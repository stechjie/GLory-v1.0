# 通过桌面 Computer Use 分发

本项目按用户指定，通过桌面 GUI 上传 TestFlight 与 Drive。Apple 上传用 macOS Transporter，TestFlight 管理和 Drive 上传用桌面 Chrome。网页动作走 `@oai/sky`，不依赖 Chrome 扩展、浏览器插件、DOM 自动化或商店/Drive 上传 API。插件 ID 是 `computer-use@openai-bundled`。新会话若需要显式启用，用 `[@Computer Use](plugin://computer-use@openai-bundled/)`。使用当前安装的 Computer Use 指南，若未列入会话技能可在 `/Volumes/repository/codex/home/plugins/cache/openai-bundled/computer-use/` 中查当前版本的 `skills/computer-use/SKILL.md`。

## 操作与恢复

通过 `mcp__node_repl.js` 初始化，工具发现中的名称为 `mcp__node_repl__js`。若内核因超时或空闲复位，重新导入并读现有页面状态，已开始的外部任务继续跟进。

```js
globalThis.sky = (await import("@oai/sky")).sky;
var chrome = "com.google.Chrome";
var transporter = "com.apple.TransporterApp";
nodeRepl.write((await sky.get_app_state({app: chrome, disableDiff: true})).text);
```

只输出任务相关界面行。操作后读最新的 AX 树，索引会随页面变化。输入 URL 可用地址栏和 `sky.paste`，中文说明可用真实粘贴或键入触发前端 input。遇到 AX 找不到操作或没反应时从最新截图定位实际按钮。截图仅在不含敏感内容时输出。

```js
var state = await sky.get_app_state({app: transporter});
var fs = await import("node:fs/promises");
var {fileURLToPath} = await import("node:url");
if (state.screenshot) {
  await nodeRepl.emitImage({
    bytes: await fs.readFile(fileURLToPath(state.screenshot.url)),
    mimeType: "image/png"
  });
}
```

`Sky Computer Use service startup request failed` 时，先重新初始化 `@oai/sky`，用 bundle ID 查询实际窗口，然后按当前 Computer Use 指南检查工具和桌面连接。短暂失败恢复后回读之前已开始的操作。遇到长期不可用或站点受限时保留上传所需的已签名文件和当前进度，说明具体失败与接管点。轮询间隔放在独立等待调用，避免把长 sleep 写进默认 30 秒的 REPL 调用。

## 登录与凭据

ASC、Transporter 及 Drive 优先复用已登录窗口。需要登录时用新鲜界面状态选目标登录账号和安全输入。Mac 本地 `node_repl` 可用辅助脚本检测三个凭据段是否齐备，输出只有布尔值。

```js
var login = await import("file:///Volumes/repository/github/GLory/GLory-v1.0/.agents/skills/glory-publish-test-patch/scripts/gui_login.mjs");
nodeRepl.write(await login.checkLoginSources());
```

