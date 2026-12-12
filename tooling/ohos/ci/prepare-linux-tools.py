#!/usr/bin/env python3
"""Prepare a production tools overlay from the pinned RISC-V APK payloads.

Never executes foreign binaries or APK install scripts. The base filesystem is
installed separately by guest/install-init.sh, before this overlay is applied.
"""
import argparse
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import shutil
import tarfile
import zlib


def extract_payload(archive, root):
    links = []
    for member in archive:
        name = PurePosixPath(member.name)
        if name.is_absolute() or '..' in name.parts:
            raise ValueError('APK path escapes tools root')
        target = root.joinpath(*name.parts)
        if target == root:
            continue
        parent = root
        for part in name.parts[:-1]:
            parent /= part
            if parent.is_symlink():
                raise ValueError('APK path traverses a symlink')
            parent.mkdir(exist_ok=True)
        if member.isdir():
            if target.is_symlink():
                raise ValueError('APK directory replaces a symlink')
            target.mkdir(exist_ok=True)
        elif member.isfile():
            if target.exists() or target.is_symlink():
                target.unlink()
            with archive.extractfile(member) as source, target.open('xb') as sink:
                shutil.copyfileobj(source, sink)
        elif member.issym():
            if target.exists() or target.is_symlink():
                target.unlink()
            target.symlink_to(member.linkname)
        elif member.islnk():
            links.append((target, member.linkname))
            continue
        else:
            raise ValueError('Unsupported APK archive node')
        if not member.issym():
            target.chmod(member.mode & 0o777)
    for target, name in links:
        parent = root
        for part in target.relative_to(root).parts[:-1]:
            parent /= part
            if parent.is_symlink():
                raise ValueError('APK hardlink traverses a symlink')
        source = (root / name).resolve()
        if not source.is_relative_to(root) or not source.is_file():
            raise ValueError('APK hardlink escapes tools root')
        if target.exists() or target.is_symlink():
            target.unlink()
        target.hardlink_to(source)


def prepare(inputs, output, lock):
    output = output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    for row in json.loads(lock.read_text()):
        data = (inputs / 'apks' / row['filename']).read_bytes()
        if len(data) != row['bytes'] or hashlib.sha256(data).hexdigest() != row['sha256']:
            raise ValueError('APK differs from package lock: ' + row['filename'])
        members = []
        while data:
            decoder = zlib.decompressobj(31)
            members.append(decoder.decompress(data) + decoder.flush())
            if not decoder.eof:
                raise ValueError('Truncated APK gzip member')
            data = decoder.unused_data
        if len(members) != 3:
            raise ValueError('Expected signature, control and data APK members')
        with tarfile.open(fileobj=io.BytesIO(members[2])) as archive:
            extract_payload(archive, output)
    (output / 'etc').mkdir(exist_ok=True)
    (output / 'etc/resolv.conf').write_text('nameserver 10.0.2.3\n')
    for name in ('usr/bin/python3', 'usr/bin/gh', 'usr/bin/git', 'usr/bin/rg'):
        if not (output / name).exists():
            raise ValueError('Required tool missing: ' + name)
    if not list(output.glob('usr/lib/python3*/ensurepip/_bundled/pip-*.whl')):
        raise ValueError('Python APK must include the pip wheel used by the command router')
    alias = output / 'usr/bin/python'
    if not alias.exists() and not alias.is_symlink():
        alias.symlink_to('python3')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--inputs', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    lock = Path(__file__).resolve().parents[1] / 'research/linux-job/packages.lock.json'
    prepare(args.inputs, args.output, lock)


if __name__ == '__main__':
    main()
