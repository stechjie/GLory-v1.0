# database/ —— 数据库结构的唯一真相

这里的 SQL 文件是 Glory 数据库结构的**唯一来源**。不在 Supabase Dashboard 上手点表。

理由和 `docs/CHECKS.md` 那套一样：手点出来的状态没人能复现。有了这些文件，
新建一个 Supabase 项目、换到 AWS RDS、或者在本机起一个 PostgreSQL，
都是把 001 → 002 → 003 依次跑一遍就还原出来。

## 规则

**编号只增不改。老文件永远不动。**

别的机器已经按老文件建过表了，回头改它会让两边对不上 —— 而且不报错，只是结构悄悄不一致。
要改结构就加新文件：

```
001_players.sql            ← 建好之后再也不动
002_player_bio.sql
003_player_identities.sql
...
012_add_players_avatar.sql ← 想给 players 加一列？加这个，不是回去改 001
```

这跟本地存档的做法是同一个概念，只是换了个地方：

| | 本地存档 | 数据库 |
|---|---|---|
| 版本号 | `SaveSchema.PROFILE_VERSION` | 文件编号 001 / 002 / … |
| 升级方式 | `migrate_profile()` 里加一段 | 加一个新 .sql 文件 |
| 老数据 | 读档时就地迁移 | 跑新文件时 `alter table` |

## 代价表（决定要不要"以后再说"时看这个）

| 操作 | 难度 |
|---|---|
| 加一张新表 | 🟢 零风险 |
| 加一列（可空或带默认值） | 🟢 PostgreSQL 里瞬时完成，不锁表 |
| 给已有列加 `not null` | 🟡 要先给老数据回填 |
| 改一列的**含义** | 🔴 要写数据迁移脚本 |
| 改主键 / 改外键指向谁 | 🔴🔴 要动所有表 |

最后一行就是 `player_id` 必须在第一天定死的全部理由（见 `docs/账号系统RFC.md` 第四节）。

## 内容 id 会改名，数据库要跟着改

数据表里的 id 不是永恒的。`SaveSchema.PET_ID_RENAMES` 里就留着一次：
`pet_duck` → `pet_rabbit`（美术做完后改的名）。

本地存档靠读档时改写来处理。**数据库里存的 id 同样要改**，否则玩家会拥有一个
数据表里已经不存在的东西。那也是一个新编号文件，例如 `0XX_rename_pet_ids.sql`。

这件事直接关联 `docs/联机审计与整改方案.md` 的 `C11`（数据表哈希校验）——
两边表对不上时，现在**没有任何机制能发现**。

## 怎么跑

Supabase Dashboard → SQL Editor，按编号顺序逐个执行。
以后接了 Supabase CLI 再改成 `supabase db push`。

## 当前清单

