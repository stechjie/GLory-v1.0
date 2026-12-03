-- 050: 通行证任务（2026-12-01，docs/赛季通行证设计.md 第十节，backend/app/season_tasks.py）
--
-- 每日 / 每周 / 赛季任务，做完自动给通行证经验（加到 049 的 player_season_pass.xp）。
-- 任务池在 data/season_tasks.json，只有账号服务器读。
--
-- 🔴 **必须在更新账号服务器之前跑。** 漏跑的话对局照常结算（任务进度在保存点里，失败只记日志），
-- 但任务页打不开（HTTP 500）。启动自检（app/schema_check.py）会报缺。
-- 写法带 if not exists，手工在 Supabase 里贴两遍不会报错。


-- ============================================================================
-- 一个人领到的一个任务
-- ============================================================================
--
-- 不是玩家一上线就建：第一次打开任务页、或者那天第一局结算时才发（懒发）。
-- 发的时候把这个任务**当时的内容**（条件、目标、经验、文字）整份存进 spec ——
-- 之后改 data/season_tasks.json，已经发出去的任务不变，下次刷新才用新规则。
-- 不然改一次数字，做到一半的任务会突然变难或突然完成。
--
-- 每日、每周没做完就作废（2026-12-01 用户定：周任务也不保留）—— 不删行，只是过了那一天 / 那一周
-- 就不再读它。旧行由 season_tasks.prune 定时删（留 35 天给客服查）。

create table if not exists player_season_tasks (
  player_id    uuid not null references players(player_id) on delete cascade,
  season       int  not null,
  constraint season_task_season_positive check (season >= 1),

  -- daily = 每日，weekly = 每周，season = 赛季任务（整季一份）。
  period       text not null,
  constraint season_task_period check (period in ('daily', 'weekly', 'season')),
  -- daily = 那一天（游戏时区，YYYY-MM-DD）；weekly = 那一周的星期一；season = 固定写 'season'。
  period_key   text not null,
  constraint season_task_period_key check (
    (period = 'season' and period_key = 'season')
    or (period <> 'season' and period_key ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$')),
  -- 第几个（每日 0-2、每周 0-4、赛季任务按配置顺序）。
  slot         smallint not null,
  constraint season_task_slot check (slot between 0 and 49),

  -- 发出时的整份内容：id / metric / mode / race / per_match_min / zh / en。
  spec         jsonb not null,
  target       integer not null,
  constraint season_task_target check (target between 1 and 1000000),
  -- 只涨到 target 为止。
  progress     integer not null default 0,
  constraint season_task_progress check (progress between 0 and target),
  xp           integer not null,
  constraint season_task_xp check (xp between 0 and 100000),
  completed_at timestamptz,
  constraint season_task_completed check ((completed_at is not null) = (progress >= target)),

  -- 这一格换过几次。一天能换几次看配置的 daily_rerolls（现在是 1），按当天每日任务的这一列加总算。
  rerolls      smallint not null default 0,
  constraint season_task_rerolls check (rerolls between 0 and 10),
  -- 完成提示弹过了（回到主菜单时弹「任务完成 +N 经验」，弹过就不再弹）。
  seen_at      timestamptz,

  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  primary key (player_id, season, period, period_key, slot)
);

-- 定时清旧的每日 / 每周任务用。
create index if not exists player_season_tasks_old
  on player_season_tasks (period_key) where period <> 'season';

alter table player_season_tasks enable row level security;

comment on table player_season_tasks is
  '通行证任务：一个人领到的一个任务一行。spec 是发出时的内容快照。每日 / 每周过期不删，35 天后定时清。';
