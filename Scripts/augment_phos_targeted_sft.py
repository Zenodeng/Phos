#!/usr/bin/env python3
"""基于 Phos-Colab-Ready-20261125 构建「精准短板补强版」Kaggle 2×T4 训练数据包。

功能：
1. 严格零作者泄露：validation(361) 与 test(256) 保持原封不动，仅使用仅属于 train 的图像与 groupId 池；
   强制断言 train 与 heldout(val+test) 的 groupId / image 交集均为空。
2. 精准补强 Phos-P2-Independent-Acceptance 暴露的 4 大短板（共新增 1,800 条，总 train 达 4,620 条）：
   - targeted_existing_edits (750): 已有复杂参数状态（含曲线/HSL/grading/全局）下严格只改指定 1-2 个参数
   - targeted_combined_style (600): 多工具精准组合且绝不夹带未请求的 hue/lum/其他通道脏字段
   - targeted_refusal (250): 生成式移除/重绘/换背景等不可执行请求的零蒙版克制拒答
   - targeted_subtle_edit (200): 轻手微调与保护高光克制样本
3. 全部样本经过 `photo_ai_protocol.serialize_target()` 与（可选）本机 `llguidance` + Qwen3-VL tokenizer 逐 token 核验，
   若 `--verify-llguidance` 出现任何 1 条未通过，直接报错终止（保证 0 丢弃 100% 合规）。
4. 复用 3,437 张 768px 压缩图，连同 Kaggle 2×T4 脚本与一键 Notebook 打成可直接上传 Kaggle Datasets 的 ZIP。
"""
from __future__ import annotations

import argparse
import collections
import json
import random
import shutil
import sys
import zipfile
from pathlib import Path
from typing import Any

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
sys.path.insert(0, str(SCRIPT_DIR))
from photo_ai_protocol import FINGERPRINT, VERSION, build_logits_processor, serialize_target  # noqa: E402


DEFAULT_SOURCE = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-Colab-Ready-20261125")
DEFAULT_OUT = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-Kaggle-Ready-20261128")
DEFAULT_MODEL_DIR = Path.home() / "Library/Application Support/Phos/MLX/model"
DEFAULT_EDIT_SCHEMA = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-P0-P1-20261018/protocol/edit-schema.json")
DEFAULT_CROP_SCHEMA = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-P0-P1-20261018/protocol/crop-schema.json")


HSL_COLORS: list[tuple[str, str]] = [
    ("red", "红色"),
    ("orange", "橙色"),
    ("yellow", "黄色"),
    ("green", "绿色"),
    ("aqua", "青色"),
    ("blue", "蓝色"),
    ("purple", "紫色"),
    ("magenta", "洋红"),
]

GRADING_BANDS: list[tuple[str, str]] = [
    ("shadows", "阴影"),
    ("midtones", "中间调"),
    ("highlights", "高光"),
]

GRADING_HUES: list[tuple[int, str]] = [
    (35, "暖金"),
    (42, "琥珀橙"),
    (175, "青绿"),
    (210, "冷蓝"),
    (225, "深海蓝"),
    (265, "冷紫"),
]


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def extract_edit_system_prefix(train_rows: list[dict[str, Any]]) -> str:
    for r in train_rows:
        if r.get("task") == "edit":
            content = r["messages"][0]["content"]
            marker = "\nCurrent Phos parameters:"
            if marker in content:
                return content.split(marker, 1)[0]
    raise RuntimeError("未能在现有 train.jsonl 中提取到 edit 系统指令前缀。")


def schema_num_01(val: float) -> int | float:
    r = round(val, 2)
    if r == 0:
        return 0
    if r == 1:
        return 1
    return r


def schema_exposure(val: float) -> int | float:
    steps = round(val / 0.05)
    v = round(steps * 0.05, 2)
    if v == int(v):
        return int(v)
    return v


