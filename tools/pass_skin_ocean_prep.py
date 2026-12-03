#!/usr/bin/env python3
"""把美术交的「海底通行证」原图处理成游戏里用的图（ui/theme/PassSkin.gd 的 ocean 皮肤）。

用法（要 Pillow + numpy）：
    python tools/pass_skin_ocean_prep.py <美术原图目录> [输出目录]
    python tools/pass_skin_ocean_prep.py --entry <入口框.png> <入口图案.png> [输出目录]
    输出目录默认 assets/ui/season_pass/ocean/

--entry 是主菜单的通行证入口（scenes/menu/MainMenu.gd），两张图美术单独交、文件名不固定：
裁掉四周透明边，按 ENTRY 的高度缩小，存成 entry_frame.png / entry_icon.png。

做三件事：
1. 只拷游戏用得到的图，改成短名字（见 PIECES）。
2. 按显示尺寸缩小（每张约留 2.5 倍逻辑像素的清晰度，同 ParchmentKit「贴图按约 2 倍存」）。
   缩小不改切片坐标：PassSkin 里的分段点都按「原图像素」写，运行时按贴图实际大小换算。
3. 抹掉两处正中的贝壳（ERASE）：
   - 信息条（top_info_bar）：正上方就是标题牌，两颗贝壳叠在一起（美术效果图里信息条中间也没有）。
   - 中号金键另出一张无贝壳款 btn_gold_plain：格子里的「领取」上面紧挨着说明字，贝壳会压字。
     带贝壳的 btn_gold 照样出（「开通 VIP」用）。

换了原图要重跑这个脚本，再跑一次 Godot 导入（--headless --import）。
原图尺寸变了的话，PassSkin.gd 里的 source / frame / xs / ys 要重量。
"""

from __future__ import annotations

import sys
from pathlib import Path

import numpy as np
from PIL import Image

# 输出名 -> (原图名, 缩放倍数)
PIECES = {
    "bg": ("bg_underwater_pass", 1.0),
    "title": ("title_plaque", 0.35),
    "tab_on": ("tab_selected", 0.8),
    "tab_off": ("tab_unselected", 0.8),
    "info_bar": ("top_info_bar", 1.0),
    "panel": ("reward_big_panel_2x", 0.6),
    "task_row": ("task_row", 1.0),
    "card_free": ("reward_card_free", 1.0),
    "card_vip": ("reward_card_vip", 1.0),
    "xp_slot": ("exp_bar_slot_small", 1.0),
    "xp_fill": ("exp_bar_fill_small", 0.5),
    "btn_gold_long": ("btn_gold_long", 0.7),
    "btn_gold": ("btn_gold_medium", 0.8),
    "btn_gold_plain": ("btn_gold_medium", 0.8),
    "btn_gold_small": ("btn_gold_small", 0.8),
    "btn_plain": ("btn_neutral_long", 1.0),
    "btn_gray": ("btn_neutral_gray", 1.0),
    "btn_round": ("btn_round_small", 0.7),
}

# 抹掉框上沿正中的花：把旁边一段素边镜像着铺过去，两头和下沿渐变接回原图。
#   x       抹哪几列（两头各 edge 列渐变，这两段原图本身也得是素边）
#   rows    第 0 行到 feather[1] 行换成素边，feather[0]..feather[1] 行往下渐变回原图
#   plain   素边从哪几列取（这几列的金边是一条直线、没有花）
ERASE = {
    # 信息条：贝壳 + 浪花从 x 700 到 1450；金边在 123..138 行，150 行以下是纸面。
    "info_bar": {"x": (656, 1496), "feather": (150, 172), "edge": 24, "plain": (400, 680)},
    # 中号金键的「无贝壳」款（格子里的「领取」、买等级的「购买」）：上面紧挨着说明字，
    # 贝壳会压字。花从 x 210 到 475；两边素边那段金边在 85..109 行，112 行以下是金色键面。
    "btn_gold_plain": {"x": (196, 486), "feather": (110, 124), "edge": 10, "plain": (180, 200)},
}