`name` 取 `apple`、`googleTest`、`supabaseTest`。从实际登录窗口提取元素索引，把 `app` 指向 Chrome 或 Apple 的 Transporter，并选择 `field: "email"` 或 `field: "password"`。调用 `login.fillLoginField(sky, {name, app, field, elementIndex})` 后，根据未含敏感值的界面状态提交登录。辅助脚本不会自动提交。若 UI 改版导致校验失败，复查域名和账号后走 [鉴权说明](access.md#鉴权) 的同调用读取与填写方式。账号选择、双重验证和服务权限根据实际登录结果处理。每次新 REPL 初始化 `@oai/sky` 和本模块。

## iOS 上传与测试组

- 打开 Transporter，确认本机登录、Provider 和 App。点击“添加软件包”，文件选择器按 `super+shift+g`，输入本次 `ipa-result.json` 的绝对路径，等待 `GoToWindow` 的 `PathTextField` 出现。先聚焦当前字段，再用 `sky.set_value` 输入绝对路径，回车后重新取 AX 树。回读文件名与大小，打开。候选完成 ITMSP 准备后确认主行显示本次版本、构建号及 App ID `6811578280`，再点“交付”。新行或按钮不在 AX 树中时用当前截图。记录 Transporter 交付结果和警告内容。
- Chrome 中进入 [GLory TestFlight iOS 构建列表](https://appstoreconnect.apple.com/teams/8f36911c-463e-47f9-8f5d-278cb5cfd98f/apps/6811578280/testflight/ios)。交付后先看“构建版本上传”和构建表。页面不自动更新时确认在正确 ASC 标签页，再用 `super+r` 刷新这一个标签页。等目标构建完成处理，记录构建详情 UUID；仅以目标构建对应行操作，避免把新说明或群组写到旧版本。发生缺出口合规信息、包被拒等情况，根据该构建的真实状态和已有合规资料处理。需要新答案时引用平台具体要求。
- 先添加现有内部组 `GLory 内部验证`（`90dd8f53-b157-49c4-b899-8da72091b76a`）。进群组的“构建版本”验证目标构建确实在组内。
- 再添加现有外部组 `Glory tester`（`77fbf129-88aa-4489-98a0-658698cd4fcf`）。目标用户明确要求外测，按实际状态填写“测试内容”并提交 **TestFlight Beta App 审核**，或在已获批且需要显式启动时点“开始测试”。保留已有组、公开邀请和成员。说明按本次改动写，例如要求验证测试服登录、进房及本次改动。若 `set_value` 后表单显示文字但提交仍灰，聚焦并使用 `sky.paste` 替换文本，让页面接收实际输入事件。确认界面、目标构建及状态后继续。遵循 Computer Use 对当前 UI 操作的要求。
- 分别回读两个群组的“构建版本”中该 UUID 的状态。外部组需已可测试；总构建表的“正在测试”可能只反映内部可用。到外部组回读公开邀请启用状态、邀请限制及 URL，常用链接 `https://testflight.apple.com/join/W2p1ukJp`。新构建待审时报告“已提交外测审核”及当前状态，继续轮询。只在目标构建已可外测时将二维码页面的 iOS 版本标为可用。

## Android 上传与回读

- 用桌面 Chrome 打开 [GLory-v1.0 Drive 目录](https://drive.google.com/drive/folders/1xjn5Hpa4AzSS8v7hgECEZstHb3dG6m11)。从账号菜单/AX 回读确认是 `bytegamesg2025@gmail.com` 且目录 ID 正确。使用本次 `apk-result.json` 的真实产物，可先在项目发布目录给同一字节创建版本化文件名 `Glory-<version>-<versionCode>-android.apk`。已存在同名文件先查版本、大小与归属，避免制造重复文件。
- 点“新建 → 上传文件”。等系统选择器打开再按 `super+shift+g`，确认路径输入框可用后输入绝对路径，回车定位文件，回读选中文件的名称和大小，点“打开”。Chrome 打开对话框的路径输入有时不接收快捷键。等 `PathTextField` 出现，点当前输入框后用 `sky.set_value` 设置绝对路径。回车时系统可能保留上一次选中的旧包，务必确认新 APK 所在行的 selected 状态。用 AX 或截图确认本次文件进入上传队列。
- 保持 Drive 标签页打开，轮询上传条直至“已完成 1 项上传”或等价完成状态。上传期间可以切换到 ASC，但刷新前要确认选中的是 ASC。ETA 波动时看已传字节。失败或存储不足先确认本次目标不存在、可用空间和可重试动作。保留历史文件和目录既有权限。
- 在目录回读实际文件和大小，必要时用文件资料、预览地址或共享弹窗读取 file ID 与链接，例如 `https://drive.google.com/file/d/<file-id>/view`。若通过共享继承权限，记录现有状态。Drive 容量 UI 通常以 MiB 计算但显示 MB，精确字节与 SHA-256 以签名 APK、本地和测试站下载验证为准。保存新 Drive 链接到发布证据。

## Drive 额度、重试与链接

- 主账号剩余空间小于 APK 时，在已登录的 Chrome Google 账号菜单核对项目备用账号 `bytegamein@gmail.com`。只有目录 ID 与原项目相同、会话身份正确、页面提供上传动作且有足够额度时，才用此账号上传。继承既有权限并在交付中记录所用账号。
- ETA 波动期间记录上传字节。进度回退时先等 Drive 自行恢复。明确显示「上传失败」时，重读目录确保当前文件未完成，再点当前上传面板的「重试」。如果 AX 按钮没生效，用最新截图定位圆形重试控件。验证新队列已经实际推进。保持 Drive 页开启。可用 `super+n` 单独为 ASC 开窗，以免错刷新 Drive。
- 上传完成后从正确行打开「共享」对话框，核对继承的可用访问权限并点击「复制链接」，关闭对话框。在 Chrome 地址栏 `super+l`、`super+v`，从受控的 AX 输出提取 `drive.google.com/file/d/<id>/view`，再按 Escape。在新标签页打开此链接回读文件名。选择行工具栏偶尔未真正复制，优先用共享对话框。
- Google Drive 连接器仅作为当次发布明确授权的备用方式。先验证 GUI 未完成且同目录无新文件，再读取 Google Drive Skill，核对连接器身份与目录权限。发现 `mcp__codex_apps__google_drive_upload_file` 后，将同一份签名 APK 的绝对路径传给 `file_uri`，原目录 ID 传给 `parent_folder_id`，版本化文件名传给 `file_name`。若连接器无法读取本机文件或超过限制，保留签名包和当前进度以便恢复。
