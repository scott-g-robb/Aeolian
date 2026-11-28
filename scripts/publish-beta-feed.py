#!/usr/bin/env python3
"""Prepare beta metadata; --publish updates only the public 'updates' branch.

Run after the processed build is assigned to every active TestFlight group.
Use the expiry reported by App Store Connect, not an estimated release date.
"""
import argparse
import datetime
import json
import plistlib
import subprocess
import tempfile
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('app', type=Path)
parser.add_argument('--expires-at', required=True, help='TestFlight expiry in ISO 8601 UTC, ending in Z')
parser.add_argument('--publish', action='store_true')
args = parser.parse_args()
expiry = datetime.datetime.fromisoformat(args.expires_at.replace('Z', '+00:00'))
if expiry.tzinfo is None or expiry <= datetime.datetime.now(datetime.timezone.utc):
    raise SystemExit('The beta expiry must be a future UTC timestamp.')
info = plistlib.loads((args.app/'Contents/Info.plist').read_bytes())
assert info['CFBundleIdentifier'] == 'dev.grobb.Atmos'
subprocess.run(['python3', str(Path(__file__).with_name('verify-runtime-compatibility.py')), str(args.app)], check=True)
metadata = {'schemaVersion': 1, 'bundleIdentifier': info['CFBundleIdentifier'],
            'version': info['CFBundleShortVersionString'], 'build': int(info['CFBundleVersion']),
            'expiresAt': expiry.astimezone(datetime.timezone.utc).isoformat().replace('+00:00', 'Z')}
root = Path(__file__).resolve().parent.parent
output = root/'release-metadata/testflight.json'
output.parent.mkdir(exist_ok=True)
output.write_text(json.dumps(metadata, indent=2)+'\n')
print(f'Prepared {output}')
if args.publish:
    # An isolated checkout keeps source changes, the current branch and any
    # installed artifacts untouched. Git handles credentials through Keychain.
    with tempfile.TemporaryDirectory(prefix='aeolian-beta-feed-') as directory:
        def git(*arguments, check=True):
            return subprocess.run(['git', '-C', directory, *arguments], check=check)
        git('init', '-q', '--initial-branch=updates')
        git('remote', 'add', 'origin', 'https://github.com/scott-g-robb/Aeolian.git')
        exists = git('ls-remote', '--exit-code', '--heads', 'origin', 'refs/heads/updates', check=False)
        if exists.returncode == 0:
            git('fetch', '-q', '--depth=1', 'origin', 'updates')
            git('checkout', '-q', '-B', 'updates', 'FETCH_HEAD')
        elif exists.returncode != 2:
            raise SystemExit('Could not inspect the public updates branch.')
        for key in ('user.name', 'user.email'):
            value = subprocess.check_output(['git', '-C', str(root), 'config', key], text=True).strip()
            git('config', key, value)
        (Path(directory)/'testflight.json').write_bytes(output.read_bytes())
        git('add', 'testflight.json')
        changed = git('diff', '--cached', '--quiet', check=False)
        if changed.returncode == 1:
            git('commit', '-q', '-m', f"Publish Aeolian TestFlight {metadata['version']} ({metadata['build']})")
            git('push', 'origin', 'HEAD:refs/heads/updates')
        elif changed.returncode != 0:
            raise SystemExit('Could not compare beta metadata.')
    print('Published beta metadata; no source branch or GitHub release was changed.')
