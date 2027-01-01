#!/usr/bin/env python3
"""Build an embedded, optionally signed desktop HAP and a sideload .app.

The desktop HAP is built by its formula; this tool turns it into the
self-contained deliverable:

  1. injects the Electron entry files (and backend launcher) that run the
     app's own CLI/daemon instead of a host service;
  2. stages every CLI under libs/<abi>/ and declares it in
     module.executableBinaryPaths -- the only location the OHOS runtime
     allows an app to exec (resfile gets EPERM even with mode 0755);
  3. signs the staged HAP with the supplied developer material and verifies
     the signature with the same hap-sign-tool;
  4. wraps the signed HAP into the .app container
     (manifest.json + Contents/<bundle_with_underscores>/<module>-default.hap,
      the layout produced by DevEco Studio installerMode).

Without signing material the tool stops after the unsigned HAP; an unsigned
.app cannot be installed, so it is not produced.
"""
import argparse
import fnmatch
import hashlib
import json
import os
import shutil
import stat
import subprocess
import sys
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile, ZipInfo

APP_DIR = 'resources/resfile/resources/app/'
LIBS_PREFIX = 'libs/'


def sha256_file(path):
    with Path(path).open('rb') as src:
        return hashlib.file_digest(src, 'sha256').hexdigest()


def read_hap_json(hap, member):
    with ZipFile(hap) as archive:
        return json.loads(archive.read(member))


def add_file(archive, name, source, mode, stored=False):
    entry = ZipInfo(name)
    entry.create_system = 3
    entry.compress_type = ZIP_STORED if stored else ZIP_DEFLATED
    entry.flag_bits = 0x800
    entry.external_attr = (stat.S_IFREG | mode) << 16
    with Path(source).open('rb') as inp, archive.open(entry, 'w') as out:
        shutil.copyfileobj(inp, out)


HAP_SIGNER_DOT_RULE = (
    'hap-sign-tool only writes a native-lib code signature for files under '
    "libs/<abi>/ whose name contains a '.', while OHOS requires a code "
    'signature for every libs entry at install; rename it (for example '
    "append '.bin')")


def require_signable_libs_entry(name):
    """Reject a libs entry the HAP signer would silently skip."""
    if '.' not in name.rsplit('/', 1)[-1]:
        raise SystemExit(f'libs entry without a dot in its file name: {name}; '
                         f'{HAP_SIGNER_DOT_RULE}')


def check_libs_entries(hap):
    """Verify every libs entry can carry a code signature (signed or not)."""
    with ZipFile(hap) as archive:
        bad = [name for name in archive.namelist()
               if name.startswith(LIBS_PREFIX) and not name.endswith('/')
               and '.' not in name.rsplit('/', 1)[-1]]
    if bad:
        raise SystemExit('libs entries without a dot in the file name cannot be '
                         f'code-signed: {", ".join(bad[:5])}; {HAP_SIGNER_DOT_RULE}')


def run(argv, *, timeout=None):
    result = subprocess.run(argv, capture_output=True, text=True, timeout=timeout, input='')
    if result.returncode != 0:
        sys.stderr.write(result.stdout)
        sys.stderr.write(result.stderr)
        raise SystemExit(f'command failed ({result.returncode}): {argv[0]}')
    return result


def resolve_formula_file(formula, relative):
    prefix = run(['brew', '--prefix', formula]).stdout.strip()
    if not prefix:
        raise SystemExit(f'brew --prefix {formula} returned nothing')
    path = Path(prefix) / relative
    if not path.exists():
        raise SystemExit(f'missing {formula} path: {path}')
    return path


def resolve_spec_path(spec_dir, item):
    if isinstance(item, str):
        path = Path(item)
        return path if path.is_absolute() else (spec_dir / path).resolve()
    if item.get('formula'):
        return resolve_formula_file(item['formula'], item['path'])
    return (spec_dir / item['path']).resolve()