def erase_ornament(im: Image.Image, spec: dict) -> Image.Image:
    a = np.asarray(im.convert("RGBA")).astype(np.float32)
    out = a.copy()
    x0, x1 = spec["x"]
    p0, p1 = spec["plain"]
    f0, f1 = spec["feather"]
    edge = float(spec["edge"])
    period = p1 - p0
    for x in range(x0, x1):
        i = (x - x0) % (period * 2)
        src = p0 + i if i < period else p1 - 1 - (i - period)
        # 离两头越近越像原图：0 = 原图，1 = 素边
        w = min(1.0, (x - x0) / edge, (x1 - 1 - x) / edge)
        out[:f1, x] = a[:f1, src] * w + a[:f1, x] * (1.0 - w)
    for y in range(f0, f1):
        t = (y - f0) / float(f1 - f0)
        out[y, x0:x1] = out[y, x0:x1] * (1.0 - t) + a[y, x0:x1] * t
    return Image.fromarray(np.clip(out + 0.5, 0, 255).astype(np.uint8), "RGBA")


def shrink(im: Image.Image, factor: float) -> Image.Image:
    if factor >= 0.999:
        return im
    size = (max(1, round(im.width * factor)), max(1, round(im.height * factor)))
    if im.mode == "RGBA":
        # 预乘 alpha 再缩，透明边不会渗出黑边。
        return im.convert("RGBa").resize(size, Image.LANCZOS).convert("RGBA")
    return im.resize(size, Image.LANCZOS)


# 主菜单入口：输出名 -> 存多高（入口在游戏里约 96 高、书约 50 高，同样留 2.5 倍以上）。
ENTRY = {"entry_frame": 256, "entry_icon": 160}
# 裁透明边时四周留几像素（原图像素），免得缩小时边缘的半透明被切掉。
ENTRY_PAD = 6


def crop_to_content(im: Image.Image) -> Image.Image:
    a = np.asarray(im)[:, :, 3]
    ys, xs = np.nonzero(a > 16)
    box = (max(0, xs.min() - ENTRY_PAD), max(0, ys.min() - ENTRY_PAD),
           min(im.width, xs.max() + 1 + ENTRY_PAD), min(im.height, ys.max() + 1 + ENTRY_PAD))
    return im.crop(box)


def prep_entry(paths: list[Path], out: Path) -> int:
    for name, path in zip(ENTRY, paths):
        if not path.is_file():
            print(f"缺图：{path}")
            return 1
        im = Image.open(path)
        im.load()
        im = crop_to_content(im.convert("RGBA"))
        cropped = im.size
        im = shrink(im, ENTRY[name] / im.height)
        target = out / (name + ".png")
        im.save(target, optimize=True)
        print(f"{name:15s} <- {path.name}  裁边后 {cropped[0]}x{cropped[1]} -> {im.width}x{im.height}"
              f"  {target.stat().st_size // 1024} KB")
    return 0


def main() -> int:
    root = Path(__file__).resolve().parent.parent
    if len(sys.argv) >= 4 and sys.argv[1] == "--entry":
        out = Path(sys.argv[4]) if len(sys.argv) > 4 else root / "assets/ui/season_pass/ocean"
        out.mkdir(parents=True, exist_ok=True)
        return prep_entry([Path(sys.argv[2]), Path(sys.argv[3])], out)
    if len(sys.argv) < 2 or sys.argv[1].startswith("--"):
        print(__doc__)
        return 2
    src = Path(sys.argv[1])
    out = Path(sys.argv[2]) if len(sys.argv) > 2 else root / "assets/ui/season_pass/ocean"
    out.mkdir(parents=True, exist_ok=True)
    for name, (source, factor) in PIECES.items():
        path = src / (source + ".png")
        if not path.is_file():
            print(f"缺图：{path}")
            return 1
        im = Image.open(path)
        im.load()
        im = im.convert("RGB") if name == "bg" else im.convert("RGBA")
        if name in ERASE:
            im = erase_ornament(im, ERASE[name])
        original = im.size
        im = shrink(im, factor)
        target = out / (name + ".png")
        im.save(target, optimize=True)
        print(f"{name:15s} <- {source:22s} {original[0]}x{original[1]} -> {im.width}x{im.height}"
              f"  {target.stat().st_size // 1024} KB")
    return 0


if __name__ == "__main__":
    sys.exit(main())
