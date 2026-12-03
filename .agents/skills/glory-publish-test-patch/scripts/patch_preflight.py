#!/usr/bin/env python3
"""Read-only GLory test VM / Firebase inventory guard; optionally verify active CDN."""
import argparse
import subprocess
import sys

REMOTE = r'''
import hashlib
import json
import sqlite3
import sys
from pathlib import Path
import httpx

sys.path.insert(0, "/opt/glory/repo/backend")
from app.patch_service import metadata_token
from app.patch_firebase import FirebaseHosting

PROJECT = "project-60c72d94-b558-4e4f-992"
SITE = "glory-patches"
BASE = "https://test-api.gogoglory.com"
ROOT = Path("/var/lib/glory-patches")
verify = "--verify-active" in sys.argv
with httpx.Client(timeout=httpx.Timeout(180, connect=15), trust_env=False,
                  follow_redirects=False) as client:
    def get(url, **kwargs):
        r = client.get(url, **kwargs)
        r.raise_for_status()
        return r
    project = get("http://metadata.google.internal/computeMetadata/v1/project/project-id",
                  headers={"Metadata-Flavor": "Google"}).text.strip()
    if project != PROJECT:
        raise SystemExit("Wrong VM project; no publication allowed.")
    with sqlite3.connect(f"file:{ROOT / 'catalogue.sqlite3'}?mode=ro", uri=True) as db:
        db.row_factory = sqlite3.Row
        meta = dict(db.execute("SELECT revision,deployment_id FROM patch_meta WHERE id=1").fetchone())
        epoch = db.execute("SELECT epoch FROM patch_epoch WHERE id=1").fetchone()[0]
        active = [dict(r) for r in db.execute(
            "SELECT a.channel,a.release_id,r.seq,r.status FROM patch_active a "
            "JOIN patch_release r USING(release_id)")]
        artifacts = [dict(r) for r in db.execute(
            "SELECT release_id,platform,base_id,sha256,size,url FROM patch_artifact")]
        hotfixes = [dict(r) for r in db.execute(
            "SELECT hotfix_id,channel,target,sha256,patch_seq FROM patch_hotfix WHERE status='active'")]
    expected = {}
    missing_blobs = []
    for a in artifacts:
        checksum, platform = a["sha256"], a["platform"]
        path = f"/patches/{checksum}/{platform}.zip"
        blob = ROOT / "blobs" / (checksum + ".zip")
        if a["url"] != f"https://{SITE}.web.app{path}":
            raise SystemExit("Catalogue URL differs from expected patch hosting.")
        if not blob.is_file() or blob.is_symlink() or blob.stat().st_size != a["size"]:
            missing_blobs.append(path)
        expected[path] = a
    headers = {"Authorization": "Bearer " + metadata_token()}
    api = FirebaseHosting.API
    rels = get(api + f"sites/{SITE}/releases", headers=headers,
               params={"pageSize": 1}).json().get("releases", [])
    if not rels:
        raise SystemExit("No live Hosting release; inspect initialization before uploading.")
    version = rels[0]["version"]["name"]
    cfg = rels[0]["version"].get("config", {})
    expected_cfg = {"headers": [{"glob": "/patches/**", "headers": {
        "Cache-Control": "public,max-age=31536000,immutable",
        "X-Content-Type-Options": "nosniff"}}]}
    files = {}
    page = None
    while True:
        params = {"pageSize": 1000}
        if page:
            params["pageToken"] = page
        data = get(api + version + "/files", headers=headers, params=params).json()
        for item in data.get("files", []):
            if item["path"] in files:
                raise SystemExit("Duplicate path in Hosting file list.")
            files[item["path"]] = item.get("hash")
        page = data.get("nextPageToken")
        if not page:
            break
    system_paths = {"/__/firebase/init.js", "/__/firebase/init.json"}
    live = set(files) - system_paths
    unknown = sorted(live - set(expected))
    absent = sorted(set(expected) - live)
    safe = not (unknown or absent or missing_blobs) and cfg == expected_cfg
    result = {"project": project, **meta, "hotfix_epoch": epoch, "active": active,
              "hotfixes": hotfixes, "live_version": version, "live_files": files,
              "catalogue_patch_paths": sorted(expected), "unknown_live_paths": unknown,
              "missing_catalogue_paths_on_cdn": absent, "missing_or_invalid_blobs": missing_blobs,
              "hosting_config_match": cfg == expected_cfg,
              "safe_inventory_match": safe}
    print(json.dumps(result, ensure_ascii=False, indent=2), flush=True)
    if not safe:
        raise SystemExit("Hosting inventory/config mismatch: do not upload.")
    if verify:
        internal = [r for r in active if r["channel"] == "internal"]
        if len(internal) != 1 or internal[0]["status"] != "published":
            raise SystemExit("No unique published internal release.")
        release = internal[0]
        target = [a for a in artifacts if a["release_id"] == release["release_id"]]
        if {a["platform"] for a in target} != {"android", "ios"} or len(target) != 2:
            raise SystemExit("Current internal release is not a dual mobile release.")
        checks = []
        for a in sorted(target, key=lambda x: x["platform"]):
            params = {"channel": "internal", "platform": a["platform"], "base_id": a["base_id"]}
            def snap(seq):
                return get(BASE + "/v1/patches/check",
                           params={**params, "installed_seq": seq}).json()
            before, after = snap(0), snap(release["seq"])
            for s in (before, after):
                if any(s.get(k) != v for k,v in params.items()) or s.get("required_patch_seq") != release["seq"]:
                    raise SystemExit("Public manifest channel/platform/base/seq mismatch.")
                if s.get("revision") != meta["revision"] or s.get("deployment_id") != meta["deployment_id"] or s.get("hotfix_epoch") != epoch:
                    raise SystemExit("Public state changed during verification.")
            if before.get("action") != "download" or any(before.get("artifact", {}).get(k) != a[k] for k in ("platform","base_id","sha256","size","url")):
                raise SystemExit("Fresh client artifact mismatch.")
            if after.get("action") != "none" or after.get("artifact") is not None:
                raise SystemExit("Installed client requested duplicate download.")
            digest = hashlib.sha256()
            size = 0
            with client.stream("GET", a["url"], headers={"Accept-Encoding": "identity"}) as r:
                r.raise_for_status()
                for chunk in r.iter_bytes():
                    size += len(chunk)
                    if size > a["size"]:
                        raise SystemExit("CDN size exceeds catalogue.")
                    digest.update(chunk)
            if size != a["size"] or digest.hexdigest() != a["sha256"]:
                raise SystemExit("CDN SHA-256/size mismatch.")
            checks.append({"platform": a["platform"], "seq": release["seq"],
                           "base_id": a["base_id"], "size": size, "sha256": digest.hexdigest(),
                           "fresh_action": "download", "installed_action": "none"})
        print(json.dumps({"verified_active": release["release_id"],
                          "verification_host": "test VM", "checks": checks},
                         ensure_ascii=False, indent=2), flush=True)
'''


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--verify-active", action="store_true", help="also verify both active public ZIPs from VM")
    args = p.parse_args()
    command = [
        "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=7",
        "-o", "StrictHostKeyChecking=yes", "nins17121@34.124.141.90",
        "sudo -n /opt/glory/venv/bin/python -" + (" --verify-active" if args.verify_active else ""),
    ]
    return subprocess.run(command, input=REMOTE, text=True, check=False).returncode


if __name__ == "__main__":
    sys.exit(main())
