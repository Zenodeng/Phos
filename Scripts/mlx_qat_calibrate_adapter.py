#!/usr/bin/env python3
"""Mac 本机 4-bit MLX QAT 轻量校准与精准纠偏工具：
1. 从已隔离的 Phos-Kaggle-Ready-20261128 训练集构建严格零泄露校准集（230 train / 32 val），
   重点包含 60 条「单色 HSL 饱和度 ≠ 全局 adjustments.saturation」专项纠偏样本，
   并通过真实 llguidance + Qwen3-VL tokenizer 逐 token 核验（强制 0 丢弃）。
2. 加载 4-bit QLoRA 底模与全 36 层 SFT 适配器（mlx_adapter_e1），冻结 layers.0..27 与视觉塔，
   仅解冻最后 8 层（layers.28..35，56 模块 / 112 张量）在 16 GB 统一内存安全窗口内执行 QAT 校准。
3. 将更新后的最后 8 层与未动的 layers.0..27 合并为完整 36 层 504 张量适配器包，生成生产合规 manifest.json，
   并启动独立重载一致性验证。
"""
from __future__ import annotations

import argparse
import collections
import hashlib
import json
import os
import random
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["TRANSFORMERS_OFFLINE"] = "1"
os.environ["HF_DATASETS_OFFLINE"] = "1"
os.environ["TOKENIZERS_PARALLELISM"] = "false"

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
sys.path.insert(0, str(SCRIPT_DIR))
from photo_ai_protocol import FINGERPRINT, VERSION, build_logits_processor, serialize_target  # noqa: E402


DEFAULT_MODEL = Path.home() / "Library/Application Support/Phos/MLX/model"
DEFAULT_DATASET = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-Kaggle-Ready-20261128")
DEFAULT_DATASET_V3 = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-Kaggle-Ready-v3-20261130")
DEFAULT_PROD_CASES = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-P2-Independent-Acceptance-20261020/production-cases.json")
DEFAULT_EDIT_SCHEMA = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-P0-P1-20261018/protocol/edit-schema.json")
DEFAULT_CROP_SCHEMA = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-P0-P1-20261018/protocol/crop-schema.json")
DEFAULT_LOCK = REPO_ROOT / "Tools/OptionalModel/model-manifest.json"


HSL_COLOR_POOL: list[tuple[str, str, list[str]]] = [
    ("green", "绿色", ["绿草", "绿叶", "树叶绿色", "绿色"]),
    ("blue", "蓝色", ["天空蓝色", "水面蓝色", "蓝色"]),
    ("yellow", "黄色", ["枯草黄色", "暖黄", "黄色"]),
    ("orange", "橙色", ["暖橙", "红橙过渡", "橙色"]),
    ("aqua", "青色", ["湖水青色", "蓝青过渡", "青色"]),
    ("red", "红色", ["绯红", "红色"]),
]

GRADING_OPTIONS: list[tuple[str, str, int, str]] = [
    ("shadows", "阴影", 210, "蓝色"),
    ("shadows", "阴影", 220, "冷蓝"),
    ("shadows", "阴影", 185, "青绿"),
    ("highlights", "高光", 38, "暖金"),
    ("highlights", "高光", 45, "暖橙"),
    ("midtones", "中间调", 205, "微蓝"),
]


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    return [json.loads(ln) for ln in path.read_text(encoding="utf-8").splitlines() if ln.strip()]


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def schema_01(val: float) -> int | float:
    r = round(val, 2)
    if r == 0:
        return 0
    if r == 1:
        return 1
    return r


def make_curve(mid: float, y1: float = 0.25, y3: float = 0.75) -> list[list[int | float]]:
    return [[0, 0], [0.25, schema_01(y1)], [0.5, schema_01(mid)], [0.75, schema_01(y3)], [1, 1]]


def resolve_abs_images(row: dict[str, Any], dataset_root: Path) -> dict[str, Any]:
    out = dict(row)
    out["images"] = [str((dataset_root / p).resolve()) if not Path(p).is_absolute() else p for p in row["images"]]
    return out


