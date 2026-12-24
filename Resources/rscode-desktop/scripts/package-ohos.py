#!/usr/bin/env python3
"""Attach rscode-app and rscode-bun HNPs to an unsigned RSCode HAP."""

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import stat
import subprocess
import tempfile
import zipfile


def pack_hnp(stage: Path, output_dir: Path) -> Path:
    config = json.loads((stage / "hnp.json").read_text())
    if config.get("type") != "hnp-config":
        raise ValueError("Invalid HNP config type")
    name = config["name"]
    version = config["version"]
    for link in config.get("install", {}).get("links", []):
        source = link.get("source", "")
        rel = PurePosixPath(source.lstrip("/"))
        if rel.is_absolute() or ".." in rel.parts or not (stage / rel).is_file():
            raise ValueError(f"Invalid HNP link source: {source}")
    package = output_dir / f"{name}.hnp"
    package.unlink(missing_ok=True)
    root = stage.name
    with zipfile.ZipFile(package, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        entry = zipfile.ZipInfo(f"{root}/")
        entry.create_system = 3
        entry.external_attr = ((stat.S_IFDIR | 0o755) << 16) | 0x10
        archive.writestr(entry, b"")
        for path in sorted(stage.rglob("*")):
            relative = path.relative_to(stage).as_posix()
            if path.is_symlink():
                entry = zipfile.ZipInfo(f"{root}/{relative}")
                entry.create_system = 3
                entry.external_attr = (stat.S_IFLNK | 0o777) << 16
                entry.compress_type = zipfile.ZIP_STORED
                archive.writestr(entry, os.readlink(path).encode())
                continue
            # Normalize modes: hmdfs only stores 660/770 and would strip
            # world execute bits from HNP-installed binaries.
            mode = 0o755 if path.stat().st_mode & 0o111 else 0o644
            if path.is_dir():
                entry = zipfile.ZipInfo(f"{root}/{relative}/")
                entry.create_system = 3
                entry.external_attr = ((stat.S_IFDIR | 0o755) << 16) | 0x10
                archive.writestr(entry, b"")
            else:
                entry = zipfile.ZipInfo(f"{root}/{relative}")
                entry.create_system = 3
                entry.external_attr = (stat.S_IFREG | mode) << 16
                entry.compress_type = zipfile.ZIP_DEFLATED
                archive.writestr(entry, path.read_bytes())
    return package


def prepare_hnp_permissions(package: Path, output: Path, sdk: Path):
    with tempfile.TemporaryDirectory(prefix="rscode-bin-permissions-", dir=output.parent) as directory:
        temporary = Path(directory)
        permissions = temporary / "permissions.json"
        permissions.write_text(json.dumps({
            "requestPermissions": [{"name": "ohos.permission.INHERIT_PARENT_PERMISSION"}],
        }) + "\n")
        executable = temporary / "executable"
        count = 0
        with zipfile.ZipFile(package) as source, zipfile.ZipFile(output, "w") as destination:
            for entry in source.infolist():
                data = source.read(entry)
                if (entry.external_attr >> 16 & 0o111
                        and data[:6] == b"\x7fELF\x02\x01"
                        and data[18:20] == b"\xb7\x00"
                        and int.from_bytes(data[16:18], "little") in (2, 3)
                        and int.from_bytes(data[24:32], "little") != 0):
                    executable.write_bytes(data)
                    subprocess.run([
                        str(sdk / "native/llvm/bin/llvm-objcopy"),
                        "--remove-section=.permission",
                        "--add-section", f".permission={permissions}", str(executable),
                    ], check=True)
                    data = executable.read_bytes()
                    count += 1
                destination.writestr(entry, data)
        print(f"{package.name}: configured permission inheritance for {count} executables")


def materialize_tree(app_dir: Path, target: Path):
    app_dir = app_dir.resolve()
    target = target.resolve()
    target.mkdir(parents=True, exist_ok=True)

    def find_container(pkg: Path):
        p = pkg.parent
        while p != app_dir and p.name != 'node_modules':
            p = p.parent
        return p if p.name == 'node_modules' else None

    def iter_packages(container: Path):
        for entry in container.iterdir():
            if entry.name == '.bin' or entry.name.startswith('.'):
                continue
            if entry.name.startswith('@'):
                if not entry.is_dir():
                    continue
                for pkg in entry.iterdir():
                    if pkg.is_dir():
                        yield f"{entry.name}/{pkg.name}", pkg
            else:
                if entry.is_dir():
                    yield entry.name, entry

    def exists_from(dest_pkg: Path, dep_name: str):
        p = dest_pkg
        while True:
            if (p / 'node_modules' / dep_name).exists():
                return True
            if p == target or p.parent == p:
                break
            p = p.parent
        return False

    copied = {}

    def copy_package(src_pkg: Path, dest_pkg: Path, stack):
        real = src_pkg.resolve()
        if dest_pkg.exists():
            return
        if real in stack:
            return
        if real.is_file():
            dest_pkg.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(real, dest_pkg)
            return
        dest_pkg.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(real, dest_pkg, symlinks=False)
        container = find_container(real)
        if not container:
            return
        stack = stack | {real}
        for dep_name, dep_path in iter_packages(container):
            if dep_path.resolve() == real:
                continue
            if exists_from(dest_pkg, dep_name):
                continue
            copy_package(dep_path, dest_pkg / 'node_modules' / dep_name, stack)

    def copy_path(src: Path, dest: Path):
        if src.is_symlink():
            real = src.resolve()
            if real.is_dir():
                copy_package(real, dest, frozenset())
            else:
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(real, dest)
        elif src.is_dir():
            dest.mkdir(parents=True, exist_ok=True)
            for child in src.iterdir():
                copy_path(child, dest / child.name)
        else:
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dest)

    for child in app_dir.iterdir():
        copy_path(child, target / child.name)


