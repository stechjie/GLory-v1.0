# GLory 测试环境与鉴权

以下标识用于认路。运行时与两个 `AGENTS.md`、服务元数据、GUI 实际归属交叉核对。应用和群组名称可能变化，记录实际 ID 和目标版本。

| 项目 | 测试环境 |
| --- | --- |
| 工作区 / Git | `/Volumes/repository/github/GLory` / `GLory-v1.0`，主发布分支 `origin/main` |
| GCP | `project-60c72d94-b558-4e4f-992`，Google 账号 `bytegamesg2025@gmail.com`，VM 曾显示 `glory-server-3` |
| IP / SSH | `34.124.141.90`，`ssh -o BatchMode=yes nins17121@34.124.141.90` |
| 对外服务 | `https://test-api.gogoglory.com`，`test-battle.gogoglory.com:8080`（UDP + DTLS），`wss://test-voice.gogoglory.com` |
| 数据库及登录身份 | Supabase `glory-dev`，项目 `tzkysvnpjmgzfbvazugi`，`https://tzkysvnpjmgzfbvazugi.supabase.co` |
| iOS | App ID `6811578280`，Bundle ID `com.superforge.glory`，ASC 团队 `8f36911c-463e-47f9-8f5d-278cb5cfd98f`，Transporter Provider `KOH CHEE HUI` |
| Drive | 测试包上传目录 `GLory-v1.0`，ID `1xjn5Hpa4AzSS8v7hgECEZstHb3dG6m11`。优先使用测试 Google 账号，额度不足时按分发文档核对备用账号。资源同步走仓库资源入口所配置的正本 `glory/assets` |
| 补丁 | 测试 API 的 `internal` 渠道，Firebase 主机 `glory-patches.web.app` |
| 二维码 | `https://test-api.gogoglory.com/beta/`，站点根 `/opt/glory/public/beta` |

## 本机能力预检

从新会话以实际权限执行 Skill 随附的只读脚本。脚本并行检查本机项目、资源同步所用 Drive 域名的 DNS/TLS、到测试 VM 的 SSH 与 GCP 项目身份、精简 iOS 签名和 Android 构建与 Release 密钥库可用性。证书、描述文件、签名密钥、工具链路径见 [签名与工具链](signing-toolchain.md)。

```bash
python3 /Volumes/repository/github/GLory/GLory-v1.0/.agents/skills/glory-publish-test-patch/scripts/check_host.py
```

同时从可用的 `mcp__node_repl.js` 用 `@oai/sky` 读取 macOS Chrome 和 Transporter 窗口。具体操作见 [桌面分发](distribution.md)。桌面工具尚未装载时，发现并加载它，然后进入两个 app 的窗口验证。匿名 HTTPS 响应只验证网络路径，资源目录权限和同步成功报告仍由同步入口核验。SSH 失败时按下文区分网络和认证，也可以使用已获授权的网页 SSH。若本机签名失败，核对描述文件可解码及发布身份是否可见，按构建工具的钥匙串流程处理。若出现整个会话同时缺网络、真实签名与桌面能力的情况，先确认它是否位于 Mac 的本地 Codex 工作区。预检失败的能力要恢复并复核，仍可执行与该能力无关的只读检查。

## 鉴权

先用现有登录、系统钥匙串、已登记 SSH key 与签名配置。需要凭据时读取本机 `/Volumes/repository/github/GLory/auth.md` 中**对应服务**条目。“App Store Connect 的账号密码”用于 ASC 和 Transporter。“glory测试服google cloud账号密码”用于测试 GCP，Drive 现有会话同账号时可直接使用。“Google Drive resource maintenance”只用于现有资源同步工具所需的授权。“glory测试服 Supabase Apple ID 登录配置”用于测试项目的控制台及该项目所属数据库。Apple 沙盒购买账号、常用 Apple ID、正式服账号等各有用途。Drive 资源同步用仓库公开目录读取器。

将安全字段的填写限制在匹配的服务和已核对的域名。Apple 的 ASC 登录通常跳转到 `idmsa.apple.com`。Google 登录通常在 `accounts.google.com`。通过 Computer Use 填凭据时，优先使用 [本地登录辅助](../scripts/gui_login.mjs)，用法见 [桌面分发](distribution.md#登录与凭据)。辅助脚本从本地读取对应条目，核对应用、目标 URL、字段及当前账号后填写。工具调用文本只包含定位和填写逻辑。文件的原始内容、解析出的密码、验证码和含敏感值的界面、日志、命令参数均应保持私密。使用已授权凭据继续即可。遇到必须本人完成的设备推送、通行密钥、验证码、CAPTCHA 或安全接管时，报告准确服务、账号和屏幕可见挑战，只让用户处理该步骤。此前出现过 Google 数字匹配，实际数字以当前页面为准。

SSH 不通先判断网络超时还是公钥拒绝，核对当前测试 IP、已登记 key 与本机 SSH 配置。需要走 GCP 控制台时用桌面 Chrome 打开 [测试项目实例列表](https://console.cloud.google.com/compute/instances?project=project-60c72d94-b558-4e4f-992)，确认右上账号和项目 ID，再用 SSH 网页与其原生上传功能。保留主机密钥校验。用实例元数据查项目和外网 IP，并通过运行中的账号配置核对 Supabase。可运行：

```bash
curl -fsS --max-time 5 -H 'Metadata-Flavor: Google' \
  http://metadata.google.internal/computeMetadata/v1/project/project-id
curl -fsS --max-time 5 -H 'Metadata-Flavor: Google' \
  http://metadata.google.internal/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip
```

读取测试 VM 的 `/opt/glory/backend.env` 或运行进程环境时，仅输出项目匹配的布尔值或项目 ID，解析 Supabase URL 和数据库 DSN 的主机名/用户名。保留后台启动所用凭据。账号服务使用的应用模式标志可能是 `prod`，环境归属以 VM 项目、域名和数据库为准。正式 GCP 项目 `project-60d2cb8c-3b40-4f95-a67`、正式 Supabase `jiqctertgtxoabvyhbid` 和正式入口均在本流程范围之外。
