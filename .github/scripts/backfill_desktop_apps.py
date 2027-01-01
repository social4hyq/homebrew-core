#!/usr/bin/env python3
"""Rebuild and publish installer-ready desktop `.app` release assets.

This is the manual repair/backfill tool behind desktop-app-backfill.yml. For
one desktop formula it:

1. takes the signed HAP from the existing GitHub release `.app`/`.app.tar.xz`
   asset, or from the newest `app-<formula>-run*` Actions artifact;
2. rewraps that already-signed HAP into the HarmonyOS installer layout
   (Contents/<bundle_with_underscores>/<module>-default.hap + manifest.json),
   matching DevEco Studio's buildOption.packOptions.installerMode;
3. signs the outer `.app` with the formula's APP_SIGN_MATERIAL secret using
   the pinned Java hap-sign-tool, and verifies the result;
4. publishes the direct `<formula>-<version>.app` archive plus its
   `<formula>-<version>.app.json` sidecar to the GitHub release, uploads the
   `.app` to the current AtomGit bottle release, removes legacy tar.xz
   archives, and refreshes release notes.

Requires GH_TOKEN/GITHUB_TOKEN (contents:write, actions:read), ATOMGIT_TOKEN,
APP_SIGN_MATERIAL_JSON, java on PATH, and HAP_SIGNER_JAR pointing at the
verified hap-sign-tool.jar for repairs. Promotion copies device-accepted
.app bytes directly and requires neither signing keys nor Java.
"""
import argparse
import base64
import binascii
import gzip
import hashlib
import importlib.util
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import urllib.error
import urllib.request
import zipfile
import zlib
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("desktop_apps", HERE / "desktop_apps.py")
desktop_apps = importlib.util.module_from_spec(spec)
spec.loader.exec_module(desktop_apps)

ATOMGIT_API = "https://atomgit.com/api/v5/repos/social4hyq/homebrew-core"
SIGNER_JAR_SHA256 = "9cee965bb292080a0d29fb48450091f5dcc9d010bb18da39175f581ffed7c4f4"


def gh_headers(token, accept="application/vnd.github+json"):
    return {
        "Accept": accept,
        "Authorization": f"Bearer {token}" if token else "",
        "User-Agent": "harmonybrew-desktop-backfill",
        "X-GitHub-Api-Version": "2022-11-28",
    }


def github_json(url, token):
    request = urllib.request.Request(url, headers=gh_headers(token))
    with urllib.request.urlopen(request, timeout=60) as response:
        return json.loads(response.read())


def github_download(url, token, destination):
    request = urllib.request.Request(url, headers=gh_headers(token, "application/octet-stream"))
    with urllib.request.urlopen(request, timeout=600) as response, Path(destination).open("wb") as out:
        shutil.copyfileobj(response, out)


def atomgit_release(tag, token):
    request = urllib.request.Request(
        f"{ATOMGIT_API}/releases/tags/{tag}",
        headers={"Authorization": f"Bearer {token}", "User-Agent": "harmonybrew-desktop-backfill"},
    )
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return json.loads(response.read())
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise


def atomgit_delete_asset(tag, asset_id, token):
    request = urllib.request.Request(
        f"{ATOMGIT_API}/releases/{tag}/attach_files/{asset_id}",
        method="DELETE",
        headers={"Authorization": f"Bearer {token}", "User-Agent": "harmonybrew-desktop-backfill"},
    )
    try:
        with urllib.request.urlopen(request, timeout=60):
            return
    except urllib.error.HTTPError as error:
        if error.code != 404:
            raise


def formula_info(root, formula):
    path = root / "Formula" / formula[:1] / f"{formula}.rb"
    text = path.read_text()
    match = re.search(
        r'root_url\s+"https://atomgit\.com/social4hyq/homebrew-core/releases/download/([^"]+)"',
        text,
    )
    if not match:
        raise SystemExit(f"{formula}: cannot find bottle root_url in {path}")
    atomgit_tag = match.group(1)
    prefix = f"{formula}-v"
    if not atomgit_tag.startswith(prefix):
        raise SystemExit(f"{formula}: unexpected bottle tag {atomgit_tag}")
    version = re.sub(r"-r\d+$", "", atomgit_tag[len(prefix):])
    spec_path = root / "Resources" / formula / "app-package.json"
    package_spec = json.loads(spec_path.read_text())
    return atomgit_tag, f"{formula}-v{version}", version, package_spec


