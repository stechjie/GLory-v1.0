#!/usr/bin/env python3
"""Verify a GLory battle bundle locally, or promote it on the test VM."""

import argparse
from datetime import datetime, timezone
import fcntl
from hashlib import sha256
import json
import os
from pathlib import Path, PurePosixPath
import re
import shlex
import stat
import subprocess
import tempfile
import time
from zipfile import ZipFile

TEST_PROJECT = "project-60c72d94-b558-4e4f-992"
RELEASES = Path("/home/nins17121/Glory/releases")
DROPIN = Path("/etc/systemd/system/glory-server.service.d/99-glory-current.conf")
SERVICE = "glory-server"
MANIFEST = "server_bundle_manifest.json"
HEALTH = "https://test-api.gogoglory.com/health"
PATH_ARG = re.compile(r'(?m)(^ExecStart=[^\n]+?\s--path\s+)(?:"([^"\n]+)"|(\S+))')
STARTUP_ERROR = re.compile(r"(?m)SCRIPT ERROR|Parse Error|^ERROR:|setup failed")


class Busy(RuntimeError):
    pass


def run(*args, timeout=30):
    return subprocess.check_output(args, text=True, timeout=timeout).strip()


def digest(stream):
    result = sha256()
    for block in iter(lambda: stream.read(1024 * 1024), b""):
        result.update(block)
    return result.hexdigest()


def verify_archive(archive_path, evidence_path, commit):
    report = json.loads(evidence_path.read_text())
    if report["git_sha"] != commit or report["git_dirty"] or not report["candidate_verified"] or not report["smoke"]["passed"]:
        raise ValueError("Bundle evidence must describe this clean commit and a passed cold start.")
    with archive_path.open("rb") as stream:
        if digest(stream) != report["sha256"]:
            raise ValueError("Archive SHA-256 differs from build evidence.")
    with ZipFile(archive_path) as archive:
        manifest = json.loads(archive.read(MANIFEST))
        if (manifest["git_sha"] != commit or manifest["git_dirty"]
                or manifest["source_tree_sha256"] != report["source_tree_sha256"]
                or manifest["balance_version"] != report["balance_version"]
                or type(manifest["protocol"]) is not int or manifest["protocol"] <= 0):
            raise ValueError("Manifest identity differs from build evidence.")
        files = {entry["path"]: entry["sha256"] for entry in manifest["files"]}
        if (len(files) != len(manifest["files"]) or len(archive.namelist()) != len(files) + 1
                or set(archive.namelist()) != set(files) | {MANIFEST}):
            raise ValueError("Archive has missing, duplicate or unexpected entries.")
        for info in archive.infolist():
            name = PurePosixPath(info.filename)
            if (name.is_absolute() or ".." in name.parts or "\\" in info.filename or info.is_dir()
                    or stat.S_ISLNK(info.external_attr >> 16)):
                raise ValueError(f"Unsafe ZIP entry: {info.filename}")
            if info.filename != MANIFEST:
                with archive.open(info) as stream:
                    if digest(stream) != files[info.filename]:
                        raise ValueError(f"Manifest hash must match: {info.filename}")
    return manifest, report


def test_vm():
    if os.geteuid() != 0:
        raise ValueError("Run deployment with sudo on the test VM.")
    project = run("curl", "-fsS", "--max-time", "5", "-H", "Metadata-Flavor: Google",
                  "http://metadata.google.internal/computeMetadata/v1/project/project-id")
    if project != TEST_PROJECT:
        raise ValueError("GCP metadata does not identify the GLory test project.")


def service_pid(service):
    return run("systemctl", "show", service, "-p", "MainPID", "--value")


def journal(service, process):
    if not process.isdecimal() or int(process) <= 1:
        raise ValueError(f"{service} has no running main process.")
    return run("journalctl", "-u", service, "_PID=" + process, "-o", "cat", "--no-pager")


def connections(service, pattern, connected):
    active = set()
    for action, identity in re.findall(pattern, journal(service, service_pid(service))):
        if action == connected:
            active.add(identity)
        else:
            active.discard(identity)
    return len(active)


def idle():
    account = connections("glory-backend", r"WS (连接建立|断开) player=([0-9a-f-]+)", "连接建立")
    battle = connections(SERVICE, r"\[NET\] client (connected|disconnected) peer=(\d+)", "connected")
    if account or battle:
        raise Busy(f"account_online={account} battle_connections={battle}")
    return {"account_online": account, "battle_connections": battle}


def effective_path():
    value = run("systemctl", "show", SERVICE, "-p", "ExecStart", "--value")
    match = re.search(r'(?:^|\s)--path\s+(?:"([^"]+)"|(\S+))', value)
    if not match:
        raise ValueError("The systemd effective battle launch path is missing.")
    return Path(match[1] or match[2])


def write_dropin(contents):
    with tempfile.NamedTemporaryFile(dir=DROPIN.parent, mode="w", delete=False) as stream:
        candidate = Path(stream.name)
        stream.write(contents)
    try:
        candidate.chmod(stat.S_IMODE(DROPIN.stat().st_mode))
        os.replace(candidate, DROPIN)
    finally:
        candidate.unlink(missing_ok=True)


def wait_ready(previous_pid, protocol):
    needle = f"server started protocol={protocol} port=8080" if protocol else "server started protocol="
    end = time.monotonic() + 60
    while time.monotonic() < end:
        current = service_pid(SERVICE)
        if current.isdecimal() and int(current) > 1 and current != previous_pid:
            startup = journal(SERVICE, current)
            if STARTUP_ERROR.search(startup):
                raise ValueError("Battle service emitted startup errors; see journal for PID " + current)
            if "ServerMain ready" in startup and needle in startup:
                return current
        time.sleep(1)
    raise TimeoutError(f"Battle service startup did not report {needle}.")