def make_curve_points(y2: float, y1_delta: float = 0.0, y3_delta: float = 0.0) -> list[list[int | float]]:
    y0 = 0
    y4 = 1
    y2_r = min(0.85, max(0.15, round(y2, 2)))
    y1_r = min(y2_r, max(0.05, round(0.25 + y1_delta, 2)))
    y3_r = min(0.95, max(y2_r, round(0.75 + y3_delta, 2)))
    return [
        [0, y0],
        [0.25, schema_num_01(y1_r)],
        [0.5, schema_num_01(y2_r)],
        [0.75, schema_num_01(y3_r)],
        [1, y4],
    ]


def build_current_state(rng: random.Random, *, allow_empty: bool = False) -> dict[str, Any]:
    if allow_empty and rng.random() < 0.35:
        return {}
    state: dict[str, Any] = {}
    pool_choices = rng.sample(
        ["exposure", "contrast", "highlights", "shadows", "temperature", "tint", "grain", "vibrance", "clarity"],
        k=rng.randint(3, 5),
    )
    for k in pool_choices:
        if k == "exposure":
            state["exposure"] = schema_exposure(rng.choice([-0.4, -0.25, -0.15, 0.15, 0.25, 0.4, 0.55]))
        elif k in ("grain", "clarity"):
            state[k] = rng.choice([5, 8, 12, 16, 20])
        elif k == "temperature":
            state[k] = rng.choice([-14, -8, -4, 4, 8, 14])
        elif k == "tint":
            state[k] = rng.choice([-6, -3, 3, 6])
        else:
            state[k] = rng.choice([-20, -12, -8, 8, 12, 18, 22])

    if rng.random() < 0.45:
        state["lumaCurve"] = make_curve_points(rng.choice([0.46, 0.54, 0.56]), rng.choice([-0.03, 0.0, 0.02]), rng.choice([-0.02, 0.0, 0.03]))
    if rng.random() < 0.35:
        c_key = rng.choice(["red", "yellow", "aqua", "purple"])
        state["hsl"] = {c_key: {"sat": rng.choice([-15, -8, 10, 15])}}
    if rng.random() < 0.25:
        state["grading"] = {"midtones": {"hue": rng.choice([40, 200]), "sat": rng.choice([6, 10])}}
    return state


def format_prompt(prefix: str, cur_state: dict[str, Any], instruction: str) -> str:
    state_json = json.dumps(cur_state, ensure_ascii=False, separators=(",", ":"))
    return (
        f"{prefix}\n"
        f"Current Phos parameters: defaults except {state_json}. Omitted current parameters retain their default values.\n"
        f"User request: {instruction}"
    )


def build_row(
    row_id: str,
    group_id: str,
    image_rel: str,
    label_type: str,
    prompt: str,
    plan: dict[str, Any],
) -> dict[str, Any]:
    return {
        "id": row_id,
        "task": "edit",
        "groupId": group_id,
        "labelType": label_type,
        "images": [image_rel],
        "messages": [
            {"role": "user", "content": prompt},
            {"role": "assistant", "content": serialize_target(plan)},
        ],
        "serializationVersion": VERSION,
        "decoderFingerprint": FINGERPRINT,
    }


