"""Stage an independent Electron-OHOS project in a new build directory."""
import json
import os
import re
import shutil
import sys
from pathlib import Path


BUNDLE = 'com.social4hyq.hybrora.gpt'
TITLE = 'Hybrora GPT'
SOURCE = Path(__file__).resolve().parent


def default_prefix():
    configured = os.environ.get('HOMEBREW_PREFIX')
    if configured:
        return Path(configured)
    for candidate in (Path('/opt/harmonybrew'), Path.home() / '.harmonybrew'):
        if (candidate / 'bin/brew').exists():
            return candidate
    return Path.home() / '.harmonybrew'


def ignored(directory, names):
    ignored_names = {'build', '.hvigor', '.git', 'local.properties'} & set(names)
    if Path(directory).as_posix().endswith('/resfile/resources'):
        ignored_names.add('app')
    return ignored_names


def ignore_native_dependencies(directory, names):
    return {name for name in names if Path(name).suffix.lower() in {'.node', '.so', '.dll', '.dylib', '.exe', '.wasm'}}


def stage(template, destination):
    if not (template / 'electron/libs/arm64-v8a/libelectron.so').is_file():
        raise ValueError('Electron-OHOS ARM64 template is incomplete')
    shutil.copytree(template, destination, ignore=ignored)
    scope = destination / 'AppScope/app.json5'
    config = scope.read_text()
    version = json.loads((SOURCE / 'package.json').read_text())['version']
    major, minor, patch = map(int, version.split('.'))
    # OHOS caps versionCode at 2**31 - 1. The upstream patch component has six
    # digits, so fold it into thousands instead of concatenating it whole.
    version_code = major * 10_000_000 + minor * 1_000 + patch // 1_000
    for key, value in {'bundleName': BUNDLE, 'versionCode': version_code, 'versionName': version}.items():
        config, count = re.subn(rf'("{key}"\s*:\s*)("[^"]*"|\d+)', rf'\g<1>{json.dumps(value)}', config)
        if count != 1:
            raise ValueError(f'expected one {key} in {scope}')
    scope.write_text(config)

    strings_files = list(destination.glob('AppScope/resources/*/element/string.json'))
    strings_files.extend(destination.glob('**/src/main/resources/*/element/string.json'))
    for strings in strings_files:
        content = json.loads(strings.read_text())
        for item in content['string']:
            if item['name'] in {'EntryAbility_label', 'app_name', 'StatelessAbility_label'}:
                item['value'] = TITLE
        strings.write_text(json.dumps(content, ensure_ascii=False))
    for filename in ('app_icon.png', 'startIcon.png'):
        shutil.copyfile(SOURCE / 'assets/icon.png', destination / 'AppScope/resources/base/media' / filename)

    module = destination / 'electron/src/main/module.json5'
    text = re.sub(r'("scheme"\s*:\s*)"[^"]+"', r'\1"codex"', module.read_text())
    text = re.sub(r'(?m)^([ \t]*"extractNativeLibs": true,\n)+', r'\1', text)
    module.write_text(text)

    app = destination / 'web_engine/src/main/resources/resfile/resources/app'
    app.mkdir(parents=True)
    for name in ('main.cjs', 'preload.cjs', 'probe.cjs', 'import.cjs', 'desktop.cjs',
                 'runtime-paths.cjs', 'vendor.json', 'index.html', 'renderer.js',
                 'package.json'):
        shutil.copyfile(SOURCE / name, app / name)
    for name in ('window-tray.cjs', 'quit-confirmation.cjs', 'system-theme.cjs'):
        shared = SOURCE / name
        if not shared.is_file():
            shared = SOURCE.parent / '_shared/hap-app' / name
        shutil.copyfile(shared, app / name)
    shutil.copyfile(SOURCE / 'assets/icon.png', app / 'app-icon.png')
    prefix = default_prefix()
    codex = Path(os.environ.get('CODEX_DESKTOP_CODEX_CLI') or prefix / 'opt/codex/bin/codex')
    if not codex.is_absolute():
        raise ValueError('CODEX_DESKTOP_CODEX_CLI must be an absolute path')
    host_path = f'{prefix}/bin:{prefix}/sbin:/system/bin:/system/xbin:/usr/bin:/bin:/vendor/bin'
    host = {'codex': str(codex), 'path': host_path}
    if proxy := os.environ.get('CODEX_DESKTOP_PROXY'):
        from urllib.parse import urlsplit
        url = urlsplit(proxy)
        if url.scheme != 'http' or url.hostname not in {'127.0.0.1', 'localhost'} or not url.port or url.username or url.password or url.path or url.query or url.fragment:
            raise ValueError('CODEX_DESKTOP_PROXY must be an HTTP loopback proxy URL without credentials')
        host['proxy'] = proxy
    (app / 'host.json').write_text(json.dumps(host))
    compat = Path(os.environ.get('CODEX_DESKTOP_COMPAT_DIR') or
                  prefix / 'Homebrew/Library/Taps/social4hyq/homebrew-core/Resources/codex-desktop/app')
    (app / 'compat').mkdir()
    for name in ('owl-compat.cjs', 'owl-sqlite-shim.cjs', 'owl-host-shim.cjs', 'owl-share.cjs',
                 'owl-pty-shim.cjs', 'owl-pty-host.cjs', 'owl-utility-entry.cjs', 'owl-codex-bridge.cjs'):
        shutil.copyfile(compat / name, app / 'compat' / name)
    shutil.copytree(SOURCE / 'node_modules', app / 'node_modules', ignore=ignore_native_dependencies)


if __name__ == '__main__':
    stage(Path(sys.argv[1]), Path(sys.argv[2]))