def stage(base, spec, spec_dir, arch, output, version_code=None):
    module = read_hap_json(base, 'module.json')
    overlay_spec = spec.get('module_overlay')
    if overlay_spec:
        overlay_path = resolve_spec_path(spec_dir, overlay_spec)
        if not overlay_path.is_file():
            raise SystemExit(f'missing module overlay: {overlay_path}')
        overlay = json.loads(overlay_path.read_text())
        if overlay.get('app', {}).get('bundleName') != module.get('app', {}).get('bundleName'):
            raise SystemExit('module overlay bundle does not match HAP')
        if overlay.get('module', {}).get('name') != module.get('module', {}).get('name'):
            raise SystemExit('module overlay module name does not match HAP')
        if overlay.get('app', {}).get('versionName') != module.get('app', {}).get('versionName'):
            raise SystemExit('module overlay version does not match HAP')
        module = overlay
    app = module['app']
    bundle = app['bundleName']
    if spec.get('bundle_id') and spec['bundle_id'] != bundle:
        raise SystemExit(f'spec bundle {spec["bundle_id"]} does not match HAP {bundle}')
    if version_code:
        app['versionCode'] = version_code

    module['module']['extractNativeLibs'] = True
    declared = module['module'].setdefault('executableBinaryPaths', [])
    seen = {entry['path'] for entry in declared}

    cli_targets = []
    for item in spec.get('cli', []):
        name = item['name']
        if not name or name in ('.', '..') or '/' in name or '\\' in name:
            raise SystemExit(f'invalid CLI name: {name}')
        source = resolve_formula_file(item['formula'], item['path']) \
            if item.get('formula') else (spec_dir / item['path']).resolve()
        if not source.is_file():
            raise SystemExit(f'missing CLI: {source}')
        target = f'{LIBS_PREFIX}{arch}/{name}'
        require_signable_libs_entry(target)
        if target not in seen:
            declared.append({'path': target})
            seen.add(target)
        cli_targets.append((source, target))

    lib_targets = []
    for item in spec.get('libs', []):
        name = item['name']
        if not name or name in ('.', '..') or '/' in name or '\\' in name:
            raise SystemExit(f'invalid shared library name: {name}')
        source = resolve_formula_file(item['formula'], item['path']) \
            if item.get('formula') else (spec_dir / item['path']).resolve()
        if not source.is_file():
            raise SystemExit(f'missing shared library: {source}')
        target = f'{LIBS_PREFIX}{arch}/{name}'
        require_signable_libs_entry(target)
        if target in seen:
            raise SystemExit(f'duplicate library target: {target}')
        seen.add(target)
        lib_targets.append((source, target))

    main_entry = spec.get('main')
    if main_entry is not None:
        if not isinstance(main_entry, str) or not main_entry or main_entry.startswith('/') \
                or '\\' in main_entry or '..' in Path(main_entry).parts:
            raise SystemExit(f'invalid app main entry: {main_entry!r}')
        with ZipFile(base) as archive:
            if APP_DIR + 'package.json' not in archive.namelist():
                raise SystemExit('spec "main" requires an app package.json in the base HAP')

    app_targets = []
    for item in spec.get('app_files', []):
        source = (spec_dir / item['source']).resolve()
        if not source.is_file():
            raise SystemExit(f'missing app file: {source}')
        target = item['target']
        if not target or target.startswith('/') or '\\' in target \
                or '..' in Path(target).parts:
            raise SystemExit(f'invalid app target: {target}')
        if main_entry is not None and target == 'package.json':
            raise SystemExit('app_files must not target package.json when spec "main" is set')
        app_targets.append((source, APP_DIR + target))

    tree_targets = []
    for item in spec.get('trees', []):
        source_root = resolve_formula_file(item['formula'], item['path']) \
            if item.get('formula') else (spec_dir / item['path']).resolve()
        if not source_root.is_dir():
            raise SystemExit(f'missing tree: {source_root}')
        target = item['target'].strip('/')
        if not target or '\\' in target or '..' in Path(target).parts:
            raise SystemExit(f'invalid tree target: {target}')
        tree_root = item.get('root', 'libs')
        if tree_root == 'libs':
            prefix = f'{LIBS_PREFIX}{arch}/{target}/'
        elif tree_root == 'app':
            prefix = APP_DIR + target + '/'
        else:
            raise SystemExit(f'unknown tree root: {tree_root}')
        excludes = item.get('exclude', [])
        follow = item.get('symlinks') == 'follow'
        root = Path(source_root)
        for current, dirs, files in os.walk(root, followlinks=follow):
            current_path = Path(current)
            if not follow:
                dirs[:] = sorted(d for d in dirs if not (current_path / d).is_symlink())
            else:
                dirs.sort()
            for name in sorted(files):
                source_file = current_path / name
                if source_file.is_symlink() and not follow:
                    continue
                if not source_file.is_file():
                    continue
                relative = source_file.relative_to(root).as_posix()
                if any(fnmatch.fnmatch(relative, pattern) for pattern in excludes):
                    continue
                packaged = f'{prefix}{relative}'
                if tree_root == 'libs':
                    require_signable_libs_entry(packaged)
                tree_targets.append((source_file, packaged))
    if len({target for _, target in tree_targets}) != len(tree_targets):
        raise SystemExit('duplicate path in trees')

    skip = {'module.json', 'pack.info', *[target for _, target in cli_targets],
            *[target for _, target in lib_targets],
            *[target for _, target in app_targets], *[target for _, target in tree_targets]}
    with ZipFile(base) as source, ZipFile(output, 'x', compression=ZIP_DEFLATED) as dest:
        source_names = set(source.namelist())
        app_icon_bytes = None
        if ('resources/base/media/app_icon.png' in source_names
                and 'resources/base/media/icon.png' in source_names):
            app_icon_bytes = source.read('resources/base/media/app_icon.png')
        for entry in source.infolist():
            if entry.is_dir() or entry.filename in skip:
                continue
            if app_icon_bytes is not None and entry.filename == 'resources/base/media/icon.png':
                dest.writestr(entry, app_icon_bytes)
                continue
            if main_entry is not None and entry.filename == APP_DIR + 'package.json':
                package = json.loads(source.read(entry))
                package['main'] = main_entry
                dest.writestr(entry, json.dumps(package, separators=(',', ':')))
                continue
            with source.open(entry) as inp, dest.open(entry, 'w') as out:
                shutil.copyfileobj(inp, out)
        dest.writestr('module.json', json.dumps(module, separators=(',', ':')))
        if 'pack.info' in source.namelist():
            pack = json.loads(source.read('pack.info'))
            if version_code:
                pack['summary']['app']['version']['code'] = version_code
            dest.writestr('pack.info', json.dumps(pack, separators=(',', ':')))
        for source_file, target in app_targets:
            add_file(dest, target, source_file, 0o644)
        for source_file, target in tree_targets:
            add_file(dest, target, source_file, 0o644)
        for source_file, target in cli_targets:
            add_file(dest, target, source_file, 0o755, stored=True)
        for source_file, target in lib_targets:
            add_file(dest, target, source_file, 0o644)

    with ZipFile(output) as archive:
        for source_file, target in cli_targets + lib_targets + app_targets + tree_targets:
            with archive.open(target) as packaged, source_file.open('rb') as original:
                if hashlib.file_digest(packaged, 'sha256').digest() != \
                        hashlib.file_digest(original, 'sha256').digest():
                    raise SystemExit(f'packaged file mismatch: {target}')
    # The base HAP's own libs entries are re-signed too, so check them as well.
    check_libs_entries(output)
    return module