def find_artifact(formula, token, repo):
    matches = []
    page = 1
    while True:
        data = github_json(
            f"https://api.github.com/repos/{repo}/actions/artifacts?per_page=100&page={page}",
            token,
        )
        artifacts = data.get("artifacts") or []
        for artifact in artifacts:
            if artifact.get("expired"):
                continue
            name = artifact.get("name", "")
            if name.startswith(f"app-{formula}-run"):
                matches.append(artifact)
        if len(artifacts) < 100:
            break
        page += 1
    if not matches:
        raise SystemExit(f"{formula}: no non-expired app-<formula>-run artifact found")
    matches.sort(key=lambda item: (item.get("created_at") or "", item.get("id") or 0), reverse=True)
    return matches[0]


def download_artifact(artifact, token, repo, destination):
    env = dict(os.environ, GH_TOKEN=token)
    with Path(destination).open("wb") as out:
        subprocess.run(
            ["gh", "api", f"/repos/{repo}/actions/artifacts/{artifact['id']}/zip"],
            stdout=out,
            check=True,
            env=env,
        )


def upload_github(repo, tag, files, token):
    cmd = ["gh", "release", "upload", tag, *[str(path) for path in files],
           "--clobber", "-R", repo]
    env = dict(os.environ, GH_TOKEN=token)
    subprocess.run(cmd, check=True, env=env)


def verify_github_assets(repo, tag, paths, token):
    release = github_json(f"https://api.github.com/repos/{repo}/releases/tags/{tag}", token)
    assets = {asset["name"]: asset.get("digest") for asset in release.get("assets", [])}
    for path in paths:
        expected = f"sha256:{desktop_apps.sha256_file(path)}"
        if assets.get(path.name) != expected:
            raise SystemExit(f"GitHub upload verification failed for {tag}/{path.name}")



def delete_github_asset(repo, tag, name, token):
    env = dict(os.environ, GH_TOKEN=token)
    subprocess.run(
        ["gh", "release", "delete-asset", tag, name, "--yes", "-R", repo],
        check=True, env=env,
    )


def upload_atomgit(root, tag, path, filename, token):
    env = dict(os.environ, ATOMGIT_TOKEN=token)
    # reuse the hardened hedged uploader from publish.sh
    script = (
        f'source "{root}/.github/scripts/atomgit-upload.sh"\n'
        f'atomgit_upload_asset "$1" "$2" "$3"\n'
    )
    subprocess.run(
        ["bash", "-c", script, "atomgit-upload", tag, str(path), filename],
        check=True,
        env=env,
    )


def update_release_notes(repo, tag, metadata, token):
    env = dict(os.environ, GH_TOKEN=token)
    current = subprocess.run(
        ["gh", "release", "view", tag, "-R", repo, "--json", "body", "-q", ".body"],
        check=True, capture_output=True, text=True, env=env,
    ).stdout
    start = "<!-- harmonybrew-desktop-app:start -->"
    end = "<!-- harmonybrew-desktop-app:end -->"
    if start in current and end in current:
        pre = current.split(start, 1)[0].rstrip()
        post = current.split(end, 1)[1].lstrip("\n")
        rest = "\n\n".join(part for part in (pre, post) if part)
    else:
        rest = current.strip()
    block = "\n".join([
        start,
        "## 桌面应用安装包",
        "",
        f"- 应用：{metadata.get('name') or metadata.get('formula')}",
        f"- 文件：`{metadata.get('file')}`（{metadata.get('size')} 字节）",
        f"- SHA-256：`{metadata.get('sha256')}`",
        "- 安装：AtomGit 提供可直接双击的 `.app`；GitHub 镜像为压缩包，解压后双击 `.app`。",
        f"- AtomGit 下载：{metadata.get('atomgit_url') or '（未上传）'}",
        f"- GitHub 镜像：{metadata.get('github_url') or '（未上传）'}",
        end,
    ])
    subprocess.run(
        ["gh", "release", "edit", tag, "-R", repo, "--notes", (rest + "\n\n" if rest else "") + block],
        check=True, capture_output=True, text=True, env=env,
    )


