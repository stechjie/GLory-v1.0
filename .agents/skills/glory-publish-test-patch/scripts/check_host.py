#!/usr/bin/env python3
"""Read-only preflight for the GLory macOS release host."""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
from urllib.error import HTTPError
from urllib.request import urlopen

ROOT = Path("/Volumes/repository/github/GLory")
TEST_PROJECT = "project-60c72d94-b558-4e4f-992"


def drive_web():
    # Probe the hostname used by sync_res.sh without sending credentials.
    try:
        with urlopen("https://drive.google.com/", timeout=12) as response:
            return response.status == 200, f"HTTP {response.status}"
    except HTTPError as error:
        return error.code in (401, 403), f"HTTP {error.code}"
    except OSError as error:
        return False, str(error)


def run(command, timeout):
    try:
        result = subprocess.run(command, cwd=ROOT, text=True, capture_output=True, timeout=timeout)
        return result.returncode == 0, (result.stdout if result.returncode == 0 else result.stderr or result.stdout).strip()
    except (OSError, subprocess.TimeoutExpired) as error:
        return False, f"{type(error).__name__}: {command[0]}"


def test_ssh():
    ok, output = run(
        ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "nins17121@34.124.141.90",
         'curl -fsS --max-time 5 -H "Metadata-Flavor: Google" '
         'http://metadata.google.internal/computeMetadata/v1/project/project-id'],
        timeout=18,
    )
    return ok and output == TEST_PROJECT, output


def android_keystore():
    # Use the same credential lookup as the APK entrypoint.
    from glory_aab_build import signing_password
    try:
        password = signing_password()
    except (OSError, subprocess.TimeoutExpired):
        return False, "Android Release 签名密码查询未能运行"
    if not password:
        return False, "Android Release 签名密码无法从本机钥匙串或批准的环境变量读取"
    java_home = Path(os.getenv("JAVA_HOME") or "/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home")
    keytool = java_home / "bin/keytool"
    keystore = ROOT / "build/aab/.signing/glory-release.keystore"
    if not keytool.is_file() or not keystore.is_file():
        return False, "Android keytool 或 Release keystore 路径不可用"
    try:
        status = subprocess.run(
            [str(keytool), "-list", "-keystore", str(keystore), "-storepass:env", "GLORY_KEYSTORE_PASSWORD"],
            env=dict(os.environ, GLORY_KEYSTORE_PASSWORD=password),
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=15,
        )
    except (OSError, subprocess.TimeoutExpired):
        return False, "Android Release keystore 检查未能运行"
    return status.returncode == 0, "Android Release keystore 已验证可打开" if status.returncode == 0 else "Android Release keystore 无法用现有凭据打开"


def main():
    cwd = ROOT / "GLory-v1.0"
    if platform.system() != "Darwin" or not (cwd / "project.godot").is_file():
        print(json.dumps({"ok": False, "reason": "需要连接原 Mac 的 Glory 本地工作区"}, ensure_ascii=False))
        return 1

    sys.dont_write_bytecode = True
    sys.path.insert(0, str(ROOT / "tools"))
    checks = {
        "drive_web_transport": (drive_web, ()),
        "test_ssh": (test_ssh, ()),
        "ios_signing_preflight": (run, (["./tools/build_ipa.sh", "--check", "--method", "app-store", "--server-environment", "test"], 180)),
        "android_release_keystore": (android_keystore, ()),
        "android_build_preflight": (run, (["./tools/build_apk.sh", "--check", "--server-environment", "test"], 180)),
    }
    with ThreadPoolExecutor(max_workers=len(checks)) as executor:
        pending = {name: executor.submit(check, *args) for name, (check, args) in checks.items()}
        results = {}
        for name, future in pending.items():
            ok, detail = future.result()
            results[name] = {"ok": ok, "detail": detail}
    ok = all(result["ok"] for result in results.values())
    print(json.dumps({"ok": ok, "checks": results}, ensure_ascii=False, indent=2))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
