#!/usr/bin/env python3
"""Collect local GLory release readiness without exposing credentials or device IDs."""

import argparse
from datetime import datetime, timezone
from hashlib import sha256
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile


WORKSPACE = Path("/Volumes/repository/github/GLory")
XCODE = Path("/Volumes/repository/Xcode/Xcode.app/Contents/Developer")
TEAM = "D5ANXXK2R2"
BUNDLE = "com.superforge.glory"
SIWA_KEY_ID = "G5C5A5WQ7B"
SIWA_PUBLIC_KEY_SHA256 = "0f2a9be98585a7ee07e024a4997b24224984839b1048abd8579b5f9ae851dd04"


def command(args, *, env=None, cwd=None, timeout=15):
    try:
        return subprocess.run(
            args, cwd=cwd, env=env, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None


def ok(result):
    return result is not None and result.returncode == 0


def check_siwa_key(path):
    """Check the local production key without emitting key material or contacting Apple."""
    status = {"directory_private": False, "file_private": False, "spki_matches": False}
    try:
        directory = path.parent.lstat()
        status["directory_private"] = (
            stat.S_ISDIR(directory.st_mode) and stat.S_IMODE(directory.st_mode) == 0o700
            and directory.st_uid == os.getuid()
        )
        file = path.lstat()
        status["file_private"] = (
            stat.S_ISREG(file.st_mode) and stat.S_IMODE(file.st_mode) == 0o600
            and file.st_uid == os.getuid()
        )
    except OSError:
        return status
    if status["directory_private"] and status["file_private"]:
        result = command(["openssl", "pkey", "-in", str(path), "-passin", "pass:", "-pubout", "-outform", "DER"])
        status["spki_matches"] = ok(result) and sha256(result.stdout).hexdigest() == SIWA_PUBLIC_KEY_SHA256
    return status


def profile_check(path, ad_hoc):
    result = command(["security", "cms", "-D", "-i", str(path)])
    if not ok(result):
        return {"matches": False}
    try:
        profile = plistlib.loads(result.stdout)
        entitlements = profile["Entitlements"]
        expires = profile["ExpirationDate"].replace(tzinfo=timezone.utc)
        matches = (
            TEAM in profile["TeamIdentifier"]
            and entitlements.get("application-identifier") == f"{TEAM}.{BUNDLE}"
            and "Default" in entitlements.get("com.apple.developer.applesignin", [])
            and expires > datetime.now(timezone.utc)
            and bool(profile.get("ProvisionedDevices")) == ad_hoc
            and not profile.get("ProvisionsAllDevices")
            and not entitlements.get("get-task-allow")
        )
        return {"matches": matches, "expires": expires.date().isoformat()}
    except (ValueError, KeyError, AttributeError, TypeError):
        return {"matches": False}


def check_auth_index(path):
    try:
        contents = path.read_text(encoding="utf-8-sig")
    except (OSError, UnicodeError):
        return {"readable": False}
    headings = "\n".join(re.findall(r"(?m)^#{1,6}\s+(.+)$", contents)).lower()
    patterns = {
        "gcp_production": r"正式服.*google cloud",
        "app_store_connect": r"app store connect",
        "apple_sandbox": r"苹果沙盒|apple sandbox",
        "apple_signin_revocation": r"正式服.*sign in with apple.*撤销",
        "play_console": r"google play console",
        "production_supabase": r"正式服.*supabase",
        "resource_drive": r"google drive|云端硬盘",
        "android_unlock": r"android.*密码|android.*pin",
        "iphone_unlock": r"iphone.*密码|iphone.*pin",
    }
    return {
        "readable": True,
        "section_labels_found": {name: bool(re.search(p, headings)) for name, p in patterns.items()},
    }


def apple_devices(env):
    with tempfile.TemporaryDirectory(prefix="glory-review-devices-") as directory:
        output = Path(directory) / "devices.json"
        result = command(
            ["xcrun", "devicectl", "list", "devices", "--json-output", str(output)], env=env
        )
        if not ok(result) or not output.is_file():
            return {"observed": False}
        try:
            rows = json.loads(output.read_text()).get("result", {}).get("devices", [])
        except (OSError, ValueError):
            return {"observed": False}
    physical = [
        row for row in rows
        if row.get("hardwareProperties", {}).get("reality") == "physical"
        and row.get("hardwareProperties", {}).get("platform") == "iOS"
        and row.get("hardwareProperties", {}).get("productType", "").startswith("iPhone")
    ]
    return {
        "observed": True,
        "paired_and_connected": sum(
            row.get("connectionProperties", {}).get("pairingState") == "paired"
            and row.get("connectionProperties", {}).get("tunnelState") == "connected"
            for row in physical
        ),
    }


def android_devices():
    result = command(["adb", "devices", "-l"])
    if not ok(result):
        return {"observed": False}
    rows = [line.split() for line in result.stdout.decode(errors="replace").splitlines()[1:]]
    states = [row[1] for row in rows if len(row) >= 2]
    return {
        "observed": True,
        "ready": states.count("device"),
        "ready_usb": sum(
            len(row) >= 2 and row[1] == "device" and any(field.startswith("usb:") for field in row[2:])
            for row in rows
        ),
        "unauthorized": states.count("unauthorized"),
        "offline": states.count("offline"),
    }


def check_builders(workspace, xcode, env):
    commands = {
        "ios": [
            str(workspace / "tools/build_ipa.sh"), "--check", "--method", "app-store",
            "--server-environment", "prod", "--developer-dir", str(xcode),
        ],
        "aab": [
            str(workspace / "tools/build_aab.sh"), "--check", "--server-environment", "prod",
        ],
    }
    return {name: ok(command(args, cwd=workspace, env=env, timeout=55)) for name, args in commands.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workspace", type=Path, default=WORKSPACE)
    parser.add_argument("--developer-dir", type=Path, default=XCODE)
    parser.add_argument("--builders", action="store_true", help="Also run the repository's read-only build checks")
    args = parser.parse_args()
    workspace = args.workspace.expanduser().resolve()
    repo = workspace / "GLory-v1.0"
    local_env = dict(os.environ, GLORY_WORKSPACE=str(workspace), DEVELOPER_DIR=str(args.developer_dir))
    if not (repo / "AGENTS.md").is_file():
        parser.error("expected the outer GLory workspace containing GLory-v1.0/AGENTS.md")

    profile_root = workspace / "ios-signing-20260913/ios_distribution/20261114-apple-signin"
    identity_store = Path.home() / f"Library/Keychains/glory-ios-{TEAM}.keychain-db"
    support = Path.home() / "Library/Application Support"
    apple_secret_ref = support / "Glory-iOS/signing/keychain-password"
    play_credential = os.environ.get("GLORY_PLAY_CREDENTIALS")
    play_identity = (
        Path(play_credential).expanduser() if play_credential
        else support / "Glory-Android/play-service-account.json"
    )
    android_secret_entry = command([
        "security", "find-generic-password", "-a", "GLory", "-s", "com.glory.android.release",
    ])
    sdk = command(["xcrun", "--sdk", "iphoneos", "--show-sdk-version"], env=local_env)
    sdk_version = sdk.stdout.decode(errors="replace").strip() if ok(sdk) else ""
    local_status = command(["git", "-C", str(repo), "status", "--porcelain", "-uno"])
    result = {
        "mac_host": sys.platform == "darwin",
        "tracked_workspace_changes": bool(local_status.stdout) if ok(local_status) else None,
        "credential_index": check_auth_index(workspace / "auth.md"),
        "desktop_apps": {
            "chrome_present": Path("/Applications/Google Chrome.app").is_dir(),
            "transporter_present": Path("/Applications/Transporter.app").is_dir(),
        },
        "tools_on_path": {name: shutil.which(name) is not None for name in ("git", "adb", "ffmpeg", "gcloud")},
        "ios": {
            "sdk": sdk_version if re.fullmatch(r"\d+(?:\.\d+)+", sdk_version) else None,
            "app_store_profile": profile_check(profile_root / "Glory_AppStore_2026.mobileprovision", False),
            "ad_hoc_profile": profile_check(profile_root / "Glory_AdHoc_2026.mobileprovision", True),
            "signing_keychain_present": identity_store.is_file(),
            "keychain_password_file_present": apple_secret_ref.is_file(),
            "asc_team_api_config_present": (support / "Glory-iOS/testflight/api.json").is_file(),
            "apple_signin_revocation_key": check_siwa_key(
                support / "Glory-iOS/signin-with-apple/production" / f"AuthKey_{SIWA_KEY_ID}.p8"
            ),
            "device_inventory": apple_devices(local_env),
        },
        "android": {
            "upload_keystore_present": (workspace / "build/aab/.signing/glory-release.keystore").is_file(),
            "signing_password_source_present": bool(os.environ.get("GLORY_KEYSTORE_PASSWORD")) or ok(android_secret_entry),
            "bundletool_present": any((workspace / "build/aab/tools").glob("bundletool-all-*.jar")),
            "play_api_identity_present": play_identity.is_file(),
            "device_inventory": android_devices(),
        },
        "next_live_checks": [
            "Chrome App Store Connect and Play Console roles, agreements and account verification",
            "GCP production SSH, sudo and checksum transfer",
            "Git upstream and canonical Drive read access",
            "Actual signer usability, iPhone Use/TestFlight, Android in-app reachability",
            "Sandbox payment owner prompt or upfront acceptance arrangement",
        ],
    }
    if args.builders:
        result["repo_builder_check"] = check_builders(workspace, args.developer_dir, local_env)
    print(json.dumps(result, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
