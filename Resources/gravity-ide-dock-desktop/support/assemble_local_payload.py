"""Extract the regular files from the official Antigravity IDE app tree."""
import shutil
import tarfile
from pathlib import PurePosixPath


def selected_app(tarball, destination):
    prefix = 'Antigravity IDE/resources/app/'
    with tarfile.open(tarball, 'r|gz') as archive:
        for member in archive:
            if not member.name.startswith(prefix) or not member.isfile():
                continue
            relative = PurePosixPath(member.name[len(prefix):])
            if not relative.parts or relative.is_absolute() or '..' in relative.parts:
                raise ValueError(f'unsafe IDE resource path: {relative}')
            target = destination / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.extractfile(member) as source, target.open('xb') as output:
                shutil.copyfileobj(source, output)
            target.chmod(0o700 if member.mode & 0o111 else 0o600)
    if not (destination / 'out/main.js').is_file():
        raise ValueError('vendor app is missing out/main.js')
