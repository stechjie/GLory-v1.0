#!/usr/bin/env python3
"""Load the actual mobile payload and verify the test-server first-launch gate."""

import argparse
import json
from pathlib import Path
import shutil
import subprocess
from zipfile import ZipFile, ZIP_STORED
from uuid import uuid4

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--platform", choices=("ios", "android"), required=True)
parser.add_argument("--result", type=Path, required=True)
parser.add_argument("--protocol", type=int, required=True)
parser.add_argument("--godot", type=Path, required=True)
args = parser.parse_args()
platform = args.platform
kind = {"ios": "ipa", "android": "apk"}[platform]
result = json.loads(args.result.read_text())
expected_target = result["server_target"]
if expected_target["environment"] != "test" or expected_target["backend_url"] != "https://test-api.gogoglory.com":
    raise ValueError("This harness is for signed GLory test clients.")
base = result["patch_base"]["base_id"]
test_dir = args.result.resolve().parent / f"{platform}-launch-gate"
test_dir.mkdir(exist_ok=True)
artifact = Path(result[kind])
pack = test_dir / ("payload.pck" if platform == "ios" else "payload.zip")
with ZipFile(artifact) as src:
    if platform == 'ios':
        files = [name for name in src.namelist() if name.startswith('Payload/') and name.endswith('.pck')]
        assert len(files)==1
        with src.open(files[0]) as f, pack.open('wb') as out:
            shutil.copyfileobj(f,out,length=1024*1024)
    else:
        with ZipFile(pack, 'w', ZIP_STORED) as zip:
            for item in src.infolist():
                if item.filename.startswith('assets/') and not item.is_dir():
                    with src.open(item) as f, zip.open(item.filename.removeprefix('assets/'),'w') as out:
                        shutil.copyfileobj(f,out,length=1024*1024)
(test_dir/'project.godot').write_text(f'''config_version=5
[application]
config/name="GloryTestLaunchGate"
config/use_custom_user_dir=true
config/custom_user_dir_name="GloryTestLaunchGate-{base}-{uuid4().hex[:8]}"
[rendering]
renderer/rendering_method="gl_compatibility"
''')
check='''extends SceneTree
func _initialize() -> void:
 if not ProjectSettings.load_resource_pack(PACK_FILE, true):
  print("PACK_LOAD_FAILED")
  quit(1)
  return
 var cfg = load("res://scripts/multiplayer/NetworkConfig.gd")
 var account = load("res://scripts/account/AccountConfig.gd")
 if cfg == null or account == null:
  print("PACK_SCRIPT_LOAD_FAILED")
  quit(1)
  return
 var net: Dictionary = cfg.get_script_constant_map()
 var auth: Dictionary = account.get_script_constant_map()
 if net.get("NETWORK_PROTOCOL_VERSION") != EXPECTED_PROTOCOL or net.get("SERVER_HOST") != "test-battle.gogoglory.com" or net.get("SERVER_PORT") != 8080 or auth.get("DEFAULT_BACKEND_URL") != "https://test-api.gogoglory.com":
  print("PACK_NETWORK_CONFIG_FAILED ", net.get("NETWORK_PROTOCOL_VERSION"), " ", net.get("SERVER_HOST"), " ", auth.get("DEFAULT_BACKEND_URL"))
  quit(1)
  return
 var harness := GDScript.new()
 harness.source_code = """extends "res://patcher/UpdateGate.gd"
func _start_business() -> void:
 var snapshot: Dictionary = ProjectSettings.get_meta("glory_patch_snapshot", {})
 var passed: bool = snapshot.get("action") == "none" and snapshot.get("required_patch_seq") == 0 and snapshot.get("base_id") == BASE_ID
 print("LIVE_PACK_LAUNCH_GATE_RESULT ", JSON.stringify({"passed":passed,"snapshot":snapshot,"business_start_reached":true,"battle_protocol":EXPECTED_PROTOCOL,"server":"test-battle.gogoglory.com:8080"}))
 get_tree().quit(0 if passed else 1)
func _fail(message: String) -> void:
 print("LIVE_PACK_LAUNCH_GATE_FAILED ", message)
 get_tree().quit(1)
"""
 if harness.reload() != OK:
  quit(1)
  return
 var gate: Control = harness.new()
 root.add_child.call_deferred(gate)
 create_timer(40).timeout.connect(func(): print("LIVE_PACK_LAUNCH_GATE_TIMEOUT"); quit(2))
'''
(test_dir/'check.gd').write_text(check.replace('PACK_FILE',json.dumps(str(pack))).replace('BASE_ID',json.dumps(base)).replace('EXPECTED_PROTOCOL',str(args.protocol)))
engine=args.godot.resolve()
with (test_dir/'result.log').open('w') as log:
    subprocess.run([str(engine),'--headless','--path',str(test_dir),'--script',str(test_dir/'check.gd')],stdout=log,stderr=subprocess.STDOUT,check=True,timeout=55)
text=(test_dir/'result.log').read_text()
lines=[line for line in text.splitlines() if line.startswith('LIVE_PACK_LAUNCH_GATE_RESULT ')]
assert len(lines)==1 and json.loads(lines[0].split(' ',1)[1])['passed']
print(lines[0])