def extract_signed_hap(app_path, work_dir):
    app_path = Path(app_path)
    app_file = app_path
    if app_path.name.endswith(".app.tar.xz"):
        with tarfile.open(app_path, "r:xz") as archive:
            members = [m for m in archive.getmembers() if m.isfile() and m.name.endswith(".app")]
            if len(members) != 1:
                raise SystemExit(f"{app_path.name}: expected one .app member, found {[m.name for m in members]}")
            extracted = work_dir / "old.app"
            source = archive.extractfile(members[0])
            with extracted.open("wb") as out:
                shutil.copyfileobj(source, out)
            app_file = extracted
        app_label = f"{app_path.name}!{members[0].name}"
    else:
        app_label = app_path.name
    with ZipFile(app_file) as archive:
        haps = [name for name in archive.namelist() if name.endswith(".hap") and not name.endswith("/")]
        if len(haps) != 1:
            raise SystemExit(f"{app_label}: expected one signed HAP, found {haps}")
        hap_path = work_dir / "signed-input.hap"
        with archive.open(haps[0]) as source, hap_path.open("wb") as out:
            shutil.copyfileobj(source, out)
    return hap_path, app_label


def wrap_installer_app(hap_path, output_path):
    """Rewrap a signed HAP in the DevEco installerMode .app layout."""
    with ZipFile(hap_path) as archive:
        module = json.loads(archive.read("module.json"))
    app = module["app"]
    mod = module.get("module") or {}
    bundle = app["bundleName"]
    module_name = mod.get("name") or "entry"
    path = f"Contents/{bundle.replace('.', '_')}"
    hap_name = f"{module_name}-default.hap"
    inner = f"{path}/{hap_name}"
    manifest = {
        "version": 1,
        "distributionType": "developer_id",
        "apps": [{
            "bundleName": bundle,
            "coreApp": True,
            "minAPIVersion": app.get("minAPIVersion"),
            "path": path,
            "versionCode": app.get("versionCode"),
            "versionName": app.get("versionName"),
        }],
    }
    output_path.unlink(missing_ok=True)
    with ZipFile(output_path, "x", compression=ZIP_DEFLATED, allowZip64=True) as out:
        info = ZipInfo(inner)
        info.create_system = 3
        info.compress_type = ZIP_DEFLATED
        info.flag_bits = 0x800
        info.external_attr = (stat.S_IFREG | 0o644) << 16
        with hap_path.open("rb") as source, out.open(info, "w") as target:
            shutil.copyfileobj(source, target)
        manifest_entry = ZipInfo("manifest.json")
        manifest_entry.create_system = 3
        manifest_entry.compress_type = ZIP_DEFLATED
        manifest_entry.flag_bits = 0x800
        manifest_entry.external_attr = (stat.S_IFREG | 0o644) << 16
        out.writestr(manifest_entry, json.dumps(manifest, separators=(",", ":")))
    with ZipFile(output_path) as check:
        if check.namelist() != [inner, "manifest.json"]:
            raise SystemExit(f"unexpected .app members: {check.namelist()}")
        if json.loads(check.read("manifest.json")) != manifest:
            raise SystemExit(".app manifest mismatch")
        if hashlib.sha256(check.read(inner)).hexdigest() != hashlib.sha256(hap_path.read_bytes()).hexdigest():
            raise SystemExit(".app embedded HAP differs from signed HAP")
    return module, manifest


def load_signing_material(formula):
    raw = os.environ.get("APP_SIGN_MATERIAL_JSON", "")
    if not raw:
        raise SystemExit("APP_SIGN_MATERIAL_JSON is empty for " + formula)
    try:
        payload = gzip.decompress(base64.b64decode("".join(raw.split()), validate=True))
    except (ValueError, binascii.Error, OSError, EOFError, zlib.error):
        payload = raw.encode()
    try:
        entries = json.loads(payload)
    except ValueError:
        raise SystemExit("APP_SIGN_MATERIAL_JSON must be valid JSON or gzip+base64 JSON")
    if not isinstance(entries, dict):
        raise SystemExit("APP_SIGN_MATERIAL_JSON must contain a JSON object keyed by formula name")
    entry = entries.get(formula)
    if not entry or entry is False:
        raise SystemExit(f"no signing material entry for {formula}")
    for key in ("keystore_b64", "keystore_password", "key_alias", "cert_b64", "profile_b64"):
        if not entry.get(key):
            raise SystemExit(f"signing material for {formula} is missing {key}")
    return entry