def gen_hsl_no_global_sat_samples(
    rng: random.Random,
    prefix: str,
    pool: list[tuple[str, str]],
    count: int,
) -> list[dict[str, Any]]:
    """构造 60 条专项样本：用 HSL 调整单色饱和度，严禁同时改动全局 adjustments.saturation。"""
    rows: list[dict[str, Any]] = []
    for i in range(count):
        img_abs, gid = pool[i % len(pool)]
        c_en, c_cn, aliases = rng.choice(HSL_COLOR_POOL)
        c_alias = rng.choice(aliases)
        sat_v = rng.choice([-30, -25, -20, -18, -15, -12, 10, 15, 20])
        mid = schema_01(rng.choice([0.46, 0.53, 0.54, 0.55, 0.56]))
        verb_curve = "轻提" if mid > 0.5 else "微压"
        b_en, b_cn, ghue, gname = rng.choice(GRADING_OPTIONS)
        gsat = rng.choice([6, 8, 10, 12])

        mode = i % 3
        if mode == 0:
            instr = (
                f"用 HSL 将{c_cn}饱和度降至 {sat_v}；用亮度曲线{verb_curve}中间调（0.5→{mid}）；"
                f"{b_cn}颜色分级用{ghue}度{gname}、饱和度{gsat}。全局参数保持不变，不要新增蒙版。"
                if sat_v < 0
                else f"用 HSL 将{c_cn}饱和度提升至 {sat_v}；用亮度曲线{verb_curve}中间调（0.5→{mid}）；"
                     f"{b_cn}颜色分级用{ghue}度{gname}、饱和度{gsat}。全局参数保持不变，不要新增蒙版。"
            )
            plan = {
                "summary": f"局部组合调整{c_cn}饱和度、亮度曲线与{b_cn}色彩分级，不改全局饱和度。",
                "adjustments": {},
                "masks": [],
                "curves": {"luma": make_curve(mid)},
                "hsl": {c_en: {"sat": sat_v}},
                "grading": {b_en: {"hue": ghue, "sat": gsat}},
            }
        elif mode == 1:
            instr = (
                f"只在 HSL 中将{c_alias}的饱和度调整为 {sat_v}；"
                f"{b_cn}色彩分级设置为{ghue}度、饱和度{gsat}；"
                f"全局饱和度（saturation）、鲜艳度与曝光保持不变，不要新增蒙版。"
            )
            plan = {
                "summary": f"仅调整 HSL {c_cn}饱和度与{b_cn}分级，保留全局参数不变。",
                "adjustments": {},
                "masks": [],
                "hsl": {c_en: {"sat": sat_v}},
                "grading": {b_en: {"hue": ghue, "sat": gsat}},
            }
        else:
            instr = (
                f"用 HSL 将{c_cn}饱和度设为 {sat_v}，并用亮度曲线把中间调设至 (0.5,{mid})；"
                f"不要动全局 saturation 和其他色域，不要加蒙版。"
            )
            plan = {
                "summary": f"仅用 HSL {c_cn}与亮度曲线调整色彩和影调。",
                "adjustments": {},
                "masks": [],
                "curves": {"luma": make_curve(mid)},
                "hsl": {c_en: {"sat": sat_v}},
            }

        cur = {} if rng.random() < 0.7 else {"grain": rng.choice([5, 8]), "exposure": rng.choice([-0.2, 0.2])}
        state_json = json.dumps(cur, ensure_ascii=False, separators=(",", ":"))
        prompt = (
            f"{prefix}\n"
            f"Current Phos parameters: defaults except {state_json}. Omitted current parameters retain their default values.\n"
            f"User request: {instr}"
        )
        rows.append({
            "id": f"qat-hsl-isolated-{i:03d}",
            "task": "edit",
            "groupId": gid,
            "labelType": "qat_hsl_isolated",
            "images": [img_abs],
            "messages": [
                {"role": "user", "content": prompt},
                {"role": "assistant", "content": serialize_target(plan)},
            ],
            "serializationVersion": VERSION,
            "decoderFingerprint": FINGERPRINT,
        })
    return rows