def build_app_hnp(app_dir: Path, stage_root: Path, version: str) -> Path:
    stage = stage_root / "rscode-app"
    target = stage / "resources/app"
    target.parent.mkdir(parents=True, exist_ok=True)
    # HNP installation does not preserve symlinks; materialize pnpm and extension links.
    materialize_tree(app_dir, target)
    # The command line launcher runs under the bundled Bun and talks to the app's launch socket.
    cli_source = Path(__file__).with_name("rscode-cli.js")
    if cli_source.is_file():
        app_bin = target / "bin"
        app_bin.mkdir(parents=True, exist_ok=True)
        shutil.copy2(cli_source, app_bin / "rscode-cli.js")
        (app_bin / "rscode-cli.js").chmod(0o644)
        wrapper = app_bin / "rscode"
        wrapper.write_text(
            "#!/bin/sh\n"
            "if [ -n \"$RSCODE_APP_ROOT\" ] && [ -f \"$RSCODE_APP_ROOT/bin/rscode-cli.js\" ]; then\n"
            "  app_root=\"$RSCODE_APP_ROOT\"\n"
            "else\n"
            "  app_root=\"\"\n"
            "  for candidate in /data/app/rscode-app.org/rscode-app_*/resources/app /data/service/hnp/rscode-app.org/rscode-app_*/resources/app; do\n"
            "    if [ -f \"$candidate/bin/rscode-cli.js\" ]; then app_root=\"$candidate\"; fi\n"
            "  done\n"
            "fi\n"
            "if [ -z \"$app_root\" ]; then\n"
            "  echo \"rscode: CLI script not found\" >&2\n"
            "  exit 1\n"
            "fi\n"
            "if command -v bun >/dev/null 2>&1; then\n"
            "  exec bun \"$app_root/bin/rscode-cli.js\" \"$@\"\n"
            "fi\n"
            "for bun_bin in /data/app/bin/bun /data/service/hnp/bin/bun; do\n"
            "  if [ -x \"$bun_bin\" ]; then\n"
            "    exec \"$bun_bin\" \"$app_root/bin/rscode-cli.js\" \"$@\"\n"
            "  fi\n"
            "done\n"
            "echo \"rscode: bun not found\" >&2\n"
            "exit 1\n"
        )
        wrapper.chmod(0o755)
    # Bun on OHOS reports process.platform == "openharmony"; point the npm
    # package at the HNP-installed ripgrep instead of shipping a Linux binary.
    pkg = (target / "node_modules/.pnpm/@vscode+ripgrep-universal@1.18.0"
           "/node_modules/@vscode/ripgrep-universal")
    if (pkg / "bin").is_dir():
        shutil.rmtree(pkg / "bin")
    index = pkg / "lib/index.js"
    if index.is_file():
        text = index.read_text()
        old_fn = "export function binPathFor({ os, arch }) {\n"
        if old_fn in text and "openharmony" not in text:
            text = text.replace(old_fn, old_fn + "    if (os === 'openharmony') return '/data/app/bin/rg';\n", 1)
            index.write_text(text)
    links = [{"source": "/resources/app/bin/rscode", "target": "rscode"}] if (stage / "resources/app/bin/rscode").is_file() else []
    (stage / "hnp.json").write_text(json.dumps({
        "type": "hnp-config",
        "name": "rscode-app",
        "version": version,
        "install": {"links": links},
    }, indent=2) + "\n")
    return pack_hnp(stage, stage_root)