def sign_material(unsigned, signing, output, workdir):
    signer = signing['signer']
    argv = [signer, 'sign-app', '-mode', 'localSign', '-compatibleVersion', '26',
            '-signCode', '1', '-keyAlias', signing['key_alias'],
            '-keyPwd', signing['key_password'], '-keystorePwd', signing['keystore_password'],
            '-appCertFile', signing['cert'], '-profileFile', signing['profile'],
            '-keystoreFile', signing['keystore'], '-signAlg',
            signing.get('sign_alg', 'SHA256withECDSA'),
            '-inFile', str(unsigned), '-outFile', str(output)]
    run(argv, timeout=600)
    verify = workdir / 'verify'
    verify.mkdir(exist_ok=True)
    run([signer, 'verify-app', '-inFile', str(output),
         '-outCertChain', str(verify / 'chain.cer'),
         '-outProfile', str(verify / 'profile.p7b')], timeout=600)
    if not (verify / 'chain.cer').is_file() or not (verify / 'profile.p7b').is_file():
        raise SystemExit('HAP verification produced no signer/profile output')


def sign_ohos_hap(unsigned, signing, output, workdir):
    request = workdir / 'sign-request.json'
    result = workdir / 'sign-result.json'
    request.write_text(json.dumps({
        'protocol_version': 1,
        'input_hap': str(unsigned.resolve()),
        'input_sha256': sha256_file(unsigned),
        'output_path': str(output.resolve()),
        'signing_profile_name': signing['profile'],
        'expected': {'bundle_id': signing['bundle_id'], 'version_code': signing['version_code']},
    }, separators=(',', ':')))
    run(['ohos-hap', 'sign', '--request', str(request), '--result', str(result),
         '--signer', signing['signer']], timeout=600)
    doc = json.loads(result.read_text())
    if not doc.get('ok'):
        raise SystemExit(f'signing failed: {doc.get("error")}')