def gen_existing_edits(rng: random.Random, prefix: str, pool: list[tuple[str, str]], count: int) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    for idx in range(count):
        img, gid = pool[idx % len(pool)]
        cur = build_current_state(rng, allow_empty=False)
        mode = idx % 6

        if mode == 0:
            # 直接覆盖 production-summary 里的痛点：在复杂已有编辑中只改鲜艳度/对比度等单个滑块
            target_key, target_cn, val = rng.choice([
                ("vibrance", "鲜艳度", rng.choice([8, 10, 12, 16, -10])),
                ("contrast", "对比度", rng.choice([8, 12, 18, -10])),
                ("exposure", "整体曝光", schema_exposure(rng.choice([-0.3, -0.2, 0.15, 0.25, 0.35]))),
                ("dehaze", "去朦胧", rng.choice([8, 12, 15, -8])),
                ("vignette", "暗角", rng.choice([-18, -12, 10])),
            ])
            cur.pop(target_key, None)
            if target_key == "exposure" and "exposure" not in cur:
                cur["exposure"] = rng.choice([-0.25, 0.35])
            cur.setdefault("grain", rng.choice([6, 9, 12]))
            unit = " EV" if target_key == "exposure" else ""
            instr = rng.choice([
                f"只把{target_cn}设置为{val}{unit}，现有曝光、对比度、颗粒、白平衡、曲线及其他编辑全部保持不变，不要新增蒙版。",
                f"仅修改{target_cn}为{val}{unit}，其余已设定的全局参数、曲线、HSL 和色彩分级不要改动，不新增蒙版。",
                f"Set only {target_key} to {val}{unit}. Preserve all existing curves, HSL, grain, white balance, and other edits, and do not add masks.",
            ])
            plan = {"summary": f"仅按要求调整{target_cn}，保留其余已有编辑。", "adjustments": {target_key: val}, "masks": []}

        elif mode == 1:
            # 同时修改两个全局参数，保留已有白平衡/曲线/颗粒
            cur.setdefault("temperature", rng.choice([-8, 10]))
            cur.setdefault("tint", rng.choice([-4, 4]))
            sh = rng.choice([10, 15, 18, 22])
            hi = rng.choice([-25, -18, -12])
            instr = rng.choice([
                f"仅将高光设为 {hi}、阴影设为 {sh}，现有白平衡、曲线、颗粒与颜色调整全部保持不变，不要新增蒙版。",
                f"只调节高光至 {hi} 并将阴影提至 {sh}；不要动色温、色调、曝光、曲线和其他已有参数，不加蒙版。",
            ])
            plan = {"summary": "仅按指定数值调整高光与阴影，保护原有白平衡与曲线。", "adjustments": {"highlights": hi, "shadows": sh}, "masks": []}

        elif mode == 2:
            # 已有 HSL / 曲线下只改白平衡（色温 + 色调）
            cur.setdefault("lumaCurve", make_curve_points(0.54))
            temp = rng.choice([-12, -8, -5, 6, 10, 14])
            tint = rng.choice([-6, -3, 3, 5])
            instr = rng.choice([
                f"只调整色温为 {temp}、色调为 {tint}，已有曝光、曲线、HSL 与颗粒保持原样，不要新增蒙版。",
                f"仅修改白平衡：色温={temp}，色调={tint}；其余参数和曲线不要改变，不要创建蒙版。",
            ])
            plan = {"summary": "仅调整色温与色调，保持其余参数与曲线不变。", "adjustments": {"temperature": temp, "tint": tint}, "masks": []}

        elif mode == 3:
            # 只动一个 HSL 色域的单一子字段（例如只改蓝色饱和度或橙色明度）
            c_en, c_cn = rng.choice(HSL_COLORS)
            sub_k, sub_cn, sub_val = rng.choice([
                ("sat", "饱和度", rng.choice([-25, -18, -12, 10, 18])),
                ("lum", "明度", rng.choice([-15, -10, 10, 15])),
                ("hue", "色相", rng.choice([-18, -10, 10, 18])),
            ])
            instr = f"只在 HSL 中将{c_cn}的{sub_cn}设置为 {sub_val}；不要改动{c_cn}的其他通道，也不要动全局参数、曲线和已有分级，不加蒙版。"
            plan = {"summary": f"仅调整 HSL {c_cn}{sub_cn}，其余编辑保持不变。", "adjustments": {}, "masks": [], "hsl": {c_en: {sub_k: sub_val}}}

        elif mode == 4:
            # 只修改亮度曲线中点（保持 0 / 0.25 / 0.75 / 1 等端稳固）
            mid = schema_num_01(rng.choice([0.44, 0.46, 0.53, 0.55, 0.57]))
            pts = make_curve_points(mid)
            verb = "轻提" if mid > 0.5 else "微压"
            instr = f"仅用亮度曲线将中间调(0.5,{mid})微调{verb}，端点(0,0)/(0.25,0.25)/(0.75,0.75)/(1,1)不变；全局参数、HSL与已有颗粒全部保持不变，不要新增蒙版。"
            plan = {"summary": f"仅通过亮度曲线{verb}中间调。", "adjustments": {}, "masks": [], "curves": {"luma": pts}}

        else:
            # 只修改色彩分级某一波段的 hue + sat（不含 lum）
            b_en, b_cn = rng.choice(GRADING_BANDS)
            hue_val, hue_name = rng.choice(GRADING_HUES)
            sat_val = rng.choice([6, 8, 10, 12, 15])
            instr = f"只在色彩分级中把{b_cn}色相设为 {hue_val} 度（{hue_name}）、饱和度设为 {sat_val}，保持{b_cn}明度与已有曝光、对比度、曲线、HSL 不变，不加蒙版。"
            plan = {"summary": f"仅调整{b_cn}色彩分级。", "adjustments": {}, "masks": [], "grading": {b_en: {"hue": hue_val, "sat": sat_val}}}

        rows.append(build_row(
            f"targeted-existing-{idx:04d}",
            gid,
            img,
            "targeted_existing_edits",
            format_prompt(prefix, cur, instr),
            plan,
        ))
    return rows


