#!/usr/bin/env python3
"""Resolve a distribution-observed GLory client version to its local patch baseline."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import zipfile

sys.dont_write_bytecode = True
from glory_build import PROD_DTLS_SHA256, TEST_DTLS_SHA256, digest

ROOT = Path(__file__).resolve().parents[3]
TARGETS = {
    "test": ("test", "internal", "https://test-api.gogoglory.com", "test-battle.gogoglory.com", TEST_DTLS_SHA256),
    "production": ("prod", "production", "https://api.gogoglory.com", "battle.gogoglory.com", PROD_DTLS_SHA256),
}
PACKAGES = {"ios": "com.superforge.glory", "android": "com.glory.game.google"}


def read(path):
    return json.loads(path.read_text(encoding="utf-8"))


def optional(path):
    return read(path) if path.is_file() else {}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def archive_candidates(root, args, kind):
    for path in sorted(root.glob(f"*/{kind}*-result.json")):
        folder = path.parent
        if folder.name.startswith("."):
            continue
        receipt = read(path)
        target = receipt.get("server_target") or {}
        if target.get("environment") != TARGETS[args.environment][0]:
            continue
        if receipt.get("signed") is not True or (kind == "ipa" and receipt.get("method") != "app-store"):
            continue
        lock = optional(folder / "baseline-lock.json")
        version = receipt.get("version_name") or receipt.get("version") or lock.get("version_name")
        build = receipt.get("version_code") or receipt.get("build_number") or lock.get("version_code")
        if not (version and build):
            # Earlier APK receipts only recorded native version in the verification report.
            report = optional(folder / "release-verification.json")
            match = re.fullmatch(r"(\S+) \((\d+)\)", str(report.get("version", "")))
            if match:
                version, build = match.groups()
            elif receipt.get("logs"):
                log = Path(receipt["logs"]) / "apk-badging.txt"
                if log.is_file():
                    match = re.search(r"versionCode='(\d+)' versionName='([^']+)'", log.read_text())
                    if match:
                        build, version = match.groups()
        if (str(version), str(build)) != (args.version, str(args.build)):
            continue
        expected_hash = receipt.get(kind + "_sha256") or receipt.get("sha256")
        if args.package_sha256 and expected_hash != args.package_sha256:
            continue
        if args.base_id and folder.name != args.base_id:
            continue
        yield folder, receipt, lock


def verify_apk_version(package, version, build):
    aapt = shutil.which("aapt2")
    if not aapt:
        for sdk in (os.environ.get("ANDROID_HOME"), os.environ.get("ANDROID_SDK_ROOT"),
                    Path.home() / "Library/Android/sdk", "/opt/homebrew/share/android-commandlinetools"):
            if sdk:
                binaries = sorted(Path(sdk).glob("build-tools/*/aapt2"))
                if binaries:
                    aapt = str(binaries[-1])
                    break
    require(aapt, "Set ANDROID_HOME to an SDK containing aapt2 to verify the signed APK version.")
    metadata = subprocess.check_output([aapt, "dump", "badging", str(package)], text=True)
    expected = f"package: name='{PACKAGES['android']}' versionCode='{build}' versionName='{version}'"
    require(metadata.splitlines()[0].startswith(expected), "Signed APK version or package differs from distribution.")


def verify_locked_file(path, folder, lock, legacy_key=None):
    hashes = lock.get("files_sha256") or lock.get("retained_files") or {}
    entry = hashes.get(str(path.relative_to(folder)))
    expected = entry.get("sha256") if isinstance(entry, dict) else entry
    if legacy_key and not expected:
        expected = lock.get(legacy_key)
    if expected:
        require(digest(path) == expected, f"Locked checksum mismatch: {path.name}")


def resolve(args):
    root = args.workspace.resolve() / "build/patch-baselines"
    env, channel, api, battle, pin = TARGETS[args.environment]
    kind = "ipa" if args.platform == "ios" else "apk" if env == "test" else "aab"
    matches = list(archive_candidates(root, args, kind))
    require(matches, "No matching signed build receipt. Recover the exact archive or verify the distribution version.")
    require(len(matches) == 1, "Multiple archives match. Supply the observed --package-sha256 or installed --base-id.")
    folder, receipt, lock = matches[0]
    verify_locked_file(folder / "patch-config.json", folder, lock, "patch_config_sha256")
    verify_locked_file(folder / "base.export.json", folder, lock, "manifest_sha256")
    config = read(folder / "patch-config.json")
    manifest = read(folder / "base.export.json")
    base = folder / "base.zip"
    with zipfile.ZipFile(base) as bundle:
        boot = json.loads(bundle.read("patcher/boot.json"))
        info = json.loads(bundle.read("build_info.json"))
    expected = dict(base_id=folder.name, channel=channel, backend_url=api, firebase_host="glory-patches.web.app")
    for key, value in expected.items():
        require(config.get(key) == boot.get(key) == value, f"Config/packaged boot mismatch: {key}")
    patch = receipt["patch_base"]
    require(manifest["platform"] == boot["platform"] == args.platform and
            manifest["base_id"] == patch["base_id"] == folder.name, "Baseline platform or ID mismatch.")
    require(receipt["signed"] is True and patch["debug"] is False and manifest["debug"] is False,
            "Expected signed release payload.")
    require(info["package_id"] == receipt["package_id"] == PACKAGES[args.platform] and
            info["build_id"] == receipt["build_id"] and info["git_commit"] == receipt["git_commit"],
            "Packaged application identity mismatch.")
    target = dict(environment=env, backend_url=api, battle_host=battle, dtls_cert_sha256=pin)
    for key, value in target.items():
        require(receipt["server_target"].get(key) == info["server_target"].get(key) == value,
                f"Signed build target mismatch: {key}")
    base_hash = digest(base)
    require(base_hash == manifest["sha256"] == patch["sha256"], "Baseline checksum mismatch.")
    require((lock.get("base_sha256") or lock.get("baseline_sha256") or base_hash) == base_hash,
            "Baseline archive differs from its lock.")
    payload = patch.get("payload_verification") or lock.get("payload_verification") or {}
    require(payload.get("payload_matches_baseline") is True, "Recover signed-package payload equivalence evidence.")

    package = folder / (lock.get("artifact") or lock.get("application") or lock.get(kind) or receipt[kind])
    package_hash = digest(package)
    require(package_hash == manifest["application_sha256"] == (receipt.get(kind + "_sha256") or receipt["sha256"]),
            "Signed artifact checksum differs from export manifest or build receipt.")
    if kind == "apk":
        verify_apk_version(package, args.version, args.build)
    else:
        version = info.get("version") or info.get("version_name")
        build = info.get("build_number") or info.get("version_code")
        require((version, str(build)) == (args.version, str(args.build)), "Packaged application version mismatch.")
    if kind == "ipa":
        with zipfile.ZipFile(package) as ipa:
            path, = [name for name in ipa.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)]
            plist = plistlib.loads(ipa.read(path))
            require((plist["CFBundleIdentifier"], plist["CFBundleShortVersionString"], str(plist["CFBundleVersion"]))
                    == (PACKAGES["ios"], args.version, str(args.build)) and receipt["method"] == "app-store",
                    "Expected an App Store signed IPA with the observed version.")

    # A legacy global pointer can be used only if it binds this exact directory and lock.
    pointer = None
    if kind == "aab":
        for path in (folder / "patch-pointer.json", root / "current-android-production.json"):
            record = optional(path)
            if record.get("base_id") == folder.name:
                require(Path(record["baseline_directory"]).resolve() == folder and
                        record["lock_sha256"] == digest(folder / "baseline-lock.json"), "Invalid Android pointer.")
                pointer = str(path)
                break
    stage = folder / "patch-stage"
    engine = folder / (lock.get("engine") or "engine/Godot.app/Contents/MacOS/Godot")
    if engine.is_file():
        verify_locked_file(engine, folder, lock, "engine_sha256")
    mode = "android_pointer" if pointer else "clone_stage" if stage.is_dir() and engine.is_file() else "reconstruct_stage"
    return dict(environment=args.environment, platform=args.platform, version=args.version, build=args.build,
                base_id=folder.name, channel=channel, backend_url=api, directory=str(folder),
                base_zip=str(base), base_sha256=base_hash, manifest=str(folder / "base.export.json"),
                config=str(folder / "patch-config.json"), package=str(package), package_sha256=package_hash,
                source_commit=info["git_commit"], asset_inventory_sha256=info.get("asset_inventory_sha256"),
                preset=receipt["export_preset"], export_mode=mode, pointer=pointer,
                engine=str(engine) if engine.is_file() else None, stage=str(stage) if stage.is_dir() else None)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--workspace", type=Path, default=ROOT)
    parser.add_argument("--environment", choices=TARGETS, required=True)
    parser.add_argument("--platform", choices=PACKAGES, required=True)
    parser.add_argument("--version", required=True, help="Marketing version observed on the target distribution.")
    parser.add_argument("--build", type=int, required=True, help="Installable build number or version code.")
    parser.add_argument("--package-sha256", help="Optional independently observed signed package SHA-256.")
    parser.add_argument("--base-id", help="Optional base ID read from the actual installed client.")
    args = parser.parse_args()
    try:
        result = resolve(args)
    except (ValueError, OSError, KeyError, zipfile.BadZipFile, subprocess.CalledProcessError) as exc:
        parser.exit(1, f"Baseline resolution failed: {exc}\n")
    print(json.dumps(result, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
