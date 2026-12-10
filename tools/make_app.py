"""Bundle and sign WindowOrganizer.app (WO-S2, plan §5).

    /usr/bin/python3 tools/make_app.py [--app PATH] [--version X.Y.Z] [--identity NAME] [--skip-build] [--build-dir DIR]

macOS ties the "Device Control and Data Access" grant to the app's signature. An ad-hoc signature is a hash of one
build, so every rebuild needs a new grant (spike limit 2). When the local identity "WindowOrganizer Local" exists
(tools/make_local_identity.py --create, Tom's one-time step) the app is signed with it and the grant survives
rebuilds; otherwise it is signed ad hoc and this says so.

The version and build number live once, in Resources/version.json; --version overrides the version for one run.
"""
import argparse
import json
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP = Path.home() / 'DevOps/Dev/.state/WindowOrganizer/WindowOrganizer.app'
IDENTITY = 'WindowOrganizer Local'
BUNDLE_ID = 'local.windoworganizer.app'
VERSION_FILE = ROOT / 'Resources' / 'version.json'

PLIST = '''<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>%(id)s</string>
<key>CFBundleName</key><string>Window Organizer</string>
<key>CFBundleExecutable</key><string>WindowOrganizer</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>%(version)s</string>
<key>CFBundleVersion</key><string>%(build)s</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
'''


def info_plist(version, build):
    return PLIST % {'id': BUNDLE_ID, 'version': version, 'build': build}


def read_version(path=None):
    """(version, build) from Resources/version.json; stops with a message naming the file when either is missing or bad."""
    path = Path(path or VERSION_FILE)
    try:
        data = json.loads(path.read_text())
    except (OSError, ValueError) as error:
        sys.exit('Resources/version.json (%s) cannot be read: %s' % (path, error))
    version = data.get('version') if isinstance(data, dict) else None
    build = data.get('build') if isinstance(data, dict) else None
    if not isinstance(version, str) or not version.strip():
        sys.exit('Resources/version.json (%s): "version" must be a non-empty string' % path)
    if not isinstance(build, int) or isinstance(build, bool) or build <= 0:
        sys.exit('Resources/version.json (%s): "build" must be a whole number above 0' % path)
    return version, build


def versions(flag):
    """The version and build to write: --version wins for the version when given; the build is always the file's."""
    version, build = read_version()
    return (flag or version), build


def choose_identity(listing):
    """The local identity when `security find-identity -v -p codesigning` lists it by its exact name, else ad hoc."""
    return IDENTITY if '"%s"' % IDENTITY in listing else '-'


def sign_command(app, identity):
    return ['/usr/bin/codesign', '--force', '--sign', identity, str(app)]


def bundle(binary, app, version, build):
    """Copy the binary into the bundle. The old executable is removed first: copying over a binary that is
    running (or cached by the kernel) in place gets the new one killed at launch."""
    macos = Path(app) / 'Contents' / 'MacOS'
    macos.mkdir(parents=True, exist_ok=True)
    exe = macos / 'WindowOrganizer'
    if exe.exists():
        exe.unlink()
    shutil.copy2(binary, exe)
    (Path(app) / 'Contents' / 'Info.plist').write_text(info_plist(version, build))
    icon = ROOT / 'Resources/AppIcon.icns'
    if icon.exists():
        resources = Path(app) / 'Contents' / 'Resources'
        resources.mkdir(parents=True, exist_ok=True)
        shutil.copy2(icon, resources / icon.name)
    # SwiftPM resource bundles (words.json) sit beside the binary and are found under Contents/Resources.
    for found in sorted(Path(binary).parent.glob('*.bundle')):
        target = Path(app) / 'Contents' / 'Resources' / found.name
        target.parent.mkdir(parents=True, exist_ok=True)
        if target.exists():
            shutil.rmtree(target)
        shutil.copytree(found, target)


def parse(argv):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument('--app', type=Path, default=APP)
    ap.add_argument('--version', help='overrides the version in Resources/version.json for this run')
    ap.add_argument('--identity', help='codesign identity; default: "%s" when listed, else ad hoc' % IDENTITY)
    ap.add_argument('--skip-build', action='store_true')
    ap.add_argument('--build-dir', type=Path, default=ROOT / '.build')
    return ap.parse_args(argv)


def main(argv=None):
    args = parse(argv)
    version, build = versions(args.version)   # a bad file stops here, before any build or bundle write
    if not args.skip_build:
        subprocess.run(['swift', 'build', '--scratch-path', str(args.build_dir), '-c', 'release',
                        '--product', 'WindowOrganizer'], cwd=ROOT, check=True)
    bundle(args.build_dir / 'release' / 'WindowOrganizer', args.app, version, build)
    if args.identity:
        identity = args.identity
    else:
        listing = subprocess.run(['security', 'find-identity', '-v', '-p', 'codesigning'],
                                 capture_output=True, text=True).stdout
        identity = choose_identity(listing)
    for attribute in ('com.apple.FinderInfo', 'com.apple.ResourceFork'):
        subprocess.run(['/usr/bin/xattr', '-dr', attribute, str(args.app)], check=True, capture_output=True)
    subprocess.run(sign_command(args.app, identity), check=True, capture_output=True)
    req = subprocess.run(['/usr/bin/codesign', '--display', '--requirements', '-', str(args.app)],
                         capture_output=True, text=True).stdout.strip()
    print(args.app)
    print(req.splitlines()[-1] if req else 'no requirement')
    if identity == '-':
        print('signed ad hoc: the permission grant will not survive a rebuild. '
              'Tom\'s one-time step: /usr/bin/python3 tools/make_local_identity.py --create')
    return 0


if __name__ == '__main__':
    sys.exit(main())
