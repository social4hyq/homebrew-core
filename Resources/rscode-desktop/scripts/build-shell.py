#!/usr/bin/env python3
"""Build the OpenHarmony mksh shell packaged as rscode-shell.hnp."""

import argparse
import os
from pathlib import Path
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, required=True)
    parser.add_argument("--sdk", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--workdir", type=Path, required=True)
    args = parser.parse_args()

    source = args.source.resolve()
    workdir = args.workdir.resolve()
    workdir.mkdir(parents=True, exist_ok=True)
    sdk_native = args.sdk.resolve() / "native"
    environment = os.environ | {
        "TARGET_OS": "Linux",
        "CC": f"{sdk_native / 'llvm/bin/clang'} --target=aarch64-linux-ohos",
        "CFLAGS": "-O2 -fPIE",
        "LDFLAGS": "-pie",
        "CPPFLAGS": "-DMKSH_ASSUME_UTF8 -DMKSH_OH_ADAPT -DMKSH_DONT_EMIT_IDSTRING",
        "LC_ALL": "C",
    }
    subprocess.run(["/bin/sh", str(source / "Build.sh"), "-r", "-j"],
                   cwd=workdir, env=environment, check=True)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run([
        str(sdk_native / "llvm/bin/llvm-strip"),
        "--strip-unneeded",
        "-o", str(args.output),
        str(workdir / "mksh"),
    ], check=True)
    args.output.chmod(0o755)
    print(f"OpenHarmony mksh installed into {args.output}")


if __name__ == "__main__":
    main()