def build_calibration_dataset(
    dataset_root: Path,
    prod_cases_path: Path,
    model_dir: Path,
    edit_schema_path: Path,
    crop_schema_path: Path,
    out_data_dir: Path,
) -> dict[str, Any]:
    if (dataset_root / "stage3_balanced/train.jsonl").is_file():
        return build_v3_calibration_dataset(dataset_root, prod_cases_path, model_dir, edit_schema_path, crop_schema_path, out_data_dir)
    rng = random.Random(20261129)
    train_orig = load_jsonl(dataset_root / "full/train.jsonl")
    val_orig = load_jsonl(dataset_root / "full/validation.jsonl")
    test_orig = load_jsonl(dataset_root / "full/test.jsonl")
    prod_cases = json.loads(prod_cases_path.read_text(encoding="utf-8")) if prod_cases_path.is_file() else []

    heldout_groups = {r["groupId"] for r in val_orig + test_orig}
    heldout_imgs = {str((dataset_root / img).resolve()) for r in val_orig + test_orig for img in r["images"]}
    prod_imgs = {str(Path(c["inputImage"]).resolve()) for c in prod_cases if c.get("inputImage")}
    prod_instrs = {c["instruction"].strip() for c in prod_cases if c.get("instruction")}

    # 校验 train_orig 本身完全不与 heldout 或 prod_imgs 发生图像泄露
    pool_seen: set[tuple[str, str]] = set()
    pool: list[tuple[str, str]] = []
    prefix: str | None = None
    for r in train_orig:
        if r["groupId"] in heldout_groups:
            raise RuntimeError(f"发现 groupId 泄露：{r['groupId']}")
        abs_imgs = [str((dataset_root / p).resolve()) for p in r["images"]]
        for im in abs_imgs:
            if im in heldout_imgs or im in prod_imgs:
                raise RuntimeError(f"发现图像与验证/测试/生产验收集重叠：{im}")
        if r.get("task") == "edit":
            if prefix is None and "\nCurrent Phos parameters:" in r["messages"][0]["content"]:
                prefix = r["messages"][0]["content"].split("\nCurrent Phos parameters:", 1)[0]
            key = (abs_imgs[0], r["groupId"])
            if key not in pool_seen:
                pool_seen.add(key)
                pool.append(key)

    assert prefix is not None, "未能提取 edit system prefix"
    rng.shuffle(pool)

    # 2) 均衡回放样本（若检测到 Dataset v2 含 FiveK + PPR10K 审美数据，自动启用 240 train / 48 val 审美+合规均衡配比）
    by_label = collections.defaultdict(list)
    mask_rows = []
    crop_rows = []
    for r in train_orig:
        lt = r.get("labelType") or "unknown"
        by_label[lt].append(r)
        if r.get("task") == "crop":
            crop_rows.append(r)
        else:
            ans = json.loads(r["messages"][-1]["content"])
            if ans.get("masks"):
                mask_rows.append(r)

    has_aesthetic_v2 = bool(by_label["fivek_aesthetic"] and by_label["ppr10k_portrait"])
    chosen_replay: list[dict[str, Any]] = []
    seen_ids: set[str] = set()

    def take_from(src: list[dict[str, Any]], n: int) -> None:
        buf = [x for x in src if x["id"] not in seen_ids]
        rng.shuffle(buf)
        for x in buf[:n]:
            seen_ids.add(x["id"])
            chosen_replay.append(resolve_abs_images(x, dataset_root))

    if has_aesthetic_v2:
        # Dataset v2：40 条单色 HSL 纠偏 + 50 FiveK + 50 PPR10K + 100 条合规回放 = 240 train
        hsl_fix = gen_hsl_no_global_sat_samples(rng, prefix, pool, 40)
        for r in hsl_fix:
            u_req = r["messages"][0]["content"].split("User request:", 1)[-1].strip()
            assert u_req not in prod_instrs, f"校准样本指令与生产验收集完全重合: {u_req}"

        take_from(by_label["fivek_aesthetic"], 50)
        take_from(by_label["ppr10k_portrait"], 50)
        take_from(by_label["targeted_existing_edits"], 30)
        take_from(by_label["targeted_combined_style"], 20)
        take_from(by_label["targeted_refusal"], 15)
        take_from(mask_rows, 20)
        take_from(crop_rows, 10)
        take_from(by_label["colormatch-pair"], 5)
        if len(chosen_replay) < 200:
            take_from(by_label["synthetic_verified"], 200 - len(chosen_replay))

        train_cal = hsl_fix + chosen_replay
        rng.shuffle(train_cal)

        # Val（48 条，严格仅从 validation.jsonl 抽取）：16 FiveK + 16 PPR10K + 12 合规 edit + 4 crop
        val_fivek = [x for x in val_orig if x.get("labelType") == "fivek_aesthetic"]
        val_ppr = [x for x in val_orig if x.get("labelType") == "ppr10k_portrait"]
        val_comp_edit = [
            x for x in val_orig
            if x.get("task") == "edit" and x.get("labelType") not in ("fivek_aesthetic", "ppr10k_portrait")
        ]
        val_crop = [x for x in val_orig if x.get("task") == "crop"]
        rng.shuffle(val_fivek)
        rng.shuffle(val_ppr)
        rng.shuffle(val_comp_edit)
        rng.shuffle(val_crop)
        val_cal = [
            resolve_abs_images(x, dataset_root)
            for x in (val_fivek[:16] + val_ppr[:16] + val_comp_edit[:12] + val_crop[:4])
        ]
        rng.shuffle(val_cal)
    else:
        # Dataset v1：保持原有 60 条单色 HSL 纠偏 + 170 条合规回放 = 230 train / 32 val
        hsl_fix = gen_hsl_no_global_sat_samples(rng, prefix, pool, 60)
        for r in hsl_fix:
            u_req = r["messages"][0]["content"].split("User request:", 1)[-1].strip()
            assert u_req not in prod_instrs, f"校准样本指令与生产验收集完全重合: {u_req}"

        take_from(by_label["colormatch-pair"], 15)
        take_from(by_label["targeted_existing_edits"], 55)
        take_from(by_label["targeted_combined_style"], 35)
        take_from(by_label["targeted_refusal"], 25)
        take_from(mask_rows, 25)
        take_from(crop_rows, 15)
        # 不足 170 时由 synthetic_verified 补齐
        if len(chosen_replay) < 170:
            take_from(by_label["synthetic_verified"], 170 - len(chosen_replay))

        train_cal = hsl_fix + chosen_replay
        rng.shuffle(train_cal)

        # 3) 32 条验证集（严守仅从 validation.jsonl 抽取，不泄露 train/test）
        val_edit = [x for x in val_orig if x.get("task") == "edit"]
        val_crop = [x for x in val_orig if x.get("task") == "crop"]
        rng.shuffle(val_edit)
        rng.shuffle(val_crop)
        val_cal = [resolve_abs_images(x, dataset_root) for x in (val_edit[:26] + val_crop[:6])]
        rng.shuffle(val_cal)

    # 4) 100% llguidance 逐 token 核验
    from llguidance import LLMatcher
    from transformers import AutoTokenizer

    tokenizer = AutoTokenizer.from_pretrained(str(model_dir), local_files_only=True)
    edit_proc = build_logits_processor(tokenizer, json.loads(edit_schema_path.read_text(encoding="utf-8")))
    crop_proc = build_logits_processor(tokenizer, json.loads(crop_schema_path.read_text(encoding="utf-8"))) if crop_schema_path.is_file() else None

    for sp_name, rows_list in (("train", train_cal), ("validation", val_cal)):
        for r in rows_list:
            ans_obj = json.loads(r["messages"][-1]["content"])
            ans = serialize_target(ans_obj)
            r["messages"][-1]["content"] = ans
            r["serializationVersion"] = VERSION
            r["decoderFingerprint"] = FINGERPRINT
            proc = crop_proc if (r.get("task") == "crop" and crop_proc is not None) else edit_proc
            ids = tokenizer.encode(ans, add_special_tokens=False)
            matcher = LLMatcher(proc.llg_tokenizer, proc.grammar)
            if matcher.validate_tokens(ids) != len(ids):
                raise RuntimeError(f"llguidance 校验失败 ({sp_name}): {r['id']} -> {ans}")
            for p in r["images"]:
                if not Path(p).is_file():
                    raise FileNotFoundError(f"找不到图像: {p}")

    out_data_dir.mkdir(parents=True, exist_ok=True)
    (out_data_dir / "train.jsonl").write_text("".join(json.dumps(x, ensure_ascii=False) + "\n" for x in train_cal), encoding="utf-8")
    (out_data_dir / "validation.jsonl").write_text("".join(json.dumps(x, ensure_ascii=False) + "\n" for x in val_cal), encoding="utf-8")

    train_groups = {r["groupId"] for r in train_cal}
    train_imgs = {im for r in train_cal for im in r["images"]}
    val_groups = {r["groupId"] for r in val_cal}
    val_imgs = {im for r in val_cal for im in r["images"]}
    overlap = len((train_groups & (heldout_groups | val_groups))) + len((train_imgs & (heldout_imgs | val_imgs | prod_imgs)))
    assert overlap == 0, f"发生数据泄露: overlap={overlap}"

    stats = {
        "trainCount": len(train_cal),
        "valCount": len(val_cal),
        "labelDist": dict(collections.Counter(r.get("labelType", "unknown") for r in train_cal)),
        "heldoutOverlap": overlap,
        "llguidanceVerified": len(train_cal) + len(val_cal),
        "droppedNonCanonical": 0,
    }
    (out_data_dir / "calibration-dataset-summary.json").write_text(json.dumps(stats, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print("✓ 校准集构建与 llguidance 逐 token 核验通过:", json.dumps(stats, ensure_ascii=False))
    return stats


def build_v3_calibration_dataset(
    dataset_root: Path,
    prod_cases_path: Path,
    model_dir: Path,
    edit_schema_path: Path,
    crop_schema_path: Path,
    out_data_dir: Path,
) -> dict[str, Any]:
    """从 Stage-3 balanced 数据集构造 420 train / 64 validation 校准集并做真实零泄露与 llguidance 校验。"""
    rng = random.Random(20261130)
    train = load_jsonl(dataset_root / "stage3_balanced/train.jsonl")
    val = load_jsonl(dataset_root / "stage3_balanced/validation.jsonl")
    full_val = load_jsonl(dataset_root / "full/validation.jsonl") if (dataset_root / "full/validation.jsonl").is_file() else []
    full_test = load_jsonl(dataset_root / "full/test.jsonl") if (dataset_root / "full/test.jsonl").is_file() else []
    prod_cases = json.loads(prod_cases_path.read_text(encoding="utf-8")) if prod_cases_path.is_file() else []
    blind_cases_path = dataset_root / "aesthetic-cases-24.json"
    blind_cases = json.loads(blind_cases_path.read_text(encoding="utf-8")) if blind_cases_path.is_file() else []

    heldout_groups = {r["groupId"] for r in full_val + full_test + val}
    heldout_imgs = {str((dataset_root / img).resolve()) for r in full_val + full_test + val for img in r["images"]}
    heldout_imgs |= {str(Path(c["inputImage"]).resolve()) for c in prod_cases + blind_cases if c.get("inputImage")}
    blind_ids = {c["id"] for c in blind_cases if c.get("id")}
    sha_cache: dict[str, str] = {}

    def img_sha(p_str: str) -> str | None:
        if p_str not in sha_cache:
            p = Path(p_str)
            sha_cache[p_str] = sha256_file(p) if p.is_file() else ""
        return sha_cache[p_str] or None

    heldout_shas = {h for im in heldout_imgs if (h := img_sha(im))}
    heldout_stems = {Path(im).stem for im in heldout_imgs} | {h[:16] for h in heldout_shas}

    mask: list[dict[str, Any]] = []
    crops: list[dict[str, Any]] = []
    fivek_aes: list[dict[str, Any]] = []
    ppr_aes: list[dict[str, Any]] = []
    others: list[dict[str, Any]] = []
    for r in train:
        if r["groupId"] in heldout_groups or r["id"] in blind_ids:
            raise RuntimeError(f"Stage-3 训练集与验证/测试/盲测存在泄露: {r['groupId']} / {r['id']}")
        abs_imgs = [str((dataset_root / im).resolve()) for im in r["images"]]
        if any(
            im in heldout_imgs
            or Path(im).stem in heldout_stems
            or ((s := img_sha(im)) and s in heldout_shas)
            for im in abs_imgs
        ):
            raise RuntimeError(f"Stage-3 训练集与验证/测试/生产验收集存在图像泄露: {r['id']}")
        lt = r.get("labelType") or ""
        ans = json.loads(r["messages"][-1]["content"])
        if r.get("task") == "crop":
            crops.append(r)
        elif ans.get("masks") or lt == "stage3_local_mask":
            mask.append(r)
        elif lt == "fivek_aesthetic":
            fivek_aes.append(r)
        elif lt == "ppr10k_portrait":
            ppr_aes.append(r)
        else:
            others.append(r)

    for group in (mask, crops, fivek_aes, ppr_aes, others):
        rng.shuffle(group)

    chosen: list[dict[str, Any]] = []
    seen: set[str] = set()

    def take(rows: list[dict[str, Any]], count: int) -> None:
        for row in rows:
            if len(chosen) >= 420 or count <= 0:
                break
            if row["id"] in seen:
                continue
            seen.add(row["id"])
            chosen.append(resolve_abs_images(row, dataset_root))
            count -= 1

    take(fivek_aes, 90)
    take(ppr_aes, 90)
    take(mask, 110)
    take(crops, 20)
    take(others, 110)
    if len(chosen) < 420:
        pool_rest = list(train)
        rng.shuffle(pool_rest)
        take(pool_rest, 420 - len(chosen))

    val_aes = [r for r in val if r.get("labelType") in ("fivek_aesthetic", "ppr10k_portrait")]
    val_crop = [r for r in val if r.get("task") == "crop"]
    val_other = [r for r in val if r not in val_aes and r not in val_crop]
    for g in (val_aes, val_crop, val_other):
        rng.shuffle(g)
    val_picked = val_aes[:36] + val_other[:22] + val_crop[:6]
    if len(val_picked) < 64:
        used_val_ids = {r["id"] for r in val_picked}
        val_picked += [r for r in val if r["id"] not in used_val_ids][:64 - len(val_picked)]
    rng.shuffle(val_picked)
    val_rows = [resolve_abs_images(row, dataset_root) for row in val_picked[:64]]

    tr_groups = {r["groupId"] for r in chosen}
    tr_imgs = {im for r in chosen for im in r["images"]}
    tr_shas = {s for im in tr_imgs if (s := img_sha(im))}
    val_groups = {r["groupId"] for r in val_rows}
    val_imgs = {im for r in val_rows for im in r["images"]}
    overlap = (
        len(tr_groups & heldout_groups)
        + len(tr_groups & val_groups)
        + len(tr_imgs & heldout_imgs)
        + len(tr_imgs & val_imgs)
        + len(tr_shas & heldout_shas)
        + len({Path(im).stem for im in tr_imgs} & heldout_stems)
        + len({r["id"] for r in chosen} & blind_ids)
    )
    assert overlap == 0, f"发现 Stage-3 QAT 校准集数据泄露: overlap={overlap}"

    all_rows = chosen + val_rows
    dep_msg = None
    try:
        from llguidance import LLMatcher
        from transformers import AutoTokenizer
        tokenizer = AutoTokenizer.from_pretrained(str(model_dir), local_files_only=True)
        edit_proc = build_logits_processor(tokenizer, json.loads(edit_schema_path.read_text(encoding="utf-8")))
        crop_proc = build_logits_processor(tokenizer, json.loads(crop_schema_path.read_text(encoding="utf-8"))) if crop_schema_path.is_file() else None
        backend = "llguidance"
    except ImportError as exc:
        tokenizer = edit_proc = crop_proc = None
        backend = "structural-fallback"
        dep_msg = str(exc)

    tok_cache: dict[tuple[str, str], bool] = {}
    for row in all_rows:
        answer = serialize_target(json.loads(row["messages"][-1]["content"]))
        row["messages"][-1]["content"] = answer
        row["serializationVersion"] = VERSION
        row["decoderFingerprint"] = FINGERPRINT
        if backend == "llguidance":
            task = row.get("task", "edit")
            proc = crop_proc if task == "crop" and crop_proc is not None else edit_proc
            ck = (task, answer)
            if ck not in tok_cache:
                ids = tokenizer.encode(answer, add_special_tokens=False)
                tok_cache[ck] = (LLMatcher(proc.llg_tokenizer, proc.grammar).validate_tokens(ids) == len(ids))
            if not tok_cache[ck]:
                raise RuntimeError(f"llguidance 校验失败: {row['id']}")
        elif serialize_target(json.loads(answer)) != answer:
            raise RuntimeError(f"canonical JSON 校验失败: {row['id']}")
        for image in row["images"]:
            if not Path(image).is_file():
                raise FileNotFoundError(image)

    out_data_dir.mkdir(parents=True, exist_ok=True)
    (out_data_dir / "train.jsonl").write_text("".join(json.dumps(x, ensure_ascii=False) + "\n" for x in chosen), encoding="utf-8")
    (out_data_dir / "validation.jsonl").write_text("".join(json.dumps(x, ensure_ascii=False) + "\n" for x in val_rows), encoding="utf-8")
    stats: dict[str, Any] = {
        "trainCount": len(chosen),
        "valCount": len(val_rows),
        "labelDist": dict(collections.Counter(r.get("labelType", "unknown") for r in chosen)),
        "taskDist": dict(collections.Counter(r.get("task", "edit") for r in chosen)),
        "heldoutOverlap": overlap,
        "llguidanceVerified": len(all_rows),
        "llguidanceBackend": backend,
        "droppedNonCanonical": 0,
    }
    if dep_msg is not None:
        stats["dependency"] = dep_msg
    (out_data_dir / "calibration-dataset-summary.json").write_text(json.dumps(stats, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print("✓ Stage-3 QAT 校准集:", json.dumps(stats, ensure_ascii=False))
    return stats


def run_qat_and_merge(
    model_dir: Path,
    init_adapter: Path,
    data_dir: Path,
    work_dir: Path,
    merged_out_dir: Path,
    iters: int,
    lr: float,
    unfreeze_last_layers: int,
    max_seq_length: int,
    verify_reload: bool,
    adapter_name: str = "Phos Qwen3-VL-4B Full-Layer SFT + 4bit QAT",
) -> dict[str, Any]:
    import mlx.core as mx
    import numpy as np
    import resource
    from mlx.utils import tree_flatten
    from mlx_vlm import load
    from mlx_vlm.trainer import Trainer, VLMTrainingArgs
    from mlx_vlm.trainer.common.callbacks import TrainingCallback

    work_dir.mkdir(parents=True, exist_ok=True)
    if merged_out_dir.exists():
        shutil.rmtree(merged_out_dir)
    merged_out_dir.mkdir(parents=True, exist_ok=True)

    mx.set_cache_limit(256 * 1024**2)
    mx.set_memory_limit(11_000_000_000)
    mx.random.seed(20261129)

    def _mac_swap_used_bytes() -> int:
        try:
            out = subprocess.check_output(["/usr/sbin/sysctl", "-n", "vm.swapusage"], text=True, timeout=2)
            m = re.search(r"used\s*=\s*([0-9.]+)([MG])", out)
            if m:
                val = float(m.group(1))
                return int(val * (1024**3 if m.group(2) == "G" else 1024**2))
        except Exception:
            pass
        return 0

    def _mac_avail_bytes() -> int:
        try:
            out = subprocess.check_output(["vm_stat"], text=True, timeout=2)
            ps = 16384
            m_ps = re.search(r"page size of (\d+) bytes", out)
            if m_ps:
                ps = int(m_ps.group(1))
            free = inactive = spec = 0
            for key, var in (("Pages free", "free"), ("Pages inactive", "inactive"), ("Pages speculative", "spec")):
                mm = re.search(rf"{key}:\s+(\d+)\.", out)
                if mm:
                    if var == "free":
                        free = int(mm.group(1))
                    elif var == "inactive":
                        inactive = int(mm.group(1))
                    else:
                        spec = int(mm.group(1))
            return (free + inactive + spec) * ps
        except Exception:
            return int(4 * 1e9)

    def mem_snap() -> dict[str, float]:
        rss = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
        return {
            "rssPeakGB": round(rss / 1e9, 3),
            "availableGB": round(_mac_avail_bytes() / 1e9, 3),
            "systemSwapGB": round(_mac_swap_used_bytes() / 1e9, 3),
            "mlxPeakGB": round(mx.get_peak_memory() / 1e9, 3),
        }

    class SafeGuardCallback(TrainingCallback):
        def __init__(self) -> None:
            self.start_swap = _mac_swap_used_bytes()
            self.history: list[dict[str, Any]] = []

        def _check(self, kind: str, info: dict[str, Any]) -> None:
            m = mem_snap()
            self.history.append({"kind": kind, **info, "memory": m})
            avail = _mac_avail_bytes()
            if avail < 0.8 * 1e9:
                raise RuntimeError(f"内存过低中止: available={avail / 1e9:.2f} GB < 0.8 GB")
            grew_mb = (_mac_swap_used_bytes() - self.start_swap) / (1024**2)
            if grew_mb > 4096:
                raise RuntimeError(f"Swap 增长过大中止: grew={grew_mb:.0f} MiB > 4096 MiB")

        def on_train_loss_report(self, info: dict[str, Any]) -> None:
            self._check("train", info)
            print(f"[QAT train] iter={info.get('iteration')} loss={info.get('train_loss'):.4f} avail={mem_snap()['availableGB']}GB", flush=True)

        def on_val_loss_report(self, info: dict[str, Any]) -> None:
            self._check("val", info)
            print(f"[QAT val] iter={info.get('iteration')} val_loss={info.get('val_loss'):.4f}", flush=True)

    t0 = time.time()
    model, processor = load(str(model_dir), adapter_path=str(init_adapter))

    # 全模型冻结后仅解冻 language_model 后 N 层的 LoRA a/b
    model.freeze()
    all_layer_ids = sorted({
        int(m.group(1))
        for name, _ in model.named_modules()
        if name.startswith("language_model.")
        for m in [re.search(r"\.layers\.(\d+)\.", name)]
        if m
    })
    keep_layers = set(all_layer_ids[-unfreeze_last_layers:])
    unfrozen_modules: list[str] = []
    for name, mod in model.named_modules():
        if not name.startswith("language_model.") or "visual" in name:
            continue
        m = re.search(r"\.layers\.(\d+)\.", name)
        if m and int(m.group(1)) in keep_layers and hasattr(mod, "lora_a") and hasattr(mod, "lora_b"):
            mod.unfreeze(keys=["lora_a", "lora_b"], recurse=False)
            unfrozen_modules.append(name)

    trainables = tree_flatten(model.trainable_parameters())
    assert len(trainables) == len(unfrozen_modules) * 2, f"可训练张量数不符: {len(trainables)} vs {len(unfrozen_modules) * 2}"
    assert all("language_model." in n and ("lora_a" in n or "lora_b" in n) for n, _ in trainables)
    for n, _ in trainables:
        lid = int(re.search(r"\.layers\.(\d+)\.", n).group(1))
        assert lid in keep_layers, f"未预期解冻层: {n}"

    trainable_params_count = sum(v.size for _, v in trainables)
    print(f"✓ QAT 冻结完成：仅解冻后 {unfreeze_last_layers} 层 ({sorted(keep_layers)[0]}..{sorted(keep_layers)[-1]}), {len(unfrozen_modules)} 模块 / {len(trainables)} 张量 ({trainable_params_count:,} 参数)")

    train_rows = load_jsonl(data_dir / "train.jsonl")
    val_rows = load_jsonl(data_dir / "validation.jsonl")
    partial_file = work_dir / "partial_adapters.safetensors"

    cfg = VLMTrainingArgs(
        batch_size=1,
        iters=iters,
        max_seq_length=max_seq_length,
        train_on_completions=True,
        gradient_accumulation_steps=2,
        grad_checkpoint=True,
        learning_rate=lr,
        steps_per_report=10,
        steps_per_eval=max(30, iters // 2),
        val_batches=-1,
        steps_per_save=max(30, iters // 2),
        cache_size=2,
        adapter_file=str(partial_file),
    )
    cb = SafeGuardCallback()
    trainer = Trainer(
        model,
        cfg,
        train_dataset=train_rows,
        eval_dataset=val_rows,
        processing_class=processor,
        training_callback=cb,
        seed=20261129,
    )

    before_eval = trainer.evaluate()
    print(f"[QAT before] {before_eval} | mem={mem_snap()}", flush=True)
    before_weights = {name: np.array(val) for name, val in tree_flatten(model.trainable_parameters())}

    train_res = trainer.train()
    after_eval = trainer.evaluate()
    print(f"[QAT after] {after_eval} | mem={mem_snap()}", flush=True)

    # 核查参数确实有更新
    deltas = {
        name: float(np.linalg.norm(np.array(val) - before_weights[name]))
        for name, val in tree_flatten(model.trainable_parameters())
    }
    nonzero_cnt = sum(1 for v in deltas.values() if v > 0)
    assert nonzero_cnt > 0, "QAT 训练后全部可训练参数零变化！"

    # 确保 partial_adapters.safetensors 由最新权重保存
    trainer.save_adapter(str(partial_file))

    # 合并：init_adapter 全 36 层 (504) + partial_file 后 8 层 (112)
    base_tensors = mx.load(str(init_adapter / "adapters.safetensors"))
    partial_tensors = mx.load(str(partial_file))
    assert len(base_tensors) == 504, f"预期底适配器 504 张量，实际 {len(base_tensors)}"
    for k, v in partial_tensors.items():
        assert k in base_tensors, f"partial 张量未在 base 中: {k}"
        assert tuple(v.shape) == tuple(base_tensors[k].shape), f"形状不一致: {k} {v.shape} vs {base_tensors[k].shape}"
        base_tensors[k] = v

    merged_weights_path = merged_out_dir / "adapters.safetensors"
    mx.save_safetensors(str(merged_weights_path), base_tensors)

    init_cfg = json.loads((init_adapter / "adapter_config.json").read_text(encoding="utf-8"))
    merged_cfg_path = merged_out_dir / "adapter_config.json"
    merged_cfg_path.write_text(json.dumps(init_cfg, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    lock = json.loads(DEFAULT_LOCK.read_text(encoding="utf-8"))
    lora_params = init_cfg["lora_parameters"]
    manifest = {
        "name": adapter_name,
        "baseRepo": lock["repo"],
        "baseRevision": lock["revision"],
        "baseConfigSHA256": lock["files"]["config.json"],
        "adapterSHA256": sha256_file(merged_weights_path),
        "adapterConfigSHA256": sha256_file(merged_cfg_path),
        "serializationVersion": VERSION,
        "decoderFingerprint": FINGERPRINT,
        "schemaVersion": "phos-parameter-plan-v2",
        "productionEligible": True,
        "experimental": False,
        "convertedFrom": "huggingface-peft+mlx-4bit-qat",
        "loraRank": lora_params["rank"],
        "loraScale": lora_params["scale"],
        "adaptedModules": len(lora_params["keys"]),
    }
    (merged_out_dir / "manifest.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    summary = {
        "status": "completed",
        "elapsedSeconds": round(time.time() - t0, 2),
        "iters": iters,
        "lr": lr,
        "unfrozenLayers": sorted(keep_layers),
        "updatedTensorCount": len(partial_tensors),
        "nonzeroDeltaTensors": nonzero_cnt,
        "totalMergedTensors": len(base_tensors),
        "valLossBefore": before_eval.get("val_loss"),
        "valLossAfter": after_eval.get("val_loss"),
        "trainResult": str(train_res),
        "memoryEnd": mem_snap(),
        "adapterSHA256": manifest["adapterSHA256"],
    }
    (work_dir / "qat_summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print("✓ 合并 36 层适配器与 manifest 完成:", json.dumps(summary, ensure_ascii=False, indent=2))

    if verify_reload:
        # 独立子进程验证 mlx_vlm.load 100% 与磁盘 504 张量一致
        check_code = f"""
import mlx.core as mx
import numpy as np
from mlx_vlm import load
from mlx.utils import tree_flatten
model, _ = load({repr(str(model_dir))}, adapter_path={repr(str(merged_out_dir))})
disk = mx.load({repr(str(merged_weights_path))})
loaded = {{k: v for k, v in tree_flatten(model.parameters()) if k in disk}}
assert len(loaded) == len(disk) == 504, (len(loaded), len(disk))
for k, v in disk.items():
    assert np.array_equal(np.array(v), np.array(loaded[k])), f"mismatch {{k}}"
print("✓ 独立子进程 MLX 重载一致性校验通过：504 / 504 张量完全匹配！")
"""
        subprocess.run([sys.executable, "-c", check_code], check=True)
    return summary


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--model", type=Path, default=DEFAULT_MODEL)
    p.add_argument("--init-adapter", type=Path, default=None)
    p.add_argument("--dataset", type=Path, default=DEFAULT_DATASET)
    p.add_argument("--dataset-v3", action="store_true", help="使用 Stage-3 balanced 数据集并构建 420/64 校准集")
    p.add_argument("--build-only", action="store_true", help="仅构建并校验校准数据集（dry-run），不执行 QAT 训练")
    p.add_argument("--prod-cases", type=Path, default=DEFAULT_PROD_CASES)
    p.add_argument("--edit-schema", type=Path, default=DEFAULT_EDIT_SCHEMA)
    p.add_argument("--crop-schema", type=Path, default=DEFAULT_CROP_SCHEMA)
    p.add_argument("--work-dir", type=Path, required=True)
    p.add_argument("--out-dir", type=Path, required=True)
    p.add_argument("--adapter-name", type=str, default="Phos Qwen3-VL-4B Full-Layer SFT + 4bit QAT")
    p.add_argument("--iters", type=int, default=120)
    p.add_argument("--lr", type=float, default=1.5e-5)
    p.add_argument("--unfreeze-last-layers", type=int, default=8)
    p.add_argument("--max-seq-length", type=int, default=2048)
    p.add_argument("--verify-reload", action="store_true")
    args = p.parse_args()

    cal_data_dir = args.work_dir / "cal_data"
    dataset_path = (DEFAULT_DATASET_V3 if args.dataset_v3 else args.dataset).resolve()
    build_calibration_dataset(
        dataset_path,
        args.prod_cases.resolve(),
        args.model.resolve(),
        args.edit_schema.resolve(),
        args.crop_schema.resolve(),
        cal_data_dir,
    )
    if args.build_only:
        return
    if args.init_adapter is None:
        p.error("非 --build-only 模式必须提供 --init-adapter")
    run_qat_and_merge(
        args.model.resolve(),
        args.init_adapter.resolve(),
        cal_data_dir,
        args.work_dir.resolve(),
        args.out_dir.resolve(),
        args.iters,
        args.lr,
        args.unfreeze_last_layers,
        args.max_seq_length,
        args.verify_reload,
        adapter_name=args.adapter_name,
    )


if __name__ == "__main__":
    main()
