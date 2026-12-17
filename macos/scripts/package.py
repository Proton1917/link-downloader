import base64
import json
import os
import plistlib
import re
import runpy
import shutil
import subprocess
import sys
import tomllib
import xml.etree.ElementTree as ET
from pathlib import Path
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parents[2]
MAC = ROOT / 'macos'


def graphics(resources):
    mark = ROOT / 'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher_monochrome.png'
    shutil.copyfile(mark, resources / 'DownloadMark.png')
    logos = runpy.run_path(ROOT / 'app/brand_logos.py')['LOGOS']
    for provider, key in {'baidu': 'baidupan', 'quark': 'quark', 'pan123': '123pan',
                          'pikpak': 'pikpak', 'mega': 'mega'}.items():
        logo = logos['brand_' + key]
        svg = ET.Element('svg', xmlns='http://www.w3.org/2000/svg', viewBox=' '.join(map(str, logo['box'])))
        ET.SubElement(svg, 'path', {'d': ' '.join(logo['paths']),
                                    'fill-rule': 'evenodd' if logo['evenodd'] else 'nonzero'})
        ET.ElementTree(svg).write(resources / f'Cloud-{provider}.svg', encoding='utf-8')


def info_plist(contents):
    info = plistlib.loads((MAC / 'App/Info.plist').read_bytes())
    project = tomllib.loads((MAC / 'Cargo.toml').read_text())
    info['CFBundleShortVersionString'] = project['workspace']['package']['version']
    feed = os.environ.get('SPARKLE_FEED_URL')
    key = os.environ.get('SPARKLE_PUBLIC_KEY')
    if feed or key:
        if not feed or urlparse(feed).scheme != 'https' or not urlparse(feed).hostname:
            raise ValueError('请指定 HTTPS 更新源 SPARKLE_FEED_URL')
        if not key or len(base64.b64decode(key, validate=True)) != 32:
            raise ValueError('请设置 Sparkle 的 Ed25519 公钥 SPARKLE_PUBLIC_KEY')
        info.update(SUFeedURL=feed, SUPublicEDKey=key, SUEnableAutomaticChecks=True)
    (contents / 'Info.plist').write_bytes(plistlib.dumps(info))
    return info


def rust_notices(target):
    metadata = json.loads(subprocess.check_output([
        'cargo', 'metadata', '--offline', '--locked', '--format-version', '1',
        '--manifest-path', MAC / 'Cargo.toml', '--filter-platform', 'aarch64-apple-darwin',
    ]))
    with target.open('w', encoding='utf-8') as output:
        for package in metadata['packages']:
            if package['id'] in metadata['workspace_members']:
                continue
            root = Path(package['manifest_path']).parent
            documents = [p for p in root.iterdir() if p.name.lower().startswith(
                ('license', 'licence', 'notice', 'copyright', 'copying'))]
            if not documents:
                raise ValueError(f"请核对 {package['name']} 的分发许可")
            print(package['name'], package['version'], package['license'] or '', file=output)
            print(f"https://crates.io/crates/{package['name']}/{package['version']}", file=output)
            for document in sorted(documents):
                files = sorted(document.rglob('*')) if document.is_dir() else [document]
                for file in files:
                    if file.is_file():
                        print(file.relative_to(root), file.read_text(), sep='\n', file=output)


def check_native(contents, minimum):
    candidates = [path for path in contents.rglob('*') if path.is_file() and not path.is_symlink()
                  and (path.suffix in ('.dylib', '.so') or os.access(path, os.X_OK))]
    binaries = [path for path in candidates if 'Mach-O' in subprocess.check_output(['file', '-b', path], text=True)]
    if not binaries:
        raise ValueError('应用包缺少原生程序')
    limit = tuple(map(int, minimum.split('.')))
    for path in binaries:
        subprocess.run(['lipo', path, '-verify_arch', 'arm64'], check=True)
        libs = subprocess.check_output(['otool', '-arch', 'arm64', '-L', path], text=True)
        for line in libs.splitlines()[1:]:
            name = line.strip().split(' (compatibility version')[0]
            if name.startswith('/') and not name.startswith(('/System/', '/usr/lib/')):
                raise ValueError(f'{path.name} 依赖本机路径 {name}')
        cmds = subprocess.check_output(['otool', '-arch', 'arm64', '-l', path], text=True)
        versions = re.findall(r'\bminos (\d+\.\d+)|LC_VERSION_MIN_MACOSX\s+cmdsize \d+\s+version (\d+\.\d+)', cmds)
        for modern, legacy in versions:
            version = modern or legacy
            if tuple(map(int, version.split('.'))) > limit:
                raise ValueError(f'{path.name} 最低系统版本为 {version}，高于声明的 {minimum}')
    print(f'已核对 {len(binaries)} 个 Mach-O 组件的 arm64 架构、系统版本和动态库路径')


if __name__ == '__main__':
    contents = Path(sys.argv[1])
    metadata = info_plist(contents)
    graphics(contents / 'Resources')
    rust_notices(contents / 'Resources/video/notices/Rust.txt')
    check_native(contents, metadata['LSMinimumSystemVersion'])
