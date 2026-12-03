"""赛季通行证：状态与领奖、任务（docs/赛季通行证设计.md 第九、十节）。"""

from __future__ import annotations

from typing import Annotated

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel, Field

from app import season_pass, season_tasks
from app.jwt_verify import Claims
from app.routes.me import current_claims
from app.routes.shop import _me

router = APIRouter(prefix="/v1/me/season-pass", tags=["season-pass"])


class ClaimBody(BaseModel):
    # 都不填 = 一键领取（含满级宝箱）。
    level: int | None = Field(default=None, ge=1, le=500)
    track: str | None = None
    overflow: bool = False


class RerollBody(BaseModel):
    slot: int = Field(ge=0, le=49)


class BuyLevelsBody(BaseModel):
    levels: int = Field(ge=1, le=500)
    # 客户端看到的当前等级。和服务器对不上就拒 —— 弱网重试不会买两次。
    expect_level: int = Field(ge=1, le=500)


def _unavailable(exc: Exception) -> HTTPException:
    # 配置读不到 / 不对：部署问题，不是玩家的错。原因写在日志里，玩家只看到「暂时打不开」。
    season_pass.log.error("%s", exc)
    return HTTPException(status_code=503, detail="通行证暂时打不开，请稍后再试")


def _rejected(exc: season_pass.PassRejected | season_tasks.TaskRejected) -> HTTPException:
    return HTTPException(status_code=409, detail=exc.message, headers={"X-Glory-Reason": exc.code})


_UNAVAILABLE = (season_pass.PassUnavailable, season_tasks.TasksUnavailable)


@router.get("")
async def status(claims: Annotated[Claims, Depends(current_claims)]) -> dict:
    me = await _me(claims)
    try:
        return await season_pass.state(me.player_id)
    except _UNAVAILABLE as exc:
        raise _unavailable(exc) from None


@router.post("/claim")
async def claim(body: ClaimBody, claims: Annotated[Claims, Depends(current_claims)]) -> dict:
    me = await _me(claims)
    try:
        return await season_pass.claim(me.player_id, body.level, body.track, body.overflow)
    except season_pass.PassRejected as exc:
        raise _rejected(exc) from None
    except _UNAVAILABLE as exc:
        raise _unavailable(exc) from None


# 用钻石买等级（设计第十二节）。回执里带新余额和买完之后的整份通行证状态。
@router.post("/buy-levels")
async def buy_levels(body: BuyLevelsBody, claims: Annotated[Claims, Depends(current_claims)]) -> dict:
    me = await _me(claims)
    try:
        return await season_pass.buy_levels(me.player_id, body.levels, body.expect_level)
    except season_pass.PassRejected as exc:
        raise _rejected(exc) from None
    except _UNAVAILABLE as exc:
        raise _unavailable(exc) from None


@router.get("/tasks")
async def tasks(claims: Annotated[Claims, Depends(current_claims)]) -> dict:
    me = await _me(claims)
    try:
        return await season_tasks.state(me.player_id)
    except _UNAVAILABLE as exc:
        raise _unavailable(exc) from None


@router.post("/tasks/reroll")
async def reroll(body: RerollBody, claims: Annotated[Claims, Depends(current_claims)]) -> dict:
    me = await _me(claims)
    try:
        return await season_tasks.reroll(me.player_id, body.slot)
    except season_tasks.TaskRejected as exc:
        raise _rejected(exc) from None
    except _UNAVAILABLE as exc:
        raise _unavailable(exc) from None


# 回到主菜单时调：上次以后新做完的任务，取一次就标成看过。
@router.post("/tasks/news")
async def news(claims: Annotated[Claims, Depends(current_claims)]) -> dict:
    me = await _me(claims)
    try:
        return await season_tasks.news(me.player_id)
    except _UNAVAILABLE as exc:
        raise _unavailable(exc) from None
