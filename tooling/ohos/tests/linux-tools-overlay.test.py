#!/usr/bin/env python3
"""Exercise APK overlays without foreign execution or package install scripts."""
import gzip
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location('linux_tools', ROOT / 'tooling/ohos/ci/prepare-linux-tools.py')
tools = importlib.util.module_from_spec(spec)
spec.loader.exec_module(tools)


def payload(entries):
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode='w') as archive:
        for name, data, link in entries:
            member = tarfile.TarInfo(name)
            member.mode = 0o755
            if link is not None:
                member.type = tarfile.SYMTYPE
                member.linkname = link
                archive.addfile(member)
            else:
                member.size = len(data)
                archive.addfile(member, io.BytesIO(data))
    return buffer.getvalue()


class ToolsOverlayTests(unittest.TestCase):
    def test_pinned_payload_and_dns_without_install_scripts(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'apks').mkdir()
            entries = [(f'usr/bin/{name}', b'tool', None) for name in ('python3', 'gh', 'git', 'rg')]
            entries += [('usr/bin/python-alias', b'', 'python3')]
            entries += [('usr/lib/python3.14/ensurepip/_bundled/pip-test.whl', b'wheel', None)]
            archive = gzip.compress(b'signature') + gzip.compress(b'control') + gzip.compress(payload(entries))
            (root / 'apks/tool.apk').write_bytes(archive)
            row = {'filename': 'tool.apk', 'bytes': len(archive), 'sha256': hashlib.sha256(archive).hexdigest()}
            lock = root / 'lock.json'
            lock.write_text(json.dumps([row]))
            tools.prepare(root, root / 'output', lock)
            self.assertEqual((root / 'output/etc/resolv.conf').read_text(), 'nameserver 10.0.2.3\n')
            self.assertEqual((root / 'output/usr/bin/python').read_bytes(), b'tool')
            self.assertEqual((root / 'output/usr/bin/python-alias').read_bytes(), b'tool')
            self.assertEqual((root / 'output/usr/bin/gh').stat().st_mode & 0o777, 0o755)
            row['sha256'] = '0' * 64
            lock.write_text(json.dumps([row]))
            with self.assertRaisesRegex(ValueError, 'package lock'):
                tools.prepare(root, root / 'tampered', lock)

    def test_deferred_hardlink_and_escape(self):
        for linkname in ('usr/bin/tool', '../outside'):
            with self.subTest(linkname=linkname), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                output = root / 'output'
                output.mkdir()
                (root / 'outside').write_bytes(b'outside')
                buffer = io.BytesIO()
                with tarfile.open(fileobj=buffer, mode='w') as archive:
                    member = tarfile.TarInfo('usr/bin/alias')
                    member.type = tarfile.LNKTYPE
                    member.linkname = linkname
                    archive.addfile(member)
                    member = tarfile.TarInfo('usr/bin/tool')
                    member.mode = 0o755
                    member.size = 4
                    archive.addfile(member, io.BytesIO(b'tool'))
                with tarfile.open(fileobj=io.BytesIO(buffer.getvalue())) as archive:
                    if linkname == '../outside':
                        with self.assertRaisesRegex(ValueError, 'hardlink escapes'):
                            tools.extract_payload(archive, output)
                    else:
                        tools.extract_payload(archive, output)
                        self.assertTrue((output / 'usr/bin/alias').samefile(output / 'usr/bin/tool'))

    def test_reject_escape_and_symlink_parent(self):
        for entries in ([('../escape', b'x', None)], [('/escape', b'x', None)],
                        [('dir', b'', '/tmp'), ('dir/escape', b'x', None)]):
            with self.subTest(entries=entries), tempfile.TemporaryDirectory() as directory:
                with tarfile.open(fileobj=io.BytesIO(payload(entries))) as archive:
                    with self.assertRaises(ValueError):
                        tools.extract_payload(archive, Path(directory))


if __name__ == '__main__':
    unittest.main()
