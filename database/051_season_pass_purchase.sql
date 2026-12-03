-- 051: 通行证真钱购买 + 钻石买等级（2026-12-01，docs/赛季通行证设计.md 第十一、十二节）
--
-- 一、iap_orders 加四列：通行证商品（VIP / 豪华 / VIP 升豪华）的单记下「买的是哪一季」和「开成了什么」。
--     钻石档位的单这四列都是空。
-- 二、player_season_pass 加 levels_bought：这一季用钻石买了几级（每季最多 50 级）。
--
-- 🔴 **必须在更新账号服务器之前跑。** 新的账号服务器读 iap_orders 时会带上这四列 ——
-- 漏跑的话**所有充值**（包括钻石）建单、入账都 500，启动自检（app/schema_check.py 的 iap.LOCK_ORDER）会报缺。
-- 写法带 if not exists，手工在 Supabase 里贴两遍不会报错。


-- ============================================================================
-- 一、通行证的真钱单
-- ============================================================================

-- 下单时的赛季。入账时赛季已经换了 → 不开通，改给等值钻石（iap_products.json 的 diamond）。
alter table iap_orders add column if not exists pass_season integer;
alter table iap_orders drop constraint if exists iap_order_pass_season;
alter table iap_orders add constraint iap_order_pass_season check (pass_season is null or pass_season >= 1);

-- 入账前后的档位（0 免费 / 1 VIP / 2 豪华）。pass_tier 为空 = 没开成、给了等值钻石（钻石数在 diamond_paid / diamond_free）。
-- 退款时按 pass_tier_before 把档位退回去。
alter table iap_orders add column if not exists pass_tier_before smallint;
alter table iap_orders add column if not exists pass_tier smallint;
alter table iap_orders drop constraint if exists iap_order_pass_tier;
alter table iap_orders add constraint iap_order_pass_tier check (
  (pass_tier is null or pass_tier between 1 and 2)
  and (pass_tier_before is null or pass_tier_before between 0 and 1)
  and ((pass_tier is null) = (pass_tier_before is null)));

-- 开通时送的经验（豪华 / 升级的立即 30 级）。退款时减回去。按当时的配置记快照，不按现在的配置重算。
alter table iap_orders add column if not exists pass_bonus_xp integer;
alter table iap_orders drop constraint if exists iap_order_pass_bonus_xp;
alter table iap_orders add constraint iap_order_pass_bonus_xp check (pass_bonus_xp is null or pass_bonus_xp >= 0);

comment on column iap_orders.pass_season is '通行证商品：下单时的赛季。钻石档位的单是空。';
comment on column iap_orders.pass_tier is '通行证商品：开成了什么档（1 VIP / 2 豪华）。空 = 没开成，改给了等值钻石。';


-- ============================================================================
-- 二、钻石买等级
-- ============================================================================

alter table player_season_pass add column if not exists levels_bought integer not null default 0;
alter table player_season_pass drop constraint if exists season_pass_levels_bought;
alter table player_season_pass add constraint season_pass_levels_bought check (levels_bought between 0 and 500);

comment on column player_season_pass.levels_bought is
  '这一季用钻石买了几级（data/season_pass.json 的 max_bought_levels，现在 50）。豪华送的 30 级不算在里面。';
