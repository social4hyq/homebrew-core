#!/usr/bin/env python3
"""Copy the pinned arm64 font libraries out of a partial clone of ohos_net-opensource."""

import argparse
import shutil
import subprocess
from pathlib import Path


REVISION = "9114affc54e9d7d94246708b841ec7f037119ea6"
PREFIX = "prebuilt/native/arm64-v8a"
LIBRARIES = (
    "libbrotlicommon.so.1",
    "libbrotlidec.so.1",
    "libbz2.so.1",
    "libexpat.so.1",
    "libfontconfig.so.1",
    "libfreetype.so.6",
    "libpng16.so.16",
    "libz.so.1",
)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--git-dir", type=Path, required=True, help="Partial clone of OpenHarmonyPCDeveloper/ohos_net-opensource")
    parser.add_argument("--destination", type=Path, required=True)
    args = parser.parse_args()
    if args.destination.exists():
        parser.error(f"Destination already exists: {args.destination}")
    args.destination.mkdir()
    for name in LIBRARIES:
        blob = subprocess.check_output(
            ["git", "-C", str(args.git_dir), "cat-file", "blob", f"{REVISION}:{PREFIX}/{name}"]
        )
        (args.destination / name).write_bytes(blob)
        print(args.destination / name)


if __name__ == "__main__":
    main()
