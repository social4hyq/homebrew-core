#!/usr/bin/env python3
"""Stage the pinned arm64 graphics libraries using PrepareOpenHarmonyGraphics.ps1's checks."""

import argparse
import hashlib
import json
import re
import shutil
import subprocess
import tempfile
from collections import deque
from dataclasses import dataclass
from pathlib import Path
from zipfile import ZipFile


ABI = "arm64-v8a"
RID = "linux-musl-arm64"
MUSL = "libc.musl-aarch64.so.1"
LIBC = "libc.so"
COMPONENTS = {
    "libSkiaSharp.so": ("skiasharp", "SkiaSharp"),
    "libHarfBuzzSharp.so": ("harfbuzzsharp", "HarfBuzzSharp"),
}
PACKAGE_NOTICES = ("LICENSE.txt", "THIRD-PARTY-NOTICES.txt")
SDK_NOTICES = (
    "Brotli-1.1.0.txt", "bzip2-1.0.8.txt", "Expat-COPYING.txt",
    "Fontconfig-2.15.0.txt", "FreeType-2.13.3.txt", "libpng-1.6.44.txt",
    "zlib-1.3.1.txt", "THIRD-PARTY.txt",
)


@dataclass
class Elf:
    needed: list[str]
    soname: str | None
    dynstr: tuple[int, int] | None
    imports: set[str]
    exports: set[str]


def read_elf(reader: Path, path: Path) -> Elf:
    text = subprocess.check_output([
        reader, "--wide", "--file-header", "--section-headers", "--dynamic-table",
        "--dyn-syms", path,
    ], text=True, encoding="utf-8")
    for pattern in (r"Class:\s+ELF64\b", r"Type:\s+DYN\b", r"Machine:\s+AArch64\b"):
        if not re.search(pattern, text):
            raise ValueError(f"Expected an AArch64 ELF64 shared library in {path}")

    needed = re.findall(r"\(NEEDED\)\s+Shared library: \[([^\]]+)\]", text)
    soname = re.search(r"\(SONAME\)\s+Library soname: \[([^\]]+)\]", text)
    dynstr = re.search(r"\.dynstr\s+STRTAB\s+[\da-f]+\s+([\da-f]+)\s+([\da-f]+)", text)
    imports = set()
    exports = set()
    for binding, index, symbol in re.findall(
        r"^\s*\d+:\s+\S+\s+\d+\s+\S+\s+(GLOBAL|WEAK|UNIQUE)\s+"
        r"(?:DEFAULT|PROTECTED)\s+(\S+)\s+(\S+)", text, re.MULTILINE,
    ):
        if index == "UND":
            if binding == "GLOBAL":
                imports.add(symbol)
        else:
            exports.add(symbol.replace("@@", "@"))
            if "@@" in symbol:
                exports.add(symbol.split("@@", 1)[0])
    return Elf(
        needed, soname[1] if soname else None,
        (int(dynstr[1], 16), int(dynstr[2], 16)) if dynstr else None,
        imports, exports,
    )


def sha256(path: Path) -> str:
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest().upper()


def adapt_library(reader: Path, source: Path, output: Path, soname: str) -> Elf:
    before = read_elf(reader, source)
    if MUSL not in before.needed or before.dynstr is None:
        raise ValueError(f"Missing the pinned musl dependency or .dynstr in {source}")
    offset, size = before.dynstr
    image = bytearray(source.read_bytes())
    old = MUSL.encode("ascii") + b"\0"
    index = image.find(old, offset, offset + size)
    if index < 0 or image.find(old, index + 1, offset + size) >= 0:
        raise ValueError(f"Expected one musl dependency string in .dynstr in {source}")
    # Keep dynamic string offsets stable for symbol-version records.
    image[index:index + len(old)] = LIBC.encode("ascii").ljust(len(old), b"\0")
    output.write_bytes(image)
    after = read_elf(reader, output)
    expected = [LIBC if name == MUSL else name for name in before.needed]
    if (after.soname, after.needed, after.imports, after.exports) != (
        soname, expected, before.imports, before.exports,
    ):
        raise ValueError(f"Unexpected ELF metadata change in {source.name}")
    return after


