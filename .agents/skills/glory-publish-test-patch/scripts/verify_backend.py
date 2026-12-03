#!/usr/bin/env python3
"""Create a GLory account-runtime hash inventory or verify it on the test VM."""

import argparse
import asyncio
from hashlib import sha256
import json
import logging
import os
from pathlib import Path
import subprocess
import sys
from urllib.parse import unquote, urlsplit
from urllib.request import Request, urlopen

PROJECT = "project-60c72d94-b558-4e4f-992"
SUPABASE = "tzkysvnpjmgzfbvazugi"
WORK = Path("/opt/glory/repo")


def run(*args):
    return subprocess.check_output(args, text=True, timeout=12).strip()


def inventory(source):
    tracked = run("git", "-C", str(source), "ls-files", "backend/app", "backend/admin_web",
                  "backend/requirements.txt", "deploy/glory-backend.service").splitlines()
    # Keep this runtime list aligned with deploy/update.sh.
    data = ("avatars.json", "blocked_words.txt", "shop.json", "seven_day_login.json",
            "pets/pets.json", "balance/final_status.json", "iap_products.json")
    names = tracked + ["data/" + path for path in data if (source / "data" / path).is_file()]
    if "backend/app/main.py" not in names or "backend/requirements.txt" not in names:
        raise ValueError("Missing backend inputs in the checked-out source.")
    return {"commit": run("git", "-C", str(source), "rev-parse", "HEAD"),
            "files": {name: sha256((source / name).read_bytes()).hexdigest() for name in names}}


async def check_schema(settings):
    from app import db, schema_check
    await db.connect(settings.database_url)
    try:
        return await schema_check.verify()
    finally:
        await db.disconnect()


def check(expected):
    project = run("curl", "-fsS", "--max-time", "5", "-H", "Metadata-Flavor: Google",
                  "http://metadata.google.internal/computeMetadata/v1/project/project-id")
    if project != PROJECT:
        raise ValueError("Account verification must target the GLory test VM.")
    pid = run("systemctl", "show", "glory-backend", "-p", "MainPID", "--value")
    runtime = Path("/proc") / pid
    if (runtime / "cwd").resolve() != WORK / "backend":
        raise ValueError("Backend process does not run from the expected tested checkout.")
    mismatches = []
    for name, digest in expected["files"].items():
        rel = Path(name)
        if rel.is_absolute() or ".." in rel.parts:
            raise ValueError("Invalid input inventory path.")
        path = WORK / rel
        if not path.is_file() or sha256(path.read_bytes()).hexdigest() != digest:
            mismatches.append(name)
    print(json.dumps({"commit": expected["commit"], "matched_files": len(expected["files"]) - len(mismatches),
                      "mismatches": mismatches}, ensure_ascii=False))
    if mismatches:
        raise ValueError("Live account runtime needs updating before verification.")
    for item in (runtime / "environ").read_bytes().split(b"\0"):
        if item.startswith(b"GLORY_") and b"=" in item:
            key, value = item.decode().split("=", 1)
            os.environ[key] = value
    logging.disable(logging.CRITICAL)
    sys.path.insert(0, str(WORK / "backend"))
    sys.dont_write_bytecode = True
    from app.config import get_settings
    settings = get_settings()
    url = f"https://{SUPABASE}.supabase.co"
    dsn = urlsplit(settings.database_url)
    if settings.supabase_url.rstrip("/") != url or SUPABASE not in ((dsn.hostname or "") + " " + unquote(dsn.username or "")):
        raise ValueError("Backend is not configured for the expected test Supabase project.")
    schema = asyncio.run(check_schema(settings))
    client_key = getattr(settings, "supabase_publishable_key", None) or getattr(settings, "supabase_anon_key", None)
    if not client_key:
        raise ValueError("Backend has no Supabase client key for provider verification.")
    with urlopen(Request(url + "/auth/v1/settings", headers={"apikey": client_key}), timeout=10) as response:
        apple = bool(json.load(response).get("external", {}).get("apple"))
    health = json.loads(run("curl", "-fsS", "--max-time", "10", "https://test-api.gogoglory.com/health"))
    print(json.dumps({"database": SUPABASE, "schema_errors": schema, "apple_provider": apple,
                      "health": health.get("status")}, ensure_ascii=False))
    if schema or health.get("status") != "ok":
        raise ValueError("Backend schema or public health verification failed.")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    mode = p.add_mutually_exclusive_group(required=True)
    mode.add_argument("--source", type=Path, help="Generate inventory from the pinned release source.")
    mode.add_argument("--verify", type=Path, help="Verify the inventory using the running test process.")
    args = p.parse_args()
    if args.source:
        print(json.dumps(inventory(args.source.resolve()), ensure_ascii=False, indent=2))
    else:
        try:
            check(json.loads(args.verify.read_text()))
        except (ValueError, OSError, subprocess.SubprocessError):
            # Provider and DB exceptions can include sensitive connection details.
            raise SystemExit("Backend verification failed; see preceding safe check output.") from None
        except Exception as error:
            raise SystemExit("Backend verification error type: " + type(error).__name__) from None


if __name__ == "__main__":
    main()
