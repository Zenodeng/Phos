#!/usr/bin/env python3
"""Build the Stage-3 Phos training package (v3).

Keeps E1 + Dataset v2 held-out boundaries (including all 12 baseline blind cases),
removes rendered regressions (`renderedDeltaE >= initialDeltaE`) and purple-cast
underexposures (`exposure <= -0.35` + negative tint / purple grading), uses the
production PhotoAIService system prefix, stratifies across amplitude buckets, adds
valid domain-appropriate local-mask examples, verifies 100% token-level grammar
compliance (real `llguidance` when installed), and self-verifies ZIP integrity.
"""
from __future__ import annotations

import argparse
import collections
import copy
import hashlib
import json
import py_compile
import random
import re
import shutil
import sys
import zipfile
from pathlib import Path
from typing import Any

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))
import build_dataset_v2 as v2  # noqa: E402
from photo_ai_protocol import FINGERPRINT, VERSION, serialize_target  # noqa: E402

DEFAULT_E1 = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-Kaggle-Ready-20261128")
DEFAULT_V2 = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-Kaggle-Ready-v2-20261129")
DEFAULT_FIVEK = Path("/Users/yangxiaoying/Desktop/Phos资料/datasets/MIT-Adobe-FiveK/colormatch_solved/merged/solved_passed.jsonl")
DEFAULT_PPR = Path("/Users/yangxiaoying/Desktop/Phos资料/datasets/PPR10K/colormatch_solved/merged/solved_passed.jsonl")
DEFAULT_OUT = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-Kaggle-Ready-v3-20261130")
DEFAULT_MODEL = Path.home() / "Library/Application Support/Phos/MLX/model"
DEFAULT_EDIT_SCHEMA = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-P0-P1-20261018/protocol/edit-schema.json")
DEFAULT_CROP_SCHEMA = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-P0-P1-20261018/protocol/crop-schema.json")
DEFAULT_BASELINE_CASES = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-Kaggle-Ready-v3-20261130/aesthetic-cases-24.json")

REQUIRED_SCRIPTS = (
    "kaggle_train_phos_qwen3_vl.py",
    "photo_ai_protocol.py",
    "Phos_Qwen3_VL_4B_Kaggle_2xT4.ipynb",
    "convert_peft_to_phos_mlx.py",
    "build_dataset_v3.py",
    "build_dpo_pairs.py",
    "mlx_qat_calibrate_adapter.py",
)


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def plan_from_row(row: dict[str, Any]) -> dict[str, Any]:
    return json.loads(row["messages"][-1]["content"])


def summary_for(row: dict[str, Any], plan: dict[str, Any]) -> str:
    de = float((row.get("metrics") or {}).get("initialDeltaE", row.get("_initialDE", row.get("_de", 0.0))))
    adj = plan.get("adjustments") or {}
    exp = float(adj.get("exposure", 0.0))
    hi = float(adj.get("highlights", 0.0))
    sh = float(adj.get("shadows", 0.0))
    temp = float(adj.get("temperature", 0.0))
    if de >= 12:
        diagnosis = "原图明暗与目标风格差异显著"
    elif de >= 6:
        diagnosis = "原图存在明显光影或色彩偏差"
    elif de < 3:
        diagnosis = "原图整体影调与色彩接近目标"
    else:
        diagnosis = "原图光影基础稳定，局部层次仍有优化空间"

    actions: list[str] = []
    if exp >= 0.15:
        actions.append("适当提亮整体曝光")
    elif exp <= -0.15:
        actions.append("适度压低整体曝光")
    if hi <= -15:
        actions.append("收敛高光细节")
    if sh >= 15:
        actions.append("抬升暗部层次")
    if temp >= 8:
        actions.append("增加暖调氛围")
    elif temp <= -8:
        actions.append("校正偏暖呈现清透色调")
    if plan.get("curves"):
        actions.append("配合亮度曲线梳理反差")
    if plan.get("hsl") or plan.get("grading"):
        actions.append("精细校准色彩平衡")
    if not actions:
        actions.append("微调光影过渡与色彩饱和")
    text = f"{diagnosis}，本次{'，'.join(actions[:3])}，保留自然肤色与现场质感。"
    return text[:158]


def purple_bad(plan: dict[str, Any]) -> bool:
    adj = plan.get("adjustments") or {}
    if float(adj.get("exposure", 0.0)) > -0.35:
        return False
    if float(adj.get("tint", 0.0)) < -4.0:
        return True
    for band in (plan.get("grading") or {}).values():
        if isinstance(band, dict) and float(band.get("sat", 0.0)) >= 5.0:
            hue = float(band.get("hue", 0.0)) % 360.0
            if 255.0 <= hue <= 325.0:
                return True
    return False


