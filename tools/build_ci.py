#!/usr/bin/env python3
"""Compile two independently signed iOS dylibs and deterministic Debian archives on macOS."""
import hashlib
import io
import os
import pathlib
import struct
import subprocess
import sys
import tarfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
ARCH, DEB_ARCH = sys.argv[1:]
assert (ARCH, DEB_ARCH) in [('arm64', 'iphoneos-arm64'), ('arm64e', 'iphoneos-arm64e')]
assert sys.platform == 'darwin'
run = lambda *cmd: subprocess.run(cmd, check=True)
sdk = subprocess.check_output(['xcrun', '--sdk', 'iphoneos', '--show-sdk-path'], text=True).strip()
version = '0.9.11'
output = ROOT / 'out'
output.mkdir(exist_ok=True)
dylib = output / f'KeyboardShell17-{ARCH}.dylib'
sources = ['Tweak.m', 'KeyboardViews.m', 'Keyplane.m', 'KeyplaneImages.m',
           'KeyPreview.m', 'Dock.m', 'CandidateBar.m', 'Snapshots.m', 'RimEffects.m', 'GaussianBackground.m']
run('xcrun', '--sdk', 'iphoneos', 'clang', '-target', f'{ARCH}-apple-ios17.0', '-isysroot', sdk,
    '-fobjc-arc', '-fblocks', '-O2', '-fvisibility=hidden', '-Wno-deprecated-declarations',
    '-dynamiclib', '-Wl,-install_name,@rpath/KeyboardShell17.dylib',
    '-framework', 'UIKit', '-framework', 'QuartzCore', '-framework', 'CoreGraphics',
    '-o', str(dylib), *(str(ROOT / source) for source in sources))
run('codesign', '--force', '--sign', '-', '--timestamp=none', str(dylib))
run('codesign', '--verify', '--strict', '--verbose=2', str(dylib))
data = dylib.read_bytes()
assert data[:4] == bytes.fromhex('cffaedfe'), 'not a thin 64-bit Mach-O'
cpu, subtype = struct.unpack_from('<II', data, 4)
assert cpu == 0x0100000c and subtype == (0x80000002 if ARCH == 'arm64e' else 0), (hex(cpu), hex(subtype))
print('Mach-O arch:', ARCH, 'subtype:', hex(subtype))
run('xcrun', 'otool', '-L', str(dylib))
run('codesign', '-dv', '--verbose=4', str(dylib))

prefix = 'var/jb/Library/MobileSubstrate/DynamicLibraries' if ARCH == 'arm64' else 'Library/MobileSubstrate/DynamicLibraries'
control = (f'Package: com.keyboardshell17.theme\nName: KeyboardShell17\nVersion: {version}\nArchitecture: {DEB_ARCH}\nDescription: Keyboard glass rim, native keys\nMaintainer: Ning&半生年华\nAuthor: Ning&半生年华\nSection: Tweaks\nDepends: firmware (>= 17.0)\nInstalled-Size: 128\n').encode()

def tar_bytes(entries):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode='w:gz', format=tarfile.GNU_FORMAT) as tf:
        for path, content, mode in entries:
            info = tarfile.TarInfo(path)
            info.uid = info.gid = 0
            info.uname = info.gname = 'root'
            info.mtime = 0
            info.mode = mode
            if content is None:
                info.type = tarfile.DIRTYPE
                info.size = 0
                tf.addfile(info)
            else:
                info.size = len(content)
                tf.addfile(info, io.BytesIO(content))
    return buf.getvalue()

parts = prefix.split('/')
dirs = [('/'.join(parts[:i])+'/', None, 0o755) for i in range(1, len(parts)+1)]
payload = tar_bytes(dirs + [(prefix+'/KeyboardShell17.dylib', data, 0o755), (prefix+'/KeyboardShell17.plist', (ROOT/'KeyboardShell17.plist').read_bytes(), 0o644)])
control_tar = tar_bytes([('control', control, 0o644)])

def ar_part(name, contents):
    encoded = f'{name}/'.ljust(16) + f'{0:<12}{0:<6}{0:<6}{100644:<8}{len(contents):<10}' + '`\n'
    assert len(encoded) == 60
    return encoded.encode('ascii') + contents + (b'\n' if len(contents) % 2 else b'')

pkg = output / f'com.keyboardshell17.theme_{version}_{DEB_ARCH}.deb'
pkg.write_bytes(b'!<arch>\n'+ar_part('debian-binary', b'2.0\n')+ar_part('control.tar.gz', control_tar)+ar_part('data.tar.gz', payload))
print(pkg, pkg.stat().st_size, hashlib.sha256(pkg.read_bytes()).hexdigest())
run('ar', 't', str(pkg))