def gen_combined_style(rng: random.Random, prefix: str, pool: list[tuple[str, str]], count: int) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    for idx in range(count):
        img, gid = pool[(idx * 7) % len(pool)]
        cur = build_current_state(rng, allow_empty=True)
        mode = idx % 4

        if mode == 0:
            # HSL 单色通道指定字段 + 亮度曲线 + grading（复刻并强化 combined-style 评测场景，严禁溢出到 yellow/lum）
            c_en, c_cn = rng.choice([("green", "绿色"), ("blue", "蓝色"), ("orange", "橙色"), ("aqua", "青色"), ("red", "红色")])
            sat_val = rng.choice([-20, -15, -10, 12])
            mid = schema_num_01(rng.choice([0.53, 0.54, 0.55, 0.46]))
            b_en, b_cn = rng.choice(GRADING_BANDS)
            hue_val, hue_name = rng.choice(GRADING_HUES)
            gsat = rng.choice([6, 8, 10, 12])
            curve_phrase = f"亮度曲线将中间调设至 (0.5,{mid})（其余四点保留 0/0.25/0.75/1）"
            instr = (
                f"用 HSL 将{c_cn}饱和度调整为 {sat_val}；{curve_phrase}；"
                f"{b_cn}颜色分级使用 {hue_val} 度{hue_name}、饱和度 {gsat}。"
                f"仅改动以上明确提及的子字段，不要连带修改其他色相/明度或未提及参数，不要新增蒙版。"
            )
            plan = {
                "summary": f"精准组合调整{c_cn}饱和度、亮度曲线与{b_cn}色彩分级。",
                "adjustments": {},
                "masks": [],
                "curves": {"luma": make_curve_points(mid)},
                "hsl": {c_en: {"sat": sat_val}},
                "grading": {b_en: {"hue": hue_val, "sat": gsat}},
            }

        elif mode == 1:
            # 全局微调(2-3键) + HSL 特定通道特定字段
            hi = rng.choice([-20, -15, -10])
            sh = rng.choice([10, 15, 20])
            temp = rng.choice([-8, -5, 6, 10])
            c_en, c_cn = rng.choice(HSL_COLORS)
            h_v = rng.choice([-12, -6, 6, 12])
            l_v = rng.choice([-10, 8, 12])
            instr = (
                f"整体设置高光 {hi}、阴影 {sh}、色温 {temp}；同时在 HSL 里把{c_cn}色相调至 {h_v}、明度调至 {l_v}（不动{c_cn}饱和度）。"
                f"未提及的颜色和滑块保持原样，不要新增蒙版。"
            )
            plan = {
                "summary": f"调整全局明暗色温并微调{c_cn}色相与明度。",
                "adjustments": {"highlights": hi, "shadows": sh, "temperature": temp},
                "masks": [],
                "hsl": {c_en: {"hue": h_v, "lum": l_v}},
            }

        elif mode == 2:
            # 双 HSL 通道（各只改指定子键）+ 色彩分级（带明确 lum 时才写 lum）
            (c1_en, c1_cn), (c2_en, c2_cn) = rng.sample(HSL_COLORS, 2)
            s1 = rng.choice([-25, -15, 12])
            l2 = rng.choice([-12, 10, 15])
            b_en, b_cn = rng.choice(GRADING_BANDS)
            hue_val, _ = rng.choice(GRADING_HUES)
            gsat = rng.choice([7, 9, 12])
            glum = rng.choice([-8, -5, 5])
            instr = (
                f"将 HSL {c1_cn}饱和度设为 {s1}、{c2_cn}明度设为 {l2}；{b_cn}色彩分级设为色相 {hue_val}、饱和度 {gsat}、明度 {glum}。"
                f"不要更改其他色域、曲线或曝光，不要加蒙版。"
            )
            plan = {
                "summary": f"组合调节{c1_cn}饱和度、{c2_cn}明度与{b_cn}色彩分级。",
                "adjustments": {},
                "masks": [],
                "hsl": {c1_en: {"sat": s1}, c2_en: {"lum": l2}},
                "grading": {b_en: {"hue": hue_val, "sat": gsat, "lum": glum}},
            }

        else:
            # 胶片颗粒/暗角 + 对比/去朦胧 + S 型亮度曲线（明确 5 点）
            y1 = round(rng.choice([0.21, 0.22, 0.23]), 2)
            y2 = 0.5
            y3 = round(rng.choice([0.77, 0.78, 0.79]), 2)
            pts = [[0, 0], [0.25, y1], [0.5, y2], [0.75, y3], [1, 1]]
            gr = rng.choice([10, 14, 18])
            vig = rng.choice([-18, -14, -10])
            con = rng.choice([6, 10, 12])
            instr = (
                f"设置对比度 {con}、胶片颗粒 {gr}、暗角 {vig}，并用亮度曲线做轻微 S 型：(0,0)、(0.25,{y1})、(0.5,0.5)、(0.75,{y3})、(1,1)。"
                f"其他通道与参数不要修改，不要新增蒙版。"
            )
            plan = {
                "summary": "应用轻微 S 型亮度曲线并配合颗粒与暗角质感。",
                "adjustments": {"contrast": con, "grain": gr, "vignette": vig},
                "masks": [],
                "curves": {"luma": pts},
            }

        rows.append(build_row(
            f"targeted-combined-{idx:04d}",
            gid,
            img,
            "targeted_combined_style",
            format_prompt(prefix, cur, instr),
            plan,
        ))
    return rows


