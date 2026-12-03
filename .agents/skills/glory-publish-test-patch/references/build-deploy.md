# 同步、测试服部署、构建与补丁基线

## 1. 固定本次输入

- 在 Git 根查 `git status --short`、分支及上游。执行 `git -C GLory-v1.0 fetch origin main`。当当前是正确主分支且不会覆盖改动时，`git -C GLory-v1.0 merge --ff-only origin/main`。若有碰撞、分支分叉或别的工作正在进行，保留当前工作区，用隔离工作树取得本次源并用两条构建入口的 `--project <源目录>` 指向该工作树，必要时以 `--assets <已固定资源目录>` 指定同一资产快照。只有已核实属于本次发布的本地改动才进入发布快照，记录差异。测试服服务端使用同一份已固定源码中的服务端内容。联机脚本或 balance 有改动时，战斗服和两端包的实际字节尤其要核对。
- 从外层执行 `./tools/sync_res.sh --workers 12` 并保存输出。确认此次进程成功退出，外层 `.glory-sync/last-run.json` 属于本次运行，`status` 为 `success`，`errors` 是空数组。记录资源清单、哈希和冲突取舍。构建若提示同路径内容不同或时间相同，核对 `assets-check.json`、保留策略和实际导入结果。需要采用 Drive 正本时依据清单对具体路径取舍，避免批量覆盖本地编辑。两端构建使用相同来源与资源快照，避免同步进行中读到混合资源。
- 从 `scripts/multiplayer/NetworkConfig.gd` 取 `NETWORK_PROTOCOL_VERSION`，从 `data/balance/final_status.json` 取 `balance_version`。保存 Git 提交、协议、数值版本及资源报告。部署、打包和重试使用这些输入。

在外层工作区完成 fetch 后，为新的发布生成绝对目录和干净的服务端源码。接续已有发布时沿用其中记录的提交和目录。

~~~bash
skill=/Volumes/repository/github/GLory/GLory-v1.0/.agents/skills/glory-publish-test-patch
source_sha=$(git -C GLory-v1.0 rev-parse origin/main)
release_dir="$PWD/build/release-test-$(TZ=Asia/Shanghai date +%Y%m%d-%H%M%S)-${source_sha:0:8}"
mkdir -p "$release_dir"
source="$release_dir/server-source"
git -C GLory-v1.0 worktree add --detach "$source" "$source_sha"
printf '%s\n' "$source_sha" > "$release_dir/source-sha.txt"
~~~

## 2. 测试服务器

### 先核验运行状态

- 用已确认的测试 SSH。读取 `systemctl show glory-server -p MainPID -p ExecStart -p WorkingDirectory -p ActiveState` 和 `glory-backend`。战斗候选放 `/home/nins17121/Glory/releases/`，生效指针通常是 `/etc/systemd/system/glory-server.service.d/99-glory-current.conf` 的 `--path`。账号服务一般从 `/opt/glory/repo/backend` 运行，`/opt/glory/src` 是部署源，venv 为 `/opt/glory/venv`。
- 对战斗服核对实际运行目录的清单与关键文件哈希、启动协议、数值。版本目录没有 manifest 时，比较该目录的有效服务端脚本、配置和数值字节，识别服务端专用的 `project.godot` 派生。对账号服务比较部署目录的 `backend/app`、`admin_web`、依赖及 `deploy/update.sh` 指定的数据。当前进程应已加载同一组文件。目录名中的 Git 短号、源目录、健康返回都只能提供部分证据。其他任务已部署同版本且核验通过时沿用现有服务。
- 从当前进程日志核对账号 WebSocket 和战斗 ENet 的在线情况，必要时同时用项目现有在线状态数据。启动前最后复查在线、PID 和现行版本指针。存在对局或在线玩家时遵循项目规则等待，独立准备后续材料。

### 更新账号后端

使用 [账号运行态核验工具](../scripts/verify_backend.py) 从本次已固定的源码建立哈希清单并核对测试 VM。

```bash
python3 "$skill/scripts/verify_backend.py" --source "$source" > "$release_dir/backend-expected.json"
# 将脚本和清单上传到本次测试 VM 发布目录后，在该目录执行
sudo -n /opt/glory/venv/bin/python verify_backend.py --verify backend-expected.json
```

