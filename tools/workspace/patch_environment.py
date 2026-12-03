#!/usr/bin/env python3
"""Fail-closed GLory release target selection and compiled overlay verification."""
from __future__ import annotations

import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import uuid
import zipfile

ACCOUNT = "scripts/account/AccountConfig.gd"
NETWORK = "scripts/multiplayer/NetworkConfig.gd"
CERT = "scripts/multiplayer/NetTLSCert.gd"
TARGETS = {
    "internal": ("test", "https://test-api.gogoglory.com", "test-battle.gogoglory.com",
                 "f773c1a5e917e3fe7c0c938ee19ed2ecfc0b16ed3ecf8fb8f3fa6987a49c250d"),
    "production": ("prod", "https://api.gogoglory.com", "battle.gogoglory.com",
                   "deb19b3e25862e2008e1e7c00211c41b39f92a5bcf428f990230cb260eca5354"),
}


def expected_target(boot):
    target = TARGETS.get(boot.get("channel"))
    if not target or boot.get("backend_url") != target[1]:
        raise ValueError("GLory patch channel/backend mismatch; refusing cross-environment export")
    if boot.get("firebase_host") != "glory-patches.web.app":
        raise ValueError("Unexpected GLory patch hosting")
    return target


def configure_stage(stage, boot, base=None):
    # Generic export fixtures have no game configuration; never exempt a GLory stage.
    paths = [stage / name for name in (ACCOUNT, NETWORK, CERT)]
    if not any(p.exists() for p in paths) and not str(boot.get("base_id", "")).startswith("glory-"):
        return None
    if not all(p.is_file() for p in paths):
        raise ValueError("Missing GLory environment configuration")
    env, account, battle, pin = expected_target(boot)
    if base is not None:
        with zipfile.ZipFile(base) as z:
            original = json.loads(z.read("patcher/boot.json"))
        for key in ("channel", "backend_url", "base_id", "platform", "firebase_host"):
            if original.get(key) != boot.get(key):
                raise ValueError("Staged patch environment/identity differs from immutable base")
    from glory_build import configure_server_environment, pem_sha256
    if env == "test" and pem_sha256(paths[2].read_bytes()) != pin:
        # Restore ONLY an explicitly verified test certificate from the same base.
        if base is None:
            raise ValueError("Test certificate missing; supply a verified test stage")
        candidates = [base.parent / name / CERT for name in ("patch-stage", "source-snapshot")]
        source = next((p for p in candidates if p.is_file() and pem_sha256(p.read_bytes()) == pin), None)
        if source is None:
            raise ValueError("No verified test DTLS certificate retained with this base")
        shutil.copy2(source, paths[2])
    actual = configure_server_environment(stage, env)
    if (actual["backend_url"], actual["battle_host"], actual["dtls_cert_sha256"]) != (account, battle, pin):
        raise ValueError("Stage environment configuration failed")
    return actual


PROBE = r'''extends SceneTree
func _initialize():
 call_deferred("verify")
func verify():
 var args = OS.get_cmdline_user_args()
 if args.size() < 1 or args.size() > 2:
  quit(2)
  return
 for path in args:
  if not ProjectSettings.load_resource_pack(path):
   quit(2)
   return
 var account = load("res://scripts/account/AccountConfig.gd")
 var network = load("res://scripts/multiplayer/NetworkConfig.gd")
 var cert = load("res://scripts/multiplayer/NetTLSCert.gd")
 if not account or not network or not cert:
  quit(3)
  return
 var raw = Marshalls.base64_to_raw(cert.PEM.replace("-----BEGIN CERTIFICATE-----", "").replace("-----END CERTIFICATE-----", "").replace("\n", "").strip_edges())
 var ctx = HashingContext.new()
 ctx.start(HashingContext.HASH_SHA256)
 ctx.update(raw)
 var pin = ctx.finish().hex_encode()
 print("ENVIRONMENT_PROBE ", JSON.stringify({"account":account.backend_url(),"battle":network.server_host(),"port":network.SERVER_PORT,"protocol":network.NETWORK_PROTOCOL_VERSION,"pin":pin}))
 quit()
'''


def digest(path):
    h = hashlib.sha256()
    with Path(path).open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def verify_overlay(engine, base, patch=None):
    base = Path(base).resolve()
    patch = Path(patch).resolve() if patch is not None else None
    with zipfile.ZipFile(base) as z:
        boot = json.loads(z.read("patcher/boot.json"))
    env, account, battle, pin = expected_target(boot)
    # No game scene, no autoload, no network requests or credentials. A unique
    # project name prevents reading the player's local_test_override.cfg.
    with tempfile.TemporaryDirectory(prefix="glory-environment-") as folder:
        root = Path(folder)
        (root / "project.godot").write_text('config_version=5\n[application]\nconfig/name="GLory isolated environment ' + uuid.uuid4().hex + '"\n[rendering]\nrenderer/rendering_method="gl_compatibility"\n')
        (root / "probe.gd").write_text(PROBE)
        args = [str(Path(engine).resolve()), "--headless", "--path", str(root),
                "--script", str(root / "probe.gd"), "--", str(base)]
        if patch is not None:
            args.append(str(patch))
        result = subprocess.run(args, capture_output=True, text=True, timeout=45)
    lines = [line.removeprefix("ENVIRONMENT_PROBE ") for line in result.stdout.splitlines()
             if line.startswith("ENVIRONMENT_PROBE ")]
    if result.returncode or len(lines) != 1 or "SCRIPT ERROR" in result.stderr:
        raise ValueError("Compiled environment probe failed: " + (result.stdout + result.stderr)[-1800:])
    actual = json.loads(lines[0])
    if (actual.get("account"), actual.get("battle"), actual.get("pin"), actual.get("port")) != (account, battle, pin, 8080):
        raise ValueError("Compiled patch connects to wrong environment: " + json.dumps(actual))
    if not isinstance(actual.get("protocol"), int) or actual["protocol"] <= 0:
        raise ValueError("Invalid compiled network protocol")
    return {"environment": env, "platform": boot["platform"], "base_id": boot["base_id"],
            "base_sha256": digest(base), "patch_sha256": digest(patch) if patch else None,
            "runtime": actual}


if __name__ == "__main__":
    import argparse
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--engine", type=Path, required=True)
    p.add_argument("--base", type=Path, required=True)
    p.add_argument("--patch", type=Path)
    args = p.parse_args()
    print(json.dumps(verify_overlay(args.engine, args.base, args.patch), indent=2))