def clean_aesthetic_rows(
    path: Path,
    group_prefix: str,
    domain: str,
    default_label_type: str,
    edit_prefix: str,
    counters: collections.Counter[str],
) -> list[dict[str, Any]]:
    seen_img_style: set[tuple[str, str]] = set()
    rows: list[dict[str, Any]] = []
    for raw in load_jsonl(path):
        metrics = raw.get("metrics") or {}
        initial = float(metrics.get("initialDeltaE", 99.0))
        rendered = float(metrics.get("renderedDeltaE", 99.0))
        if rendered >= initial:
            counters["negative_optimization"] += 1
            continue
        raw_plan = copy.deepcopy(raw.get("plan") or {})
        if purple_bad(raw_plan):
            counters["purple_exposure"] += 1
            continue
        cleaned = v2.clean_aesthetic_plan(raw_plan)
        if cleaned is None:
            counters["empty_plan"] += 1
            continue
        source = Path(raw.get("absSource") or raw.get("sourcePath") or raw.get("absImage") or raw["image"])
        if not source.is_file():
            counters["missing_source"] += 1
            continue
        src_hash = hashlib.sha256(source.read_bytes()).hexdigest()[:16]
        style_label = str(raw.get("styleLabel") or default_label_type)
        if (src_hash, style_label) in seen_img_style:
            counters["duplicate_image_style"] += 1
            continue
        seen_img_style.add((src_hash, style_label))
        cleaned["summary"] = summary_for({**raw, "_initialDE": initial}, cleaned)
        gid = f"{group_prefix}-{raw.get('groupId', raw['id'])}"
        instr = str(raw.get("instruction") or "优化整体光影层次与色彩质感，呈现自然耐看的专业成片风格；保留人物肤色与画面原有氛围，不要新增蒙版。")
        prompt = (
            f"{edit_prefix}\n"
            "Current Phos parameters: defaults except {}. Omitted current parameters retain their default values.\n"
            f"User request: {instr}"
        )
        rows.append({
            "id": str(raw["id"]),
            "task": "edit",
            "groupId": gid,
            "labelType": default_label_type,
            "_domain": domain,
            "_styleLabel": style_label,
            "_srcPath": str(source.resolve()),
            "_srcHash": src_hash,
            "_initialDE": initial,
            "_renderedDE": rendered,
            "_ssim": float(metrics.get("renderedSSIM", 0.0)),
            "images": [str(source.resolve())],
            "messages": [
                {"role": "user", "content": prompt},
                {"role": "assistant", "content": serialize_target(cleaned)},
            ],
            "serializationVersion": VERSION,
            "decoderFingerprint": FINGERPRINT,
        })
    return rows


def split_preserving_v2(
    rows: list[dict[str, Any]],
    v2_val_groups: set[str],
    v2_test_groups: set[str],
    v2_val_hashes: set[str],
    v2_test_hashes: set[str],
    baseline_test_ids: set[str],
    fallback_val_n: int,
    fallback_test_n: int,
    seed: int,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], list[dict[str, Any]]]:
    """按连通分量切分，并强制锁定 Dataset v2 的 val/test 与基线盲测样本不回流训练集。"""
    parent = {r["groupId"]: r["groupId"] for r in rows}

    def find(x: str) -> str:
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def union(a: str, b: str) -> None:
        ra, rb = find(a), find(b)
        if ra != rb:
            parent[rb if ra < rb else ra] = ra if ra < rb else rb

    hash_to_gid: dict[str, str] = {}
    for r in rows:
        h = r["_srcHash"]
        gid = r["groupId"]
        if h in hash_to_gid:
            union(hash_to_gid[h], gid)
        else:
            hash_to_gid[h] = gid

    pinned_test_c: set[str] = set()
    pinned_val_c: set[str] = set()
    for r in rows:
        cid = find(r["groupId"])
        if r["groupId"] in v2_test_groups or r["_srcHash"] in v2_test_hashes or r["id"] in baseline_test_ids:
            pinned_test_c.add(cid)
        elif r["groupId"] in v2_val_groups or r["_srcHash"] in v2_val_hashes:
            pinned_val_c.add(cid)
    pinned_val_c -= pinned_test_c

    if pinned_val_c or pinned_test_c:
        tr, va, te = [], [], []
        for r in rows:
            cid = find(r["groupId"])
            if cid in pinned_test_c:
                te.append(r)
            elif cid in pinned_val_c:
                va.append(r)
            else:
                tr.append(r)
        return tr, va, te

    return v2.split_by_group(rows, fallback_val_n, fallback_test_n, seed)