工具使用现行进程的测试项目配置检查 schema、Apple provider 和健康接口。运行态文件出现差异且属于本次升级时执行下列部署过程，再跑验证。若最新源码的 `deploy/update.sh` 新增需要复制的数据文件，按实际脚本同步核对清单覆盖范围。

1. 读 `deploy/README.md`、`deploy/update.sh` 及 `database/` 中自当前部署以来相关的新迁移。在已确认的测试数据库以目标代码运行 `backend/app/schema_check.py` 的 `verify()` 预检。若缺迁移，确认实际已执行状态、哈希、依赖和是否部分执行。按仓库约定执行所需迁移，能在事务中跑的设置锁超时，再跑目标 schema 检查。保留旧代码与已迁移 schema 的兼容性，数据库备份与回滚按本次迁移语义核对。
2. 保存旧运行文件、服务单元及受影响依赖的恢复点。含凭据的本机或测试 VM 配置只在相应机器上受保护地备份。将本次固定版本的 backend、deploy、脚本列明的数据和迁移放入暂存目录并校验字节。可以使用仓库 `update.sh` 的 `--after-pull` 在已核对的 `/opt/glory/src` 上跳过其内部拉取，避免 `git reset --hard` 覆盖远端工作或加载后来的提交。若 `/opt/glory/src` 有用户改动，先在独立目录制作候选，确认差异后保留未授权覆盖的文件。审阅 update.sh 涉及的 rsync、依赖、systemd、Steam issuer 与语音配置，再启用候选。
3. 重新检查 PID/运行文件与 `http://127.0.0.1:8099/health`、`https://test-api.gogoglory.com/health`、数据库 schema、迁移涉及的业务读操作与后台任务。验证测试项目 Apple provider 的配置状态（可在正确的 Supabase 项目面板读回，或用公开客户端 key 在正确项目查询 `/auth/v1/settings` 并只输出 Apple 状态）。常规升级保留已配置的 Apple 登录。健康或日志有回归，按备份恢复后端、依赖和单元并回读。

### 更新战斗服

本地与远端均使用当前候选的 ZIP 和配套构建报告。

```bash
python3 "$skill/scripts/promote_battle.py" --check-only \
  --archive "$bundle_zip" --evidence "$build_evidence" --commit "$source_sha"
sudo -n python3 promote_battle.py \
  --archive "$uploaded_zip" --evidence "$uploaded_evidence" --commit "$source_sha" \
  --expected-live-path "$live_path"
```

- 从已固定的干净工作树执行 `tools/make_server_bundle.py --source <本次源码路径> --out-dir <本次发布目录>/server --godot <匹配的控制台引擎>`。本机已用过 `glory-ios-dev/tools/godot/Godot.app/Contents/MacOS/Godot`，按实际 DTLS/Godot 版本选择。若 balance 工作簿校验缺 Python 依赖，使用本机兼容环境（已有 `build/server-bundle-venv` 等），保留工具默认的隔离冷启动检查。
- 用本 Skill 的 [战斗服切换工具](../scripts/promote_battle.py)。本机先传本次原始 ZIP、对应 `.evidence/build.json` 与完整提交做 `--check-only`。将脚本与候选文件传入测试 VM 的本次发布目录，记录当前生效的 `--path`，再以 `sudo -n python3` 调用同一工具，省略 `--check-only` 并加 `--expected-live-path <刚核对的旧运行目录>`。脚本检查归档、环境、在线、文件及启动情况，保留原 drop-in 和回滚记录。遇到 `WAIT_FOR_IDLE` 保留候选，每 30–60 秒重试同一目标，继续与重启无关的构建与检查。若旧运行目录已变，先比对真实运行版本再继续。
- 核对 `glory-server glory-backend caddy livekit`，核对三域 DNS、实际证书 pin、语音配置下发。当前测试 pin 是 `f773c1a5e917e3fe7c0c938ee19ed2ecfc0b16ed3ecf8fb8f3fa6987a49c250d`，按最新 AGENTS、构建端与现场核验。局部验证可按项目约定在服务器用 `openssl s_client -dtls1_2 -connect 127.0.0.1:8080` 获取实际证书指纹。
- 从外网用当前代码和资源在隔离客户端跑 `tools/live_server_readonly_probe.tscn`。双端构建结束后可复制本次 `build/android-work/project` 到本次发布目录下的 `battle-probe/`，用已固定源码里的 `project.godot` 恢复 autoload（打包 stage 的 patch 启动器会置换它们），补齐同一源码的 `tools/live_server_readonly_probe.*`。在隔离探测副本中设 `application/config/use_custom_user_dir=true` 并配置独立的 `application/config/custom_user_dir_name`，实际 Godot 用户目录最后一段必须以 `GloryLiveReadOnly-` 开头。将 `test-battle.gogoglory.com` 解析的测试 IP、UDP 端口、协议及绝对用户目录分别作为 `--probe-host`、`--probe-port`、`--probe-protocol`、`--probe-user-dir` 传给 Godot 的 `--` 之后，并给 `--probe-arm=readonly`。可先加 `--probe-dry-run=1` 检查配置。结果需有 DTLS 连接、房间列表和一段稳定心跳。若旧版探针自身出现 `healthy` 类型推断编译错误，在隔离副本显式声明 `var healthy: bool` 后重试。探测涵盖网络接入，真机账号登录和对局另有各自的验证结果。

