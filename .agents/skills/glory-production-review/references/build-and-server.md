# 最新代码、美术、正式包与服务器

入口见 `SKILL.md`。先按 [权限与设备预检](access.md) 打通 Git、Drive、云主机及商店。以下操作只用于 GLory 正式服。发布编号、运行目录、真实状态与包哈希都按本次回读。

## 固定输入和版本

- 外层 `/Volumes/repository/github/GLory`，Git 根 `GLory-v1.0`，远端 [stechjie/GLory-v1.0](https://github.com/stechjie/GLory-v1.0) 的 `origin/main`。读两层 `AGENTS.md`，查看状态和已配置远端。拉取当前主干引用后记录完整 SHA，从它创建隔离 worktree。现有检出有本地改动时保留原目录。用户点名要求加入但未合入的改动需纳入可追溯版本并核验。客户端、账号、战斗默认取同一版本，确需分开时记录各自 SHA 和兼容依据。
- 唯一正式美术入口为 [glory/assets](https://drive.google.com/drive/folders/1ksYudI6xNjNemvWaBOw50zKLIWcAYXqu)。从外层运行 `./tools/sync_res.sh --dry-run` 核对访问与扫描，再运行 `./tools/sync_res.sh`。只同步 `assets/`；同步完成后固定 `res/assets` 快照和清单，处理本地较新文件或云端下载失败等例外，再由双端共同使用相同输入。按清单避免把旧缓存中不再属于当前发行输入的文件带入。不要在同步过程中制作快照。保存同步时间、资源清单与哈希，以及双端实际合并资源清单。
- 从两家实际控制台查询已使用的构建号、当前公开版本和已有提审，确认适用的营销版本。Play 可以运行 `./tools/release_google_play.sh --next-code` 查询已用代码，提审仍走正式轨道。版本号不复用。iOS 和 Android 各用独立新 `base_id`，`channel=production`、`backend_url=https://api.gogoglory.com`、`firebase_host=glory-patches.web.app`。记录本次包名、构建号、源提交、SHA-256、资源与补丁基线；只从本轮回执选择实际包。

在外层定义本轮目录和干净源码路径，已存在的发布目录按回执恢复。下例创建新目录，命令交由同一活跃会话保留变量。

```bash
glory_root=/Volumes/repository/github/GLory
git -C "$glory_root/GLory-v1.0" status --short --branch
git -C "$glory_root/GLory-v1.0" fetch origin main
glory_commit=$(git -C "$glory_root/GLory-v1.0" rev-parse refs/remotes/origin/main)
mkdir -p "$glory_root/build/production-review"
glory_run=$(mktemp -d "$glory_root/build/production-review/$(date +%Y%m%d-%H%M%S).XXXXXX")
glory_src="$glory_run/GLory-v1.0"
git -C "$glory_root/GLory-v1.0" worktree add --detach "$glory_src" "$glory_commit"
```

## 双端构建与成品验证

填写本轮 `glory_ios_version`、`glory_ios_build`、`glory_android_version`、`glory_android_code`，并将同一份素材快照放在本轮 `$glory_run/res/assets`。生成 `$glory_run/ios-patch.json`、`$glory_run/android-patch.json`，包含上一节的四个字段。签名文件与解锁入口见 [权限与设备预检](access.md)，全程让现有脚本或钥匙串读取密码。

```bash
GLORY_WORKSPACE="$glory_root" "$glory_src/tools/workspace/build_ipa.sh" \
  --project "$glory_src" --assets "$glory_run/res" \
  --method app-store --server-environment prod \
  --developer-dir /Volumes/repository/Xcode/Xcode.app/Contents/Developer \
  --version "$glory_ios_version" --build-number "$glory_ios_build" \
  --patch-config "$glory_run/ios-patch.json" --result-file "$glory_run/ipa-result.json"

mkdir -p "$glory_run/build/aab"
ln -s "$glory_root/build/aab/tools" "$glory_run/build/aab/tools"
GLORY_WORKSPACE="$glory_run" "$glory_src/tools/workspace/build_aab.sh" \
  --keystore "$glory_root/build/aab/.signing/glory-release.keystore" \
  --server-environment prod --version "$glory_android_version" \
  --version-code "$glory_android_code" --patch-config "$glory_run/android-patch.json" \
  --result-file "$glory_run/aab-result.json"
```

- IPA 支持显式 `--profile`、`--keychain`、`--developer-dir`、`--templates`；预检使用同一套参数加 `--check`。项目当前要求 Xcode 和 iOS SDK 至少 27.1，并用匹配 Godot 的 iOS 音频和 iPhone Duo 布局模板。核对成品真实 SDK、最低系统版本、主程序与 Framework 签名、发布描述文件、Apple 登录权限、设备系列、Duo 布局标记、正式账号/战斗/补丁及 DTLS 指纹。审查应提交同一份 TestFlight 已验收 IPA 对应构建。
- AAB 固定从 `GLORY_WORKSPACE/GLory-v1.0` 和 `GLORY_WORKSPACE/res` 读取，因此上述 AAB 将 `GLORY_WORKSPACE` 指向隔离的本轮目录。`build/aab/tools/` 应含可信 `bundletool-all-*.jar`。恢复时检查现有链接，即可省过 `ln -s`。Android 预检可传同一 `--keystore` 加 `--check`。本地最终 AAB 独立用 JDK `jarsigner` 验签，再以该目录运行 `glory_aab_verify.py <精确 AAB 路径>`。核对 `com.glory.game.google`、构建号、当前要求适用的目标 SDK、两种 ARM 架构、16 KB 对齐、关闭调试、上传证书与 Play App Integrity 登记一致、正式补丁和 DTLS。用 AAB 派生 APKS 同包验证或 Play 安装，后者另验证商店签名链。必要的 APK 仍由 `./tools/build_apk.sh` 标准入口生成。
- IPA 与 AAB 读取回执中精确文件路径后再计算 `shasum -a 256`，走包内检查和设备验收。只读预检、签名检查、真机运行、上传和提审各记回执。先固定源和资源，再调用构建入口，省略会再次同步的 `--update` 或 `--sync`。

## 留存实际送审包的补丁基线

从当轮审核回执匹配 IPA、AAB 的版本和哈希。分别从各自构建结果找到原始精简 `base.zip`、`base.export.json` 和实际补丁配置，核对包内资源与基线逐文件一致，再独立留存在外层 `build/patch-baselines/<base_id>/`。保存对应包、构建结果、回执、引擎与后续补丁所需的导出设置及导入输入。保留可恢复的 Git 源码归档、当次合并后的原始资源和逐文件哈希，记录与各端基线的对应关系。两端共用输入时共享源码和原始资源快照，各端保持独立精简基线。将存放路径及校验结果写进当轮 `run.json`。已送审与已公开的包并存时，以目标 `base_id` 或 Android 专用 `--pointer` 选择。这一步只留存本机基线，线上补丁的发布按用户另行交代执行。

## 正式服身份与部署

| 项目 | 值 |
| --- | --- |
| Google Cloud | `project-60d2cb8c-3b40-4f95-a67`、`asia-southeast1-a`、`glory-prod-1`、`35.247.132.13` |
| 账号、战斗、语音 | `https://api.gogoglory.com`、`battle.gogoglory.com:8080` UDP/DTLS、`wss://voice.gogoglory.com` |
| 正式 DTLS SHA-256 | `deb19b3e25862e2008e1e7c00211c41b39f92a5bcf428f990230cb260eca5354` |
| Supabase 项目 | 正式 `jiqctertgtxoabvyhbid`，测试 `tzkysvnpjmgzfbvazugi` |
| 运行位置 | `/opt/glory`，战斗在 `/opt/glory/releases/<本轮>/battle`。运行中账号路径由 `glory-backend` 实际进程回读 |
| systemd | `glory-backend`、`glory-server`、`caddy`、`livekit` |

1. **构建候选。** 使用当前源码内的服务打包入口，`glory_server_godot` 为与选定候选匹配的已验证 Godot 可执行文件。

   ```bash
   python3 "$glory_src/tools/make_server_bundle.py" \
     --source "$glory_src" --out-dir "$glory_run/server" --godot "$glory_server_godot"
   ```

   保留隔离冷启动结果和 `server_bundle_manifest.json` 的源 SHA、协议、数值版本、逐文件哈希。运行数值表一致性检查和 `backend/` 回归，后者从该目录用已装对应依赖的 Python 执行 `python -m pytest -q`。从同一可追溯提交打账号更新 ZIP，显式选择实际运行需更新的内容、数据和锁定依赖，排除本机环境文件与私钥。根据当前项目准备暂存、切换、回滚与只读核验动作。依赖或数据库变更按对应迁移单独准备备份与回滚方案。

2. **验证现役兼容性。** 对照当前已向玩家分发的 Apple/Play 版本、正式服现役版本和本次候选，验证网络协议、数值版本、依赖的服务接口和补丁基线。仓库传输握手会拒绝不匹配的协议。商店等待审核时玩家仍使用现役版本。出现不兼容时，先落实兼容部署或已明确授权的协调切换方案，保持现役玩家可用，继续准备已不受影响的步骤。

3. **身份、在线与暂存。** 登录权限与传输见 [权限与设备预检](access.md)。通过已验证的 `gcloud compute ssh/scp` 或 Chrome 正式浏览器 SSH 上传本轮 ZIP 到独立目录，在两端校验 SHA-256。可用下列命令核对目标与非交互部署权限。

   ```bash
   gcloud compute instances describe glory-prod-1 \
     --project=project-60d2cb8c-3b40-4f95-a67 --zone=asia-southeast1-a \
     --format='value(name,zone.basename(),networkInterfaces[0].accessConfigs[0].natIP)'
   gcloud compute ssh glory-prod-1 \
     --project=project-60d2cb8c-3b40-4f95-a67 --zone=asia-southeast1-a \
     --command='hostname; sudo -n true'
   ```

   在 VM 回读实际元数据的项目和实例、现役服务路径、生产 Supabase 归属及当前结构、服务可读凭据和正式登录/支付开关，只保存脱敏结果。采样账号大厅与战斗连接。暂存到 `/opt/glory/releases/<本轮>`，逐文件验证、确认账号和战斗的运行配置与数据版本，回执应表明仍运行旧版本。检测到余额或玩家数据结构变动时先完成候选所需的兼容与回滚验证。

4. **切换与恢复。** 测试设备先退出，切换前再次检查账号席位、战斗连接、房间和最近在线记录。遇在线玩家进入等待并按项目停机约定执行。生成可用回滚备份、保留正式配置与数据，将两个服务按本轮顺序切换并读取当前进程。通过已有应用和启动门禁。切换失败按本轮回滚动作恢复，随后复核当前实际服务及公网，保留失败回执。此前操作结果不明时先读状态，避免重复切换或覆盖回滚目录。

5. **独立验收。** 回读四项 systemd 服务、实际生效的 unit 与进程运行目录、精确账号文件和战斗清单的 SHA-256。用正式证书做端到端战斗探针。

   ```bash
   # 在正式 VM 上读取实际服务提供的公开证书指纹
   timeout 12 openssl s_client -dtls1_2 -connect 127.0.0.1:8080 </dev/null | \
     openssl x509 -noout -fingerprint -sha256
   # 从 Mac 查询公开正式端点
   curl -fsS https://api.gogoglory.com/health
   curl -fsS https://api.gogoglory.com/v1/shop
   ```

   从 Mac 公网使用本次战斗包解压出的独立 `$glory_probe_src`。用 `$glory_src/tools/workspace/glory_build.py` 的 `configure_server_environment` 将独立副本设为 `prod`。在副本 `project.godot` 的 `[application]` 设置 `config/use_custom_user_dir=true`，将 `config/custom_user_dir_name` 设置成全新的 `$glory_probe_tag`（需以 `GloryLiveReadOnly-` 开头）。`$glory_probe_godot` 为对应的 Mac Godot 可执行文件，`$glory_protocol` 取自本轮清单。探针参数要求 IP，先核对正式域名解析，再传已确认的 IP。

   ```bash
   "$glory_probe_godot" --headless --path "$glory_probe_src" \
     res://tools/live_server_readonly_probe.tscn -- \
     --probe-host=35.247.132.13 --probe-port=8080 --probe-protocol="$glory_protocol" \
     --probe-user-dir="$HOME/Library/Application Support/$glory_probe_tag" --probe-arm=readonly
   ```

   核对 DTLS、房间列表、连接至少 30 秒、至少 3 次 pong、未登录入座且正常断连的 `LIVE_READONLY_RESULT`。核对三个生产域名、健康 `environment=prod`、商店数值版本，以及对每个新 `base_id` 调用 `GET /v1/patches/check?platform=<ios|android>&base_id=<本轮>&channel=production&installed_seq=0` 后返回对应基线。空基线应无强制补丁。语音和回调按项目实际路由检查，Apple `/iap/apple/notifications` 与 Google `/iap/google/rtdn` 的 HTTP 路由结果只记为可达。实际真机登录、支付入账和商店审核回执单列。

旧的 `build/prod-server-20261129/release-plan.md`、`runner-v2/deploy-glory`、`promote_production.py`、`restore_production.py`、`verify_externally.py` 可参考，含固定候选 SHA、协议、ZIP 哈希、旧现役例外、脚本哈希、运行与回滚路径以及旧补丁基线。下次按现役与本轮制品重新生成。仓库 `deploy/releases/20261111/promote_prod_p46.py` 同为历史指定版本。按当前正式布局执行双服务部署，通用 `deploy/update.sh` 仅可按适用的账号部署场景使用。