| 文件 | 内容 |
|---|---|
| `001_players.sql` | 账号本体。`player_id` / 显示名 / 时间戳 |
| `002_player_bio.sql` | 玩家自愿填写的展示资料。性别 / 生日月日 / 地区 |
| `003_player_identities.sql` | 登录方式 → `player_id` 的映射。**不存任何凭证** |
| `004_profile_display.sql` | 玩家资料的展示字段。头像 / 头像框 / **好友码** / 改名冷却 / 签名 / 三个可见性开关 |
| `005_friends.sql` | 交友系统。好友关系 / 拉黑 / 请求日志 / 在线状态 |
| `006_room_visits.sql` | 房间访问记录。「最近一起玩过」的同房关联 |
| `007_chat.sql` | 好友私聊。会话 / 消息 / 已读游标。仍是好友时每对只存最近 200 条；删好友后再留 30 天 |
| `008_announcements.sql` | 公告。**管理员在 Supabase 后台直接改行**（这一张是例外，见文件头）；账号服务器只写 problem 列。撤下不删 |
| `009_wallet.sql` | 账号钱包与流水。钻石**分付费 / 赠送两列**、黄金一列；流水只追加。附 `grant_diamonds()`，手工发放的唯一入口 |
| `010_shop.sql` | 商城归属与订单。归属存**内容 id**不存商品 id；订单幂等键 `(player_id, client_order_id)`。原来给充值留的 `external_id` 与唯一索引已被 `040` 删掉（充值另开了 `iap_orders`） |
| `011_loadout.sql` | 出战种族搬到账号服务器（`players.selected_races`）。出战名片要给它盖章，账号服务器得先知道它。只管格式，「必须几个」归战斗服务器 |
| `012_mail.sql` | 系统邮件。一封群发只存一行，读 / 领 / 删才在 `mail_states` 落行；`wallet_ledger` 加 `mail_id`。附 `send_mail()` / `send_mail_all()` / `withdraw_mail()`，**管理员只走这三个函数**。邮件行不删 |
| `013_match_history.sql` | 对局历史。战斗服务器签名的战报，按 `match_uid` 去重；一局六个座位 |
| `014_ranked.sql` | 排位分、信誉分与信誉事件。段位不存，是分数切片 |
| `015_ranked_seasons.sql` | 赛季、赛季奖励、赛季归档。附 `settle_season()`，幂等靠认领 `settled_at` |
| `016_bans.sql` | 封号。附 `ban_player()` / `unban_player()`（按好友码）；`ban_refresh_handoff` 寄存被封期间续期换出来的凭证（为什么见文件内）。设计见 `docs/运营后台设计.md` |
| `017_account_deletion.sql` | 注销 = 删资料、留账目。`erase_player()` 删资料与社交、换好友码，账目保留；`players.deleted_at` |
| `018_admin.sql` | 网页运营后台：管理员名单、发钱的审批、只追加的操作记录；附 `grant_coin()` |
| `019_world_chat.sql` | 世界频道消息（7 天，删除打标记）、禁言（只管世界频道，附 `mute_player()` / `unmute_player()`）、举报（证据服务器当场复制）；`erase_player()` 重定义为多删世界频道发言。设计见 `docs/聊天系统设计.md` 批次 E |
| `020_room_invite.sql` | 房间邀请好友。**不建表** —— 邀请是 `chat_messages` 上 `kind='room_invite'` 的一条私聊，加 `kind` / `payload` 两列（🟢）。红点 / 音效 / 未读 / 断线补拉全部复用 007 的链路。设计见 `docs/交友系统设计.md`、`docs/聊天系统设计.md` |
| `021_prep_skin.sql` | 棋盘皮肤：`players.prep_skin`（null = 默认），只有自己看得见、不进出战名片。设计见 `docs/棋盘皮肤.md` |
| ~~`022`~~ | **作废，编号不再使用**（2026-09-29）。原来给 `player_presence` 加 `room_started`（房间开打了没），线上一次都没跑过就撤了：房间开没开局由战斗服务器在加入时判，不进数据库。本机跑过的库多一列不影响，想清掉就 `alter table player_presence drop column room_started`。下一个新文件从 `023` 起，免得跑过旧 022 的库把新 022 当成已跑 |
| `023_match_settlement.sql` | 对局历史的「详细战况」：`match_records.settlement`（jsonb，🟢，null = 之前打的局），存结算面板那份升级石 / 总金币 / 最后一战逐棋子统计。战斗服务器签进战报 |
| `024_seven_day_login.sql` | 七日累计登录领取记录；玩家与天数、玩家与游戏日均唯一，奖励与记录在同一事务完成 |
| `025_analytics.sql` | 运营数据第一批：在线人数采样（15 秒一行，没有行 ≠ 0 人）、每人每天活跃、内部账号标签；`erase_player()` 重定义为注销时多删每日活跃记录与标签。设计见 `docs/运营数据.md` |
| `026_client_events.sql` | 运营数据第二批：游戏上报的事件（教学步骤、对局、战斗播放、报错、帧率），主键 (player_id, event_id) 去重；**客户端说的，只做统计**；`erase_player()` 重定义为多删这一张。设计见 `docs/运营数据.md` 第六节 |
| `027_ranked_reward_receipts.sql` | 排位结算回执；与积分、钱包流水在同一事务写入，供玩家结算页读取实际到账金额 |
| `028_ranked_five_tiers.sql` | 赛季归档与奖励按五档口径结算；不重写旧赛季归档。部署前核对当前赛季 0–4 档奖励配置 |
| `029_pet_draw.sql` | 钻石宠物抽取记录与每账号保底进度；抽取、钱包、归属在同一事务中完成，客户端抽取 ID 防重复扣费 |
| `030_chat_party_invite.sql` | 放宽 `chat_messages.kind` 的 check 约束，放行 `party_invite`（组队邀请私聊，见 020 预留的那句话）。**这是 10-07「排位里邀请好友 → HTTP 500」的根治**：代码先加了 kind、迁移没跟上，insert 被约束拒绝、异常冒到接口层。顺带补 `party_invite` 的部分索引。写法带 `if exists` / `if not exists`，手工执行两遍也安全 |
| `031_crimson_grandfather.sql` | 赤律族改成「商城集齐 8 个棋子解锁」：给**第一次执行时已存在**的账号补发种族 + 8 个棋子（source = grant）。`one_time_grants` 记一笔，重跑整段跳过，不会白送给之后的新玩家。**必须先于新的 `data/shop.json` 部署** |
| `037_progression.sql` | 账号等级与升级事件、森卫突破标记；旧账号的一次性种族补发。先按编号执行 `032`–`036`，再运行本迁移，最后部署新商城目录与服务端。重跑不会给新账号补发旧种族。 |
| `038_ranked_tier_floors.sql` | 段位门槛改成每段上限 100 / 200 / 400 / 800 / 1600（初誓 0–99 … 荣耀之冠 800 起）：重定义 `settle_season()` 归档那段 case（其余同 028）；把 037 按旧门槛写死的星铸保底 300 改成 200，并给 200 分以上的人补记突破。玩家平时看到的段位由 `ranked.TIER_FLOORS` 现算、更新账号服务器就变；**这个文件管赛季结算发奖与保底，必须在 `037_progression.sql` 之后、更新账号服务器之前跑**。可重复执行，不用重启 |
| `040_iap.sql` | 充值（真钱买钻石）：`player_wallets.diamond_debt`（欠账，有欠账时付费 / 赠送两列一定是 0）、流水 currency 放行 `diamond_debt`；`iap_orders`（真钱订单，幂等键 `(player_id, client_order_id)`、去重键 `(platform, external_id)`，永不裁剪）；`iap_first_bonus`（首充资格）；删掉 010 在 `shop_orders` 上的充值预留。🔴 **必须在更新账号服务器之前跑**：新代码读钱包就要 `diamond_debt`，漏跑的话商城、抽宠物、邮件领取、七日登录一起 500。跑完重启账号服务器。可重复执行。039 编号留给图鉴同步（还在 worktree 里没提交）。设计见 `docs/充值系统设计.md` |