def sign_outer_app(unsigned_app, signed_app, material, work_dir, jar_path):
    jar_path = Path(jar_path)
    if not jar_path.is_file():
        raise SystemExit(f"hap-sign-tool jar not found: {jar_path}")
    actual = hashlib.sha256(jar_path.read_bytes()).hexdigest()
    if actual != SIGNER_JAR_SHA256:
        raise SystemExit(f"hap-sign-tool.jar SHA-256 mismatch: {actual}")
    sign_dir = work_dir / "sign"
    sign_dir.mkdir(exist_ok=True)
    keystore = sign_dir / "keystore.p12"
    cert = sign_dir / "app.cer"
    profile = sign_dir / "profile.p7b"
    keystore.write_bytes(base64.b64decode(material["keystore_b64"]))
    cert.write_bytes(base64.b64decode(material["cert_b64"]))
    profile.write_bytes(base64.b64decode(material["profile_b64"]))
    for path in (keystore, cert, profile):
        path.chmod(0o600)
    password = material["keystore_password"]
    key_password = material.get("key_password") or password
    alg = material.get("sign_alg") or "SHA256withECDSA"
    signed_app.unlink(missing_ok=True)
    cmd = [
        "java", "-jar", str(jar_path), "sign-app",
        "-mode", "localSign", "-compatibleVersion", "26", "-signCode", "0",
        "-keyAlias", material["key_alias"], "-keyPwd", key_password,
        "-keystorePwd", password, "-appCertFile", str(cert),
        "-profileFile", str(profile), "-keystoreFile", str(keystore),
        "-signAlg", alg, "-inFile", str(unsigned_app), "-outFile", str(signed_app),
    ]
    proc = subprocess.run(cmd, text=True, capture_output=True)
    if proc.returncode != 0:
        detail = ((proc.stdout or "") + (proc.stderr or "")).replace(password, "***").replace(key_password, "***")
        raise SystemExit(f"sign-app on outer .app failed:\n{detail[-2000:]}")
    verify = sign_dir / "verify"
    verify.mkdir(exist_ok=True)
    proc = subprocess.run([
        "java", "-jar", str(jar_path), "verify-app", "-inFile", str(signed_app),
        "-outCertChain", str(verify / "chain.cer"), "-outProfile", str(verify / "profile.p7b"),
    ], text=True, capture_output=True)
    if proc.returncode != 0 or not (verify / "chain.cer").is_file() or not (verify / "profile.p7b").is_file():
        raise SystemExit("outer .app verification failed:\n" + (proc.stdout or "") + (proc.stderr or ""))
    shutil.rmtree(sign_dir, ignore_errors=True)


def verify_candidate_source(root, formula, commit):
    if not re.fullmatch(r"[0-9a-f]{40}", commit):
        raise SystemExit("Candidate source commit is invalid")
    known = subprocess.run(["git", "cat-file", "-e", f"{commit}^{{commit}}"], cwd=root, capture_output=True)
    if known.returncode:
        subprocess.run(["git", "fetch", "--no-tags", "origin", commit], cwd=root, check=True)
    formula_path = f"Formula/{formula[0]}/{formula}.rb"
    candidate_contents = subprocess.check_output(
        ["git", "show", f"{commit}:{formula_path}"], cwd=root, text=True,
    )
    current_contents = (root / formula_path).read_text()
    bottle_block = re.compile(r"^  bottle do\n.*?^  end\n(?:\n)?", re.MULTILINE | re.DOTALL)
    if bottle_block.sub("", candidate_contents) != bottle_block.sub("", current_contents):
        raise SystemExit("Candidate formula differs from the current release formula")
    subprocess.run([
        "git", "diff", "--exit-code", commit, "HEAD", "--",
        f"Resources/{formula}", f"Patches/{formula}", "Resources/_shared",
        ".github/scripts/pack-app.sh", ".github/scripts/pack_app.py",
    ], cwd=root, check=True)