## 3. 构建和包内验证

- 在开始长时间构建或部署前，运行只读预检 `./tools/build_ipa.sh --check --method app-store --server-environment test` 与 `./tools/build_apk.sh --check --server-environment test`。使用隔离输入时给预检带相同的 `--project` 和 `--assets`。
- iOS 查 App Store Connect 该版本的构建表和上传记录，再读外层 `build/ios-auto-work/build-number.json` 的 `last_build_number`。ad-hoc、失败构建与 App Store 共用本机计数，最终编号要同时超过本机保留值与 ASC 当前版本的最大号。Android 查测试下载配置、Drive 及本机近期产物，从 APK 的 `aapt2 dump badging` 读 versionCode。分配本次可用且递增的整数构建号。营销版本以当前渠道和 ASC 可上传版本为准，显式传 `--version`。项目自身的默认版本可能仍是历史值，预检输出仅用于识别这一差异。旧发布的 116/75 只用于识别历史记录。
- 在本次目录分别生成如下配置，iOS 和 Android 有独立 ID。ID 用小写字母、数字和连字符，选择带日期及平台构建号的未使用值。失败重打只要内容变动就使用新基线 ID，并查对应商店构建号能否复用。

```json
{
  "base_id": "glory-ios-yyyymmdd-test-tf123",
  "channel": "internal",
  "backend_url": "https://test-api.gogoglory.com",
  "firebase_host": "glory-patches.web.app"
}
```

用实际 `release_dir`、`ios_version`、`ios_build`、`android_version` 和 `android_build` 调用。资源已单独同步，两条打包命令均使用项目默认的精简 Release。资源扫描在各自隔离构建目录中运行，按当前代码、场景和动态资源声明保留依赖，排除无引用美术等冗余资源。保留原始资源、纹理质量和现有设备架构。依赖扫描失败时先修复再重打，禁止回退全量资源导出。

```bash
./tools/build_ipa.sh --method app-store --server-environment test \
  --version "$ios_version" --build-number "$ios_build" \
  --patch-config "$release_dir/ios-patch-config.json" --result-file "$release_dir/ipa-result.json"
./tools/build_apk.sh --server-environment test \
  --version "$android_version" --version-code "$android_build" \
  --patch-config "$release_dir/android-patch-config.json" --result-file "$release_dir/apk-result.json"
```

交付前查看每端本次构建日志目录的 `slim-resources.json`，记录排除清单与数量，并结合实际包的资源清单和 `patch_base.payload_verification` 核对精简结果。

使用入口支持的签名钥匙串、证书、描述文件及 Android release key。按 `tools/workspace/SLIM_BUILD.md` 排障。将结果中的 `ipa` / `apk` 路径与实际文件 SHA-256/字节数核对，签名、包名、Version/Build、arm64（Android 同时保留既有 armv7）、实际打包身份、Apple Sign In entitlement、精简依赖和 `patch_base.payload_verification` 均需通过。Android 结果未单列版本号时，以 APK manifest 为准。签名验收可读入口签名日志并用 `apksigner verify` 和 IPA 解压后 `codesign`、`Info.plist` 回读。核对 `server_target` 及包内 boot/network/balance，确认测试 API、DTLS pin、协议和数据版本与在线服务器匹配。始终上传结果 JSON 指向的版本，避免选中 `latest` 链接、旧包或正在写入的包。

