#!/usr/bin/env python3
"""Install the current user's five-minute GLory LAN resource refresh on macOS."""
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile


LABEL = "com.glory.lan-assets.refresh"


def save_plist(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as output:
        temp = Path(output.name)
        try:
            output.write(data)
            output.flush()
            os.fsync(output.fileno())
        except BaseException:
            temp.unlink()
            raise
    os.replace(temp, path)


def install():
    workspace = Path(__file__).resolve().parents[4]
    python = workspace / ".glory-tools/venv/bin/python"
    script = workspace / "tools/glory_lan.py"
    if not python.is_file() or not script.is_file():
        raise SystemExit(f"找不到发布脚本或资源同步环境，请先检查 {script} 和 {python}")
    log_dir = Path.home() / "Library/Logs/GLory-LAN-HTTP"
    log_dir.mkdir(parents=True, exist_ok=True)
    path = Path.home() / "Library/LaunchAgents" / f"{LABEL}.plist"
    path.parent.mkdir(parents=True, exist_ok=True)
    settings = {
        "Label": LABEL,
        "StartInterval": 300,
        "RunAtLoad": True,
        "ProgramArguments": [str(python), str(script), "--refresh"],
        "EnvironmentVariables": {
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_SSH_COMMAND": "ssh -oBatchMode=yes -oConnectTimeout=15 -oServerAliveInterval=15 -oServerAliveCountMax=2",
        },
        "StandardOutPath": str(log_dir / "asset-refresh.log"),
        "StandardErrorPath": str(log_dir / "asset-refresh-error.log"),
    }
    data = plistlib.dumps(settings)
    previous = path.read_bytes() if path.is_file() else None
    domain = f"gui/{os.getuid()}"
    service = f"{domain}/{LABEL}"
    loaded = subprocess.run(["launchctl", "print", service], stdout=subprocess.DEVNULL,
                            stderr=subprocess.DEVNULL).returncode == 0
    if loaded and data == previous:
        print(f"定时刷新已安装：{service}")
        return
    if loaded:
        subprocess.run(["launchctl", "bootout", service], check=True)
    try:
        if data != previous:
            save_plist(path, data)
        subprocess.run(["launchctl", "bootstrap", domain, str(path)], check=True)
    except BaseException:
        if previous is None:
            path.unlink(missing_ok=True)
        else:
            save_plist(path, previous)
            if loaded:
                subprocess.run(["launchctl", "bootstrap", domain, str(path)], check=True)
        raise
    print(f"已安装每 5 分钟一次的局域网资源刷新：{service}")


if __name__ == "__main__":
    install()