def make_mask_row(base: dict[str, Any], index: int) -> dict[str, Any]:
    plan = plan_from_row(base)
    masks = list(plan.get("masks") or [])
    is_portrait = (base.get("_domain") == "ppr10k")

    if is_portrait:
        mode = index % 4
        if mode == 0:
            mask = {
                "kind": "person", "target": "subject", "brightness": "brighten",
                "inverted": False, "adjustments": {"exposure": 0.3, "shadows": 18},
            }
            request = "开放式优化人物主体与背景光比，柔和提亮人物主体与肤色层次，必要时使用局部蒙版。"
            m_desc = "并提亮人物主体阴影层次"
        elif mode == 1:
            mask = {
                "kind": "person", "target": "background", "brightness": "darken",
                "inverted": True, "adjustments": {"exposure": -0.25, "highlights": -12},
            }
            request = "开放式优化主体与环境分离度，适度压暗背景突出人物主体，必要时使用局部蒙版。"
            m_desc = "并适度压暗背景强化主体分离"
        elif mode == 2:
            mask = {
                "kind": "subject", "target": "subject", "brightness": "brighten",
                "inverted": False, "adjustments": {"exposure": 0.25, "clarity": 8},
            }
            request = "开放式增强人像主体质感与通透度，保持背景自然柔和，自行判断是否需要局部蒙版。"
            m_desc = "并用主体蒙版提升通透度"
        else:
            mask = {
                "kind": "radial", "target": "region", "brightness": "brighten",
                "inverted": False,
                "geometry": {"x0": 0.5, "y0": 0.55, "radiusX": 0.32, "radiusY": 0.36, "feather": 0.5},
                "adjustments": {"exposure": 0.2, "shadows": 12},
            }
            request = "开放式聚焦画面中心人物区域适度补光，保持边缘自然过渡，必要时使用径向蒙版。"
            m_desc = "并建立径向蒙版柔和补光中心主体"
    else:
        mode = index % 4
        if mode == 0:
            mask = {
                "kind": "luminanceRange", "target": "highlights", "brightness": "darken",
                "inverted": False,
                "geometry": {"lumLow": 0.65, "lumHigh": 1, "lumSoft": 0.15},
                "adjustments": {"exposure": -0.15, "highlights": -20},
            }
            request = "开放式控制画面高光区域不过曝，柔和回收亮部细节，必要时使用亮度范围蒙版。"
            m_desc = "并通过亮区范围蒙版回收高光细节"
        elif mode == 1:
            mask = {
                "kind": "luminanceRange", "target": "shadows", "brightness": "brighten",
                "inverted": False,
                "geometry": {"lumLow": 0, "lumHigh": 0.35, "lumSoft": 0.15},
                "adjustments": {"exposure": 0.2, "shadows": 18},
            }
            request = "开放式整理暗部影调，适度抬升阴影通透度同时保持亮部稳定，必要时使用亮度范围蒙版。"
            m_desc = "并通过暗部范围蒙版改善阴影通透度"
        elif mode == 2:
            mask = {
                "kind": "radial", "target": "region", "brightness": "brighten",
                "inverted": False,
                "geometry": {"x0": 0.5, "y0": 0.5, "radiusX": 0.35, "radiusY": 0.35, "feather": 0.45},
                "adjustments": {"exposure": 0.2, "clarity": 10},
            }
            request = "开放式突出画面中心主体层次并微调局部清晰度，必要时使用径向蒙版。"
            m_desc = "并运用径向蒙版突显中心层次"
        else:
            mask = {
                "kind": "linear", "target": "region", "brightness": "darken",
                "inverted": False,
                "geometry": {"x0": 0.5, "y0": 0.9, "x1": 0.5, "y1": 0.4, "feather": 0.4},
                "adjustments": {"exposure": -0.2, "highlights": -15},
            }
            request = "开放式压稳画面上部天空与高光过渡，保留地景层次，必要时使用线性渐变蒙版。"
            m_desc = "并用线性渐变蒙版压稳上部高光过渡"

    plan["masks"] = masks + [mask]
    base_sum = str(plan.get("summary") or "完成全局光影与色彩调整").rstrip("。.")
    combined_sum = f"{base_sum}，{m_desc}。"
    if len(combined_sum) > 158:
        combined_sum = f"{base_sum[:115]}，{m_desc}。"
    plan["summary"] = combined_sum[:158]

    user_content = base["messages"][0]["content"]
    if "\nUser request: " not in user_content:
        raise ValueError(f"提示词缺少 User request: 段落: {base['id']}")
    head = user_content.split("\nUser request: ", 1)[0]

    row = copy.deepcopy(base)
    row["id"] = f"{base['id']}-mask-{index:04d}"
    row["labelType"] = "stage3_local_mask"
    row["messages"] = [
        {"role": "user", "content": f"{head}\nUser request: {request}"},
        {"role": "assistant", "content": serialize_target(plan)},
    ]
    row["serializationVersion"] = VERSION
    row["decoderFingerprint"] = FINGERPRINT
    return row


