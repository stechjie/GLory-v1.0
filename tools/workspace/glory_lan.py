"""Publish a read-only LAN view of committed assets and verified Drive-only assets."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


def git(repo, *args):
    return subprocess.check_output(["git", "-C", repo, *args])


def public_path(name):
    parts = name.split("/")
    if any(part in ("", ".", "..") or "\\" in part for part in parts):
        raise ValueError(f"Invalid asset path: {name}")
    return all(not part.startswith(".") for part in parts[:-1]) and (
        not parts[-1].startswith(".") or parts[-1] == ".gdignore")


def write_git_assets(repo, blobs, assets):
    with subprocess.Popen(["git", "-C", repo, "cat-file", "--batch"],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        try:
            for name, oid in blobs.items():
                proc.stdin.write(oid + b"\n")
                proc.stdin.flush()
                object_id, kind, size = proc.stdout.readline().split()
                if object_id != oid or kind != b"blob":
                    raise ValueError(f"Invalid Git object: {name}")
                remaining = int(size)
                target = assets / name
                target.parent.mkdir(parents=True, exist_ok=True)
                with target.open("xb") as dest:
                    while remaining:
                        chunk = proc.stdout.read(min(remaining, 1024 * 1024))
                        if not chunk:
                            raise EOFError(name)
                        dest.write(chunk)
                        remaining -= len(chunk)
                if proc.stdout.read(1) != b"\n":
                    raise ValueError(f"Incomplete Git object: {name}")
        finally:
            proc.stdin.close()
            proc.stdout.close()
        if proc.wait():
            raise RuntimeError("git cat-file failed")


def read_json(path):
    return json.loads(path.read_text(encoding="utf-8"))


def drive_inputs(cache, state_dir, excluded):
    state = read_json(state_dir / "state.json")
    inventory = read_json(state_dir / "remote-inventory.json")
    run = read_json(state_dir / "last-run.json")
    if (run["status"] != "success" or run.get("errors")
            or run["started_at"] != state["last_run_id"]
            or run["started_at"] != inventory["scanned_at"]
            or state["folder_id"] != inventory["folder_id"]):
        raise ValueError("Drive inventory and successful sync must belong to the same run")
    inputs = {}
    for path, item in sorted(inventory["files"].items()):
        if not path.startswith("assets/"):
            continue
        name = path[len("assets/"):]
        if not public_path(name) or name in excluded:
            continue
        record = state["files"][path]
        digest = record["sha256"]
        if (not item.get("id") or item["id"] != record["id"]
                or not re.fullmatch(r"[0-9a-f]{64}", digest)):
            raise ValueError(f"Unverified Drive record: {path}")
        source = cache / name
        if record.get("applied") is False:
            source = Path(record["local_preserved"]["cloud_copy"]).resolve()
            conflicts = state_dir / "conflicts"
            if (not source.is_relative_to(conflicts)
                    or source.relative_to(conflicts).parts[1:] != tuple(path.split("/"))):
                raise ValueError(f"Invalid conflict source: {path}")
        if source.resolve() != source or not source.is_file():
            raise ValueError(f"Drive source missing or symlinked: {path}")
        inputs[name] = (source, digest, item["id"])
    return inputs


def verified_blob_id(source, expected, git_id_length):
    with source.open("rb") as stream:
        size = os.fstat(stream.fileno()).st_size
        oid = hashlib.new("sha1" if git_id_length == 40 else "sha256")
        oid.update(f"blob {size}\0".encode())
        digest = hashlib.sha256()
        while data := stream.read(1024 * 1024):
            digest.update(data)
            oid.update(data)
    if digest.hexdigest() != expected:
        raise ValueError(f"Drive SHA-256 mismatch: {source}")
    return oid.hexdigest().encode()


def select_shared_art(repo, commit, tracked, inputs, previous, current):
    """Recognize a new Drive edit without treating a re-uploaded old Git blob as new."""
    shared = {}
    overrides = {}
    for name in sorted(tracked.keys() & inputs.keys()):
        source, digest, file_id = inputs[name]
        oid = tracked[name].decode()
        baseline = previous.get(name, {})
        published_drive_sha = None
        # Git remains authoritative for scripts inside the assets directory.
        if (not name.endswith((".gd", ".gd.uid", ".cs", ".cs.uid"))
                and baseline.get("git") == oid and baseline.get("id") == file_id):
            published_drive_sha = baseline.get("published_drive_sha")
            if baseline["drive"] != digest:
                candidate = verified_blob_id(source, digest, len(oid))
                if candidate != tracked[name]:
                    history = git(repo, "log", "--format=", "--raw", "--no-abbrev", "-z",
                                  "--no-renames", "--full-history", "--diff-merges=first-parent",
                                  commit, "--", ":(literal)assets/" + name)
                    known_blobs = {blob for entry in history.split(b"\0") if entry.startswith(b":")
                                   for blob in entry.split()[2:4]}
                    if candidate not in known_blobs:
                        published_drive_sha = digest
        shared[name] = dict(git=oid, id=file_id, drive=digest, published_drive_sha=published_drive_sha)
        if published_drive_sha:
            # A known old image may have been uploaded again. In that case keep
            # the last verified newer art while Git still points to the same blob.
            selected = source if published_drive_sha == digest else current / "assets" / name
            overrides[name] = (selected, published_drive_sha, file_id)
    return shared, overrides


def publish_locked(repo, cache, state_dir, revision, root):
    commit = git(repo, "rev-parse", "--verify", revision + "^{commit}").strip().decode()
    tree = git(repo, "rev-parse", commit + ":assets").strip().decode()
    tracked = {}
    for entry in git(repo, "ls-tree", "-r", "-z", tree).split(b"\0"):
        if entry:
            metadata, raw_name = entry.split(b"\t", 1)
            name = os.fsdecode(raw_name)
            if not public_path(name):
                continue
            mode, kind, oid = metadata.split()
            if mode not in (b"100644", b"100755") or kind != b"blob":
                raise ValueError(f"Unsupported Git asset: {name}")
            tracked[name] = oid
    deleted = git(repo, "log", "--format=", "--name-only", "--diff-filter=D", "--no-renames",
                  "-z", commit, "--", "assets").split(b"\0")
    retired = {os.fsdecode(name).removeprefix("assets/") for name in deleted if name}
    catalog = drive_inputs(cache, state_dir, retired - tracked.keys())
    current = root / "current"
    previous_sources = current / "shared-sources.json"
    last_shared = read_json(previous_sources) if previous_sources.is_file() else {}
    shared, overrides = select_shared_art(repo, commit, tracked, catalog, last_shared, current)
    drive_only = {name: entry for name, entry in catalog.items() if name not in tracked}
    inputs = {**drive_only, **overrides}
    fingerprints = []
    for name, (source, digest, _) in inputs.items():
        stat = source.stat()
        if source.is_relative_to(current):
            fingerprints.append((name, digest, "last-publication"))
        else:
            fingerprints.append((name, digest, stat.st_ino, stat.st_size, stat.st_ctime_ns))
    key = hashlib.sha256(json.dumps([tree, fingerprints, shared], sort_keys=True).encode()).hexdigest()
    if (current / "release.json").is_file() and read_json(current / "release.json")["key"] == key:
        return read_json(current / "release.json")

    previous = current.resolve() if current.is_symlink() else None
    stage = Path(tempfile.mkdtemp(prefix="snapshot-", dir=root))
    pending = root / ".next"
    try:
        assets = stage / "assets"
        assets.mkdir()
        write_git_assets(repo, {name: oid for name, oid in tracked.items() if name not in overrides}, assets)
        for name, (source, expected, _) in inputs.items():
            target = assets / name
            target.parent.mkdir(parents=True, exist_ok=True)
            digest = hashlib.sha256()
            with source.open("rb") as src, target.open("xb") as dest:
                while data := src.read(1024 * 1024):
                    digest.update(data)
                    dest.write(data)
            if digest.hexdigest() != expected:
                raise ValueError(f"Drive SHA-256 mismatch: {name}")
        report = dict(key=key, commit=commit, git_files=len(tracked) - len(overrides),
                      drive_only_files=len(drive_only), drive_updates=len(overrides))
        (stage / "shared-sources.json").write_text(json.dumps(shared), encoding="utf-8")
        (stage / "release.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        pending.unlink(missing_ok=True)
        pending.symlink_to(stage.name)
        os.replace(pending, current)
    except BaseException:
        if current.resolve() != stage:
            shutil.rmtree(stage)
        raise
    for old in root.glob("snapshot-*"):
        if old not in (stage, previous) and old.is_dir() and not old.is_symlink():
            shutil.rmtree(old)
    return report


def publish(repo, cache, state_dir, revision):
    state_dir = state_dir.resolve()
    root = state_dir / "lan-public"
    root.mkdir(exist_ok=True)
    with (root / "publish.lock").open("a+") as lock, (state_dir / "sync.lock").open("a+") as sync:
        fcntl.flock(lock, fcntl.LOCK_EX)
        fcntl.flock(sync, fcntl.LOCK_SH)
        return publish_locked(repo, cache.resolve(), state_dir, revision, root)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--refresh", action="store_true", help="fetch origin/main before publishing")
    args = parser.parse_args()
    repo = Path(__file__).resolve().parents[2]
    if args.refresh:
        subprocess.run(["git", "-C", repo, "fetch", "--no-tags", "origin",
                        "refs/heads/main:refs/remotes/origin/main"], check=True, timeout=120)
    print(json.dumps(publish(repo, repo.parent / "res/assets", repo.parent / ".glory-sync",
                             "refs/remotes/origin/main")))
