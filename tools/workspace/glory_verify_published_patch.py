#!/usr/bin/env python3
"""Verify a published mobile patch using the public requests made by installed clients."""
import argparse
import hashlib
from http.client import HTTPException
import json
from pathlib import Path
import re
import sys
from urllib import parse, request
import zipfile

from glory_patch import immutable, inventory

ENVIRONMENTS = {
    "test": ("https://test-api.gogoglory.com", "internal"),
    "production": ("https://api.gogoglory.com", "production"),
}
FIREBASE = "https://glory-patches.web.app"
MAX_MANIFEST = 4 * 1024 * 1024
MAX_PATCH = 2_000_000_000


class NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def read_digest(stream, expected_size):
    digest = hashlib.sha256()
    size = 0
    while chunk := stream.read(1024 * 1024):
        size += len(chunk)
        if size > expected_size:
            raise ValueError("Patch exceeds the exporter's recorded size")
        digest.update(chunk)
    if size != expected_size:
        raise ValueError(f"Patch is incomplete ({size}/{expected_size} bytes)")
    return digest.hexdigest()


def verify(environment, platform, patch, seq):
    if seq <= 0:
        raise ValueError("Use the positive sequence assigned to the published release")
    report = json.loads(patch.with_suffix(".json").read_text(encoding="utf-8"))
    if not isinstance(report, dict):
        raise ValueError("Expected an exporter report object")
    base = report.get("base_id")
    if (type(report.get("protocol")) is not int or report["protocol"] != 1
            or report.get("platform") != platform or not isinstance(base, str)
            or not re.fullmatch(r"[A-Za-z0-9_-]{1,96}", base)):
        raise ValueError("Exporter protocol, platform or base_id is invalid")
    size = report.get("size")
    if type(size) is not int or not 0 < size <= MAX_PATCH or patch.stat().st_size != size:
        raise ValueError("Local ZIP and exporter size differ or exceed the patch limit")
    with patch.open("rb") as stream:
        digest = read_digest(stream, size)
    if digest != report.get("sha256"):
        raise ValueError("Local ZIP and exporter SHA-256 differ")
    with zipfile.ZipFile(patch) as archive:
        paths = inventory(archive)
    files = report.get("files")
    if (not paths or not isinstance(files, list) or not all(isinstance(p, str) for p in files)
            or sorted(files) != sorted(paths) or any(immutable(p) for p in paths)):
        raise ValueError("ZIP must contain exactly the unique, mutable paths in the exporter report")

    api, channel = ENVIRONMENTS[environment]
    opener = request.build_opener(NoRedirect)

    def fetch(url):
        req = request.Request(url, headers={"Accept-Encoding": "identity", "Cache-Control": "no-cache"})
        response = opener.open(req, timeout=120)
        if response.status != 200 or response.geturl() != url:
            response.close()
            raise ValueError("Expected HTTP 200 at the original URL")
        return response

    def snapshot(installed):
        query = parse.urlencode(dict(channel=channel, platform=platform, base_id=base, installed_seq=installed))
        with fetch(f"{api}/v1/patches/check?{query}") as response:
            data = response.read(MAX_MANIFEST + 1)
        if len(data) > MAX_MANIFEST:
            raise ValueError("Public manifest exceeds its size limit")
        result = json.loads(data)
        if not isinstance(result, dict):
            raise ValueError("Public manifest is not an object")
        for key, expected in dict(protocol=1, channel=channel, platform=platform,
                                  base_id=base, required_patch_seq=seq).items():
            actual = result.get(key)
            if type(actual) is not type(expected) or actual != expected:
                raise ValueError(f"Unexpected {key} at installed_seq={installed}")
        return result

    fresh = snapshot(0)
    url = f"{FIREBASE}/patches/{digest}/{platform}.zip"
    artifact = fresh.get("artifact")
    if (fresh.get("action") != "download" or not isinstance(artifact, dict)
            or artifact.get("url") != url or artifact.get("sha256") != digest
            or type(artifact.get("size")) is not int or artifact["size"] != size
            or artifact.get("platform") != platform or artifact.get("base_id") != base):
        raise ValueError("Fresh client does not receive the exact exported platform patch")
    with fetch(url) as response:
        if read_digest(response, size) != digest:
            raise ValueError("Public Firebase file and local ZIP hashes differ")

    current = snapshot(seq)
    if current.get("action") != "none" or "artifact" not in current or current["artifact"] is not None:
        raise ValueError("Client already at this sequence should receive no download")
    for key in ("deployment_id", "revision", "hotfix_epoch"):
        value = fresh.get(key)
        valid = (isinstance(value, str) and bool(value)) if key == "deployment_id" else (type(value) is int and value >= 0)
        if not valid or type(value) is not type(current.get(key)) or value != current[key]:
            raise ValueError(f"Missing or changed {key} during verification, refresh release state")
    return dict(environment=environment, channel=channel, platform=platform, base_id=base, seq=seq,
                size=size, sha256=digest, url=url, changed_paths=len(paths),
                fresh_action="download", installed_action="none", deployment_id=fresh["deployment_id"],
                revision=fresh["revision"], hotfix_epoch=fresh["hotfix_epoch"])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--environment", choices=ENVIRONMENTS, required=True)
    parser.add_argument("--platform", choices=("ios", "android"), required=True)
    parser.add_argument("--patch", type=Path, required=True, help="ZIP with its sibling exporter JSON")
    parser.add_argument("--seq", type=int, required=True)
    args = parser.parse_args()
    try:
        result = verify(args.environment, args.platform, args.patch, args.seq)
    except (ValueError, OSError, HTTPException, zipfile.BadZipFile) as exc:
        parser.exit(1, f"Patch verification failed: {exc}\n")
    json.dump(result, sys.stdout, ensure_ascii=False, indent=2)
    print()


if __name__ == "__main__":
    main()