| `041_ranked_reward_coin_limit.sql` | 排位奖励回执金币上限由15放宽到20，与胜利15–20金币保持一致。旧约束会使整份战报、六名玩家积分/钱包/经验回滚。可重复执行，不改余额、不补造战报。更新账号服前先执行；仅更新客户端不生效。 |
| `042_skin_draw.sql` | 樱花祈愿：钻石抽棋盘皮肤碎片。`skin_draw_progress`（每人每张皮肤的碎片数与抽数）、`skin_draws`（每一抽的回执，`(player_id, client_draw_id)` 防重复扣费）。集满 10 片在同一事务里发皮肤归属。🔴 **必须在更新账号服务器之前跑**，并且和新的 `data/shop.json`（樱花登记成要归属）一起部署。可重复执行。设计见 `docs/樱花祈愿.md` |
| `043_invites.sql` | 邀请码：`player_invites`（被邀请人一辈子一行，码用的是 `players.friend_code`、表里只存 player_id）。被邀请人达到 `GLORY_INVITE_REWARD_LEVEL` 级时账号服务器在同一事务里给两边各发一封带钻石的邮件；邀请人拿满上限 / 已注销记在 `inviter_skipped`（客服要的）。上限、窗口刻意不进约束（在 .env）。🔴 **必须在更新账号服务器之前跑**。可重复执行。设计 2026-11-03 拍板，见文件头 |
| `044_redeem_codes.sql` | 兑换码：`redeem_codes`（通用码与单次码同表；`max_uses` 这里建成必填，045 放开成可不限）、`redeem_claims`（码×人唯一、同 campaign 一人一条，campaign 由触发器从码上抄，码的 campaign 冻结）；附 `create_redeem_code()` / `create_redeem_batch()`（12 位、整批同一 campaign）/ `withdraw_redeem_code()` / `withdraw_redeem_campaign()`；`admin_requests.kind` 放行 `redeem_code`（建码走后台双人批）。🔴 **043 之后、更新账号服务器之前跑**；漏跑的话后台建码 500、启动自检报缺。可重复执行 |
| `045_redeem_unlimited.sql` | 兑换码可以不限人数（2026-11-04 用户定）：`redeem_codes.max_uses` 允许 null，`create_redeem_code()` 的 `p_max_uses` 传 null = 不限；收口靠截止时间和撤回。批量单次码不受影响。🔴 **044 之后、更新账号服务器之前跑**（测试服已跑过 044，只跑这个）；漏跑的话批准不限人数的码会报错。可重复执行 |
| `047_trial_cards.sql` | 体验卡：`player_trial_cards`（背包里的卡，同目标同天数叠一行）、`player_trials`（正在 / 已经到期的体验，到期提醒标记）、`trial_race_purchases`（每账号每种族每周 1/3/7 天各一次，北京时间周一重置）、`trial_card_ops`（获得 / 购买 / 使用 / 出售流水，永不裁剪，`client_op_id` 防重复）；`pet_draws` / `skin_draws` 加 `trial_target` / `trial_days` 两列并放宽结果约束（没抽中可以只给卡）。🔴 体验**不进** `player_entitlements`。🔴 **必须在更新账号服务器之前跑**，漏跑的话抽奖、背包、存种族 / 换皮肤 / 出战名片一起 500，启动自检会报缺。可重复执行。规则见 `backend/app/trial.py` |
| `048_chat_sticker.sql` | 聊天表情（2026-11-30）：**不建表**，放宽 `chat_messages.kind` 与 `world_messages.kind` 的 check 约束放行 `sticker`，世界频道的 `world_body_length` 给 sticker 一个 1–32 字的分支（body 是服务端写的「[表情：xx]」）。表情要不要解锁走 `data/shop.json` + `player_entitlements`，这里不加东西。🔴 **必须在更新账号服务器之前跑**，漏跑的话私聊 / 世界频道发表情 500，启动自检会报缺。可重复执行。设计见 `docs/聊天系统设计.md`「表情」一节 |
| `049_season_pass.sql` | 赛季通行证（2026-11-30）：`player_season_pass`（一个人一季一行：经验、VIP 档 0/1/2、谁给的、满级宝箱领了几个）、`season_pass_claims`（领过的格子，主键 = 玩家 + 赛季 + 等级 + 轨，挡重复领取；`auto` = 赛季结束自动补发）、`season_pass_settlements`（赛季结束补发的进度）；`admin_requests.kind` 放行 `season_pass`（后台申请发 VIP）。赛季本身不建表，和排位共用 `ranked_seasons`。🔴 **必须在更新账号服务器之前跑**，漏跑的话对局照常（通行证经验在保存点里，只记日志），但通行证页和后台发 VIP 500，启动自检会报缺。可重复执行。设计见 `docs/赛季通行证设计.md` |
| `050_season_tasks.sql` | 通行证任务（2026-12-01）：`player_season_tasks`（一个人领到的一个任务一行，主键 = 玩家 + 赛季 + 每日 / 每周 / 赛季 + 哪一天 / 哪一周 + 第几个；`spec` 是发出时的内容快照，改配置不影响已发的；`rerolls` 换过几次；`seen_at` 完成提示弹过没有）。过期的每日 / 每周任务 35 天后定时删。🔴 **必须在更新账号服务器之前跑**，漏跑的话对局照常（任务进度在保存点里，只记日志），但任务页 500，启动自检会报缺。可重复执行。设计见 `docs/赛季通行证设计.md` 第十节 |
| `051_season_pass_purchase.sql` | 通行证真钱购买 + 钻石买等级（2026-12-01）：`iap_orders` 加 `pass_season`（下单时的赛季）、`pass_tier_before` / `pass_tier`（开通前后的档位，空 = 没开成、给了等值钻石）、`pass_bonus_xp`（送的经验，退款减回）；`player_season_pass` 加 `levels_bought`（这季用钻石买了几级）。🔴 **必须在更新账号服务器之前跑**：新服务器读订单时带这几列，漏跑的话**所有充值（包括钻石）**建单、入账都 500，启动自检会报缺。可重复执行。设计见 `docs/赛季通行证设计.md` 第十一、十二节 |

**真库测试**：`backend/tests/pg_harness.py` 能在本机 PostgreSQL 上把这里全部文件跑一遍再测（设 `GLORY_TEST_PG`，只许本机）。
见 `docs/运营后台设计.md` 第七节。

## 一条硬规则

**所有表一律 `enable row level security` 且默认零 policy。**

Godot 不直连 Supabase，一切经过 FastAPI（用 secret key，绕过 RLS）。
零 policy 意味着通过 Data API 谁都读不到。需要客户端直读时，
为那个具体场景单独加 policy —— 不要一开始就开口子。

配套：建项目时 `Automatically expose new tables` 必须关掉。

041线上迁移的完整命令、事务保护与验证方法见 [服务端AI执行指引](../docs/运维_041排位奖励数据库迁移_AI执行指引.md)。
