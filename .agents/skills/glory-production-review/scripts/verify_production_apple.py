"""Read-only Apple application credential check. Run on glory-prod-1 with the backend venv."""
import hashlib
import json
import logging
import os
from pathlib import Path
import pwd
import stat
import subprocess
import sys
from datetime import datetime, timezone
from urllib.parse import urlsplit
from urllib.request import ProxyHandler, Request, build_opener


PROJECT = "project-60d2cb8c-3b40-4f95-a67"
INSTANCE = "glory-prod-1"
ZONE = "asia-southeast1-a"
APP = "com.superforge.glory"
TEAM = "D5ANXXK2R2"
KEY_ID = "G5C5A5WQ7B"
KEY = Path("/opt/glory/apple_signin_key.p8")
SPKI = "0f2a9be98585a7ee07e024a4997b24224984839b1048abd8579b5f9ae851dd04"
APPLE = "https://appleid.apple.com"


def require(ok):
    if not ok:
        raise ValueError("check failed")


def metadata(field):
    url = "http://169.254.169.254/computeMetadata/v1/" + field
    request = Request(url, headers={"Metadata-Flavor": "Google"})
    with build_opener(ProxyHandler({})).open(request, timeout=5) as response:
        require(response.headers.get("Metadata-Flavor") == "Google")
        return response.read(1024).decode().strip()


def main_pid(service):
    value = subprocess.check_output(
        ["/usr/bin/systemctl", "show", service, "--property=MainPID", "--value"],
        text=True, stderr=subprocess.DEVNULL, timeout=5,
    ).strip()
    require(value.isdecimal() and int(value) > 0)
    return int(value)


def use_backend_identity(pid):
    proc = Path("/proc") / str(pid)
    cwd = (proc / "cwd").resolve(strict=True)
    require(cwd == Path("/opt/glory/repo/backend").resolve(strict=True))
    require((proc / "exe").samefile(sys.executable))
    status = dict(line.split(":", 1) for line in (proc / "status").read_text().splitlines())
    account = pwd.getpwnam("glory")
    import grp
    group = grp.getgrnam("glory")
    require(int(status["Uid"].split()[1]) == account.pw_uid and account.pw_uid != 0)
    require(int(status["Gid"].split()[1]) == group.gr_gid and group.gr_gid != 0)
    settings = {}
    for row in (proc / "environ").read_bytes().split(b"\0"):
        if row.startswith(b"GLORY_"):
            key, value = row.split(b"=", 1)
            settings[os.fsdecode(key)] = os.fsdecode(value)
    os.setgroups([int(item) for item in status["Groups"].split()])
    os.setgid(group.gr_gid)
    os.setuid(account.pw_uid)
    os.environ.clear()
    os.environ.update(PATH="/usr/bin:/bin", HOME=account.pw_dir, **settings)
    os.chdir(cwd)
    sys.path.insert(0, str(cwd))
    return group.gr_gid


def check_apple(http, client, secret, report):
    response = http.post(APPLE + "/auth/token", data={
        "client_id": client, "client_secret": secret,
        "grant_type": "client_credentials", "scope": "user.migration",
    })
    report["apple_http"] = response.status_code
    require(response.status_code == 200)
    body = response.json()
    require(isinstance(body.get("access_token"), str) and bool(body["access_token"].strip()))
    require(str(body.get("token_type", "")).lower() == "bearer")
    require(type(body.get("expires_in")) is int and body["expires_in"] > 0)
    report["apple_client_authenticated"] = True


def verify(report):
    report["stage"] = "production_host"
    require(sys.platform == "linux" and os.geteuid() == 0)
    require(Path(sys.prefix) == Path("/opt/glory/venv"))
    require(metadata("project/project-id") == PROJECT and metadata("instance/name") == INSTANCE)
    require(metadata("instance/zone").split("/")[-1] == ZONE)
    report.update(project=PROJECT, instance=INSTANCE)

    report["stage"] = "backend_identity"
    backend = main_pid("glory-backend")
    battle = main_pid("glory-server")
    gid = use_backend_identity(backend)

    report["stage"] = "backend_configuration"
    from app.config import get_settings
    from app.apple_signin import _client_secret
    from cryptography.hazmat.primitives import serialization
    import httpx
    import jwt

    settings = get_settings()
    require(settings.environment == "prod")
    require(urlsplit(settings.supabase_url).hostname == "jiqctertgtxoabvyhbid.supabase.co")
    require((settings.apple_signin_team_id, settings.apple_signin_key_id,
             settings.apple_bundle_id, settings.apple_signin_key_file) == (TEAM, KEY_ID, APP, str(KEY)))
    require(os.environ.get("GLORY_APPLE_SIGNIN_TEAM_ID") == TEAM and
            os.environ.get("GLORY_APPLE_SIGNIN_KEY_ID") == KEY_ID and
            os.environ.get("GLORY_APPLE_SIGNIN_KEY_FILE") == str(KEY))

    report["stage"] = "key_permissions_and_fingerprint"
    info = KEY.lstat()
    require(stat.S_ISREG(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o440)
    require(info.st_uid == 0 and info.st_gid == gid)
    public = serialization.load_pem_private_key(KEY.read_bytes(), password=None).public_key()
    public_der = public.public_bytes(serialization.Encoding.DER, serialization.PublicFormat.SubjectPublicKeyInfo)
    require(hashlib.sha256(public_der).hexdigest() == SPKI)
    report.update(key_id=KEY_ID, key_mode="0440", spki_sha256=SPKI)

    report["stage"] = "backend_client_secret"
    client, secret = _client_secret()
    claims = jwt.decode(secret, public, algorithms=["ES256"], audience=APPLE, issuer=TEAM,
                        options={"require": ["iss", "aud", "sub", "iat", "exp"]})
    require(claims["sub"] == client == APP and jwt.get_unverified_header(secret)["kid"] == KEY_ID)
    require(0 < claims["exp"] - claims["iat"] <= 300)
    report.update(bundle=APP, team_id=TEAM, local_es256_verified=True)

    with httpx.Client(timeout=15, trust_env=False, follow_redirects=False) as http:
        report["stage"] = "apple_application_authentication"
        check_apple(http, client, secret, report)
        del secret
        for stage, url in (("loopback_health", "http://127.0.0.1:8099/health"),
                           ("public_health", "https://api.gogoglory.com/health")):
            report["stage"] = stage
            response = http.get(url)
            require(response.status_code == 200)
            data = response.json()
            require(data["status"] == "ok" and data["environment"] == "prod" and data["configured"] is True)
            report[stage] = "ok"

    report["stage"] = "same_processes"
    require(main_pid("glory-backend") == backend and main_pid("glory-server") == battle)
    report.update(ok=True, stage="complete", account_pid=backend, battle_pid=battle)


if __name__ == "__main__":
    logging.disable(logging.CRITICAL)
    result = {"ok": False}
    try:
        verify(result)
    except Exception:
        # The stage and Apple's numeric status are safe to retain even for malformed replies.
        pass
    result["checked_utc"] = datetime.now(timezone.utc).isoformat()
    print(json.dumps(result))
    sys.exit(0 if result["ok"] else 1)