def build_bun_hnp(bun: Path, stage_root: Path) -> Path:
    stage = stage_root / "rscode-bun"
    (stage / "bin").mkdir(parents=True, exist_ok=True)
    shutil.copy2(bun, stage / "bin/bun")
    (stage / "bin/bun").chmod(0o755)
    (stage / "hnp.json").write_text(json.dumps({
        "type": "hnp-config",
        "name": "rscode-bun",
        "version": "1.4.5",
        "install": {"links": [{"source": "/bin/bun", "target": "bun"}]},
    }, indent=2) + "\n")
    return pack_hnp(stage, stage_root)


def build_shell_hnp(shell: Path, stage_root: Path) -> Path:
    stage = stage_root / "rscode-shell"
    (stage / "bin").mkdir(parents=True, exist_ok=True)
    shutil.copy2(shell, stage / "bin/sh")
    (stage / "bin/sh").chmod(0o755)
    (stage / "hnp.json").write_text(json.dumps({
        "type": "hnp-config",
        "name": "rscode-shell",
        "version": "1.2.0",
        "install": {"links": [{"source": "/bin/sh", "target": "rscode-sh"}]},
    }, indent=2) + "\n")
    return pack_hnp(stage, stage_root)


def build_rg_hnp(rg: Path, pcre2: Path, stage_root: Path) -> Path:
    stage = stage_root / "rscode-rg"
    (stage / "bin").mkdir(parents=True, exist_ok=True)
    (stage / "lib").mkdir(parents=True, exist_ok=True)
    shutil.copy2(rg, stage / "bin/rg")
    (stage / "bin/rg").chmod(0o755)
    shutil.copy2(pcre2, stage / "lib/libpcre2-8.so.0")
    (stage / "lib/libpcre2-8.so.0").chmod(0o755)
    (stage / "hnp.json").write_text(json.dumps({
        "type": "hnp-config",
        "name": "rscode-rg",
        "version": "16.0.0",
        "install": {"links": [{"source": "/bin/rg", "target": "rg"}]},
    }, indent=2) + "\n")
    return pack_hnp(stage, stage_root)


def attach(hnps: list[tuple[str, Path]], hap: Path, output: Path, sdk: Path):
    if hap.resolve() == output.resolve():
        raise ValueError("Output must differ from the input unsigned HAP")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="rscode-attach-", dir=output.parent) as directory:
        temp = Path(directory)
        current = hap
        for name, package in hnps:
            prepared = temp / f"{name}.permission.hnp"
            prepare_hnp_permissions(package, prepared, sdk)
            next_hap = temp / f"{name}.hap"
            archive_path = f"hnp/arm64-v8a/{name}.hnp"
            with zipfile.ZipFile(current) as source, zipfile.ZipFile(next_hap, "w") as dest:
                config = json.loads(source.read("module.json"))
                packages = config["module"].setdefault("hnpPackages", [])
                packages[:] = [p for p in packages if p["package"] != f"{name}.hnp"]
                packages.append({"package": f"{name}.hnp", "type": "private"})
                for p in packages:
                    p["independentSign"] = True
                for entry in source.infolist():
                    if entry.filename == archive_path:
                        continue
                    data = json.dumps(config).encode() if entry.filename == "module.json" else source.read(entry)
                    dest.writestr(entry, data)
                dest.write(prepared, archive_path, compress_type=zipfile.ZIP_DEFLATED)
            with zipfile.ZipFile(next_hap) as check:
                if check.read(archive_path) != prepared.read_bytes():
                    raise ValueError(f"HAP {name} payload verification failed")
            current = next_hap
        shutil.copyfile(current, output)
        with zipfile.ZipFile(output) as result:
            result.testzip()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=Path, required=True)
    parser.add_argument("--shell", type=Path, required=True)
    parser.add_argument("--bun", type=Path, required=True)
    parser.add_argument("--rg", type=Path, required=True)
    parser.add_argument("--pcre2", type=Path, required=True)
    parser.add_argument("--sdk", type=Path, required=True)
    parser.add_argument("--hap", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--version", default="1.151.0.1")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="rscode-hnp-", dir=args.output.parent) as directory:
        root = Path(directory)
        app_hnp = build_app_hnp(args.app, root, args.version)
        shell_hnp = build_shell_hnp(args.shell, root)
        bun_hnp = build_bun_hnp(args.bun, root)
        rg_hnp = build_rg_hnp(args.rg, args.pcre2, root)
        attach([("rscode-app", app_hnp), ("rscode-shell", shell_hnp),
                ("rscode-bun", bun_hnp), ("rscode-rg", rg_hnp)],
               args.hap, args.output, args.sdk)


if __name__ == "__main__":
    main()
