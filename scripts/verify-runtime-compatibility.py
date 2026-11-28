#!/usr/bin/env python3
"""Reject the Date comparison imports responsible for the 0.14.4 review crash."""
import argparse
import subprocess
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('app', type=Path)
args = parser.parse_args()
binary = args.app / 'Contents/MacOS/Aeolian'
architectures = subprocess.check_output(['lipo', '-archs', str(binary)], text=True).split()
if set(architectures) != {'arm64', 'x86_64'}:
    raise SystemExit(f'Expected arm64 and x86_64, found {architectures}')
for architecture in architectures:
    imports = subprocess.check_output(['xcrun', 'dyld_info', '-arch', architecture,
                                       '-imports', str(binary)], text=True)
    for symbol in ('_$s10Foundation4DateV2geoiySbAC_ACtFZ',
                   '_$s10Foundation4DateV2leoiySbAC_ACtFZ'):
        if symbol in imports:
            raise SystemExit(f'{architecture}: unsafe back-deployed Date comparison import: {symbol}')
print('Verified both architectures: no affected Foundation Date >= or <= imports.')
