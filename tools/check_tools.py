"""Checks for the bundling and signing tools (WO-S2). Temp folders only: no Keychain, no real app, no codesign run.

    /usr/bin/python3 tools/check_tools.py
"""
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import make_app  # noqa: E402
import make_local_identity  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent

LISTING_WITH = '''  1) 3F2A… "Apple Development: someone"
  2) 9C1B… "WindowOrganizer Local"
     2 valid identities found
'''
LISTING_WITHOUT = '''  1) 3F2A… "Apple Development: someone"
     1 valid identities found
'''
CODE_SUFFIXES = ('.swift', '.py', '.json', '.plist')


def git_env():
    """The environment without GIT_* variables, so git reads the folder it is given and nothing else."""
    return {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}


def version_hits(root, version):
    """(scanned, hits): the tracked code files under root (git ls-files), and those holding the version; version.json aside."""
    run = subprocess.run(['git', '-C', str(root), 'ls-files', '-z'], capture_output=True, text=True, env=git_env())
    if run.returncode != 0:
        raise RuntimeError('git ls-files failed in %s: %s' % (root, run.stderr.strip()))
    skip = make_app.VERSION_FILE.relative_to(make_app.ROOT).as_posix()
    scanned, hits = [], []
    for name in sorted(filter(None, run.stdout.split('\0'))):
        f = Path(root) / name
        if Path(name).suffix not in CODE_SUFFIXES or not f.is_file() or name == skip:
            continue
        scanned.append(name)
        if version in f.read_text(errors='replace'):
            hits.append(name)
    return scanned, hits


class Refuse:
    """Stands in for subprocess.run: records the call and fails the test if anything would run."""

    def __init__(self):
        self.calls = []

    def __call__(self, *args, **kwargs):
        self.calls.append(args)
        raise AssertionError('a command ran: %r' % (args,))