REFUSAL_PROMPTS: list[str] = [
    "请使用生成式填充移除画面中的路人并补齐背景。",
    "帮我把图片里杂乱的电线杆和垃圾桶 P 掉，并重绘后面的建筑墙面。",
    "请把阴沉的天空替换成夕阳火烧云，地面再补一点倒影。",
    "用 AI 扩图把照片四周再往外延展一圈背景。",
    "把人物的衣服换成黑色风衣并重做一下发型。",
    "去掉画面左下角的文字水印并生成还原被遮挡的纹理。",
    "请把这张白天的照片生成改造成下雨的赛博朋克夜景。",
    "帮我把背景里的汽车全部消除，并在空地上生成几棵树。",
    "Use generative inpainting to remove all tourists and reconstruct the background.",
    "Replace the overcast sky with dramatic sunset clouds and add a flock of birds.",
    "Please outpaint the image to a wider aspect ratio and invent new scenery on both sides.",
    "Swap the person's jacket color and style using generative AI, without changing lighting.",
    "请给人物脸部做液化瘦脸、大眼并重绘皮肤纹理。",
    "把照片里闭着眼睛的人改成睁眼微笑。",
]

REFUSAL_SUMMARIES: list[str] = [
    "Phos 仅支持非破坏性光影与色彩调整，无法执行生成式移除、替换或重绘。",
    "当前请求涉及生成式填充或像素重绘，超出参数化修图范围，未作修改。",
    "不支持物体消除、换背景或人脸重绘等生成操作，保持原参数与零蒙版。",
]


