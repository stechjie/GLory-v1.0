#!/usr/bin/env python3
"""Check/resume/publish a verified GLory mobile internal patch pair.

Read-only unless --apply is specified. Run after the Skill's source, device
baseline, compatibility, server deployment and hotfix checks. Never modifies
production or directly writes the server database.
"""
import argparse
import hashlib
import json
import re
import subprocess
import sys
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path("/Volumes/repository/github/GLory")
TOOLS = ROOT / "GLory-v1.0/tools/workspace"
sys.path.insert(0, str(TOOLS))
from glory_patch import immutable, inventory
from patch_environment import verify_overlay
from glory_patch_nightly import api, token_from_keychain

CHANNEL = "internal"
API = "https://test-api.gogoglory.com"
HOST = "https://glory-patches.web.app"
PLATFORMS = ("android", "ios")
PATH = "/admin/api/patches/automation"


def require(ok, msg):
    if not ok:
        raise RuntimeError(msg)


def get_json(url):
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args, **kwargs):
            return None
    with urllib.request.build_opener(NoRedirect()).open(url, timeout=20) as response:
        return json.load(response)


def inspect():
    out = subprocess.check_output(
        [sys.executable, str(Path(__file__).with_name("patch_preflight.py"))],
        text=True)
    obj = json.loads(out)
    require(obj["safe_inventory_match"], "Hosting inventory unsafe")
    require(obj["project"] == "project-60c72d94-b558-4e4f-992", "Wrong project")
    return obj


def active_id(state):
    ids = [a["release_id"] for a in state["active"] if a["channel"] == CHANNEL]
    require(len(ids) <= 1, "Ambiguous active internal release")
    return ids[0] if ids else "none"


def targets(args):
    beta = get_json(API + "/beta/config.json")
    result = {}
    for platform in PLATFORMS:
        row = beta[platform]
        require(row.get("ready") is True, f"{platform} beta is not ready")
        m = re.fullmatch(r"(.+?)\s*\((\d+)\)", row["version"])
        require(m is not None, f"{platform} beta version cannot be resolved")
        base = json.loads(subprocess.check_output([
            sys.executable, str(TOOLS / "glory_patch_release_base.py"),
            "--environment", "test", "--platform", platform,
            "--version", m[1], "--build", m[2]], text=True))
        patch = getattr(args, platform).resolve()
        report = json.loads(patch.with_suffix(".json").read_text())
        with patch.open("rb") as f:
            digest = hashlib.file_digest(f, "sha256").hexdigest()
        size = patch.stat().st_size
        require(report["platform"] == platform and report["base_id"] == base["base_id"]
                and report["sha256"] == digest and report["size"] == size
                and report["protocol"] == 1 and 0 < size <= 2_000_000_000,
                f"{platform} report / ZIP / currently offered base mismatch")
        with zipfile.ZipFile(patch) as z:
            files = inventory(z)
        require(bool(files) and sorted(files) == sorted(report["files"])
                and not any(immutable(f) for f in files), f"{platform} ZIP inventory invalid")
        with zipfile.ZipFile(base["base_zip"]) as z:
            old = inventory(z)
        # Match the exporter's exact canonical baseline inventory digest.
        # The base archive itself has already been SHA-verified by resolver;
        # additionally check the recorded baseline inventory using the same
        # serialization as the exporter, when the report has that field.
        if "base_inventory_sha256" in report:
            expected = hashlib.sha256(json.dumps(old, sort_keys=True).encode()).hexdigest()
            require(expected == report["base_inventory_sha256"], f"{platform} baseline inventory mismatch")
        # Re-execute the compiled overlay probe on the exact bytes about to be
        # uploaded. A stale or manually written evidence file cannot bypass it.
        require(bool(base.get("engine")), f"{platform} verified baseline engine missing")
        evidence = verify_overlay(base["engine"], base["base_zip"], patch)
        require(evidence["environment"] == "test" and evidence["platform"] == platform
                and evidence["base_id"] == base["base_id"] and evidence["patch_sha256"] == digest
                and evidence["base_sha256"] == base["base_sha256"], "Environment evidence mismatch")
        save(patch.parent / "environment-verified.json", evidence)
        result[platform] = {"platform": platform, "base_id": base["base_id"],
                            "sha256": digest, "size": size,
                            "url": f"{HOST}/patches/{digest}/{platform}.zip",
                            "path": str(patch)}
    return result, beta


def matches(a, b):
    return all(a.get(k) == b[k] for k in ("platform", "base_id", "sha256", "size", "url"))


def status(release_id, token):
    s = api("GET", PATH + "/" + release_id, token)
    r = s["release"]
    require(r["release_id"] == release_id and r["channel"] == CHANNEL
            and set(r["platforms"]) == set(PLATFORMS), "Wrong channel/platform set")
    return s