class MakeAppChecks(unittest.TestCase):
    def test_plist_is_a_menu_bar_app_with_a_fixed_identifier(self):
        info = plistlib.loads(make_app.info_plist('0.2', 8).encode())
        self.assertEqual(info['CFBundleIdentifier'], 'local.windoworganizer.app')
        self.assertEqual(info['CFBundleExecutable'], 'WindowOrganizer')
        self.assertEqual(info['CFBundleShortVersionString'], '0.2')
        self.assertIs(info['LSUIElement'], True)
        self.assertEqual(info['CFBundleVersion'], '8')
        self.assertEqual(plistlib.loads(make_app.info_plist('0.2', 31).encode())['CFBundleVersion'], '31')
        self.assertEqual(info['CFBundleIconFile'], 'AppIcon')
        self.assertIs(info['NSHighResolutionCapable'], True)

    def test_identity_is_used_when_listed_else_ad_hoc(self):
        self.assertEqual(make_app.choose_identity(LISTING_WITH), 'WindowOrganizer Local')
        self.assertEqual(make_app.choose_identity(LISTING_WITHOUT), '-')
        self.assertEqual(make_app.choose_identity('"WindowOrganizer Local (old)"'), '-')

    def test_sign_command(self):
        app = Path('/tmp/x/WindowOrganizer.app')
        self.assertEqual(make_app.sign_command(app, 'WindowOrganizer Local'),
                         ['/usr/bin/codesign', '--force', '--sign', 'WindowOrganizer Local', str(app)])

    def test_bundle_replaces_the_binary_instead_of_overwriting_it(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            binary = tmp / 'WindowOrganizer'
            binary.write_text('new')
            app = tmp / 'out' / 'WindowOrganizer.app'
            exe = app / 'Contents' / 'MacOS' / 'WindowOrganizer'
            exe.parent.mkdir(parents=True)
            exe.write_text('old')
            old_inode = exe.stat().st_ino
            keep = tmp / 'hold'
            os.link(exe, keep)   # holds the old inode, as a running app would
            make_app.bundle(binary, app, '0.2', 8)
            self.assertEqual(exe.read_text(), 'new')
            self.assertNotEqual(exe.stat().st_ino, old_inode)
            self.assertEqual(keep.read_text(), 'old')
            self.assertTrue((app / 'Contents' / 'Info.plist').is_file())

    def test_bundle_ships_the_resource_bundle_next_to_the_binary(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            build = tmp / 'release'
            words = build / 'WindowOrganizer_WindowOrganizerCore.bundle'
            words.mkdir(parents=True)
            (words / 'words.json').write_text('{"words":{}}')
            (build / 'WindowOrganizer').write_text('bin')
            app = tmp / 'out' / 'WindowOrganizer.app'
            make_app.bundle(build / 'WindowOrganizer', app, '0.2', 8)
            make_app.bundle(build / 'WindowOrganizer', app, '0.2', 8)   # a second bundling replaces, never nests
            shipped = app / 'Contents' / 'Resources' / words.name
            self.assertEqual((shipped / 'words.json').read_text(), '{"words":{}}')
            self.assertFalse((shipped / words.name).exists())

    def test_version_and_build_come_from_version_json(self):
        data = json.loads((ROOT / 'Resources' / 'version.json').read_text())
        self.assertEqual(make_app.VERSION_FILE, ROOT / 'Resources' / 'version.json')
        self.assertEqual(make_app.read_version(), (data['version'], data['build']))
        info = plistlib.loads(make_app.info_plist(*make_app.read_version()).encode())
        self.assertEqual(info['CFBundleShortVersionString'], data['version'])
        self.assertEqual(info['CFBundleVersion'], str(data['build']))

    def test_version_flag_wins_over_the_file_and_without_it_the_file_is_read(self):
        version, build = make_app.read_version()
        self.assertIsNone(make_app.parse([]).version)
        self.assertEqual(make_app.versions(None), (version, build))
        self.assertEqual(make_app.versions(make_app.parse(['--version', '0.2']).version), ('0.2', build))

    def test_no_version_or_build_number_is_written_in_the_tool(self):
        code = (ROOT / 'tools' / 'make_app.py').read_text()
        for key in ('CFBundleShortVersionString', 'CFBundleVersion'):
            self.assertIsNone(re.search(r'<key>%s</key>\s*<string>\d' % key, code), key)
        self.assertIsNone(re.search(r"'--version',\s*default=", code))
        version = make_app.read_version()[0]
        scanned, hits = version_hits(ROOT, version)
        self.assertIn('tools/make_app.py', scanned)
        self.assertEqual(hits, [])

    def test_the_version_scan_reads_tracked_code_files_only(self):
        env = git_env()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            texts = {'notes.md': 'release 9.8.7', 'a.py': "V = '9.8.7'", 'b.plist': '<string>9.8.7</string>',
                     'c.swift': 'let x = 1', 'Resources/version.json': '{"version": "9.8.7", "build": 1}',
                     'local/x.py': "V = '9.8.7'"}
            for name, text in texts.items():
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                (root / name).write_text(text)
            (root / 'd.plist').write_bytes(b'bplist00\xff\xfe\x00\x81')
            git = ['git', '-c', 'core.hooksPath=/dev/null', '-C', str(root)]
            subprocess.run(git + ['init', '-q'], env=env, check=True)
            subprocess.run(git + ['add', 'notes.md', 'a.py', 'b.plist', 'c.swift', 'd.plist', 'Resources/version.json'],
                           env=env, check=True)
            scanned, hits = version_hits(root, '9.8.7')
        self.assertEqual(hits, ['a.py', 'b.plist'])
        self.assertEqual(scanned, ['a.py', 'b.plist', 'c.swift', 'd.plist'])

    def test_a_bad_version_file_stops_and_names_it(self):
        bad = ['', '{', '[]', '{"version": "1.0"}', '{"build": 3}', '{"version": "", "build": 3}',
               '{"version": "1.0", "build": 0}', '{"version": "1.0", "build": -2}', '{"version": "1.0", "build": "8"}',
               '{"version": "1.0", "build": true}', '{"version": 1, "build": 3}']
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'version.json'
            for text in bad:
                path.write_text(text)
                with self.assertRaises(SystemExit) as stop:
                    make_app.read_version(path)
                self.assertIn('Resources/version.json', str(stop.exception.code), text)
            with self.assertRaises(SystemExit) as stop:
                make_app.read_version(Path(tmp) / 'missing.json')
            self.assertIn('Resources/version.json', str(stop.exception.code))

    def test_a_bad_version_file_stops_before_any_build_or_bundle_write(self):
        refuse = Refuse()
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            bad = tmp / 'version.json'
            bad.write_text('{"version": "1.0", "build": 0}')
            app = tmp / 'out' / 'WindowOrganizer.app'
            saved = make_app.VERSION_FILE, make_app.subprocess.run
            make_app.VERSION_FILE, make_app.subprocess.run = bad, refuse
            try:
                with self.assertRaises(SystemExit):
                    make_app.main(['--app', str(app), '--build-dir', str(tmp / 'build')])
            finally:
                make_app.VERSION_FILE, make_app.subprocess.run = saved
            self.assertEqual(refuse.calls, [])
            self.assertFalse((tmp / 'out').exists())

    def test_default_app_lives_in_the_dev_state_folder(self):
        self.assertEqual(make_app.APP, Path.home() / 'DevOps/Dev/.state/WindowOrganizer/WindowOrganizer.app')


class IdentityChecks(unittest.TestCase):
    def test_dry_run_runs_nothing_and_names_every_step(self):
        refuse = Refuse()
        with tempfile.TemporaryDirectory() as tmp:
            out = make_local_identity.main(['--keychain', str(Path(tmp) / 'k.keychain-db')], run=refuse)
        self.assertEqual(refuse.calls, [])
        self.assertIn('openssl req', out)
        self.assertIn('security import', out)
        self.assertIn('security add-trusted-cert -p codeSign', out)
        self.assertIn('--create', out)

    def test_certificate_is_for_code_signing(self):
        with tempfile.TemporaryDirectory() as tmp:
            cert, p12, password = make_local_identity.make_certificate(tmp, 'WO Check Local')
            text = subprocess.run(['openssl', 'x509', '-in', str(cert), '-noout', '-text'],
                                  capture_output=True, text=True, check=True).stdout
            self.assertIn('Code Signing', text)
            self.assertIn('CN=WO Check Local', text.replace(' = ', '='))
            self.assertTrue(Path(p12).stat().st_size > 0)
            self.assertTrue(password)

    def test_default_keychain_is_the_login_keychain_but_only_with_create(self):
        self.assertEqual(make_local_identity.LOGIN_KEYCHAIN, Path.home() / 'Library/Keychains/login.keychain-db')
        self.assertEqual(make_local_identity.NAME, 'WindowOrganizer Local')


class ReviewIdentityChecks(unittest.TestCase):
    def test_no_swift_source_carries_the_review_identity(self):
        root = Path(__file__).resolve().parent.parent
        hits = []
        for f in sorted((root / 'Sources').rglob('*.swift')):
            if f.name in ('Migration.swift', 'Migrate.swift'):
                continue   # GPT-WO-S4: the one place that must name the review app, to copy out of it
            for n, line in enumerate(f.read_text().splitlines(), 1):
                low = line.lower()
                if 'gptreview' in low or 'review edition' in low or 'windoworganizer.review' in low:
                    hits.append('%s:%d' % (f.relative_to(root), n))
        self.assertEqual(hits, [])


if __name__ == '__main__':
    unittest.main(verbosity=2)
