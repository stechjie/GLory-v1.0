"""Back up, verify, or restore GLory's production Sign in with Apple private key on macOS.

Run with Python 3 and cryptography. The wrapping key lives in the login Keychain.
Only the encrypted envelope is written to the external volume.
"""
import argparse
import hashlib
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
from tempfile import NamedTemporaryFile, TemporaryDirectory

from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM


TEAM, KEY_ID = "D5ANXXK2R2", "G5C5A5WQ7B"
FINGERPRINT = "0f2a9be98585a7ee07e024a4997b24224984839b1048abd8579b5f9ae851dd04"
PRIMARY = (Path.home() / "Library/Application Support/Glory-iOS/signin-with-apple/production"
           / f"AuthKey_{KEY_ID}.p8")
VOLUME = Path("/Volumes/repository")
BACKUP = VOLUME / "GLory-release-recovery/apple-signin/production" / (PRIMARY.name + ".enc")
KEYCHAIN = Path.home() / "Library/Keychains/login.keychain-db"
SERVICE = "GLory production Sign in with Apple recovery"
ACCOUNT = TEAM + ":" + KEY_ID
MAGIC = b"GLORY-SIWA-AESGCM-v1\0"
CONTEXT = MAGIC + (ACCOUNT + ":com.superforge.glory").encode("ascii")
SECURITY = "/usr/bin/security"


class RecoveryError(Exception):
    pass


def require(condition, description):
    if not condition:
        raise RecoveryError(description)


def safe_dir(path, create):
    if create:
        path.mkdir(mode=0o700, exist_ok=True)
    st = path.lstat()
    require(stat.S_ISDIR(st.st_mode) and st.st_uid == os.getuid() and
            stat.S_IMODE(st.st_mode) == 0o700, f"Expected a private, owned directory: {path}")


def master_directory(create):
    support = Path.home() / "Library/Application Support"
    require(support.is_dir() and support.resolve() == support, "Unexpected Application Support path")
    base = support / "Glory-iOS"
    if create:
        base.mkdir(mode=0o700, exist_ok=True)
    st = base.lstat()
    require(stat.S_ISDIR(st.st_mode) and st.st_uid == os.getuid() and
            not st.st_mode & 0o022, "Unexpected Glory-iOS directory ownership or permissions")
    safe_dir(base / "signin-with-apple", create)
    safe_dir(PRIMARY.parent, create)


def external_directory(create):
    require(VOLUME.is_mount() and VOLUME.resolve() == VOLUME and
            VOLUME.stat().st_dev != Path.home().stat().st_dev, "Mount the separate repository volume")
    path = VOLUME
    for component in BACKUP.parent.relative_to(VOLUME).parts:
        path /= component
        safe_dir(path, create)


def exists(path):
    try:
        path.lstat()
    except FileNotFoundError:
        return False
    return True