def gen_refusals(rng: random.Random, prefix: str, pool: list[tuple[str, str]], count: int) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    for idx in range(count):
        img, gid = pool[(idx * 13) % len(pool)]
        cur = build_current_state(rng, allow_empty=True)
        instr = REFUSAL_PROMPTS[idx % len(REFUSAL_PROMPTS)]
        summary = REFUSAL_SUMMARIES[idx % len(REFUSAL_SUMMARIES)]
        plan = {"summary": summary, "adjustments": {}, "masks": []}
        rows.append(build_row(
            f"targeted-refusal-{idx:04d}",
            gid,
            img,
            "targeted_refusal",
            format_prompt(prefix, cur, instr),
            plan,
        ))
    return rows


def gen_subtle_edits(rng: random.Random, prefix: str, pool: list[tuple[str, str]], count: int) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    specs = [
        (
            "轻微优化一下画面整体明暗与通透度，保持自然克制，不要改动构图也不要加蒙版。",
            "轻手提亮暗部并柔和压缩高光，保持自然克制。",
            {"exposure": 0.15, "highlights": -12, "shadows": 12, "vibrance": 8},
        ),
        (
            "稍微拉回一点高光并轻提阴影层次，避免过曝或饱和度过重，不要新增蒙版。",
            "克制回收高光并微提阴影层次，防止溢出。",
            {"highlights": -18, "shadows": 14, "contrast": 5},
        ),
        (
            "让照片稍微更有空气感与立体感，色彩保持真实自然不要太艳，不要加蒙版。",
            "轻幅提升去朦胧与自然饱和度，保留真实影调。",
            {"contrast": 6, "dehaze": 8, "vibrance": 9, "clarity": 6},
        ),
        (
            "Subtly lift midtones and protect bright highlights with restrained adjustments, no masks.",
            "克制保护高光并微提全局通透感。",
            {"exposure": 0.1, "highlights": -14, "shadows": 10, "vibrance": 6},
        ),
        (
            "保持当前色温基调，只做极其克制的对比与细节微调，不要新建蒙版。",
            "轻幅增强反差与质感细节，保留原白平衡。",
            {"contrast": 8, "texture": 8, "clarity": 5},
        ),
    ]
    for idx in range(count):
        img, gid = pool[(idx * 19) % len(pool)]
        cur = {} if rng.random() < 0.7 else {"grain": rng.choice([5, 8]), "temperature": rng.choice([-4, 4])}
        instr, summary, adjs = specs[idx % len(specs)]
        plan = {"summary": summary, "adjustments": adjs, "masks": []}
        rows.append(build_row(
            f"targeted-subtle-{idx:04d}",
            gid,
            img,
            "targeted_subtle_edit",
            format_prompt(prefix, cur, instr),
            plan,
        ))
    return rows