def approved_candidate(args, root, token, work_dir, expected_version):
    artifact = github_json(
        f"https://api.github.com/repos/{args.repo}/actions/artifacts/{args.candidate_id}",
        token,
    )
    if (artifact.get("expired") or not re.fullmatch(
            rf"candidate-app-{re.escape(args.formula)}-run[0-9]+", artifact.get("name", ""))):
        raise SystemExit("Artifact is not a current candidate for this formula")
    zip_path = work_dir / "candidate.zip"
    download_artifact(artifact, token, args.repo, zip_path)
    with ZipFile(zip_path) as archive:
        apps = [name for name in archive.namelist() if re.fullmatch(r"[A-Za-z0-9._+-]+[.]app", name)]
        if len(apps) != 1 or archive.namelist().count("report.json") != 1:
            raise SystemExit("Candidate must contain one .app and one report.json")
        if archive.namelist().count("source-commit") != 1:
            raise SystemExit("Candidate must identify its build source")
        verify_candidate_source(root, args.formula, archive.read("source-commit").decode().strip())
        report = json.loads(archive.read("report.json"))
        if (report.get("version_name") != expected_version or
                report.get("app_sha256") != args.accepted_sha256):
            raise SystemExit("Candidate report does not match the released version and accepted SHA-256")
        app = work_dir / apps[0]
        with archive.open(apps[0]) as source, app.open("wb") as destination:
            shutil.copyfileobj(source, destination)
    if desktop_apps.sha256_file(app) != args.accepted_sha256:
        raise SystemExit("Candidate bytes do not match the accepted SHA-256")
    return app


def previous_app_metadata(repo, assets, name, token):
    sidecar = next((asset for asset in assets if asset.get("name") == name), None)
    if sidecar is None:
        return None
    payload = desktop_apps._api_get(
        f"https://api.github.com/repos/{repo}/releases/assets/{sidecar['id']}",
        token, accept="application/octet-stream",
    )
    return json.loads(payload)


def check_candidate_version(previous, current):
    if previous is None or previous.get("sha256") == current["sha256"]:
        return
    if int(current["version_code"]) <= int(previous["version_code"]):
        raise SystemExit("Promoted .app needs a higher versionCode than the current release")