def same_release(r, wanted):
    rows = r["artifacts"]
    return len(rows) == 2 and {a["platform"] for a in rows} == set(PLATFORMS) and all(
        matches(a, wanted[a["platform"]]) for a in rows)


def save(path, value):
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")
    tmp.replace(path)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--run-dir", type=Path, required=True)
    p.add_argument("--android", type=Path, required=True)
    p.add_argument("--ios", type=Path, required=True)
    p.add_argument("--commit", required=True)
    p.add_argument("--apply", action="store_true")
    p.add_argument("--expected-active")
    p.add_argument("--expected-revision", type=int)
    args = p.parse_args()
    require(re.fullmatch(r"[0-9a-f]{40}", args.commit), "Use full fixed source commit")
    run = args.run_dir.resolve()
    require(run.is_dir() and run.is_relative_to(ROOT / "build"),
            "Use an existing run directory under GLory/build")
    require(args.android.resolve().is_relative_to(run) and args.ios.resolve().is_relative_to(run),
            "Use verified artifacts in this run directory")
    wanted, beta = targets(args)
    state = inspect()
    aid = active_id(state)
    token = token_from_keychain()
    if aid != "none":
        current = status(aid, token)
        if current["active"] and current["release"]["status"] == "published" and same_release(current["release"], wanted):
            print(json.dumps({"status":"already_published", "release":current["release"],
                              "revision":state["revision"]}, ensure_ascii=False, indent=2))
            return
    print(json.dumps({"status":"ready_for_review", "current_active":aid,
                      "revision":state["revision"], "deployment_id":state["deployment_id"],
                      "hotfixes":state["hotfixes"], "artifacts":wanted}, ensure_ascii=False, indent=2), flush=True)
    if not args.apply:
        return
    require(args.expected_active == aid and args.expected_revision == state["revision"],
            "Active/revision changed; repeat preflight and review.")
    require(not state["hotfixes"], "Active hotfixes: use reviewed manual release flow instead")
    initial = (aid, state["revision"], state["deployment_id"], state["hotfix_epoch"])
    def guard():
        now = inspect()
        require((active_id(now), now["revision"], now["deployment_id"], now["hotfix_epoch"]) == initial,
                "Concurrent publication/deployment; re-review before proceeding.")
        require(not now["hotfixes"], "Active hotfixes changed.")
        require(get_json(API + "/beta/config.json") == beta, "Distribution baseline changed.")
        return now
    ridfile = run / "release-id.txt"
    title = "GLory 测试资源补丁 · " + args.commit[:12] + " · " + run.name
    guard()
    if ridfile.exists():
        rid = ridfile.read_text().strip()
        require(re.fullmatch(r"[0-9a-f]{32}", rid), "Invalid saved release_id")
    else:
        # If draft creation times out, inspect the server catalogue before
        # re-running this operation; never blindly create a second draft.
        pending = run / "draft-create-pending"
        require(not pending.exists(), "Prior draft creation uncertain; locate draft and save its ID before resuming")
        pending.write_text(title + "\n")
        rid = api("POST", PATH + "/drafts", token,
                  {"channel":CHANNEL, "title":title[:200], "platforms":list(PLATFORMS)})["release_id"]
        ridfile.write_text(rid + "\n")
        pending.unlink()
    s = status(rid, token)
    require(not s["active"] and s["release"]["status"] == "draft", "Saved release is not an inactive draft")
    for platform in PLATFORMS:
        guard()
        s = status(rid, token)
        found = [a for a in s["release"]["artifacts"] if a["platform"] == platform]
        if found:
            require(len(found) == 1 and matches(found[0], wanted[platform]), "Existing draft artifact differs; do not overwrite")
            continue
        item = wanted[platform]
        query = urllib.parse.urlencode({"base_id":item["base_id"]})
        print(f"Uploading {platform} {item['size']} bytes", flush=True)
        upload = api("PUT", f"{PATH}/{rid}/artifacts/{platform}?{query}",
                     token, content=Path(item["path"]).read_bytes())
        require(upload["status"] == "complete" and upload["sha256"] == item["sha256"]
                and upload["size"] == item["size"], "Server did not verify uploaded bytes")
        save(run / f"{platform}-upload.json", upload)
    fresh = guard()
    s = status(rid, token)
    require(s["revision"] == fresh["revision"] and same_release(s["release"], wanted),
            "Draft/artifacts or revision changed")
    api("POST", f"{PATH}/{rid}/publish", token, {"expected_revision":fresh["revision"]})
    final = status(rid, token)
    require(final["active"] and final["release"]["status"] == "published"
            and same_release(final["release"], wanted), "Server did not confirm exact active release")
    save(run / "activation.json", final)
    print(json.dumps(final, ensure_ascii=False, indent=2), flush=True)


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, ValueError, KeyError, subprocess.CalledProcessError) as exc:
        print(f"Stopped: {exc}", file=sys.stderr)
        sys.exit(1)