def read_private(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as f:
        st = os.fstat(fd)
        require(stat.S_ISREG(st.st_mode) and st.st_uid == os.getuid() and
                stat.S_IMODE(st.st_mode) == 0o600 and 0 < st.st_size <= 4096,
                f"Unexpected size, ownership or permissions: {path}")
        return f.read(4097)


def publish(path, value):
    # link() is atomic and refuses to replace a file created by another process.
    with NamedTemporaryFile(dir=path.parent, prefix=".glory-siwa-", delete=False) as f:
        tmp = Path(f.name)
        try:
            os.fchmod(f.fileno(), 0o600)
            f.write(value)
            f.flush()
            os.fsync(f.fileno())
            os.link(tmp, path)
        finally:
            tmp.unlink(missing_ok=True)


def validate_key(raw):
    require(re.fullmatch(rb"-----BEGIN PRIVATE KEY-----\r?\n(?:[A-Za-z0-9+/=]+\r?\n)+"
                         rb"-----END PRIVATE KEY-----\r?\n?", raw), "Expected one PKCS#8 PEM key")
    private = serialization.load_pem_private_key(raw, password=None)
    require(isinstance(private, ec.EllipticCurvePrivateKey) and isinstance(private.curve, ec.SECP256R1),
            "Expected an Apple P-256 key")
    spki = private.public_key().public_bytes(serialization.Encoding.DER,
                                             serialization.PublicFormat.SubjectPublicKeyInfo)
    require(hashlib.sha256(spki).hexdigest() == FINGERPRINT, "The public fingerprint does not match GLory")


def wrapping_key(may_create):
    require(KEYCHAIN.is_file() and not KEYCHAIN.is_symlink(), "Login Keychain is unavailable")
    query = [SECURITY, "find-generic-password", "-s", SERVICE, "-a", ACCOUNT, "-w", str(KEYCHAIN)]

    def read():
        return subprocess.run(query, capture_output=True, timeout=25)

    item = read()
    if item.returncode == 44 and may_create:
        # Only the child reads this pipe. No secret is present in argv, logs or shell history.
        def quoted(arg):
            return '"' + arg.replace('\\', '\\\\').replace('"', '\\"') + '"'
        value = os.urandom(32).hex()
        command = ("add-generic-password -s " + quoted(SERVICE) + " -a " + quoted(ACCOUNT)
                   + " -w " + value + " " + quoted(str(KEYCHAIN)) + "\n")
        subprocess.run([SECURITY, "-i"], input=command.encode(), stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=25)
        item = read()  # No -U. A concurrent creator wins and its value is reused.
    require(item.returncode == 0, "Wrapping key unavailable. Unlock or restore the original login Keychain")
    encoded = item.stdout.rstrip(b"\r\n")
    require(re.fullmatch(b"[0-9a-fA-F]{64}", encoded), "Unexpected wrapping key; existing item preserved")
    return bytes.fromhex(encoded.decode("ascii"))


def recover(wrapping):
    blob = read_private(BACKUP)
    require(blob.startswith(MAGIC) and len(blob) > len(MAGIC) + 28, "Unexpected backup envelope")
    nonce = blob[len(MAGIC):len(MAGIC) + 12]
    try:
        raw = AESGCM(wrapping).decrypt(nonce, blob[len(MAGIC) + 12:], CONTEXT)
    except InvalidTag:
        raise RecoveryError("Backup authentication failed; existing files were preserved") from None
    validate_key(raw)
    return raw


def install_if_absent(path, value):
    if not exists(path):
        try:
            publish(path, value)
        except FileExistsError:
            pass
    existing = read_private(path)
    validate_key(existing)
    require(existing == value, "Existing key has a different encoding; existing file preserved")


def run(action, restore_test):
    require(sys.platform == "darwin" and os.getuid() != 0, "Run as the release Mac user")
    os.umask(0o077)
    external_directory(action == "backup")
    if action == "backup":
        master_directory(False)
        master = read_private(PRIMARY)
        validate_key(master)
        present = exists(BACKUP)
        wrapping = wrapping_key(may_create=not present)
        if not present:
            nonce = os.urandom(12)
            blob = MAGIC + nonce + AESGCM(wrapping).encrypt(nonce, master, CONTEXT)
            try:
                publish(BACKUP, blob)
            except FileExistsError:
                pass
        require(recover(wrapping) == master, "Backup conflicts with primary; existing files preserved")
    else:
        require(exists(BACKUP), "Encrypted backup missing")
        raw = recover(wrapping_key(may_create=False))
        if action == "restore":
            master_directory(True)
            install_if_absent(PRIMARY, raw)
        elif restore_test:
            master_directory(True)
            with TemporaryDirectory(dir=PRIMARY.parent, prefix=".recovery-drill-") as d:
                install_if_absent(Path(d) / PRIMARY.name, raw)
            require(not exists(Path(d)), "Recovery drill directory still present")
    print(action + " OK" + ("; temporary recovery verified and removed" if restore_test else "")
          + "; public fingerprint " + FINGERPRINT)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("backup", "verify", "restore"))
    parser.add_argument("--restore-test", action="store_true", help="verify with a temporary local recovery")
    args = parser.parse_args()
    if args.restore_test and args.action != "verify":
        parser.error("--restore-test applies to verify")
    try:
        run(args.action, args.restore_test)
    except (RecoveryError, OSError, ValueError, subprocess.SubprocessError) as exc:
        # Do not log process captures, library inputs or private bytes.
        reason = str(exc) if isinstance(exc, RecoveryError) else type(exc).__name__
        sys.exit("Recovery check stopped: " + reason)
