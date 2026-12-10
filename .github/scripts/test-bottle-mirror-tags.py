#!/usr/bin/env python3
"""Exercise version-scoped GitHub bottle mirror tags without network access."""
import hashlib
import json
import os
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LIB = ROOT / ".github/scripts/lib.sh"


def check(condition, message):
    if not condition:
        raise AssertionError(message)


def mirror_tag(tag):
    result = subprocess.run(
        ["bash", "-c", f'source "{LIB}"; bottle_mirror_tag "$1"', "test", tag],
        capture_output=True, text=True,
    )
    return result.returncode, result.stdout.strip()


def run_case(mode, initial=None):
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        bin_dir = root / "bin"
        bin_dir.mkdir()
        state = root / "release.json"
        log = root / "calls.jsonl"
        bottle = root / "zcode-desktop-4.0.0.arm64_ohos.bottle.tar.gz"
        bottle.write_bytes(b"test bottle data")
        if initial is not None:
            state.write_text(json.dumps(initial))
        mock_gh = bin_dir / "gh"
        mock_gh.write_text(r'''#!/usr/bin/env python3
import hashlib, json, os, pathlib, sys
args = sys.argv[1:]
state_path = pathlib.Path(os.environ["GH_STATE"])
log_path = pathlib.Path(os.environ["GH_LOG"])
mode = os.environ["GH_MODE"]
with log_path.open("a") as log:
    log.write(json.dumps(args) + "\n")
def load():
    return json.loads(state_path.read_text()) if state_path.exists() else None
def save(value):
    state_path.write_text(json.dumps(value))
def add_asset(release, path):
    blob = pathlib.Path(path).read_bytes()
    name = pathlib.Path(path).name
    asset = {"name": name, "size": len(blob), "digest": "sha256:" + hashlib.sha256(blob).hexdigest()}
    release["assets"] = [a for a in release.get("assets", []) if a["name"] != name] + [asset]
    save(release)
if args[0] == "api":
    release = load()
    if release is None:
        sys.exit(1)
    print(json.dumps(release))
elif args[:2] == ["release", "create"]:
    tag, path = args[2], args[3]
    save({"tag_name": tag, "assets": []})
    add_asset(load(), path)
elif args[:2] == ["release", "upload"]:
    release = load()
    if mode == "conflict":
        sys.exit(2)
    add_asset(release, args[-1])
elif args[:2] == ["release", "edit"]:
    sys.exit(0)
else:
    sys.exit(3)
''')
        mock_gh.chmod(0o755)
        env = {
            **os.environ,
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "GH_STATE": str(state),
            "GH_LOG": str(log),
            "GH_MODE": mode,
        }
        command = (
            f'source "{LIB}"; '
            'github_bottle_mirror social4hyq/homebrew-core '
            'zcode-desktop-v4.0.0 '
            f'"{bottle}" "{bottle.name}" '
            'zcode-desktop-v4.0.0-r16 4893'
        )
        result = subprocess.run(["bash", "-c", command], env=env, capture_output=True, text=True)
        calls = [json.loads(line) for line in log.read_text().splitlines()]
        stored = json.loads(state.read_text()) if state.exists() else None
        return result, calls, stored, hashlib.sha256(bottle.read_bytes()).hexdigest()


def main():
    check(mirror_tag("zcode-desktop-v4.0.0-r16") == (0, "zcode-desktop-v4.0.0"),
          "stable release tag did not drop the bottle revision")
    check(mirror_tag("deepseek-harness-desktop-v0.2.3-alpha.4-r3")
          == (0, "deepseek-harness-desktop-v0.2.3-alpha.4"),
          "pre-release version tag was parsed incorrectly")
    check(mirror_tag("zcode-desktop-v4.0.0")[0] != 0,
          "tag without a bottle revision was accepted as an AtomGit tag")

    result, calls, release, bottle_digest = run_case("create")
    check(result.returncode == 0, f"first publish failed: {result.stderr}")
    check(any(call[:2] == ["release", "create"] for call in calls),
          "first publish did not create the version release")
    check(release["tag_name"] == "zcode-desktop-v4.0.0", "created wrong stable tag")
    check(release["assets"][0]["digest"] == "sha256:" + bottle_digest,
          "created release asset has wrong digest")

    initial = {"tag_name": "zcode-desktop-v4.0.0", "assets": []}
    result, calls, release, _ = run_case("upload", initial)
    check(result.returncode == 0, f"asset append failed: {result.stderr}")
    check(any(call[:2] == ["release", "upload"] for call in calls),
          "existing version release did not receive the bottle")

    bottle_bytes = b"test bottle data"
    asset = {"name": "zcode-desktop-4.0.0.arm64_ohos.bottle.tar.gz",
             "size": len(bottle_bytes), "digest": "sha256:" + hashlib.sha256(bottle_bytes).hexdigest()}
    initial["assets"] = [asset]
    result, calls, _, _ = run_case("retry", initial)
    check(result.returncode == 0, f"identical retry failed: {result.stderr}")
    check(not any(call[:2] == ["release", "upload"] for call in calls),
          "identical retry uploaded a duplicate asset")

    initial["assets"] = [{**asset, "digest": "sha256:" + "0" * 64}]
    result, calls, release, _ = run_case("conflict", initial)
    check(result.returncode != 0, "same-name, different-content asset collision was accepted")
    check(release["assets"][0]["digest"] == "sha256:" + "0" * 64,
          "asset collision overwrote the previous mirror")
    check(not any(call[:2] == ["release", "upload"] for call in calls),
          "asset collision attempted an overwrite")
    print("test-bottle-mirror-tags: ok")


if __name__ == "__main__":
    main()
