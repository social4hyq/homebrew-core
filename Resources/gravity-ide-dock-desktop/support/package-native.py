"""Add the fixed OHOS libraries to the unsigned shell HAP during the build."""
import shutil
import sys
import zipfile
from pathlib import Path

shell, output, native = map(Path, sys.argv[1:])
library_dir = 'libs/arm64-v8a/'
libraries = {library_dir + item.name: item for item in native.iterdir()}
with zipfile.ZipFile(shell) as source, zipfile.ZipFile(output, 'x') as target:
    for member in source.infolist():
        if member.filename in libraries:
            continue
        with source.open(member) as reader, target.open(member, 'w') as writer:
            shutil.copyfileobj(reader, writer)
    for name, library in libraries.items():
        target.write(library, name, compress_type=zipfile.ZIP_STORED)