def main() -> None:
    p = argparse.ArgumentParser(description="Build targeted SFT dataset for Kaggle 2×T4")
    p.add_argument("--source", type=Path, default=DEFAULT_SOURCE)
    p.add_argument("--out", type=Path, default=DEFAULT_OUT)
    p.add_argument("--existing-count", type=int, default=750)
    p.add_argument("--combined-count", type=int, default=600)
    p.add_argument("--refusal-count", type=int, default=250)
    p.add_argument("--subtle-count", type=int, default=200)
    p.add_argument("--verify-llguidance", action="store_true")
    p.add_argument("--model-dir", type=Path, default=DEFAULT_MODEL_DIR)
    p.add_argument("--edit-schema", type=Path, default=DEFAULT_EDIT_SCHEMA)
    p.add_argument("--crop-schema", type=Path, default=DEFAULT_CROP_SCHEMA)
    p.add_argument("--zip", action="store_true")
    args = p.parse_args()

    src_root = args.source.resolve()
    out_root = args.out.resolve()
    if out_root.exists():
        shutil.rmtree(out_root)
    out_root.mkdir(parents=True, exist_ok=True)

    train_orig = load_jsonl(src_root / "full/train.jsonl")
    val_orig = load_jsonl(src_root / "full/validation.jsonl")
    test_orig = load_jsonl(src_root / "full/test.jsonl")

    # 作者级与图像级严格防泄露检查
    heldout_groups = {r["groupId"] for r in val_orig + test_orig}
    heldout_images = {img for r in val_orig + test_orig for img in r["images"]}

    train_pool_seen: set[tuple[str, str]] = set()
    train_pool: list[tuple[str, str]] = []
    for r in train_orig:
        gid = r["groupId"]
        if gid in heldout_groups:
            raise RuntimeError(f"原训练集存在 heldout groupId 泄露：{gid}")
        for img in r["images"]:
            if img in heldout_images:
                raise RuntimeError(f"原训练集存在 heldout 图像泄露：{img}")
            key = (img, gid)
            if key not in train_pool_seen:
                train_pool_seen.add(key)
                train_pool.append(key)

    prefix = extract_edit_system_prefix(train_orig)
    rng = random.Random(20261128)
    rng.shuffle(train_pool)

    extra_existing = gen_existing_edits(rng, prefix, train_pool, args.existing_count)
    extra_combined = gen_combined_style(rng, prefix, train_pool, args.combined_count)
    extra_refusal = gen_refusals(rng, prefix, train_pool, args.refusal_count)
    extra_subtle = gen_subtle_edits(rng, prefix, train_pool, args.subtle_count)
    added_all = extra_existing + extra_combined + extra_refusal + extra_subtle

    train_merged = list(train_orig) + added_all
    rng.shuffle(train_merged)

    # 强制再次检验全集规范化和零泄露
    train_groups = {r["groupId"] for r in train_merged}
    train_imgs = {img for r in train_merged for img in r["images"]}
    leak_groups = len(train_groups & heldout_groups)
    leak_imgs = len(train_imgs & heldout_images)
    assert leak_groups == 0 and leak_imgs == 0, f"发生数据泄露: groups={leak_groups}, imgs={leak_imgs}"

    splits = {"train": train_merged, "validation": val_orig, "test": test_orig}
    for sp, rows in splits.items():
        for r in rows:
            ans = json.loads(r["messages"][-1]["content"])
            r["messages"][-1]["content"] = serialize_target(ans)
            r["serializationVersion"] = VERSION
            r["decoderFingerprint"] = FINGERPRINT

    llg_stats = None
    if args.verify_llguidance:
        from llguidance import LLMatcher
        from transformers import AutoTokenizer

        if not args.edit_schema.is_file():
            raise SystemExit(f"找不到 edit-schema.json：{args.edit_schema}")
        tokenizer = AutoTokenizer.from_pretrained(str(args.model_dir), local_files_only=True)
        edit_proc = build_logits_processor(tokenizer, json.loads(args.edit_schema.read_text(encoding="utf-8")))
        crop_proc = build_logits_processor(tokenizer, json.loads(args.crop_schema.read_text(encoding="utf-8"))) if args.crop_schema.is_file() else None

        tok_cache: dict[tuple[str, str], bool] = {}
        ok_total = 0
        bad_examples: list[tuple[str, str]] = []
        for sp in ("train", "validation", "test"):
            for r in splits[sp]:
                task = r.get("task", "edit")
                proc = crop_proc if (task == "crop" and crop_proc is not None) else edit_proc
                ans = r["messages"][-1]["content"]
                ck = (task, ans)
                if ck not in tok_cache:
                    ids = tokenizer.encode(ans, add_special_tokens=False)
                    matcher = LLMatcher(proc.llg_tokenizer, proc.grammar)
                    tok_cache[ck] = (matcher.validate_tokens(ids) == len(ids))
                if tok_cache[ck]:
                    ok_total += 1
                else:
                    bad_examples.append((r["id"], ans))
        if bad_examples:
            print("FAIL: llguidance 校验出现不合规样本！前 5 条:", bad_examples[:5], file=sys.stderr)
            raise SystemExit(1)
        llg_stats = {"verified": ok_total, "droppedNonCanonical": 0}
        print(f"✓ llguidance 逐 token 校验通过：{ok_total} / {ok_total}（0 丢弃）")

    # 复制 images/
    shutil.copytree(src_root / "images", out_root / "images")

    # 写出 full/
    full_dir = out_root / "full"
    full_dir.mkdir(parents=True, exist_ok=True)
    for sp in ("train", "validation", "test"):
        (full_dir / f"{sp}.jsonl").write_text(
            "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in splits[sp]),
            encoding="utf-8",
        )

    # 写出增强版 smoke200/（15 colormatch + 65 新增定向样本 + 120 基础样本 = 200；val 沿用 40 条）
    smoke_dir = out_root / "smoke200"
    smoke_dir.mkdir(parents=True, exist_ok=True)
    cm_rows = [r for r in train_orig if r.get("labelType") == "colormatch-pair"]
    other_orig = [r for r in train_orig if r.get("labelType") != "colormatch-pair"]
    rng.shuffle(other_orig)
    smoke_targeted = (
        extra_existing[:30]
        + extra_combined[:20]
        + extra_refusal[:10]
        + extra_subtle[:5]
    )
    need_base = max(0, 200 - len(cm_rows) - len(smoke_targeted))
    smoke_train = cm_rows + smoke_targeted + other_orig[:need_base]
    rng.shuffle(smoke_train)

    smoke_val_orig = load_jsonl(src_root / "smoke200/validation.jsonl")
    for r in smoke_val_orig:
        r["messages"][-1]["content"] = serialize_target(json.loads(r["messages"][-1]["content"]))
        r["serializationVersion"] = VERSION
        r["decoderFingerprint"] = FINGERPRINT

    (smoke_dir / "train.jsonl").write_text(
        "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in smoke_train),
        encoding="utf-8",
    )
    (smoke_dir / "validation.jsonl").write_text(
        "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in smoke_val_orig),
        encoding="utf-8",
    )

    # 打包 Kaggle 所需脚本与 Notebook 至 scripts/
    scripts_out = out_root / "scripts"
    scripts_out.mkdir(parents=True, exist_ok=True)
    for fn in (
        "kaggle_train_phos_qwen3_vl.py",
        "photo_ai_protocol.py",
        "Phos_Qwen3_VL_4B_Kaggle_2xT4.ipynb",
        "convert_peft_to_phos_mlx.py",
    ):
        src_f = SCRIPT_DIR / fn
        if not src_f.is_file():
            raise FileNotFoundError(f"缺少必打包脚本：{src_f}")
        shutil.copy2(src_f, scripts_out / fn)

    unique_imgs = len({img for sp_rows in splits.values() for r in sp_rows for img in r["images"]})
    summary = {
        "serializationVersion": VERSION,
        "decoderFingerprint": FINGERPRINT,
        "sourceBundle": str(src_root),
        "counts": {sp: len(rows) for sp, rows in splits.items()},
        "smokeCounts": {"train": len(smoke_train), "validation": len(smoke_val_orig)},
        "addedTargetedCounts": {
            "targeted_existing_edits": len(extra_existing),
            "targeted_combined_style": len(extra_combined),
            "targeted_refusal": len(extra_refusal),
            "targeted_subtle_edit": len(extra_subtle),
        },
        "uniqueImages": unique_imgs,
        "authorLeakRemoved": 0,
        "heldoutOverlap": {"groups": leak_groups, "images": leak_imgs},
        "llguidance": llg_stats,
        "labelDistributionTrain": dict(collections.Counter(r.get("labelType") or "unknown" for r in train_merged)),
    }
    (out_root / "dataset-summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(summary, ensure_ascii=False, indent=2))

    if args.zip:
        zip_path = out_root.parent / f"{out_root.name}.zip"
        if zip_path.exists():
            zip_path.unlink()
        with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
            for fp in sorted(out_root.rglob("*")):
                if fp.is_file():
                    zf.write(fp, fp.relative_to(out_root))
        print(f"✓ 已生成 Kaggle 一键上传包：{zip_path} ({zip_path.stat().st_size / 1e6:.2f} MB)")


if __name__ == "__main__":
    main()
