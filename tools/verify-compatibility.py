#!/usr/bin/env python3
"""Check deployment metadata and loader dependencies, not old-OS runtime behavior."""
import json
import pathlib
import plistlib
import re
import subprocess
import sys

app = pathlib.Path(sys.argv[1])
contents = app / 'Contents'
info = plistlib.loads((contents / 'Info.plist').read_bytes())
arch = sys.argv[2]
minimum = {'x86_64': '10.15.7', 'arm64': '11.0'}[arch]
def require(ok, why):
    if not ok:
        raise SystemExit(why)

def version(v):
    return tuple((list(map(int, v.split('.'))) + [0, 0])[:3])

require(info['LSMinimumSystemVersion'] == minimum and info.get('MXCompatibilityEdition') is True,
        'Wrong compatibility edition or deployment target')
require(info.get('MacOSXUpdatesEnabled') is False and info.get('SUEnableAutomaticChecks') is False
        and 'SUFeedURL' not in info and 'SUPublicEDKey' not in info, 'Unexpected automatic update configuration')
require(not (contents/'Frameworks/Sparkle.framework').exists(), 'Sparkle 2.10 cannot load on Catalina')
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
report = json.loads(subprocess.check_output([sys.executable, str(pathlib.Path(__file__).with_name('verify-bundle-architecture.py')),
                                             str(app), '--expected', arch]))
require('Contents/Frameworks/libswift_Concurrency.dylib' in report['binaries'], 'Missing Swift runtime')
for name in report['binaries']:
    path = app / name
    loads = subprocess.check_output(['otool', '-arch', arch, '-l', str(path)], text=True)
    header = re.search(r'cmd LC_(?:BUILD_VERSION|VERSION_MIN_MACOSX)\s+cmdsize \d+\s+(?:platform \S+\s+)?(?:minos|version) (\S+)', loads)
    require(header and version(header[1]) <= version(minimum), 'Incompatible deployment target: '+name)
    if name.endswith(('/MacOSX', '/FileActionsWorker')):
        paths = re.findall(r'cmd LC_RPATH\s+cmdsize \d+\s+path (\S+)', loads)
        require('/usr/lib/swift' in paths and '@executable_path/../Frameworks' in paths and
                not any('xctoolchain' in path for path in paths), 'Missing portable Swift search paths')
    for library in re.findall(r'cmd LC_LOAD_DYLIB\s+cmdsize \d+\s+name (\S+)', loads):
        require(not any(x in library for x in ['Sparkle.framework/', 'ScreenCaptureKit.framework/'] + (['UniformTypeIdentifiers.framework/'] if arch == 'x86_64' else [])),
                'Unavailable mandatory dependency: '+library)
        if library.startswith('@rpath/') and library != '@rpath/libswiftCore.dylib':
            require((contents/'Frameworks'/library[7:]).exists(), 'Missing embedded library: '+library)
    print(name, header[1])
print('PASS compatibility packaging', arch, minimum)
