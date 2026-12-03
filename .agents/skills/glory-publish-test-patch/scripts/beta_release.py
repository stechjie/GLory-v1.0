#!/usr/bin/env python3
"""Stage a verified APK and update the GLory test download page."""

import argparse
from datetime import datetime, timezone
import fcntl
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import shutil
from tempfile import NamedTemporaryFile
from urllib.request import Request, urlopen

PROJECT = "project-60c72d94-b558-4e4f-992"
ROOT = Path("/opt/glory/public/beta")
BACKUPS = Path("/var/backups/glory/beta-site")
BETA = "https://test-api.gogoglory.com/beta/"
CONFIG_URL = BETA + "config.json"


def read_gcp_project():
    request = Request(
        "http://metadata.google.internal/computeMetadata/v1/project/project-id",
        headers={"Metadata-Flavor": "Google"},
    )
    with urlopen(request, timeout=5) as response:
        return response.read().decode().strip()


def test_vm_only():
    if os.geteuid() != 0 or read_gcp_project() != PROJECT or not ROOT.is_dir():
        raise ValueError("Run as root on the GLory test VM with the beta site installed.")


def verify_apk(path, expected_hash, expected_size):
    with path.open("rb") as stream:
        size = os.fstat(stream.fileno()).st_size
        digest = sha256()
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    if size != expected_size or digest.hexdigest() != expected_hash:
        raise ValueError(f"APK size or SHA-256 mismatch: {path}")


def stage_apk(src, target, expected_hash, expected_size):
    target.parent.mkdir(exist_ok=True, mode=0o755)
    if target.exists():
        verify_apk(target, expected_hash, expected_size)
        return

    with NamedTemporaryFile(dir=target.parent, prefix=".apk-stage-") as staged:
        with src.open("rb") as original:
            shutil.copyfileobj(original, staged, length=1024 * 1024)
        staged.flush()
        os.fsync(staged.fileno())
        path = Path(staged.name)
        verify_apk(path, expected_hash, expected_size)
        path.chmod(0o644)
        try:
            os.link(path, target)
        except FileExistsError:
            verify_apk(target, expected_hash, expected_size)


def read_public_config():
    with urlopen(CONFIG_URL, timeout=15) as response:
        if response.geturl() != CONFIG_URL:
            raise ValueError("The public beta config unexpectedly redirects.")
        return response.read()


def verify_public_route(apk_url, target, expected_size):
    request = Request(apk_url, headers={"Range": "bytes=0-3"})
    with urlopen(request, timeout=15) as response, target.open("rb") as local:
        if (response.geturl() != apk_url or response.status != 206
                or response.headers.get("Content-Range") != f"bytes 0-3/{expected_size}"
                or response.read(4) != local.read(4)):
            raise ValueError("The public APK route did not return the expected file range.")


def candidate_config(before, args, apk_url):
    config = json.loads(before)
    config["ios"].update(
        ready=True, version=f"{args.ios_version} ({args.ios_build})", url=args.ios_url
    )
    config["ios"].pop("pending_version", None)
    config["android"].update(
        ready=True, mode="apk", url=apk_url, version=f"{args.version} ({args.build})",
        size_bytes=args.size, size_label=f"{args.size / (1024 * 1024):.1f} MiB",
    )
    return config


def replace_config(path, contents):
    # The temporary file must be on the same filesystem as the target.
    with NamedTemporaryFile(dir=path.parent, prefix=".config-stage-", delete=False) as staged:
        temp_path = Path(staged.name)
    try:
        with temp_path.open("wb") as stream:
            stream.write(contents)
            stream.flush()
            os.fsync(stream.fileno())
        temp_path.chmod(0o644)
        os.replace(temp_path, path)
    finally:
        temp_path.unlink(missing_ok=True)


def publish(args, target, apk_url):
    verify_apk(target, args.sha256, args.size)
    verify_public_route(apk_url, target, args.size)

    path = ROOT / "config.json"
    before = path.read_bytes()
    if read_public_config() != before:
        raise ValueError("The live beta config differs from the server file.")
    candidate = candidate_config(before, args, apk_url)
    if json.loads(before) == candidate:
        return {"config": candidate, "status": "already_published"}
    if sha256(before).hexdigest() != args.expected_config_sha256:
        raise ValueError("The beta config changed since preflight. Read it again.")

    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    backup = BACKUPS / stamp
    backup.mkdir(parents=True)
    (backup / "config.json").write_bytes(before)
    contents = (json.dumps(candidate, ensure_ascii=False, indent=2) + "\n").encode()
    if path.read_bytes() != before:
        raise ValueError("The beta config changed while staging the release.")
    replace_config(path, contents)
    try:
        if read_public_config() != contents:
            raise ValueError("The published beta config failed the HTTPS readback.")
    except BaseException:
        if path.read_bytes() == contents:
            replace_config(path, before)
        raise
    return {"config": candidate, "status": "published", "backup": str(backup)}


def matching(pattern, label):
    def parse(value):
        if not re.fullmatch(pattern, value):
            raise argparse.ArgumentTypeError(f"Invalid {label}")
        return value
    return parse


def positive_integer(value):
    number = int(value)
    if number <= 0:
        raise argparse.ArgumentTypeError("Expected a positive integer")
    return number


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    stage = commands.add_parser("stage-apk")
    stage.add_argument("apk", type=Path)
    publication = commands.add_parser("publish")
    version_number = matching(r"[0-9]+(?:\.[0-9]+){1,2}", "marketing version")
    digest_value = matching(r"[0-9a-f]{64}", "SHA-256")
    for command in (stage, publication):
        command.add_argument("--version", type=version_number, required=True)
        command.add_argument("--build", type=positive_integer, required=True)
        command.add_argument("--sha256", type=digest_value, required=True)
        command.add_argument("--size", type=positive_integer, required=True)
    publication.add_argument("--ios-version", type=version_number, required=True)
    publication.add_argument("--ios-build", type=positive_integer, required=True)
    publication.add_argument("--ios-url", type=matching(
        r"https://testflight\.apple\.com/join/[A-Za-z0-9]+/?", "TestFlight public invitation"
    ), required=True)
    publication.add_argument("--expected-config-sha256", type=digest_value, required=True)
    args = parser.parse_args()

    test_vm_only()
    filename = f"Glory-{args.version}-{args.build}-android.apk"
    target = ROOT / "downloads" / filename
    public_url = BETA + "downloads/" + filename
    with (ROOT.parent / ".glory-beta-release.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if args.command == "stage-apk":
            stage_apk(args.apk, target, args.sha256, args.size)
            result = {"status": "apk_staged", "url": public_url, "path": str(target)}
        else:
            result = publish(args, target, public_url)
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