def sample_stratified_aesthetic(
    fk_tr: list[dict[str, Any]],
    pp_tr: list[dict[str, Any]],
    seed: int,
    total_target: int = 3000,
) -> list[dict[str, Any]]:
    """按校正振幅（>=14 / 8..14 / 3..8 / <3）与双域（FiveK + PPR10K）分层抽样。"""
    rng = random.Random(seed)

    def pick_from_pair(a_pool: list[dict[str, Any]], b_pool: list[dict[str, Any]], k: int, used: set[str]) -> list[dict[str, Any]]:
        a = [r for r in a_pool if r["id"] not in used]
        b = [r for r in b_pool if r["id"] not in used]
        rng.shuffle(a)
        rng.shuffle(b)
        out: list[dict[str, Any]] = []
        take_a = min(len(a), k // 2)
        take_b = min(len(b), k - take_a)
        out.extend(a[:take_a])
        out.extend(b[:take_b])
        if len(out) < k:
            rem = a[take_a:] + b[take_b:]
            rng.shuffle(rem)
            out.extend(rem[:k - len(out)])
        for r in out:
            used.add(r["id"])
        return out

    def amp(r: dict[str, Any]) -> float:
        return float(r.get("_initialDE", 0.0))

    used: set[str] = set()
    subtle = pick_from_pair(
        [r for r in fk_tr if amp(r) < 3],
        [r for r in pp_tr if amp(r) < 3],
        300,
        used,
    )
    high_extreme = pick_from_pair(
        [r for r in fk_tr if amp(r) >= 14],
        [r for r in pp_tr if amp(r) >= 14],
        700,
        used,
    )
    high_strong = pick_from_pair(
        [r for r in fk_tr if 8 <= amp(r) < 14],
        [r for r in pp_tr if 8 <= amp(r) < 14],
        1100,
        used,
    )
    mid_needed = max(0, total_target - len(subtle) - len(high_extreme) - len(high_strong))
    mid = pick_from_pair(
        [r for r in fk_tr if 3 <= amp(r) < 8],
        [r for r in pp_tr if 3 <= amp(r) < 8],
        mid_needed,
        used,
    )
    selected = high_extreme + high_strong + mid + subtle
    if len(selected) < total_target:
        rem = [r for r in (fk_tr + pp_tr) if r["id"] not in used]
        rng.shuffle(rem)
        selected.extend(rem[:total_target - len(selected)])
    rng.shuffle(selected)
    return selected[:total_target]


def sample_stage3_val(
    e1_val: list[dict[str, Any]],
    fk_va: list[dict[str, Any]],
    pp_va: list[dict[str, Any]],
    seed: int,
) -> list[dict[str, Any]]:
    rng = random.Random(seed)
    e1_s = v2.sample_e1_val(e1_val, target=40, seed=seed)
    fk_pool = list(fk_va)
    pp_pool = list(pp_va)
    rng.shuffle(fk_pool)
    rng.shuffle(pp_pool)
    val = e1_s + fk_pool[:44] + pp_pool[:44]
    rng.shuffle(val)
    return val[:128]


def export_row(row: dict[str, Any], e1_root: Path, images_dir: Path, cache: dict[str, str]) -> dict[str, Any]:
    materialized = v2.materialize_image(row, e1_root, images_dir, cache)
    return {
        "id": row["id"],
        "task": row.get("task", "edit"),
        "groupId": row["groupId"],
        "labelType": row.get("labelType", ""),
        "images": materialized,
        "messages": row["messages"],
        "serializationVersion": VERSION,
        "decoderFingerprint": FINGERPRINT,
    }


def assert_summary_and_prompt(rows: list[dict[str, Any]]) -> None:
    contradictory = re.compile(
        r"(不新增蒙版|不要新增蒙版|零蒙版).*(使用|增加|建立|创建).*?(蒙版)|保持.*不变.*(调整|提亮|压暗)"
    )
    for row in rows:
        user_msg = row["messages"][0]["content"]
        plan = plan_from_row(row)
        text = str(plan.get("summary") or "")
        if contradictory.search(text):
            raise AssertionError(f"summary 与操作自相矛盾: {row['id']} {text}")
        if row.get("task") == "edit":
            u_req = user_msg.split("\nUser request:", 1)[-1]
            if u_req.count("User request:") > 0:
                raise AssertionError(f"存在重复 User request: {row['id']}")
            has_masks = bool(plan.get("masks"))
            no_mask_req = ("不要新增蒙版" in u_req or "不新增蒙版" in u_req or "不加蒙版" in u_req or "零蒙版" in u_req)
            if has_masks and no_mask_req and row.get("labelType") != "targeted_refusal":
                raise AssertionError(f"指令禁蒙版但答案含蒙版: {row['id']}")
            adj = plan.get("adjustments") or {}
            exp = float(adj.get("exposure", 0.0))
            sh = float(adj.get("shadows", 0.0))
            hi = float(adj.get("highlights", 0.0))
            if "提亮整体曝光" in text and exp <= -0.3:
                raise AssertionError(f"summary 与曝光方向矛盾: {row['id']} {text} exp={exp}")
            if "压低整体曝光" in text and exp >= 0.3 and hi >= 0 and sh >= 0:
                raise AssertionError(f"summary 与曝光方向矛盾: {row['id']} {text} exp={exp}")


def assert_zero_byte_leakage(train_rows: list[dict[str, Any]], heldout_rows: list[dict[str, Any]], out_root: Path) -> int:
    def file_sha(rel: str, cache: dict[str, str]) -> str:
        if rel not in cache:
            p = out_root / rel
            cache[rel] = hashlib.sha256(p.read_bytes()).hexdigest()
        return cache[rel]

    cache: dict[str, str] = {}
    tr_hashes = {file_sha(im, cache) for r in train_rows for im in r["images"]}
    ho_hashes = {file_sha(im, cache) for r in heldout_rows for im in r["images"]}
    overlap = len(tr_hashes & ho_hashes)
    assert overlap == 0, f"发现跨切分真实图像 SHA-256 字节泄露: {overlap}"
    return overlap


def verify_llg(
    rows_by_split: list[tuple[str, list[dict[str, Any]]]],
    model_dir: Path,
    edit_schema: Path,
    crop_schema: Path,
) -> dict[str, Any]:
    try:
        from llguidance import LLMatcher
        from transformers import AutoTokenizer
        from photo_ai_protocol import build_logits_processor
    except ImportError as exc:
        total = 0
        for _, rows in rows_by_split:
            for row in rows:
                answer = row["messages"][-1]["content"]
                parsed = json.loads(answer)
                if serialize_target(parsed) != answer:
                    raise AssertionError(f"canonical JSON failed: {row['id']}")
                total += 1
        return {
            "verified": total,
            "failed": 0,
            "backend": "structural-fallback",
            "dependency": str(exc),
        }

    tokenizer = AutoTokenizer.from_pretrained(str(model_dir), local_files_only=True)
    edit_proc = build_logits_processor(tokenizer, json.loads(edit_schema.read_text(encoding="utf-8")))
    crop_proc = build_logits_processor(tokenizer, json.loads(crop_schema.read_text(encoding="utf-8"))) if crop_schema.is_file() else edit_proc

    tok_cache: dict[tuple[str, str], bool] = {}
    total = 0
    failed: list[str] = []
    for split, rows in rows_by_split:
        for row in rows:
            task = row.get("task", "edit")
            proc = crop_proc if task == "crop" else edit_proc
            answer = row["messages"][-1]["content"]
            if serialize_target(json.loads(answer)) != answer:
                raise AssertionError(f"non-canonical JSON in {split}:{row['id']}")
            ck = (task, answer)
            if ck not in tok_cache:
                ids = tokenizer.encode(answer, add_special_tokens=False)
                matcher = LLMatcher(proc.llg_tokenizer, proc.grammar)
                tok_cache[ck] = (matcher.validate_tokens(ids) == len(ids))
            if tok_cache[ck]:
                total += 1
            else:
                failed.append(f"{split}:{row['id']}")
    if failed:
        raise AssertionError(f"llguidance 校验失败 ({len(failed)} 条)，前 5 条: {failed[:5]}")
    return {
        "verified": total,
        "failed": 0,
        "backend": "llguidance",
        "uniqueCheckedAnswers": len(tok_cache),
    }


def verify_v3_zip_integrity(zip_path: Path, expected_splits: list[str]) -> dict[str, Any]:
    checked_rows = 0
    with zipfile.ZipFile(zip_path, "r") as zf:
        names = set(zf.namelist())
        for fn in REQUIRED_SCRIPTS:
            req = f"scripts/{fn}"
            assert req in names, f"ZIP 缺少脚本: {req}"
        assert "dataset-summary.json" in names, "ZIP 缺少 dataset-summary.json"
        for sp_file in expected_splits:
            assert sp_file in names, f"ZIP 缺少数据文件: {sp_file}"
            for ln in zf.read(sp_file).decode("utf-8").splitlines():
                if not ln.strip():
                    continue
                row = json.loads(ln)
                for img in row["images"]:
                    assert not Path(img).is_absolute(), f"ZIP 含绝对路径图像: {sp_file}:{row['id']} -> {img}"
                    assert img in names, f"ZIP 缺少引用图像 {img} ({sp_file}:{row['id']})"
                ans = row["messages"][-1]["content"]
                assert ans == serialize_target(json.loads(ans)), f"ZIP 内非规范 JSON: {sp_file}:{row['id']}"
                checked_rows += 1
    return {
        "zipVerifiedRows": checked_rows,
        "missingImages": 0,
        "nonCanonical": 0,
        "absolutePaths": 0,
        "scriptsPresent": len(REQUIRED_SCRIPTS),
    }


def build_blind_cases_24(
    baseline_cases_path: Path,
    fk_te: list[dict[str, Any]],
    pp_te: list[dict[str, Any]],
    all_train_rows: list[dict[str, Any]],
    out_path: Path,
) -> dict[str, Any]:
    existing = json.loads(baseline_cases_path.read_text(encoding="utf-8"))
    base12 = existing[:12]
    assert len(base12) == 12 and base12[0].get("baseParams"), "缺失前 12 条基线审美用例模板"
    template_base = copy.deepcopy(base12[0]["baseParams"])
    template_base["temperature"] = 0
    template_base["tint"] = 0

    train_ids = {r["id"] for r in all_train_rows}
    train_groups = {r["groupId"] for r in all_train_rows}
    train_hashes = {r.get("_srcHash") for r in all_train_rows if r.get("_srcHash")}
    used_imgs = {str(Path(c["inputImage"]).resolve()) for c in base12}

    def pick_unseen(pool: list[dict[str, Any]], n: int, pred) -> list[dict[str, Any]]:
        picks: list[dict[str, Any]] = []
        for r in pool:
            if len(picks) >= n:
                break
            if r["id"] in train_ids or r["groupId"] in train_groups or r.get("_srcHash") in train_hashes:
                continue
            src = str(Path(r["_srcPath"]).resolve())
            if src in used_imgs or not Path(src).is_file():
                continue
            if pred(r):
                used_imgs.add(src)
                picks.append(r)
        return picks

    rng = random.Random(20261201)
    fk_shuffled = list(fk_te)
    pp_shuffled = list(pp_te)
    rng.shuffle(fk_shuffled)
    rng.shuffle(pp_shuffled)

    # 1) 4 条高动态过曝与中性阴影防紫盲测（-P1 / -P1.5）
    over_picks = pick_unseen(
        sorted(fk_shuffled, key=lambda r: (-float(r.get("_initialDE", 0)), r["id"])),
        4,
        lambda r: r.get("_styleLabel") == "fivek-expertC-overexposed" or r["id"].endswith("-P1") or r["id"].endswith("-P1.5"),
    )
    over_instrs = [
        "画面亮部明显过曝，请合理压低曝光并回收高光细节，同时保持暗部与中性灰干净真实、严禁偏紫，不要新增蒙版。",
        "高反差过曝场景，请收住高光层次并适度压暗曝光，保持冷暖影调自然不偏品红或紫色，不要新增蒙版。",
        "Overexposed bright highlights with subtle neutral shadows: lower exposure cleanly, recover highlight detail, keep shadows neutral without purple cast, no new masks.",
        "画面偏亮过曝发白，请压低曝光与高光并梳理立体影调，避免阴影染紫或肤色发灰，不要新增蒙版。",
    ]

    # 2) 4 条极端欠曝 / 高ΔE / 白平衡校准盲测（-N1 / -N1.5 或 initialDE >= 14）
    under_picks = pick_unseen(
        sorted(fk_shuffled, key=lambda r: (-float(r.get("_initialDE", 0)), r["id"])),
        4,
        lambda r: r.get("_styleLabel") == "fivek-expertC-underexposed" or r["id"].endswith("-N1") or r["id"].endswith("-N1.5"),
    )
    if len(under_picks) < 4:
        under_picks += pick_unseen(
            sorted(fk_shuffled, key=lambda r: (-float(r.get("_initialDE", 0)), r["id"])),
            4 - len(under_picks),
            lambda r: float(r.get("_initialDE", 0)) >= 12.0,
        )
    under_instrs = [
        "极端欠曝暗沉画面，请大胆提亮曝光与暗部并兼顾高光保护，同时校正色温与 tint 偏色呈现通透电影感，不要新增蒙版。",
        "照片严重欠曝偏灰，请大幅提亮主体与中间调、增强反差并校准白平衡偏移，保留自然色彩，不要新增蒙版。",
        "Underexposed muddy frame with color cast: lift exposure and shadows boldly, recover clean tonal contrast, and balance white-balance temperature and tint cleanly, no new masks.",
        "大幅欠曝夜景/暗调照片，请合理提高曝光并精细调整暗部与高光过渡，校正灰暗偏色使整体透亮耐看，不要新增蒙版。",
    ]

    # 3) 4 条开放式局部蒙版盲测（2 人像 + 2 风景，不限制禁止蒙版）
    mask_ppr = pick_unseen(pp_shuffled, 2, lambda _: True)
    mask_fk = pick_unseen(fk_shuffled, 2, lambda r: r.get("_styleLabel") == "fivek-expertC-normal")
    mask_cases_specs = list(zip(mask_ppr, [
        "开放式人像精修：请先诊断人物受光与背景光比关系，用人物/主体与局部蒙版分离主体和背景、兼顾自然肤色质感。",
        "Open-ended portrait retouch: inspect lighting contrast between the subject and background, refine global tone and use person/subject/local masks where helpful while keeping skin natural.",
    ])) + list(zip(mask_fk, [
        "开放式风景/日常光影整理：请分析亮部天空与暗部地景层次，自行决定是否使用亮度范围或渐变蒙版做出立体过渡。",
        "开放式商业成片优化：观察画面主次区域与高光/暗部反差，合理组合全局调整与局部蒙版提升画面层次。",
    ]))

    new12: list[dict[str, Any]] = []
    for bucket, picks, instrs in (
        ("overexposed-antipurple", over_picks, over_instrs),
        ("underexposed-highde", under_picks, under_instrs),
    ):
        for r, instr in zip(picks, instrs):
            new12.append({
                "id": r["id"],
                "group": f"stage3-{bucket}",
                "task": "edit",
                "instruction": instr,
                "inputImage": r["_srcPath"],
                "baseParams": copy.deepcopy(template_base),
                "protectedFields": [],
            })
    for r, instr in mask_cases_specs:
        new12.append({
            "id": r["id"],
            "group": "stage3-open-masks",
            "task": "edit",
            "instruction": instr,
            "inputImage": r["_srcPath"],
            "baseParams": copy.deepcopy(template_base),
            "protectedFields": [],
        })

    assert len(new12) == 12, f"新增盲测用例不足 12 条（仅 {len(new12)} 条）"
    all24 = base12 + new12
    for c in all24:
        assert Path(c["inputImage"]).is_file(), f"盲测图像缺失: {c['inputImage']}"
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(all24, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return {
        "totalCases": len(all24),
        "baselineCount": len(base12),
        "newCount": len(new12),
        "newGroups": dict(collections.Counter(c["group"] for c in new12)),
        "path": str(out_path),
    }


def main() -> None:
    ap = argparse.ArgumentParser(description="Build Phos Stage-3 Dataset v3 for Kaggle 2xT4")
    ap.add_argument("--e1-source", type=Path, default=DEFAULT_E1)
    ap.add_argument("--v2-source", type=Path, default=DEFAULT_V2)
    ap.add_argument("--fivek-solved", type=Path, default=DEFAULT_FIVEK)
    ap.add_argument("--ppr10k-solved", type=Path, default=DEFAULT_PPR)
    ap.add_argument("--out", type=Path, default=DEFAULT_OUT)
    ap.add_argument("--model-dir", type=Path, default=DEFAULT_MODEL)
    ap.add_argument("--edit-schema", type=Path, default=DEFAULT_EDIT_SCHEMA)
    ap.add_argument("--crop-schema", type=Path, default=DEFAULT_CROP_SCHEMA)
    ap.add_argument("--baseline-cases", type=Path, default=DEFAULT_BASELINE_CASES)
    ap.add_argument("--emit-blind-cases", type=Path, default=None)
    ap.add_argument("--verify-llguidance", action="store_true")
    ap.add_argument("--zip", action="store_true")
    args = ap.parse_args()

    out = args.out.resolve()
    staged_base12: list[dict[str, Any]] | None = None
    if args.baseline_cases.is_file():
        staged_base12 = json.loads(args.baseline_cases.read_text(encoding="utf-8"))[:12]

    out.mkdir(parents=True, exist_ok=True)
    for sub in ("full", "stage3_balanced", "smoke200", "images", "scripts"):
        p = out / sub
        if p.exists():
            shutil.rmtree(p)
    (out / "dataset-summary.json").unlink(missing_ok=True)

    e1 = args.e1_source.resolve()
    e1_train = load_jsonl(e1 / "full/train.jsonl")
    e1_val = load_jsonl(e1 / "full/validation.jsonl")
    e1_test = load_jsonl(e1 / "full/test.jsonl")
    for row in e1_train + e1_val + e1_test:
        row["_domain"] = "e1"
        row["messages"][-1]["content"] = serialize_target(plan_from_row(row))
        row["serializationVersion"] = VERSION
        row["decoderFingerprint"] = FINGERPRINT

    edit_prefix = v2.extract_edit_system_prefix(e1_train)

    # 读取 Dataset v2 保留的 val/test 边界，避免已盲测/保留组在 v3 中回流进训练集
    v2_val_groups: set[str] = set()
    v2_test_groups: set[str] = set()
    v2_val_hashes: set[str] = set()
    v2_test_hashes: set[str] = set()
    if args.v2_source.is_dir() and (args.v2_source / "full/validation.jsonl").is_file():
        for sp_name, gset, hset in (
            ("full/validation.jsonl", v2_val_groups, v2_val_hashes),
            ("full/test.jsonl", v2_test_groups, v2_test_hashes),
        ):
            for row in load_jsonl(args.v2_source / sp_name):
                gset.add(row["groupId"])
                for im in row.get("images") or []:
                    hset.add(Path(im).stem)
                    p = args.v2_source / im
                    if p.is_file():
                        hset.add(hashlib.sha256(p.read_bytes()).hexdigest()[:16])

    baseline_test_ids = {c["id"] for c in staged_base12} if staged_base12 else set()

    counters: collections.Counter[str] = collections.Counter()
    fk_all = clean_aesthetic_rows(args.fivek_solved.resolve(), "fivek", "fivek", "fivek_aesthetic", edit_prefix, counters)
    pp_all = clean_aesthetic_rows(args.ppr10k_solved.resolve(), "ppr10k", "ppr10k", "ppr10k_portrait", edit_prefix, counters)

    fk_tr, fk_va, fk_te = split_preserving_v2(fk_all, v2_val_groups, v2_test_groups, v2_val_hashes, v2_test_hashes, baseline_test_ids, 100, 100, 20261129)
    pp_tr, pp_va, pp_te = split_preserving_v2(pp_all, v2_val_groups, v2_test_groups, v2_val_hashes, v2_test_hashes, baseline_test_ids, 80, 80, 20261129)

    rng = random.Random(20261130)
    full_train = e1_train + fk_tr + pp_tr
    full_val = e1_val + fk_va + pp_va
    full_test = e1_test + fk_te + pp_te
    rng.shuffle(full_train)

    e1_replay = v2.sample_e1_replay(e1_train, target_total=2100, seed=20261130)
    aes_base = sample_stratified_aesthetic(fk_tr, pp_tr, seed=20261130, total_target=3000)

    # 双域均衡构造 900 条合法局部蒙版样本（FiveK 与 PPR10K 各约一半）
    fk_mask_cand = [r for r in aes_base if r["_domain"] == "fivek" and not plan_from_row(r).get("masks")]
    pp_mask_cand = [r for r in aes_base if r["_domain"] == "ppr10k" and not plan_from_row(r).get("masks")]
    rng.shuffle(fk_mask_cand)
    rng.shuffle(pp_mask_cand)
    mask_sources = pp_mask_cand[:450] + fk_mask_cand[:450]
    if len(mask_sources) < 900:
        extra = [r for r in (pp_mask_cand[450:] + fk_mask_cand[450:])]
        mask_sources.extend(extra[:900 - len(mask_sources)])
    mask_rows = [make_mask_row(r, i) for i, r in enumerate(mask_sources[:900])]

    stage_train = e1_replay + aes_base + mask_rows
    rng.shuffle(stage_train)

    stage_val = sample_stage3_val(e1_val, fk_va, pp_va, seed=20261130)

    # smoke200 均衡冒烟子集（兼容 Notebook RUN_MODE="smoke"）
    smoke_tr = list(e1_replay[:80]) + [r for r in aes_base if r["_domain"] == "fivek"][:50] + [r for r in aes_base if r["_domain"] == "ppr10k"][:50] + list(mask_rows[:20])
    rng.shuffle(smoke_tr)
    smoke_va = list(stage_val[:40])

    # DPO 提示词抽样集（严格仅源自 stage3_balanced/train，共 1,200 条覆盖过曝/欠曝/人像/局部蒙版）
    dpo_over = [r for r in aes_base if r.get("_styleLabel") == "fivek-expertC-overexposed"]
    dpo_under = [r for r in aes_base if r.get("_styleLabel") == "fivek-expertC-underexposed"]
    dpo_norm = [r for r in aes_base if r.get("_styleLabel") == "fivek-expertC-normal"]
    dpo_ppr = [r for r in aes_base if r["_domain"] == "ppr10k"]
    dpo_mask = list(mask_rows)
    for pool in (dpo_over, dpo_under, dpo_norm, dpo_ppr, dpo_mask):
        rng.shuffle(pool)
    dpo_prompts = dpo_over[:250] + dpo_under[:250] + dpo_norm[:200] + dpo_ppr[:300] + dpo_mask[:200]
    rng.shuffle(dpo_prompts)
    dpo_prompts = dpo_prompts[:1200]

    images_dir = out / "images"
    images_dir.mkdir()
    cache: dict[str, str] = {}
    split_rows = [
        ("full/train", full_train),
        ("full/validation", full_val),
        ("full/test", full_test),
        ("stage3_balanced/train", stage_train),
        ("stage3_balanced/validation", stage_val),
        ("stage3_balanced/dpo_prompts", dpo_prompts),
        ("smoke200/train", smoke_tr),
        ("smoke200/validation", smoke_va),
    ]
    exported: dict[str, list[dict[str, Any]]] = {}
    for name, rows in split_rows:
        assert_summary_and_prompt(rows)
        exported[name] = [export_row(r, e1, images_dir, cache) for r in rows]
        dest = out / f"{name}.jsonl"
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in exported[name]), encoding="utf-8")

    # 严格的 groupId、相对路径与文件字节 SHA-256 零泄露校验
    all_trains = exported["full/train"] + exported["stage3_balanced/train"] + exported["stage3_balanced/dpo_prompts"] + exported["smoke200/train"]
    all_heldouts = exported["full/validation"] + exported["full/test"] + exported["stage3_balanced/validation"] + exported["smoke200/validation"]
    v2.assert_zero_leakage(all_trains, all_heldouts, "all_splits")
    sha_overlap = assert_zero_byte_leakage(all_trains, all_heldouts, out)

    scripts_out = out / "scripts"
    scripts_out.mkdir()
    for name in REQUIRED_SCRIPTS:
        src = SCRIPT_DIR / name
        if not src.is_file():
            raise FileNotFoundError(f"缺少必打包脚本: {src}")
        dst = scripts_out / name
        shutil.copy2(src, dst)
        if dst.suffix == ".py":
            py_compile.compile(str(dst), doraise=True)
        elif dst.suffix == ".ipynb":
            nb = json.loads(dst.read_text(encoding="utf-8"))
            for cell in nb["cells"]:
                if cell.get("cell_type") == "code":
                    compile("".join(cell["source"]), name, "exec")

    llg: dict[str, Any] = {"verified": 0, "failed": 0, "backend": "skipped"}
    if args.verify_llguidance:
        llg = verify_llg(list(exported.items()), args.model_dir, args.edit_schema, args.crop_schema)

    def amp(r: dict[str, Any]) -> float:
        return float(r.get("_initialDE", 0.0))

    subtle_aes_n = sum(1 for r in aes_base if amp(r) < 3)
    e1_subtle_n = sum(1 for r in e1_replay if r.get("labelType") in ("targeted_subtle_edit", "explicit-no-edit", "targeted_refusal"))

    summary: dict[str, Any] = {
        "version": "stage3-20261130",
        "serializationVersion": VERSION,
        "decoderFingerprint": FINGERPRINT,
        "splits": {k: len(v) for k, v in exported.items()},
        "stage3Composition": {
            "e1Replay": len(e1_replay),
            "aesthetic": len(aes_base),
            "localMasks": len(mask_rows),
            "e1ByLabel": dict(collections.Counter(r.get("labelType") or "unknown" for r in e1_replay)),
            "maskByDomain": dict(collections.Counter(r["_domain"] for r in mask_sources[:900])),
        },
        "aestheticAmplitude": {
            "high_ge_14": sum(1 for r in aes_base if amp(r) >= 14),
            "high_8_to_14": sum(1 for r in aes_base if 8 <= amp(r) < 14),
            "high_ge_8": sum(1 for r in aes_base if amp(r) >= 8),
            "mid_3_to_8": sum(1 for r in aes_base if 3 <= amp(r) < 8),
            "subtle_lt_3": subtle_aes_n,
        },
        "stage3RestraintAndSubtle": {
            "aestheticSubtleLt3": subtle_aes_n,
            "e1SubtleAndRefusal": e1_subtle_n,
            "totalTrainSubtleOrRestraint": subtle_aes_n + e1_subtle_n,
            "shareOfStage3TrainPct": round((subtle_aes_n + e1_subtle_n) / len(stage_train) * 100.0, 2),
        },
        "dropped": dict(counters),
        "uniqueImages": len({im for rows in exported.values() for r in rows for im in r["images"]}),
        "heldoutOverlap": {"groups": 0, "images": 0, "sha256": sha_overlap},
        "llguidance": llg,
    }

    if args.emit_blind_cases is not None and staged_base12:
        tmp_cases_in = out / "_base12_tmp.json"
        tmp_cases_in.write_text(json.dumps(staged_base12, ensure_ascii=False), encoding="utf-8")
        try:
            summary["blindCases24"] = build_blind_cases_24(tmp_cases_in, fk_te, pp_te, full_train + stage_train, args.emit_blind_cases.resolve())
        finally:
            tmp_cases_in.unlink(missing_ok=True)

    summary_path = out / "dataset-summary.json"
    summary_path.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    def write_clean_zip(target_zip: Path) -> None:
        if target_zip.exists():
            target_zip.unlink()
        include_dirs = ("full", "stage3_balanced", "smoke200", "images", "scripts")
        with zipfile.ZipFile(target_zip, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
            for dname in include_dirs:
                dp = out / dname
                if dp.is_dir():
                    for path in sorted(dp.rglob("*")):
                        if path.is_file():
                            zf.write(path, path.relative_to(out).as_posix())
            if summary_path.is_file():
                zf.write(summary_path, "dataset-summary.json")

    if args.zip:
        zip_path = out.with_suffix(".zip")
        expected_files = [f"{name}.jsonl" for name, _ in split_rows]
        write_clean_zip(zip_path)
        zcheck = verify_v3_zip_integrity(zip_path, expected_files)
        summary["zipSelfCheck"] = {
            **zcheck,
            "zipPath": str(zip_path),
            "mb": round(zip_path.stat().st_size / 1e6, 2),
        }
        summary_path.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        write_clean_zip(zip_path)
        zcheck2 = verify_v3_zip_integrity(zip_path, expected_files)
        assert zcheck2["missingImages"] == 0 and zcheck2["nonCanonical"] == 0
        print(f"ZIP={zip_path} ({summary['zipSelfCheck']['mb']} MB)")

    print(json.dumps(summary, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
