# 正式服 Apple 删号授权撤销

GLory 的原生 Apple 登录由 iOS 包内权限、Apple ID token 和目标 Supabase 的 Apple Client ID 支持。账号服务在删号时收到一次性 `apple_authorization_code`，用 Sign in with Apple 私钥签发短期 client secret，再向 Apple 换取 token、核对绑定身份并撤销授权。这个操作使用 Apple Developer 的 Sign in with Apple Key。StoreKit 支付、App Store Connect API 和 iOS 分发签名使用各自的材料。客户端和正式服已包含此流程时，本次只部署服务端配置即可，无需重新打包、提交商店或迁移数据库。实现见仓库 `backend/app/apple_signin.py`、`backend/app/routes/profile.py` 和 `backend/README.md`。 [Apple 删号及撤销说明](https://developer.apple.com/documentation/technotes/tn3194-handling-account-deletions-and-revoking-tokens-for-sign-in-with-apple)

## 已交接的正式密钥

| 项目 | 核对值 |
|---|---|
| Apple 团队 | KOH CHEE HUI，Team ID `D5ANXXK2R2` |
| 应用与 Key ID | Bundle ID `com.superforge.glory`，Key ID `G5C5A5WQ7B` |
| Mac 私密来源 | `~/Library/Application Support/Glory-iOS/signin-with-apple/production/AuthKey_G5C5A5WQ7B.p8`，当前用户持有，目录 `0700`、常规文件 `0600` |
| 独立加密备份 | 外置盘 `/Volumes/repository/GLory-release-recovery/apple-signin/production/AuthKey_G5C5A5WQ7B.p8.enc`，AES-256-GCM。Mac 登录钥匙串保存独立解密凭据，服务名 `GLory production Sign in with Apple recovery`，账号 `D5ANXXK2R2:G5C5A5WQ7B`。 |
| 公钥身份 | PKCS#8 EC P-256 私钥对应的 DER SubjectPublicKeyInfo SHA-256 为 `0f2a9be98585a7ee07e024a4997b24224984839b1048abd8579b5f9ae851dd04` |
| 正式服务安装目标 | `/opt/glory/apple_signin_key.p8`，`root:glory`、`0440`，由 `glory-backend` 读取 |
| 凭据索引 | 本机 `/Volumes/repository/github/GLory/auth.md` 的「正式服 Sign in with Apple 删号授权撤销」条目列有上述引用信息 |

2026-11-30 交接时，已用此私钥为上表团队和应用签发短期 ES256 client secret。Apple 在 `https://appleid.apple.com/auth/token` 对 `grant_type=client_credentials`、`scope=user.migration` 返回 HTTP 200 和 access token。验证请求只认证应用，响应凭据已丢弃。没有调用用户迁移接口或撤销任何玩家授权。此结果证明 Apple 当时接受该应用和密钥组合。服务器生效状态按当次进程核验，玩家撤销结果须单独验收。

日常先运行本机只读预检 `scripts/preflight.py` 并查看 `ios.apple_signin_revocation_key`。三个布尔值分别核对目录归属与权限、文件归属与权限、公钥指纹，只有前两项通过才读取公钥。若密钥轮换或需核实 Apple 当前接受状态，使用短时 client secret，在内存中对上述固定 Apple 端点 POST 相同 grant 与 scope，核对 HTTP 200、Bearer token 和有效期后立即丢弃。仅保存状态码、时间和验证结果。无效用户授权码的响应不足以确认密钥有效。应用认证测试无需 Apple ID 密码、玩家的一次性授权码或账号删除操作。[Apple 应用访问令牌](https://developer.apple.com/documentation/signinwithapple/transferring-your-apps-and-users-to-another-team)

## 校验备份、恢复或换机

日常读取内置 FileVault 卷上的主件。清理企业微信缓存、构建产物或重新检出 Git 时，保留主件目录、外置盘的加密备份及登录钥匙串条目。2026-11-30 已在此 Mac 上从外置盘实际解密到临时私有目录，验证 PKCS#8 文件、公钥指纹和逐字节一致后，清理了临时恢复件。

下列命令从 GLory **Git 根目录**执行，使用发布 Mac 用户、已解锁的登录钥匙串，以及装有 `cryptography` 的 Python 3。本机 `/usr/bin/python3` 已实测。日常只读验证使用第一条。第二条演练恢复，完成后自动清理；第三条在主件丢失时恢复至固定路径。首次建立备份或核对已有备份与主件逐字节一致时使用第四条。[恢复工具](../scripts/apple_key_recovery.py)

```bash
/usr/bin/python3 -B .agents/skills/glory-production-review/scripts/apple_key_recovery.py verify
/usr/bin/python3 -B .agents/skills/glory-production-review/scripts/apple_key_recovery.py verify --restore-test
/usr/bin/python3 -B .agents/skills/glory-production-review/scripts/apple_key_recovery.py restore
/usr/bin/python3 -B .agents/skills/glory-production-review/scripts/apple_key_recovery.py backup
```

换 Mac 时要同时恢复外置盘的加密文件和原登录钥匙串中的对应条目。若任一项丢失，而正式机仍持有上表指纹的有效密钥，可用已授权、已核对主机身份的 SSH，从正式机将主件恢复到新 Mac 的私有目录，核对指纹后重新建立备份。仅当没有可恢复的有效副本时，由正确 Apple 团队的账户持有人或管理员轮换 Sign in with Apple 密钥。Apple 原密钥只能下载一次。轮换后同步更新 `auth.md`、本手册、提审主文档及三个核验或恢复脚本中的路径、标识与公钥指纹，并复验 Apple 应用认证。[Apple 密钥下载与撤销说明](https://developer.apple.com/help/account/keys/revoke-edit-and-download-keys/)

通过已核验主机身份的 SSH 或 SCP 将受限副本传往目标，采用私密中转目录时设为 `0700`、文件设为 `0600`。在两端只记录公钥指纹是否相符。清理中转副本，保留 Mac 稳定原件。私钥和 token 的原文不得写入日志、Git、客户端、交付包或技能。

## 部署并复核

1. 按 [正式包构建与服务器](build-and-server.md) 核对生产项目 `project-60d2cb8c-3b40-4f95-a67`、VM `glory-prod-1`、区域 `asia-southeast1-a`、正式 API `api.gogoglory.com` 及生产 Supabase `jiqctertgtxoabvyhbid`。从 `glory-backend` 实际工作目录和生效单元确认当前运行的发布版本已支持撤销，且 Apple 登录提供方和 Bundle ID 对应目标 App。若发布版本不匹配，记录缺项并按本轮授权处理。
2. 获得正式部署锁后检查账号连接、战斗连接及最近玩家活动，确认无人在线才继续，重启前再查一次。备份账号服务的有效环境文件并保留已有所有者和权限。私钥安装到正式侧受限路径，`/opt/glory/apple_signin_key.p8`，设置 `root:glory`、`0440`，验证实际运行账户能读。实际环境文件中原子写入的三项设置为 `GLORY_APPLE_SIGNIN_TEAM_ID=D5ANXXK2R2`、`GLORY_APPLE_SIGNIN_KEY_ID=G5C5A5WQ7B`、`GLORY_APPLE_SIGNIN_KEY_FILE=/opt/glory/apple_signin_key.p8`。只重启 `glory-backend` 使三项配置生效。已有非空配置先比对，清楚验证相同配置时直接做复核。确认需要更换时保留原配置、私钥和可回滚路径。
3. 从独立的正式 SSH 会话运行下方只读复核。将输出的账号、战斗进程号与更新前记录比对。若执行了重启，应见账号进程号已换，战斗进程号一致。另行复核原正式数据版本。复核失败时按返回阶段检查实际进程和配置，必要时恢复原配置，并验证账号服务恢复后再清理已确认未被引用的副本。
4. 只有具备获授权的一次性 QA 游戏账号时，才在正式候选 iPhone 上登录，确认该账号确实绑定了 Apple 身份，再通过原生界面删号。核对实际授权撤销和 `deleted=true`、`apple_revocation_required=false`。`apple_revocation_required=true` 表示需手动撤销。没有这样的账号时，记录配置、服务健康和本地签名的结果，并标明真实 Apple 撤销尚未实测。 [真机验收](device-qa.md)

工作区 `build/prod-server-20261129/apple-revocation/` 中的脚本只适用于当次钉住的 `e0e80a38`、战斗协议及数值版本。使用历史脚本前审阅其固定校验和暂存清理逻辑。其 Cloud Shell 包装器会删除传入的临时上传副本，只可传可清理的副本。以当前生产实际身份、版本和所用的部署入口重新选择步骤。

## 复查当前正式服务的 Apple 应用认证

在 Mac 的 GLory Git 根目录，用已验证的正式 SSH 通道将 [现网复核脚本](../scripts/verify_production_apple.py) 传给服务器的 Python 标准输入。已配置 Google Cloud CLI 和非交互 sudo 的会话可直接执行以下命令。

```bash
gcloud compute ssh glory-prod-1 --project=project-60d2cb8c-3b40-4f95-a67 \
  --zone=asia-southeast1-a --command='sudo -n /opt/glory/venv/bin/python -I -B -' \
  -- -T < .agents/skills/glory-production-review/scripts/verify_production_apple.py
```

脚本先核对 GCP 项目、实例和区域，然后读取 `glory-backend` 进程的生效配置，切换到同一服务用户和组，从运行目录调用应用自身的 `_client_secret()`。它会验证文件权限、公钥指纹、ES256 签名和 Apple 应用认证，同时请求回环与公开健康端点并复核进程号。只发送应用身份请求，返回的 Apple token 在内存中处理后释放。重复复核无需上传私钥、重启服务或对玩家账号操作。

成功要求本次远端命令退出码为 0，JSON 中 `ok` 与 `apple_client_authenticated` 均为 true。失败时记录当次 `stage`，若 Apple 已应答也会提供 `apple_http`。若 Apple 已认证而公开健康失败，按这两项的实际结果分别记录。部署已应用且后续复核中断时，先用本命令独立复核当前状态，再决定是否需要修复。实际玩家授权码换取、撤销和游戏删号仍按第 4 步验收。

## 2026-11-30 正式服部署回执

上海时间 11:15 开始部署，正式机 `glory-prod-1` 确认无玩家在线后，安装 Key ID `G5C5A5WQ7B` 并只重启账号服务。新进程的运行账户可读 `/opt/glory/apple_signin_key.p8`（`root:glory 0440`）。两次分别用该进程的配置向 Apple 认证，均收到 HTTP 200 及 Bearer 令牌。前后战斗进程相同，正式服回环和公网健康检查通过，公网商店数值版本与变更前相同。iOS 送审 143 已有删号时的授权码处理，本次变更沿用该构建及既有补丁基线。

本轮实测覆盖应用身份认证。玩家操作回执需使用获准删除且绑定 Apple 的专用测试账号另行取得。下次提审或密钥轮换仍按上面的只读步骤复核现网。[正式服部署回执](/Volumes/repository/github/GLory/build/prod-server-20261130-apple-signin/production-deployment-receipt.json) · [公网复查](/Volumes/repository/github/GLory/build/prod-server-20261130-apple-signin/public-after.json)