def verify_tree(directory, manifest):
    if directory.is_symlink():
        raise ValueError(f"Expected a release directory: {directory}")
    with (directory / MANIFEST).open() as stream:
        if json.load(stream) != manifest:
            raise ValueError(f"Release manifest differs from the candidate: {directory}")
    for row in manifest["files"]:
        path = directory / row["path"]
        if path.resolve() != path:
            raise ValueError(f"Release file uses a symlink: {path}")
        with path.open("rb") as stream:
            if digest(stream) != row["sha256"]:
                raise ValueError(f"Release file differs from the manifest: {path}")


def verify_services(target, pid):
    for service in (SERVICE, "glory-backend", "caddy", "livekit"):
        run("systemctl", "is-active", service)
    command = (Path("/proc") / pid / "cmdline").read_bytes().split(b"\0")
    if b"--path" not in command or command[command.index(b"--path") + 1] != os.fsencode(target):
        raise ValueError("Running battle process arguments differ from the target directory.")
    health = json.loads(run("curl", "-fsS", "--max-time", "10", HEALTH))
    if health.get("status") != "ok":
        raise ValueError("Test account service health check did not pass.")
    return health


def promote(args, manifest, bundle):
    target = RELEASES / args.archive.stem
    current = effective_path()
    if current == target:
        verify_tree(target, manifest)
        pid = wait_ready(None, manifest["protocol"])
        health = verify_services(target, pid)
        return {"status": "already_deployed", "release": str(target), "commit": args.commit,
                "protocol": manifest["protocol"], "pid": pid, "health": health}
    if current != args.expected_live_path or current.parent != RELEASES:
        raise ValueError("Running release differs from the checked path.")
    previous = DROPIN.read_text()
    match = PATH_ARG.search(previous)
    if not match or Path(match[2] or match[3]) != current:
        raise ValueError("Battle drop-in and effective launch path disagree.")
    previous_pid = service_pid(SERVICE)
    checks = [idle()]
    with tempfile.TemporaryDirectory(prefix=".battle-stage-", dir=RELEASES) as temp:
        existing = target.exists() or target.is_symlink()
        stage = Path(temp) / "candidate"
        if existing:
            verify_tree(target, manifest)
        else:
            stage.mkdir()
            with ZipFile(args.archive) as archive:
                archive.extractall(stage)
            verify_tree(stage, manifest)
            user = run("systemctl", "show", SERVICE, "-p", "User", "--value") or "root"
            run("chown", "-R", f"{user}:{run('id', '-gn', user)}", str(stage))
        time.sleep(3)
        checks.append(idle())
        if effective_path() != current or service_pid(SERVICE) != previous_pid or DROPIN.read_text() != previous:
            raise ValueError("Live service changed while staging. Recheck before retrying.")
        backup = Path("/var/backups/glory") / datetime.now(timezone.utc).strftime("battle-%Y%m%dT%H%M%S%fZ")
        backup.mkdir(mode=0o700)
        (backup / "previous.conf").write_text(previous)
        replacement = previous[:match.start()] + match[1] + shlex.quote(str(target)) + previous[match.end():]
        (backup / "candidate.conf").write_text(replacement)
        if not existing:
            stage.rename(target)

    write_dropin(replacement)
    try:
        run("systemctl", "daemon-reload")
        if effective_path() != target:
            raise ValueError("Updated battle path did not take effect.")
        run("systemctl", "restart", SERVICE, timeout=60)
        live_pid = wait_ready(previous_pid, manifest["protocol"])
        health = verify_services(target, live_pid)
    except BaseException:
        write_dropin(previous)
        try:
            failed_pid = service_pid(SERVICE)
        except (OSError, subprocess.SubprocessError):
            failed_pid = None
        run("systemctl", "daemon-reload")
        run("systemctl", "restart", SERVICE, timeout=60)
        wait_ready(failed_pid, None)
        raise
    report = {"status": "deployed", "project": TEST_PROJECT, "commit": args.commit,
              "protocol": manifest["protocol"], "balance_version": manifest["balance_version"],
              "archive_sha256": bundle["sha256"], "release": str(target), "old_release": str(current),
              "pid": live_pid, "idle_checks": checks, "health": health, "backup": str(backup)}
    (backup / "deployment.json").write_text(json.dumps(report, indent=2) + "\n")
    return report


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, required=True)
    parser.add_argument("--evidence", type=Path, required=True)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--expected-live-path", type=Path)
    parser.add_argument("--check-only", action="store_true")
    args = parser.parse_args()
    if not re.fullmatch(r"[0-9a-f]{40}", args.commit) or not re.fullmatch(r"glory_server_[A-Za-z0-9_-]+\.zip", args.archive.name):
        parser.error("Use the full Git hash and original server bundle filename.")
    if not args.check_only and not args.expected_live_path:
        parser.error("Deployment requires --expected-live-path from live systemd.")
    manifest, report = verify_archive(args.archive, args.evidence, args.commit)
    if args.check_only:
        print(json.dumps({"status": "archive_verified", "commit": args.commit, "protocol": manifest["protocol"],
                          "files": len(manifest["files"]), "sha256": report["sha256"]}))
        return
    test_vm()
    with open("/var/lock/glory-test-battle-release.lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        print(json.dumps(promote(args, manifest, report), indent=2))


if __name__ == "__main__":
    try:
        main()
    except Busy as error:
        raise SystemExit(f"WAIT_FOR_IDLE {error}")
