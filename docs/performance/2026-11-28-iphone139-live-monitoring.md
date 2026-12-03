# GLory iPhone 139 晚间发热采集

## 当前状态

- 用户已授权：iPhone通过Mac连接，持续监控GLory发热；必要时构建覆盖安装，用户亲自对局；保持原有画质。
- 手机：iPhone 17，USB UDID `00008150-00041D183C92401C`，bundle `com.superforge.glory`，最终安装版本实读 `1.0.2 (139)`。
- 开始时CoreDevice读到137，安装前的InstallationProxy独立读回已是139，再次CoreDevice确认139。本会话没有执行覆盖安装或修改游戏源码。
- 采集于北京时间2026-11-28 20:58:07启动，计划最长90分钟，约22:28结束。
- 截至约21:06，CPU、整机GPU、物理内存、电池和energy流持续更新；进程GloryIOS PID57881。
- 最后手机截图为TestFlight 139首次启动说明页，尚待点“继续”进入游戏。当前引擎资源和回合样本为0，不能把说明页的极低CPU/GPU当作游戏性能改善。
- 用户已被告知可点“继续”进入大厅并亲自排位；感觉明显发热时提供回合和备战/战斗阶段即可。

## 活动记录与结束

本轮控制记录：`/Volumes/repository/github/GLory/build/iphone-monitor-20261128-evening/active-session.json`。

原始记录：`/Volumes/repository/github/GLory/build/iphone-thermal-136-20261127/normal-custom/match139-20261128evening/`。

- 主采集host PID98771，system PID98829，Apple热轨PID98831，sidecar PID389；恢复时必须现场核对，PID可能失效或复用。
- 正常停止：在原始记录目录创建`stop-recording`，待主采集退出和热轨回传完成后，再创建`stop-sidecar`。
- `resource-marker.json`保存原诊断开关字节；主采集finally恢复并读回，结果为`marker-verified.json`。断线后可通过`capture139.py restore`重试还原。
- 原始热轨可能仅在停止后回传，保持sidecar至回传结束。原生trace缺模板时使用`thermal-sidecar-recovery.json`中的离线导入命令；不得覆盖原始文件。
- Mac已使用caffeinate绑定主采集进程防止空闲睡眠；USB断开仍会影响采集。

## 数据口径和实际限制

- 主有效游戏日志是`resource_perf.jsonl`，采集后去重为`engine-resource.jsonl`；旧`iphone_perf_127.jsonl`已经陈旧。旧system summary中的game_samples=0不是当前游戏采集的判据。
- `sidecar-coverage.json`每30秒检查CPU/GPU样本年龄、实际PID、引擎UTC和回合事件，不把“进程还活着”当“数据还更新”。
- HouseArrest用于读取游戏资源日志及脱敏网络阶段事件，避免旧devicectl中途读回失败。
- CPU以单核100%为单位；GPU为整机，不是应用独占；energy字段不换算成瓦特或温度。
- USB供电且正在充电（起始约77–79%）；这是比较条件，不能把电池温度或机身摄氏温度补写出来。
- Apple Thermal State已经连接真实物理iPhone并进入recording循环；截至21:06尚未结束并导出Current热区间，所以当前档位未验证。旧137同工具链在停止后约3秒才落盘atrc。当前缺iOS27.2.1匹配符号缓存的日志须保留，不能据此直接判定热状态失败。
- 仅当前用户真实对局完成后，才能评价139连续运行的发热改善。

## 已核实的优化与下一步热点

139与138的BattleRenderer/BattleVfx/StatusVFXController/PrepScreen/PrepUI/PrepLawnFx/GameState等持续性能源代码一致；139还含加载灰屏和队友断线升级石历史修复。

138相对137主要新增iOS备战圆盘网格缓存与单张战场背景预取。旧固定R13同机ABBA/BAAB：CPU58.379→48.091%，整机GPU55.524→45.867%，FPS59.818→59.854，315秒均Nominal；只是固定场景证据，不能外推本轮整局。

优先对齐本局宝物三选一窗口的负载。旧单项筛查三卡使CPU增加约11.74百分点、GPU增加约23.49百分点；TreasureCardFrame每帧重绘静态边框与多个圆盘。若本次命中，可评估缓存几何/拆分静态绘制，不能减少视觉效果。

旧猫/兔/蘑菇宠物包装切动作可能留下不可见循环run动画；需结合当前宠物类型及节点级证据验证，不能仅凭hidden_playing_animations总数断言浪费。主页面切换、加载宠物及子Viewport生命周期未发现确定残留漏渲染。

后续制作新包应继承139冻结source `/Volumes/repository/github/GLory/build/release-test-20261128-190412-7c68164b/source`，共享工作区缺少部分近期功能，不能从旧共享树整包回退。

## 本轮验证表

| 平台 | 验证状态 | 范围 |
| --- | --- | --- |
| Mac | 已实测 | 新采集适配与sidecar运行，CPU/GPU新鲜度可读；热轨结束导出待完成 |
| iOS | 已实测 | 139原生安装版本、正常启动到TestFlight说明页、系统性能流；真实对局未开始验收 |
| Android | 未验证 | 本轮无该平台执行路径，无游戏源码变更 |
| Windows / Steam | 未验证 | 本轮无该平台执行路径，无游戏源码变更 |
| 战斗服务器（无界面） | 未验证 | 本轮未部署或修改 |

## 保留的138审计分支

138最初成品审计因UID/import生成元数据差异失败。独立审查证明8份纹理字节及相关包内引用一致，报告保存在`build/iphone-monitor-20261128-evening/metadata-review/`；原失败证据及原审计器保留。发现手机已139后停止138安装准备，没有放宽原门禁或生成假通过回执。


## 21 回合采集结束与 140 交接

139 已完成 21 回合，官方热轨成功导出。完整数据在 `build/iphone-monitor-20261128-evening/analysis139/`。140 优化、覆盖安装和新的正式采集见同目录 [iphone140-thermal-optimization](2026-11-28-iphone140-thermal-optimization.md)。
