#!/usr/bin/env python3
"""Build a self-contained native design preview for this Mac. Never launches it."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / 'target' / 'design-preview'
IDENTIFIER = 'com.codegraff.harness.design-preview.local'
DIST_IDENTIFIER = 'com.codegraff.harness.design-preview'
EXE = 'harness-design-preview'  # Finder uses this name to select the offline entry point


def info_bytes(identifier, version):
    return plistlib.dumps({
        'CFBundleIdentifier': identifier, 'CFBundleExecutable': EXE,
        'CFBundleName': 'Harness Design Preview', 'CFBundleDisplayName': 'Harness Design Preview',
        'CFBundleShortVersionString': version, 'CFBundleVersion': version, 'CFBundlePackageType': 'APPL',
        'LSMinimumSystemVersion': '12.0', 'NSHighResolutionCapable': True,
        'NSPrincipalClass': 'NSApplication',
    })


def notices(root):
    # Only public license material goes into Resources. Keep upstream notice links valid.
    project = '''LICENSE THIRD_PARTY_NOTICES.md
        third_party/licenses/CodeGraff-LICENSE.txt third_party/licenses/Geist-OFL.txt
        third_party/licenses/GoogleSansCode-OFL.txt third_party/licenses/LaTeX-Rust-NOTICES.txt third_party/licenses/Zeron-MIT.txt
        apps/nano/nanoui/LICENSE apps/nano/nanoui/THIRD_PARTY_NOTICES.md
        apps/nano/assets/file-icons/LICENSE.symbols apps/nano/assets/icons/LICENSE.lobehub
        apps/nano/assets/icons/LICENSE.mlx apps/nano/assets/icons/LICENSE.omlx apps/nano/assets/session-emoji/LICENSE
        apps/nano/assets/fonts/licenses/Geist-OFL.txt apps/nano/assets/fonts/licenses/THIRD_PARTY_NOTICES.md
        apps/nano/native_math/vendor/latex-rust/LICENSE-APACHE apps/nano/native_math/vendor/latex-rust/LICENSE-MIT
        apps/nano/native_math/vendor/latex-rust/fonts/stix-two-math/OFL.txt'''.split()
    project += ['apps/nano/nanoui/third_party/licenses/' + f for f in (
        'GPUI-Apache-2.0.txt', 'GPUI-Kit-Apache-2.0.txt', 'Lato-OFL.txt', 'Unicode-3.0.txt',
        'Windows-Terminal-MIT.txt', 'brotli-MIT.txt', 'codegraff-LICENSE.txt', 'gpui-motion-MIT.txt', 'mygo-MIT.txt')]
    files = [(root / p, Path(p)) for p in project]
    packages = root / 'apps/nano/zig-pkg'
    files += [(packages / 'N-V-__8AAJStHwHBMyJpk0Co2z_LW7obT2wCMdyGdJZ6LYHH/LICENSE.txt', Path('third_party/luau/LICENSE.txt')),
              (packages / 'http_zig-0.1.0-2CB7E00SAwAnwnBkJDgCDm3zLwrCmZZkHNSw5t7X9Vbf/LICENSE', Path('third_party/http-zig/LICENSE'))]
    manifest = root / 'apps/nano/native_math/Cargo.toml'
    crates = json.loads(subprocess.check_output(['cargo', 'metadata', '--offline', '--locked', '--format-version=1', '--manifest-path', str(manifest)]))
    for crate in crates['packages']:
        if not crate['source']:  # vendored math, covered above
            continue
        if crate['source'] != 'registry+https://github.com/rust-lang/crates.io-index':
            raise ValueError('unreviewed native-math dependency source')
        folder = Path(crate['manifest_path']).parent
        items = [p for p in sorted(folder.iterdir()) if re.fullmatch(r'(LICENSE(?:-(?:MIT|APACHE|ZLIB|0BSD))?(?:\.md)?|COPYRIGHT|COPYING|UNLICENSE|NOTICE)', p.name)]
        if not items:
            raise ValueError('no redistributable notice found for ' + crate['name'])
        dest = Path('third_party/cargo') / (crate['name'] + '-' + crate['version'])
        files.extend((p, dest / p.name) for p in items)
    return files


def review_bytes(data, home):
    if (home and home in data) or b'/Users/' in data or re.search(rb'-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----', data):
        raise ValueError('release input contains a build-machine path or private-key header')


def assemble_distribution(app, binary, version, files):
    for source, target in files:
        if not source.is_file() or source.is_symlink():
            raise FileNotFoundError(source)
        if target.is_absolute() or '..' in target.parts:
            raise ValueError('notice target must be relative to Resources')
        review_bytes(source.read_bytes(), os.fsencode(Path.home()))
    if not binary.is_file() or binary.is_symlink():
        raise FileNotFoundError(binary)
    review_bytes(binary.read_bytes(), os.fsencode(Path.home()))
    app.mkdir(parents=True, exist_ok=False)  # never touch an existing signed app
    try:
        contents = app / 'Contents'
        (contents / 'MacOS').mkdir(parents=True)
        shutil.copyfile(binary, contents / 'MacOS' / EXE)
        (contents / 'MacOS' / EXE).chmod(0o755)
        (contents / 'Info.plist').write_bytes(info_bytes(DIST_IDENTIFIER, version))
        for source, target in files:
            dest = contents / 'Resources' / target
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, dest)
    except BaseException:
        shutil.rmtree(app)  # only the new bundle created above
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--no-build', action='store_true', help='use an already-built preview prefix')
    parser.add_argument('--distribution', action='store_true', help='assemble a fresh bundle for Developer ID signing; does not sign or publish it')
    args = parser.parse_args()
    if sys.platform != 'darwin':
        parser.error('this bundle uses macOS WebKit; the standalone HTML also opens in other browsers')
    prefix = OUT / 'build'
    if not args.no_build:
        env = {**os.environ, 'CARGO_NET_OFFLINE': 'true'}
        cache = []
        if args.distribution:
            home = Path.home()
            cargo = Path(env.get('CARGO_HOME', home / '.cargo'))
            env['CARGO_ENCODED_RUSTFLAGS'] = '\x1f'.join('--remap-path-prefix=' + str(p) + '=' + target
                                                        for p, target in ((home, '/build'), (ROOT, '/src'), (cargo, '/cargo')))
            # Zig caches the native Cargo step by source inputs, not ambient Rust flags.
            cache = ['--cache-dir', str(OUT / 'distribution-cache')]
        subprocess.run([str(ROOT / 'scripts/heavy-build.sh'), 'zig', 'build', '-Doptimize=ReleaseSafe',
                        *cache, '--prefix', str(prefix)], cwd=ROOT / 'apps/nano', env=env, check=True)
    binary = prefix / 'bin/harness-nano'
    if not binary.is_file():
        parser.error('no preview binary in target/design-preview/build; run without --no-build')
    version = re.search(r'(?m)^version\s*=\s*"([\d.]+)"', (ROOT / 'Cargo.toml').read_text().split('[workspace.package]', 1)[1]).group(1)
    if args.distribution:
        app = OUT / 'distribution' / 'Harness Design Preview.app'
        assemble_distribution(app, binary, version, notices(ROOT))
        print(app)
        return
    app = OUT / 'Harness Design Preview.app'
    info = app / 'Contents/Info.plist'
    if app.exists() and (not info.is_file() or plistlib.loads(info.read_bytes()).get('CFBundleIdentifier') != IDENTIFIER):
        parser.error('refusing to replace a different application')
    macos = app / 'Contents/MacOS'
    macos.mkdir(parents=True, exist_ok=True)
    info.write_bytes(info_bytes(IDENTIFIER, version))
    shutil.copy2(binary, macos / EXE)
    subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', str(app)], check=True)
    subprocess.run(['/usr/bin/codesign', '--verify', '--strict', str(app)], check=True)
    print(app)


if __name__ == '__main__':
    main()
