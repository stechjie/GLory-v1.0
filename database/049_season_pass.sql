-- 049: 赛季通行证（2026-11-30，docs/赛季通行证设计.md，backend/app/season_pass.py）
--
-- 赛季本身不建新表：和排位共用 015 的 ranked_seasons（同一个赛季号、同样的开始 / 结束时间）。
-- 每季的奖励在 data/season_pass.json，只有账号服务器读。
--
-- 🔴 **必须在更新账号服务器之前跑。** 漏跑的话对局照常结算（通行证经验在保存点里，失败只记日志），
-- 但通行证页打不开（HTTP 500）、后台申请发 VIP 被约束拒（500）。启动自检（app/schema_check.py）会报缺。
-- 写法带 if not exists / if exists，手工在 Supabase 里贴两遍不会报错。


-- ============================================================================
-- 一、一个人一季的通行证
-- ============================================================================
--
-- 没打过这季的人没有行（读的时候当经验 0、免费档）。第一局拿到经验时建行。

create table if not exists player_season_pass (
  player_id        uuid not null references players(player_id) on delete cascade,
  season           int  not null,
  constraint season_pass_season_positive check (season >= 1),

  -- 这季累计经验。满级后照常累积（满级宝箱按它算）。
  xp               integer not null default 0,
  constraint season_pass_xp_non_negative check (xp >= 0),

  -- 0 = 免费，1 = VIP，2 = 豪华。只升不降（退款收回是以后的事，见设计第十一节）。
  tier             smallint not null default 0,
  constraint season_pass_tier_range check (tier between 0 and 2),

  -- 谁给的：gm = 后台申请批准，iap = 真钱购买（第 3 步）。tier = 0 时三列都空。
  tier_source      text,
  constraint season_pass_tier_source check (tier_source is null or tier_source in ('gm', 'iap')),
  -- gm = 后台申请编号；iap = 订单号。客服查「这个 VIP 哪来的」靠它。
  tier_ref         text,
  constraint season_pass_tier_ref_length check (tier_ref is null or char_length(tier_ref) <= 64),
  tier_at          timestamptz,
  constraint season_pass_tier_complete check (
    (tier = 0 and tier_source is null and tier_at is null)
    or (tier > 0 and tier_source is not null and tier_at is not null)),

  -- 满级宝箱已经领了几个（满级后每多 xp_per_level 经验一个）。
  overflow_claimed integer not null default 0,
  constraint season_pass_overflow_non_negative check (overflow_claimed >= 0),

  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  primary key (player_id, season)
);

alter table player_season_pass enable row level security;

comment on table player_season_pass is
  '赛季通行证：一个人一季一行。赛季号同 ranked_seasons.season。没打过这季的人没有行。';
comment on column player_season_pass.tier is '0 = 免费，1 = VIP，2 = 豪华。只升不降。';


-- ============================================================================
-- 二、领过的格子
-- ============================================================================
--
-- 🔴 **只领一次靠这张表的主键。** 领取事务先锁 player_season_pass 那一行再发东西、再插这里；
-- 两台手机同时点，第二个在锁上等到第一个提交，然后看见「已领过」。
-- level 不卡 100：以后某季改成 120 级不用跑迁移。

create table if not exists season_pass_claims (
  player_id  uuid not null references players(player_id) on delete cascade,
  season     int  not null,
  level      smallint not null,
  constraint season_pass_claim_level check (level between 1 and 500),
  track      text not null,
  constraint season_pass_claim_track check (track in ('free', 'vip')),
  -- true = 赛季结束时后台自动补发的，不是玩家点的。
  auto       boolean not null default false,
  claimed_at timestamptz not null default now(),
  primary key (player_id, season, level, track)
);

alter table season_pass_claims enable row level security;

comment on table season_pass_claims is '通行证领过的格子。主键挡重复领取。auto = 赛季结束自动补发。永不裁剪。';


-- ============================================================================
-- 三、赛季结束补发的进度
-- ============================================================================
--
-- 后台任务每 5 分钟看一眼：到点的赛季、这里还没有 finished_at 的，就把没领的东西发掉。
-- 一个人一个事务；中途崩了下次接着来（已发的有领取记录，不会重发）。

create table if not exists season_pass_settlements (
  season      int primary key,
  started_at  timestamptz not null default now(),
  finished_at timestamptz,
  -- 这一季补发了几个人（有东西发的才算）。
  players     integer not null default 0
);

alter table season_pass_settlements enable row level security;

comment on table season_pass_settlements is '通行证赛季结束补发：started_at 开始、finished_at 发完。';


-- ============================================================================
-- 四、后台申请放行 season_pass
-- ============================================================================
--
-- 和 044 同一个形状：语句完全合法，要到真 insert 那一刻才被约束拒 ——
-- 所以 app/schema_check.py 有一条探针专门核它。

alter table admin_requests drop constraint if exists admin_request_kind;
alter table admin_requests add constraint admin_request_kind
	check (kind in ('grant_diamonds', 'grant_coin', 'mail', 'redeem_code', 'season_pass'));
