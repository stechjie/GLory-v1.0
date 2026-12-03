# 累计补丁构建、发布和断点恢复

## 实际成功的 2026-12-03 流程（历史证据，不能当未来默认参数）

- 工作区 /Volumes/repository/github/GLory；运行目录 build/release-test-patch-20261203-069cf76d；目标 commit 069cf76dbe9e5c620933a68bed30a56f9b5df41e。
- Git 同步时保留不相关本地改动；Drive 最近同步 4862 个远端文件，downloaded=49, checked=589, skipped=4224, errors=[]。该次为下载，不是反向上传。
- Android 1.0.2(86)，iOS 1.0.2(144)，来自 2026-11-29 基线。正式发布者实际 base 以每轮 resolver 结果为准。
- Android 稳定导出 android/stable-export/android.zip / android.json；iOS ios/stable-export/ios.zip / ios.json。原始比较 ZIP、精简报告、导入及导出日志、材质报告同目录。
- Android 12,558,075 B，163 路径，SHA-256 0b827238244a0c3dabd2d6bc74dacd7e22bf8014d44edb6e244c7c051ffee320。
- iOS 12,555,247 B，155 路径，SHA-256 aebf3239bb13cece00e54801ff47c39cc148c74711e6cba1db1bf6aa112a9c21。
- release_id 4aadb4f2b03b4ec4944ce4fe11ba5317，internal seq 7，revision 156。发布前 12 个 /patches/ 历史文件完全覆盖；服务端上传 job 完成并逐个回读 CDN，正式 production 所查两端仍 seq 0。Mac 本地额外独立下载太慢未完成；真机未验。不得伪造历史验收。

## 正确恢复构建缓存

1. 在基线解析后的真实 archive 检查 base.export.json、baseline-lock.json、签名包、engine_version、preset policy、native inventory，基线 ZIP SHA-256。完整 stage 可用则独立克隆 stage/engine；同步本轮源码与 Drive 正本到克隆，按路径应用真实变更，保留未变文件的导入元数据与 .godot。避免复用来自其他平台/基线的 UID。
2. 只有 source-snapshot 时，从原始构建记录定位实际 Android 构建 stage，iOS 常有 patch-stage。保留缓存候选路径/来源/哈希证据；冷导出易将 FBX/GLB 动画、模型场景重新序列化，放大 diff。先做无变更导出，以完整基线比较字节与语义（检查不可变描述符、原始资源、依赖、运行挂载）；若不能证明等价，不要从其他 smoke stage 盲拷缓存。可复核旧缓存作为候选，但不得声明其 hash 等于 base 的 uid_cache.bin（历史两者不一致）。源 .import 恢复只允许改可证明相同资源的 UID，必须保留 [deps]/[params] 及合法文本；不要照抄历史临时脚本把 ZIP 中的 NUL 终止 remap 写入源 .import。
3. 在本轮隔离 stage 中复用仓库 export_patch.py 的 native/engine/preset 检查、verify_import、verify_model_materials、glory_slim.apply、verify_pack_export、retain_excluded_base_files 和 glory_patch.build。不可变项目文件差异、原始资源删除、SDK/native 变化都不是可忽略缓存问题。若通用导出器不能稳定复现，修复其可重复的构建逻辑并增加测试，不跳过保护。
4. 比较 ZIP inventory、类别、前 30 个最大文件、前一个累计 patch 与源码/资源 diff。真正变更的 .ctex/.scn/.gdc 必须保留，不能简单排除 .godot。检查原始基线加新补丁实际挂载的业务行为。修复点与累计旧修复要全部覆盖。
5. 本轮 stage、engine、export 目录独立；不要重写基线、删除旧包或覆盖旧发布证据。失败只新建导出目录或复用已验证成品。

## 上传与恢复命令示例

使用当前 run 的真实输出与基线；下面是发布代理在 Mac 本地调用项目已有函数的模式。执行前必须完成 SKILL.md 的 preflight、兼容和服务器检查。不能将这个示例不加校验当成发布脚本。

```python
from pathlib import Path
import sys, json, urllib.parse
sys.path.insert(0, "/Volumes/repository/github/GLory/GLory-v1.0/tools/workspace")
import glory_patch_nightly as p
token = p.token_from_keychain()  # 不打印
# 若 run/release-id.txt 已存在，先 GET 草稿/active，仅复用确切目标。
# 若不存在，POST drafts，立即保存 release_id，再上传。
# 对每个平台，取经过核验的 manifest 和 ZIP：
# query = urllib.parse.urlencode({"base_id": manifest["base_id"]})
# result = p.api("PUT", f"/admin/api/patches/automation/{rid}/artifacts/{platform}?{query}",
#                token, content=zip_path.read_bytes())
# 校验 result status=complete、size、sha256，再刷新 GET。
# 激活前复读 active、revision、两端 artifact、分发和共享 Hosting。
# p.api("POST", f"/admin/api/patches/automation/{rid}/publish", token,
#       {"expected_revision": verified_revision})
# 再 GET 确认 published / active=true。不可盲用之前的 revision。
```

服务端日志在 /var/lib/glory-patches/jobs/<job_id>.json；文件目录 /var/lib/glory-patches/blobs。超时只读查 job、草稿、active 和公网，不重复触发大文件全量校验。必要时从正确 VM 跑 scripts/patch_preflight.py 的 --verify-active，进行实际公网 CDN 全量字节回读和已安装版本免下载验证。

## 与完整测试环境 Skill 的边界

本技能覆盖测试服服务器部署和客户端 patch。完整签名包只有在 native/launcher/SDK 等导致不可 patch 或用户明确要求时才执行。引用的 access、build-deploy、distribution、qr、signing-toolchain、release-replay 及 deployment scripts 源自已安装 update-glory-test-environment Skill，使用仓库实际工具、运行环境和实时发布记录为准；历史版本号、旧路径、签名配置均需复核。