def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--formula", required=True)
    parser.add_argument("--repo", default=desktop_apps.REPO)
    parser.add_argument("--root", default=".")
    parser.add_argument("--candidate-id", type=int)
    parser.add_argument("--accepted-sha256")
    args = parser.parse_args()
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]*-desktop", args.formula):
        parser.error("invalid desktop formula")
    if args.candidate_id is not None:
        if args.candidate_id <= 0 or not re.fullmatch(r"[0-9a-f]{64}", args.accepted_sha256 or ""):
            parser.error("promotion requires a positive artifact ID and the accepted SHA-256")
    elif args.accepted_sha256 is not None:
        parser.error("--accepted-sha256 requires --candidate-id")
    elif args.formula in {"orca-desktop", "rscode-desktop"}:
        print(f"{args.formula}: awaiting an explicitly approved candidate")
        return

    root = Path(args.root).resolve()
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""
    atomgit_token = os.environ.get("ATOMGIT_TOKEN") or ""
    jar_path = os.environ.get("HAP_SIGNER_JAR") or ""
    if not token:
        raise SystemExit("GH_TOKEN/GITHUB_TOKEN is required")
    if not atomgit_token:
        raise SystemExit("ATOMGIT_TOKEN is required")
    if args.candidate_id is None and not jar_path:
        raise SystemExit("HAP_SIGNER_JAR is required")

    atomgit_tag, mirror_tag, expected_version, package_spec = formula_info(root, args.formula)
    print(f"== {args.formula}: version={expected_version} mirror={mirror_tag} atomgit={atomgit_tag} ==")
    try:
        release = github_json(
            f"https://api.github.com/repos/{args.repo}/releases/tags/{mirror_tag}", token)
    except urllib.error.HTTPError as error:
        if error.code != 404:
            raise
        release = None
        print(f"GitHub mirror release {mirror_tag} not found; will create it")
    assets = (release or {}).get("assets") or []
    keep_names = {
        f"{args.formula}-{expected_version}-app.tar.xz",
        f"{args.formula}-{expected_version}.app",
    }
    legacy_assets = [
        asset["name"] for asset in assets
        if asset.get("name", "") not in keep_names
        and (asset.get("name", "").endswith(".app.tar.xz")
             or asset.get("name", "").endswith(".app"))
    ]
    previous = previous_app_metadata(
        args.repo, assets, f"{args.formula}-{expected_version}.app.json", token,
    ) if args.candidate_id is not None or assets else None
    if args.candidate_id is None and previous and previous.get("candidate_artifact_id"):
        print(f"{args.formula}: current release was promoted from an approved candidate")
        return
    existing_app = next(
        (asset for asset in assets
         if asset.get("name", "").endswith(".app.tar.xz")
         or asset.get("name", "").endswith(".app")),
        None,
    )

    work_dir = Path(tempfile.mkdtemp(prefix=f"desktop-repair-{args.formula}-"))
    try:
        if args.candidate_id is not None:
            candidate = approved_candidate(args, root, token, work_dir, expected_version)
            hap_path, source_label = extract_signed_hap(candidate, work_dir)
        elif existing_app:
            print(f"source: GitHub release asset {existing_app['name']} ({existing_app.get('size')} bytes)")
            local_source = work_dir / existing_app["name"]
            github_download(
                f"https://api.github.com/repos/{args.repo}/releases/assets/{existing_app['id']}",
                token, local_source,
            )
            hap_path, source_label = extract_signed_hap(local_source, work_dir)
        else:
            artifact = find_artifact(args.formula, token, args.repo)
            print(f"source: artifact {artifact['name']} (id {artifact['id']}, created {artifact['created_at']})")
            zip_path = work_dir / "artifact.zip"
            download_artifact(artifact, token, args.repo, zip_path)
            extracted = work_dir / "artifact"
            extracted.mkdir()
            with ZipFile(zip_path) as archive_zip:
                archive_zip.extractall(extracted)
            report_path = next(extracted.rglob("report.json"), None)
            if not report_path:
                raise SystemExit(f"{args.formula}: artifact has no report.json")
            report = json.loads(report_path.read_text())
            if report.get("version_name") != expected_version:
                raise SystemExit(
                    f"{args.formula}: artifact version {report.get('version_name')} != formula version {expected_version}")
            app_files = list(report_path.parent.glob("*.app")) or list(extracted.rglob("*.app"))
            if not app_files:
                raise SystemExit(f"{args.formula}: artifact has no .app file")
            hap_path, source_label = extract_signed_hap(app_files[0], work_dir)

        with ZipFile(hap_path) as archive:
            module_json = json.loads(archive.read("module.json"))
        app_meta = module_json["app"]
        if app_meta.get("bundleName") != package_spec.get("bundle_id"):
            raise SystemExit(
                f"{args.formula}: HAP bundle {app_meta.get('bundleName')} != spec {package_spec.get('bundle_id')}")
        if app_meta.get("versionName") != expected_version:
            raise SystemExit(
                f"{args.formula}: HAP version {app_meta.get('versionName')} != expected {expected_version}")

        if args.candidate_id is not None:
            signed_app = candidate
        else:
            unsigned_app = work_dir / "unsigned.app"
            wrap_installer_app(hap_path, unsigned_app)
            material = load_signing_material(args.formula)
            signed_app = work_dir / "signed.app"
            sign_outer_app(unsigned_app, signed_app, material, work_dir, jar_path)

        stage_dir = work_dir / "stage"
        stage_dir.mkdir()
        github_archive_name = f"{args.formula}-{expected_version}-app.tar.xz"
        bundle_cmd = [
            sys.executable, "-I", str(HERE / "desktop_apps.py"), "bundle",
            "--formula", args.formula,
            "--app", str(signed_app),
            "--spec", str(root / "Resources" / args.formula / "app-package.json"),
            "--name", package_spec.get("id") or args.formula,
            "--version", expected_version,
            "--bundle-id", app_meta["bundleName"],
            "--version-code", str(app_meta["versionCode"]),
            "--out-dir", str(stage_dir),
            "--atomgit-tag", atomgit_tag,
            "--github-tag", mirror_tag,
            "--github-file", github_archive_name,
        ]
        if app_meta.get("minAPIVersion") is not None:
            bundle_cmd += ["--api", str(app_meta["minAPIVersion"])]
        result = subprocess.run(bundle_cmd, check=True, capture_output=True, text=True)
        bundled = json.loads(result.stdout)
        archive = Path(bundled["archive"])
        metadata_path = Path(bundled["metadata"])
        github_archive = stage_dir / github_archive_name
        tar_env = dict(os.environ)
        tar_env["XZ_OPT"] = "-9e -T0"
        subprocess.run(
            ["tar", "-cJf", str(github_archive), "-C", str(stage_dir), archive.name],
            check=True, env=tar_env,
        )
        metadata = json.loads(metadata_path.read_text())
        with ZipFile(signed_app) as signed_zip:
            metadata["manifest"] = json.loads(signed_zip.read("manifest.json"))
        if args.candidate_id is not None:
            if metadata["sha256"] != args.accepted_sha256:
                raise SystemExit("Staged .app differs from the accepted candidate")
            check_candidate_version(previous, metadata)
            metadata["candidate_artifact_id"] = args.candidate_id
        metadata_path.write_text(json.dumps(metadata, ensure_ascii=False, indent=2) + "\n")
        print(json.dumps({
            "formula": args.formula,
            "version": metadata["version"],
            "file": metadata["file"],
            "size": metadata["size"],
            "sha256": metadata["sha256"],
            "source": source_label,
            "atomgit_tag": atomgit_tag,
            "github_tag": mirror_tag,
        }, ensure_ascii=False))

        atomgit_release_data = atomgit_release(atomgit_tag, atomgit_token)
        if atomgit_release_data is None:
            raise SystemExit(f"AtomGit release {atomgit_tag} does not exist")
        desired_digest = f"sha256:{metadata['sha256']}"
        assets_before = atomgit_release_data.get("assets") or []
        current_assets = [
            asset for asset in assets_before
            if asset.get("name") == archive.name and asset.get("id")
        ]
        if any(asset.get("digest") == desired_digest for asset in current_assets):
            print(f"AtomGit release {atomgit_tag} already has the matching {archive.name}; skipping upload")
        else:
            # A same-named AtomGit attachment is not overwritten by a new
            # presigned PUT (the existing object can answer 203 and stay
            # unchanged), so remove the stale attachment before uploading.
            for asset in current_assets:
                atomgit_delete_asset(atomgit_tag, asset["id"], atomgit_token)
                print(f"removed stale AtomGit asset {atomgit_tag}/{asset['name']}")
            upload_atomgit(root, atomgit_tag, archive, archive.name, atomgit_token)
            print(f"uploaded to AtomGit release {atomgit_tag}: {archive.name}")
        atomgit_release_data = atomgit_release(atomgit_tag, atomgit_token) or {}
        assets_after = atomgit_release_data.get("assets") or []
        uploaded = next((asset for asset in assets_after if asset.get("name") == archive.name), None)
        if uploaded is None or uploaded.get("digest") != desired_digest:
            raise SystemExit(
                f"AtomGit upload verification failed for {atomgit_tag}/{archive.name}: "
                f"got {uploaded and uploaded.get('digest')}, expected {desired_digest}")
        for asset in assets_after:
            asset_name = asset.get("name", "")
            if asset_name == archive.name:
                continue
            if asset_name.endswith(".app.tar.xz") or asset_name.endswith(".app"):
                asset_id = asset.get("id")
                if asset_id:
                    atomgit_delete_asset(atomgit_tag, asset_id, atomgit_token)
                    print(f"removed legacy AtomGit asset {atomgit_tag}/{asset_name}")
        if release is None:
            env = dict(os.environ, GH_TOKEN=token)
            subprocess.run([
                "gh", "release", "create", mirror_tag, "-R", args.repo,
                "--title", mirror_tag,
                "--notes", f"Desktop app package for {mirror_tag} (AtomGit release: {atomgit_tag}).",
            ], check=True, env=env)
            print(f"created GitHub mirror release {mirror_tag}")
        uploaded_paths = [github_archive, metadata_path]
        upload_github(args.repo, mirror_tag, uploaded_paths, token)
        if args.candidate_id is not None:
            verify_github_assets(args.repo, mirror_tag, uploaded_paths, token)
        print(f"uploaded to GitHub release {mirror_tag}: {github_archive.name}, {metadata_path.name}")
        for name in legacy_assets:
            delete_github_asset(args.repo, mirror_tag, name, token)
            print(f"removed legacy GitHub asset {mirror_tag}/{name}")

        update_release_notes(args.repo, mirror_tag, metadata, token)
        print(f"desktop app repair complete: {args.formula} {metadata['version']}")
    finally:
        shutil.rmtree(work_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