def check_closure(libraries: dict[str, Elf], sdk_exports: set[str]) -> None:
    for name, elf in libraries.items():
        linked = sdk_exports.copy()
        visited = {LIBC}
        pending = deque(elf.needed)
        while pending:
            dependency = pending.popleft()
            if dependency in visited:
                continue
            if dependency not in libraries:
                raise ValueError(f"Missing dependency {dependency} for {name}")
            visited.add(dependency)
            provider = libraries[dependency]
            linked.update(provider.exports)
            pending.extend(provider.needed)
        if missing := elf.imports - linked:
            raise ValueError(f"Incomplete SDK symbol closure for {name}: {', '.join(sorted(missing))}")


def extract_package(archive: Path, target: Path, library: str) -> Path:
    target.mkdir()
    binary = f"runtimes/{RID}/native/{library}"
    with ZipFile(archive) as package:
        for member in (binary, *PACKAGE_NOTICES):
            # Copy exactly the selected members under fixed names.
            with package.open(member) as source, (target / Path(member).name).open("xb") as output:
                shutil.copyfileobj(source, output)
    return target / library


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    for option in ("checkout", "sdk", "downloads", "extractions", "prebuilt", "destination"):
        parser.add_argument(f"--{option}", type=Path, required=True)
    args = parser.parse_args()
    destination = args.destination.absolute()
    if destination.exists() or destination.is_symlink():
        parser.error(f"Destination already exists: {destination}")

    pinned_scripts = args.checkout / "scripts"
    lock = json.loads((pinned_scripts / "graphics-packages.lock.json").read_text())
    sdk = json.loads((args.sdk / "oh-uni-package.json").read_text())
    if (sdk["apiVersion"], sdk["releaseType"]) != ("26", "Release"):
        parser.error("Use the OpenHarmony API 26 Release Native SDK")
    reader = args.sdk.absolute() / "llvm/bin/llvm-readelf"
    sdk_exports = read_elf(reader, args.sdk / "sysroot/usr/lib/aarch64-linux-ohos/libc.so").exports
    if not sdk_exports:
        raise ValueError("No exports parsed from the SDK libc")

    sources = {}
    for name, (key, _) in COMPONENTS.items():
        package, version = (lock[key][field] for field in ("package", "version"))
        archive = args.downloads / key / f"{package}.{version}.nupkg"
        with tempfile.TemporaryDirectory(prefix=f"{key}-", dir=args.extractions) as extraction:
            extracted = extract_package(archive, Path(extraction) / "package", name)
            sources[name] = (extracted.read_bytes(), {
                notice: extracted.with_name(notice).read_bytes() for notice in PACKAGE_NOTICES
            })

    with tempfile.TemporaryDirectory(prefix=".graphics-", dir=destination.parent) as temporary:
        stage = Path(temporary) / "ready"
        stage.mkdir()
        licenses = stage / "licenses"
        licenses.mkdir()
        metadata = {}
        libraries = {}
        with tempfile.TemporaryDirectory(prefix="verified-", dir=args.extractions) as verification:
            for name, expected_hash in lock["hashes"][ABI].items():
                source = args.prebuilt / name
                soname = name
                if name in COMPONENTS:
                    key, label = COMPONENTS[name]
                    soname = lock[key]["soname"]
                    source = Path(verification) / name
                    data, notices = sources[name]
                    source.write_bytes(data)
                    for notice, text in notices.items():
                        (licenses / f"{label}-{notice}").write_bytes(text)
                source_hash = sha256(source)
                if source_hash != expected_hash:
                    raise ValueError(f"SHA-256 mismatch for {ABI} {name}: {source_hash}")
                output = stage / name
                elf = adapt_library(reader, source, output, soname)
                libraries[name] = elf
                metadata[name] = {
                    "sourceSha256": source_hash, "sha256": sha256(output),
                    "soname": elf.soname, "needed": elf.needed,
                }
        check_closure(libraries, sdk_exports)
        for notice in SDK_NOTICES:
            shutil.copyfile(pinned_scripts / "graphics-licenses" / notice, licenses / notice)
        manifest = {
            "abi": ABI, "api": sdk["apiVersion"], "sdkVersion": sdk["version"],
            "skiaSharp": lock["skiasharp"]["version"],
            "harfBuzzSharp": lock["harfbuzzsharp"]["version"],
            "openHarmonyNetRevision": lock["openharmonyNetRevision"],
            "libraries": metadata,
            "licenses": {path.name: sha256(path) for path in sorted(licenses.iterdir())},
        }
        (stage / "graphics-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        stage.rename(destination)
    print(f"Prepared {len(libraries)} graphics libraries for {ABI} at {destination}")


if __name__ == "__main__":
    main()
