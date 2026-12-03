-- 048: 聊天表情（2026-11-30，backend/app/stickers.py，docs/聊天系统设计.md「表情」一节）
--
-- **不建表。** 表情是 chat_messages / world_messages 上 kind='sticker' 的一条消息：
-- payload 是 {"sticker_id": <int>}，body 是服务端写的「[表情：赞]」（旧客户端看得懂）。
-- 表情要不要解锁走商城目录（data/shop.json）+ player_entitlements，这里一行都不用加。
-- 房间 / 对局内的表情走战斗服务器转发，不落库（同那两处的文字与语音）。
--
-- 020 定下的规矩：新类型「只能靠先发迁移、再加客户端来引入」。030 漏掉这条 check
-- 导致组队邀请 HTTP 500 —— 所以和 033 一样，两张表的约束在同一个文件里一起放宽。
--
-- 🔴 **必须在更新账号服务器之前跑。** 漏跑的话私聊 / 世界频道发表情会 HTTP 500
-- （insert 被约束拒绝、异常冒到接口层），启动自检（app/schema_check.py）会报缺。
-- 写法带 if exists，手工在 Supabase 里贴两遍不会报错。

-- --------------------------------------------------------------------------
-- 私聊：第五种消息类型
-- --------------------------------------------------------------------------

alter table chat_messages
  drop constraint if exists chat_message_kind_allowed;

alter table chat_messages
  add constraint chat_message_kind_allowed
    check (kind in ('text', 'room_invite', 'party_invite', 'voice', 'sticker'));

comment on column chat_messages.kind is
  '消息类型：text=普通文本，room_invite=房间邀请，party_invite=组队邀请，voice=语音消息（payload 带 clip_id 与 seconds），sticker=聊天表情（payload 带 sticker_id）。';

-- --------------------------------------------------------------------------
-- 世界频道：放行 sticker，body 约束按类型分开
--
-- 表情的 body 是服务端写的「[表情：xx]」占位，限 1–32 字，理由同 033 的语音：
-- 挡死「表情 + 一段自由文字」这种半吊子形态。客户端传的 body 在路由里一律丢掉。
-- --------------------------------------------------------------------------

alter table world_messages
  drop constraint if exists world_kind_allowed;

alter table world_messages
  add constraint world_kind_allowed check (kind in ('text', 'voice', 'sticker'));

alter table world_messages
  drop constraint if exists world_body_length;

alter table world_messages
  add constraint world_body_length check (
    (kind = 'text' and char_length(body) between 1 and 100)
    or (kind = 'voice' and char_length(body) between 1 and 32)
    or (kind = 'sticker' and char_length(body) between 1 and 32)
  );

comment on column world_messages.kind is
  '消息类型：text=普通文本，voice=语音消息（body 是服务端写的「[语音 N″]」占位），sticker=聊天表情（body 是「[表情：xx]」占位，payload 带 sticker_id）。';
comment on column world_messages.payload is
  '类型相关的机器可读数据。text 为 null；voice 为 {"clip_id": <uuid>, "seconds": <number>}；sticker 为 {"sticker_id": <int>}。';
