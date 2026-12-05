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
     (manifest.json + Contents/<bundle>/<bundle>-signed.hap).

Without signing material the tool stops after the unsigned HAP; an unsigned
.app cannot be installed, so it is not produced.
"""
import argparse
import hashlib
import json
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
    entry.external_attr = (stat.S_IFREG | mode) << 16
    with Path(source).open('rb') as inp, archive.open(entry, 'w') as out:
        shutil.copyfileobj(inp, out)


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
    if not path.is_file():
        raise SystemExit(f'missing {formula} file: {path}')
    return path


def stage(base, spec, spec_dir, arch, output, version_code=None):
    module = read_hap_json(base, 'module.json')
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
        if target not in seen:
            declared.append({'path': target})
            seen.add(target)
        cli_targets.append((source, target))

    app_targets = []
    for item in spec.get('app_files', []):
        source = (spec_dir / item['source']).resolve()
        if not source.is_file():
            raise SystemExit(f'missing app file: {source}')
        target = item['target']
        if not target or target.startswith('/') or '\\' in target \
                or '..' in Path(target).parts:
            raise SystemExit(f'invalid app target: {target}')
        app_targets.append((source, APP_DIR + target))

    skip = {'module.json', 'pack.info', *[target for _, target in cli_targets],
            *[target for _, target in app_targets]}
    with ZipFile(base) as source, ZipFile(output, 'x', compression=ZIP_DEFLATED) as dest:
        for entry in source.infolist():
            if entry.is_dir() or entry.filename in skip:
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
        for source_file, target in cli_targets:
            add_file(dest, target, source_file, 0o755, stored=True)

    with ZipFile(output) as archive:
        for source_file, target in cli_targets + app_targets:
            with archive.open(target) as packaged, source_file.open('rb') as original:
                if hashlib.file_digest(packaged, 'sha256').digest() != \
                        hashlib.file_digest(original, 'sha256').digest():
                    raise SystemExit(f'packaged file mismatch: {target}')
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
    bundle = app['bundleName']
    manifest = {
        'version': 1,
        'distributionType': distribution_type,
        'apps': [{
            'bundleName': bundle,
            'versionCode': app['versionCode'],
            'versionName': app['versionName'],
            'minAPIVersion': app['minAPIVersion'],
            'path': f'Contents/{bundle}',
            'coreApp': True,
        }],
    }
    inner = f'Contents/{bundle}/{bundle}-signed.hap'
    with ZipFile(output, 'x', compression=ZIP_DEFLATED) as archive:
        add_file(archive, inner, signed, 0o644)
        archive.writestr('manifest.json', json.dumps(manifest, separators=(',', ':')))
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
        app = args.out_dir / f'{ident}-{version}.app'
        app.unlink(missing_ok=True)
        app_manifest = wrap_app(signed, module, app, args.distribution_type)
        report.update(signed_hap=str(signed.resolve()), signed_sha256=sha256_file(signed),
                      app=str(app.resolve()), app_sha256=sha256_file(app),
                      manifest=app_manifest)
    print(json.dumps(report, indent=1))


if __name__ == '__main__':
    main()
