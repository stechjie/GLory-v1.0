# 二维码下载页发布

固定入口是 `https://test-api.gogoglory.com/beta/`。现有二维码 `GLory-v1.0/deploy/beta-site/invite-qr.png` 只编码这个入口。两端版本变化由页面配置控制。Android 的页面模式是 `apk`，使用同站公开下载；Google Drive 保存同一 APK 供直接分享。iOS 使用已验证的外部测试 URL。

## 上线前

- 阅读 `deploy/beta-site/README.md`。公网直接用 `curl -fsS` 保存当前 `/beta/config.json` 到本次发布目录并记录 SHA-256，核对当前标签、下载路由和 URL。确认当前测试服务身份、目录、磁盘空间、Caddy 已将 `/beta/*` 映射至 `/opt/glory/public/beta`。站点已配置时只更新 APK 和 config。
- 将本次结果 JSON 指向的 APK 和下述脚本传到已核对的测试 VM 的发布目录，例如 `/home/nins17121/Glory/delivery/<本次发布ID>/`。可用 SCP、rsync 或 GCP SSH 网页文件传输进行服务器部署，Drive 上传仍按 GUI 完成。中断续传后重新校验整包。

[发布脚本](../scripts/beta_release.py) 预先校验测试 GCP 项目。 `stage-apk` 核对大小和 SHA-256，在现有站点发布目录内原子放入版本化 APK。同名同内容可复用。同名异内容停止。

```bash
sudo python3 beta_release.py stage-apk "$uploaded_apk" \
  --version "$android_version" --build "$android_build" \
  --sha256 "$apk_sha256" --size "$apk_size"
```

- 在 VM 以外经 HTTPS 下载新版本 APK 并比对完整 SHA-256 和大小。可流式执行 `curl -fsS --retry 2 "$apk_url" | shasum -a 256`，开启 shell 的 `pipefail`。结合 HEAD 的 Content-Length 或真正下载后的文件大小，记录公开下载反馈。远端暂存目录里的哈希相同仍需通过此检查。Mac 链路持续过慢时，可从测试 VM 用公开 HTTPS URL 流式读取整包并核对 SHA-256，再从 Mac 对同一公开 URL 发起头、中、尾三个 Range 请求并比对确定边界处的实际字节与 Content-Range，注明完整读取与分段抽查各自来源。若返回 404，检查 Caddy 根及 APK 是否实际放入 `/opt/glory/public/beta/downloads/`。
- 确认对应 Drive 新文件已回读，ASC **两个组**的本次构建均已可测试，且外部组的公开邀请仍可使用。录入实际核验过的版本、组状态和链接。若外测待审且旧版仍适用，保留当前可用配置。需要对不兼容旧版本提示等待时按 beta README 使用 `ready: false` 或合理的 `pending_version`，确保页面不把等待审核的新版本标成已可下载。

## 原子切换与回读

用本机之前保存的公开 config SHA-256 执行，避免覆盖并发更新。参数使用刚读回的外测 URL 和本次实际构建。

```bash
sudo python3 beta_release.py publish \
  --version "$android_version" --build "$android_build" \
  --sha256 "$apk_sha256" --size "$apk_size" \
  --ios-version "$ios_version" --ios-build "$ios_build" --ios-url "$external_url" \
  --expected-config-sha256 "$previous_config_sha256"
```

脚本检查 APK 完整本地哈希和公网 Range 响应，保存上一版 config 并原子更新。公网 config 回读失败则恢复备份内容。脚本的参数来自操作者的验证证据，TestFlight 内外部状态仍应从 GUI 回读。若发现 config 并发变化，重读新旧版本和状态后决定是否继续，避免回退到较旧包。

从测试站公网回读 `/beta/config.json`、`/beta/?manual=1` 以及 iOS/Android 手机路由。常见静态 HTML 原先写有旧版本，等待页面异步取得 config 再验 UI。运行 `node --test deploy/beta-site/*.test.mjs` 核验路由和语言。验证实际二维码可识别并指向固定入口，若目标地址沿用，复用同一二维码 PNG。需要检查服务端实际图片时下载 `/beta/invite-qr.png`，用本机可用的二维码解码器或手机识别。若链接配错或平台状态改变，按实际兼容性回滚 config 或显示等待，避免恢复不能进服的旧配置。

把公开 config 按本次已经验证的字段同步到 `GLory-v1.0/deploy/beta-site/config.json`，保留其他本地改动。报告中给测试者 `/beta/`、本次 Android Drive 链接、Android 直链、TestFlight 外部邀请和两个版本号。