## 4. 基线与首启

- 把每端构建的精简 `base.zip`、`base.export.json`、结果 JSON、patch config 和哈希固定到外层 `build/patch-baselines/<base_id>/`。保留新旧基线的独立文件及实际对应关系。
- 测试 VM 的补丁目录是 `/var/lib/glory-patches/catalogue.sqlite3`。将 [基线登记工具](../scripts/patch_admission.py) 传入本次测试服发布目录，用 `sudo -n /opt/glory/venv/bin/python patch_admission.py inspect` 读取本次活跃补丁、部署 ID 和热修世代，保存 JSON。
- 有活跃补丁时，在采纳基线前验证其内容已并入本次两端。下载并校验活跃归档的哈希，按归档路径对照各自新基线。字节差异要能由已纳入的更新解释，核对源码和生效行为。活跃热修若仍必需，先确认新全包确实包含对应修复。无法确认则解决内容缺口再发布。无活跃补丁时，先从公网读首启动作，若已经为 `none` 则记录当前状态。
- 对照真实签名包确认已纳入当前补丁后，把经过对照的 inspect JSON 传给测试 VM 上的 `sudo -n /opt/glory/venv/bin/python patch_admission.py register --platform <ios或android> --base-id <本次ID> --verified-state <已对照JSON> --actor <本次发布ID>`。工具校验现场状态、用 SQLite backup 备份、续用同一有效登记并回读。活跃发布、热修世代或部署 ID 变化时重新比对，避免把更晚内容跳过。代码与活跃补丁发生实质差异时根据源码/测试验证等效性再登记。
- 从公网回读两端 `GET /v1/patches/check?channel=internal&platform=<ios或android>&base_id=<本次ID>&installed_seq=0`，需 `action: none`、`required_patch_seq: 0`、`artifact: null`。随后从本机执行 [真实包首启检查](../scripts/client_launch_gate.py)，显式传 `--platform <ios或android> --result <本次结果JSON> --protocol <战斗协议> --godot <匹配Godot绝对路径>`。工具从实际 IPA PCK 或 APK 的 assets 装载更新器，读包内端点及协议，再通过真实 HTTPS 验证首启门禁到达业务切换控制点。探针与真机实测分别留证。

## 固定送审基线的测试流程

用户指定从送审客户端复现问题时，先读外层 `build/patch-baselines/current-test-review-parity.json` 和两端各自的归档说明。iOS 144 对应送审 143，Android 86 对应送审 85。两端共用冻结代码、4,799 份输入资源和三处测试环境替换。以记录的正式源码和资源快照重做全量包。常规“更新到最新”独立按当次要求同步。

测试问题优先复用测试者已安装版本的内部基线。在外层工作区按下列步骤复制目标平台的导出项目并应用本次问题的修复。累计补丁要包含该基线上已确认需要保留的修复。以下两组参数分别为 `ios / glory-ios-20261129-test-tf144 / iOS Xcode`、`android / glory-android-20261129-test-apk86 / Android`。

```sh
platform=ios
base="$PWD/build/patch-baselines/glory-ios-20261129-test-tf144"
preset="iOS Xcode"
trial=$(mktemp -d "$PWD/build/test-fix-${platform}.XXXXXX")
cp -cR "$base/patch-stage" "$trial/project"
cp -cR "$base/engine" "$trial/engine"
# 将本次要验证的修复应用到 "$trial/project" 后执行
python3 ./tools/export_patch.py --stage "$trial/project" \
  --godot "$trial/engine/Godot.app/Contents/MacOS/Godot" \
  --preset "$preset" --platform "$platform" --config "$base/patch-config.json" \
  --base "$base/base.zip" --output "$trial/output"
```

对照输出的差异清单，使用相应测试整包挂载补丁并复现问题，记录前后结果。真机、测试账号或对局相关问题在相应端实测。需要线上验证时，先核对测试 GCP 项目、internal 渠道、两端 base_id、现行累积补丁与兼容测试人群，再按当次分发范围发布。本地演练产物只留验证证据。涉及引擎、SDK、签名、原生插件或不可兼容导出设置的修改，使用新构建号和新基线重新打测试整包。
