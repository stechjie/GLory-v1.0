#!/usr/bin/env python3
"""Read the active test patch, or register a full client after content validation."""

import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import sqlite3
import subprocess
import sys

PROJECT = "project-60c72d94-b558-4e4f-992"
DATABASE = Path("/var/lib/glory-patches/catalogue.sqlite3")
BACKEND = Path("/opt/glory/repo/backend")
BACKUPS = Path("/var/backups/glory")
FIREBASE = "glory-patches.web.app"


def test_project():
    output = subprocess.check_output(
        ["curl", "-fsS", "--max-time", "5", "-H", "Metadata-Flavor: Google",
         "http://metadata.google.internal/computeMetadata/v1/project/project-id"],
        text=True,
    ).strip()
    if output != PROJECT:
        raise ValueError("Patch operation must target the GLory test VM.")


def read_state(path):
    with sqlite3.connect(path.as_uri() + "?mode=ro", uri=True) as db:
        db.row_factory = sqlite3.Row
        db.execute("BEGIN")
        meta = dict(db.execute("SELECT deployment_id,revision FROM patch_meta WHERE id=1").fetchone())
        release = db.execute(
            "SELECT r.release_id,r.seq,r.title FROM patch_active a JOIN patch_release r "
            "ON a.release_id=r.release_id WHERE a.channel='internal'"
        ).fetchone()
        artifacts = [] if release is None else [
            dict(row) for row in db.execute(
                "SELECT platform,base_id,sha256,size,url FROM patch_artifact WHERE release_id=? ORDER BY platform",
                (release["release_id"],),
            )
        ]
        hotfixes = [dict(row) for row in db.execute(
            "SELECT hotfix_id,target,sha256 FROM patch_hotfix "
            "WHERE channel='internal' AND status='active' ORDER BY hotfix_id"
        )]
        epoch = db.execute("SELECT epoch FROM patch_epoch WHERE id=1").fetchone()[0]
    return {"project": PROJECT, **meta, "hotfix_epoch": epoch,
            "release": None if release is None else {**dict(release), "artifacts": artifacts},
            "hotfixes": hotfixes}


def comparable(state):
    return {key: value for key, value in state.items() if key != "revision"}


def require_same_patch(actual, approved):
    if comparable(actual) != comparable(approved) or actual["hotfixes"]:
        raise ValueError("Active patch, hotfix or deployment changed. Recheck packaged content before admission.")


def fresh(snapshot):
    return (snapshot["action"] == "none" and snapshot["required_patch_seq"] == 0
            and snapshot["artifact"] is None and not snapshot["hotfixes"])


def admit(platform, base_id, expected, actor):
    state = read_state(DATABASE)
    require_same_patch(state, expected)
    sequence = state["release"]["seq"] if state["release"] else 0
    sys.path.insert(0, str(BACKEND))
    sys.dont_write_bytecode = True
    from app.patch_store import PatchStore

    store = PatchStore(DATABASE, firebase_host=FIREBASE)
    before = store.snapshot("internal", platform, base_id, 0)
    backup = None
    if not fresh(before):
        if before["action"] != "store_update" or not sequence:
            raise ValueError("Unexpected update action for the new full-client baseline.")
        with sqlite3.connect(DATABASE.as_uri() + "?mode=ro", uri=True) as db:
            old = db.execute("SELECT includes_seq FROM patch_client_base WHERE channel=? AND platform=? AND base_id=?",
                             ("internal", platform, base_id)).fetchone()
            if old:
                raise ValueError("This ID is already registered at another patch sequence; use a new base ID.")
            backup = BACKUPS / datetime.now(timezone.utc).strftime("client-base-%Y%m%dT%H%M%S%fZ")
            backup.mkdir(mode=0o700)
            with sqlite3.connect(backup / "catalogue.before.sqlite3") as copy:
                db.backup(copy)
        require_same_patch(read_state(DATABASE), expected)
        store.register_client_base("internal", platform, base_id, sequence, actor)
    after = store.snapshot("internal", platform, base_id, 0)
    require_same_patch(read_state(DATABASE), expected)
    if not fresh(after):
        raise ValueError("The fresh-client patch response is not ready.")
    return {"before": before, "after": after, "backup": str(backup) if backup else None}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("inspect")
    add = commands.add_parser("register")
    add.add_argument("--platform", choices=("ios", "android"), required=True)
    add.add_argument("--base-id", required=True)
    add.add_argument("--verified-state", type=Path, required=True,
                     help="inspect JSON for the patch already compared with this signed package")
    add.add_argument("--actor", required=True)
    args = parser.parse_args()
    test_project()
    if args.command == "inspect":
        result = read_state(DATABASE)
    else:
        if not re.fullmatch(r"glory-" + args.platform + r"-[a-z0-9-]{5,70}", args.base_id):
            parser.error("Use this platform's independent glory-<platform>-... base ID.")
        result = admit(args.platform, args.base_id, json.loads(args.verified_state.read_text()), args.actor)
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