def wrap_app(signed, module, output, distribution_type):
    app = module['app']
    mod = module.get('module') or {}
    bundle = app['bundleName']
    # HarmonyOS PC's AppGallery installer only accepts the DevEco installerMode
    # layout: Contents/<bundle with dots replaced by underscores>/<module>-default.hap.
    # Dotted directory names and <bundle>-signed.hap archives are rejected.
    bundle_dir = bundle.replace('.', '_')
    module_name = mod.get('name') or 'entry'
    path = f'Contents/{bundle_dir}'
    manifest = {
        'version': 1,
        'distributionType': distribution_type,
        'apps': [{
            'bundleName': bundle,
            'coreApp': True,
            'minAPIVersion': app['minAPIVersion'],
            'path': path,
            'versionCode': app['versionCode'],
            'versionName': app['versionName'],
        }],
    }
    inner = f'{path}/{module_name}-default.hap'
    with ZipFile(output, 'x', compression=ZIP_DEFLATED) as archive:
        add_file(archive, inner, signed, 0o644)
        manifest_entry = ZipInfo('manifest.json')
        manifest_entry.create_system = 3
        manifest_entry.compress_type = ZIP_DEFLATED
        manifest_entry.flag_bits = 0x800
        manifest_entry.external_attr = (stat.S_IFREG | 0o644) << 16
        archive.writestr(manifest_entry, json.dumps(manifest, separators=(',', ':')))
    with ZipFile(output) as archive, Path(signed).open('rb') as source:
        if archive.namelist() != [inner, 'manifest.json']:
            raise SystemExit(f'unexpected .app members: {archive.namelist()}')
        if json.loads(archive.read('manifest.json')) != manifest:
            raise SystemExit('.app manifest mismatch')
        with archive.open(inner) as embedded:
            if hashlib.file_digest(embedded, 'sha256').digest() != \
                    hashlib.file_digest(source, 'sha256').digest():
                raise SystemExit('.app embedded HAP differs from signed HAP')
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--hap', required=True, type=Path,
                        help='base unsigned HAP (staging) or signed HAP (--wrap-only)')
    parser.add_argument('--spec', required=True, type=Path, help='app package spec JSON')
    parser.add_argument('--out-dir', required=True, type=Path)
    parser.add_argument('--arch', default='arm64-v8a')
    parser.add_argument('--version-code', type=int,
                        help='override versionCode (local cover-install verification only)')
    parser.add_argument('--sign-json', type=Path,
                        help='signing material JSON; omit to stop after the unsigned HAP')
    parser.add_argument('--wrap-only', action='store_true',
                        help='wrap an already-signed HAP into .app (signing happened elsewhere)')
    parser.add_argument('--distribution-type', default='developer_id')
    args = parser.parse_args()

    spec = json.loads(args.spec.read_text())
    if spec.get('schema_version') != 1:
        raise SystemExit('unsupported spec schema_version')
    if not args.hap.is_file():
        raise SystemExit(f'missing HAP: {args.hap}')
    spec_dir = args.spec.resolve().parent
    args.out_dir.mkdir(parents=True, exist_ok=True)
    module = read_hap_json(args.hap, 'module.json')
    bundle = module['app']['bundleName']
    version = module['app']['versionName']
    ident = spec.get('id') or bundle.split('.')[-1]

    if args.wrap_only:
        check_libs_entries(args.hap)
        app = args.out_dir / f'{ident}-{version}.app'
        app.unlink(missing_ok=True)
        app_manifest = wrap_app(args.hap, module, app, args.distribution_type)
        print(json.dumps({
            'schema_version': 1,
            'bundle_id': bundle,
            'version_name': version,
            'version_code': module['app']['versionCode'],
            'unsigned_hap': None,
            'signed_hap': str(args.hap.resolve()),
            'signed_sha256': sha256_file(args.hap),
            'app': str(app.resolve()),
            'app_sha256': sha256_file(app),
            'manifest': app_manifest,
        }, indent=1))
        return

    unsigned = args.out_dir / f'{ident}-{version}-embedded-unsigned.hap'
    unsigned.unlink(missing_ok=True)
    stage(args.hap, spec, spec_dir, args.arch, unsigned, args.version_code)
    module = read_hap_json(unsigned, 'module.json')
    report = {
        'schema_version': 1,
        'bundle_id': module['app']['bundleName'],
        'version_name': module['app']['versionName'],
        'version_code': module['app']['versionCode'],
        'unsigned_hap': str(unsigned.resolve()),
        'unsigned_sha256': sha256_file(unsigned),
        'signed_hap': None,
        'app': None,
    }
    if args.sign_json:
        signing = json.loads(args.sign_json.read_text())
        signed = args.out_dir / f'{ident}-{version}-signed.hap'
        signed.unlink(missing_ok=True)
        if signing.get('mode') == 'ohos-hap':
            signing.update(bundle_id=module['app']['bundleName'],
                           version_code=module['app']['versionCode'])
            sign_ohos_hap(unsigned, signing, signed, args.out_dir)
        elif signing.get('mode') == 'material':
            sign_material(unsigned, signing, signed, args.out_dir)
        else:
            raise SystemExit(f'unknown signing mode: {signing.get("mode")}')
        check_libs_entries(signed)
        app = args.out_dir / f'{ident}-{version}.app'
        app.unlink(missing_ok=True)
        app_manifest = wrap_app(signed, module, app, args.distribution_type)
        report.update(signed_hap=str(signed.resolve()), signed_sha256=sha256_file(signed),
                      app=str(app.resolve()), app_sha256=sha256_file(app),
                      manifest=app_manifest)
    print(json.dumps(report, indent=1))


if __name__ == '__main__':
    main()
