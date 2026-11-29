#!/usr/bin/env python3
"""构建 Phos Dataset v2（指令控参/保护回放 + MIT-Adobe FiveK + PPR10K 人像审美）用于 Kaggle 2×T4 续训。

产出目录结构：
- `full/`: 全量 E1 train (4,620) + FiveK train + PPR10K train，以及严格按 groupId 隔离的 validation / test
- `stage2_balanced/`: 2,880 train + 64 validation（40% E1 分层防遗忘回放 + 30% FiveK 精选 + 30% PPR10K 人像精选），
  专为 2×T4 单晚 1 完整 epoch 余弦退火（180 steps）设计
- `smoke200/`: 200 train + 40 validation 均衡冒烟集
- `images/`: 去重图像池（E1 复原 + FiveK/PPR10K 512px JPG 无损去重拷贝）
- `scripts/`: 打包最新 `kaggle_train_phos_qwen3_vl.py`、`photo_ai_protocol.py`、`Phos_Qwen3_VL_4B_Kaggle_2xT4.ipynb`、`convert_peft_to_phos_mlx.py`
"""
from __future__ import annotations

import argparse
import collections
import hashlib
import json
import py_compile
import random
import shutil
import sys
import zipfile
from pathlib import Path
from typing import Any

from PIL import Image, ImageOps

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))
from photo_ai_protocol import FINGERPRINT, VERSION, build_logits_processor, serialize_target  # noqa: E402


DEFAULT_E1 = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-Kaggle-Ready-20261128")
DEFAULT_FIVEK_SOLVED = Path("/Users/yangxiaoying/Desktop/Phos资料/datasets/MIT-Adobe-FiveK/colormatch_solved/merged/solved_passed.jsonl")
DEFAULT_PPR10K_SOLVED = Path("/Users/yangxiaoying/Desktop/Phos资料/datasets/PPR10K/colormatch_solved/merged/solved_passed.jsonl")
DEFAULT_OUT = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-Kaggle-Ready-v2-20261129")
DEFAULT_MODEL_DIR = Path.home() / "Library/Application Support/Phos/MLX/model"
DEFAULT_EDIT_SCHEMA = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-P0-P1-20261018/protocol/edit-schema.json")
DEFAULT_CROP_SCHEMA = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-P0-P1-20261018/protocol/crop-schema.json")

REQUIRED_SCRIPTS = (
    "kaggle_train_phos_qwen3_vl.py",
    "photo_ai_protocol.py",
    "Phos_Qwen3_VL_4B_Kaggle_2xT4.ipynb",
    "convert_peft_to_phos_mlx.py",
)


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    return [json.loads(ln) for ln in path.read_text(encoding="utf-8").splitlines() if ln.strip()]


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def extract_edit_system_prefix(rows: list[dict[str, Any]]) -> str:
    marker = "\nCurrent Phos parameters:"
    for r in rows:
        if r.get("task") == "edit":
            content = r["messages"][0]["content"]
            if marker in content:
                return content.split(marker, 1)[0]
    raise RuntimeError("未能在 E1 train.jsonl 中找到 edit 系统指令前缀。")


def clean_aesthetic_plan(plan: dict[str, Any]) -> dict[str, Any] | None:
    p: dict[str, Any] = {
        "summary": str(plan.get("summary") or "").strip() or "优化整体明暗层次与色彩平衡，呈现自然耐看的成片观感。",
        "adjustments": {k: v for k, v in dict(plan.get("adjustments") or {}).items() if v != 0},
        "masks": list(plan.get("masks") or []),
    }
    if isinstance(plan.get("curves"), dict) and plan["curves"]:
        p["curves"] = dict(plan["curves"])

    if isinstance(plan.get("hsl"), dict):
        cleaned_hsl: dict[str, dict[str, Any]] = {}
        for color, ch in plan["hsl"].items():
            if not isinstance(ch, dict):
                continue
            nz = {k: v for k, v in ch.items() if v != 0}
            if nz:
                cleaned_hsl[color] = nz
        if cleaned_hsl:
            p["hsl"] = cleaned_hsl

    if isinstance(plan.get("grading"), dict):
        cleaned_gr: dict[str, dict[str, Any]] = {}
        for band, val in plan["grading"].items():
            if not isinstance(val, dict):
                continue
            nz: dict[str, Any] = {}
            sat_v = val.get("sat", 0)
            lum_v = val.get("lum", 0)
            if sat_v != 0:
                if "hue" in val:
                    nz["hue"] = val["hue"]
                nz["sat"] = sat_v
            if lum_v != 0:
                nz["lum"] = lum_v
            if nz:
                cleaned_gr[band] = nz
        if cleaned_gr:
            p["grading"] = cleaned_gr

    has_edit = bool(p["adjustments"] or p.get("curves") or p.get("hsl") or p.get("grading") or p["masks"])
    if not has_edit:
        return None
    return p


def load_solved_aesthetic_rows(
    solved_path: Path,
    domain: str,
    prefix: str,
    group_prefix: str,
    default_label_type: str,
) -> tuple[list[dict[str, Any]], int, int]:
    raw_rows = load_jsonl(solved_path)
    out: list[dict[str, Any]] = []
    dropped_empty = 0
    dropped_dup_img = 0
    seen_img_style: set[tuple[str, str]] = set()
    for r in raw_rows:
        cleaned = clean_aesthetic_plan(r["plan"])
        if cleaned is None:
            dropped_empty += 1
            continue
        src_img = Path(r.get("absSource") or r.get("sourcePath") or r.get("absImage") or r["image"])
        if not src_img.is_file():
            raise FileNotFoundError(f"{domain} 样本缺少源图: {src_img} (id={r['id']})")
        src_hash = sha256_bytes(src_img.read_bytes())[:16]
        style_label = r.get("styleLabel") or default_label_type
        if (src_hash, style_label) in seen_img_style:
            dropped_dup_img += 1
            continue
        seen_img_style.add((src_hash, style_label))
        gid = f"{group_prefix}-{r['groupId']}"
        instruction = r["instruction"]
        prompt = (
            f"{prefix}\n"
            "Current Phos parameters: defaults except {}. Omitted current parameters retain their default values.\n"
            f"User request: {instruction}"
        )
        m = r.get("metrics") or {}
        out.append({
            "id": str(r["id"]),
            "task": "edit",
            "groupId": gid,
            "labelType": default_label_type,
            "_domain": domain,
            "_styleLabel": style_label,
            "_srcPath": str(src_img.resolve()),
            "_srcHash": src_hash,
            "_ssim": float(m.get("renderedSSIM", 0.0)),
            "_de": float(m.get("renderedDeltaE", 99.0)),
            "images": [str(src_img.resolve())],
            "messages": [
                {"role": "user", "content": prompt},
                {"role": "assistant", "content": serialize_target(cleaned)},
            ],
            "serializationVersion": VERSION,
            "decoderFingerprint": FINGERPRINT,
        })
    return out, dropped_empty, dropped_dup_img


def split_by_group(
    rows: list[dict[str, Any]],
    val_groups_n: int,
    test_groups_n: int,
    seed: int,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], list[dict[str, Any]]]:
    # 用并查集将共享同一图像 SHA-256 的 groupId 归入同一连通分量，彻底防止跨组重复图泄露
    parent = {r["groupId"]: r["groupId"] for r in rows}

    def find(x: str) -> str:
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def union(a: str, b: str) -> None:
        ra, rb = find(a), find(b)
        if ra != rb:
            if ra < rb:
                parent[rb] = ra
            else:
                parent[ra] = rb

    hash_to_gid: dict[str, str] = {}
    for r in rows:
        h = r["_srcHash"]
        gid = r["groupId"]
        if h in hash_to_gid:
            union(hash_to_gid[h], gid)
        else:
            hash_to_gid[h] = gid

    clusters = sorted({find(r["groupId"]) for r in rows})
    rng = random.Random(seed)
    rng.shuffle(clusters)
    assert len(clusters) > val_groups_n + test_groups_n, (
        f"组分量不足以切分 val={val_groups_n} + test={test_groups_n}（仅有 {len(clusters)} 组）"
    )
    val_c = set(clusters[:val_groups_n])
    test_c = set(clusters[val_groups_n:val_groups_n + test_groups_n])
    tr, va, te = [], [], []
    for r in rows:
        cid = find(r["groupId"])
        if cid in val_c:
            va.append(r)
        elif cid in test_c:
            te.append(r)
        else:
            tr.append(r)
    return tr, va, te


def sample_e1_replay(e1_train: list[dict[str, Any]], target_total: int = 1152, seed: int = 20261129) -> list[dict[str, Any]]:
    rng = random.Random(seed)
    used_ids: set[str] = set()
    selected: list[dict[str, Any]] = []

    def take_from(cands: list[dict[str, Any]], limit: int) -> int:
        avail = [r for r in cands if r["id"] not in used_ids]
        rng.shuffle(avail)
        picked = avail[:limit]
        for r in picked:
            used_ids.add(r["id"])
            selected.append(r)
        return len(picked)

    # 1. 四大精准补强桶
    take_from([r for r in e1_train if r.get("labelType") == "targeted_existing_edits"], 240)
    take_from([r for r in e1_train if r.get("labelType") == "targeted_combined_style"], 200)
    take_from([r for r in e1_train if r.get("labelType") == "targeted_refusal"], 120)
    take_from([r for r in e1_train if r.get("labelType") == "targeted_subtle_edit"], 80)
    # 2. 构图裁剪
    take_from([r for r in e1_train if r.get("task") == "crop"], 120)
    # 3. 含局部蒙版的 edit 样本
    take_from(
        [
            r for r in e1_train
            if r.get("task") == "edit" and bool(json.loads(r["messages"][-1]["content"]).get("masks"))
        ],
        220,
    )
    # 4. 其余类别分层补齐至 1152（优先保留稀有手工/方向/无修改类，其余由 synthetic_verified 补足）
    need = max(0, target_total - len(selected))
    rare_labels = ("explicit-no-edit", "approved-style", "colormatch-pair", "directional_synthetic_verified")
    for lbl in rare_labels:
        if need <= 0:
            break
        added = take_from([r for r in e1_train if r.get("labelType") == lbl], need)
        need -= added
    if need > 0:
        take_from(e1_train, need)
    return selected[:target_total]


def sample_aesthetic_balanced(
    rows: list[dict[str, Any]],
    quotas: list[tuple[str, int]],
    total_target: int,
) -> list[dict[str, Any]]:
    ranked = sorted(rows, key=lambda r: (-r["_ssim"], r["_de"], r["id"]))
    used_groups: set[str] = set()
    used_ids: set[str] = set()
    selected: list[dict[str, Any]] = []

    for style_key, quota in quotas:
        count = 0
        for r in ranked:
            if count >= quota:
                break
            if r["_styleLabel"] != style_key:
                continue
            if r["groupId"] in used_groups or r["id"] in used_ids:
                continue
            used_groups.add(r["groupId"])
            used_ids.add(r["id"])
            selected.append(r)
            count += 1

    # 若某一子风格不足配额，按质量优先从同域剩余独立组顺补
    if len(selected) < total_target:
        for r in ranked:
            if len(selected) >= total_target:
                break
            if r["groupId"] in used_groups or r["id"] in used_ids:
                continue
            used_groups.add(r["groupId"])
            used_ids.add(r["id"])
            selected.append(r)

    # 极端兜底（同一组允许第 2 条）
    if len(selected) < total_target:
        for r in ranked:
            if len(selected) >= total_target:
                break
            if r["id"] in used_ids:
                continue
            used_ids.add(r["id"])
            selected.append(r)

    assert len(selected) == total_target, f"审美分层采样不足：期望 {total_target}，实际 {len(selected)}"
    return selected


def sample_e1_val(e1_val: list[dict[str, Any]], target: int = 32, seed: int = 20261129) -> list[dict[str, Any]]:
    rng = random.Random(seed)
    used: set[str] = set()
    out: list[dict[str, Any]] = []

    def take(cands: list[dict[str, Any]], k: int) -> None:
        avail = [r for r in cands if r["id"] not in used]
        rng.shuffle(avail)
        for r in avail[:k]:
            used.add(r["id"])
            out.append(r)

    take([r for r in e1_val if r.get("task") == "crop"], 6)
    take([r for r in e1_val if r.get("task") == "edit" and bool(json.loads(r["messages"][-1]["content"]).get("masks"))], 10)
    take([r for r in e1_val if r.get("labelType") == "directional_synthetic_verified"], 4)
    take(e1_val, max(0, target - len(out)))
    return out[:target]


def clean_row_for_export(row: dict[str, Any]) -> dict[str, Any]:
    keep = ("id", "task", "groupId", "labelType", "images", "messages", "serializationVersion", "decoderFingerprint")
    return {k: row[k] for k in keep if k in row}


def materialize_image(
    row: dict[str, Any],
    e1_root: Path,
    out_images_dir: Path,
    cache: dict[str, str],
) -> list[str]:
    if row.get("_domain") in ("fivek", "ppr10k"):
        src = Path(row["_srcPath"])
        key = f"ext::{src}"
        if key not in cache:
            raw = src.read_bytes()
            digest = sha256_bytes(raw)[:16]
            rel = f"images/{digest}.jpg"
            dest = out_images_dir / f"{digest}.jpg"
            if not dest.exists():
                need_reencode = src.suffix.lower() not in (".jpg", ".jpeg")
                if not need_reencode:
                    with Image.open(src) as im:
                        if max(im.size) > 512 or im.mode != "RGB":
                            need_reencode = True
                if not need_reencode:
                    dest.write_bytes(raw)
                else:
                    with Image.open(src) as im:
                        im = ImageOps.exif_transpose(im).convert("RGB")
                        if max(im.size) > 512:
                            im.thumbnail((512, 512), Image.Resampling.LANCZOS)
                        im.save(dest, format="JPEG", quality=85, optimize=True)
            cache[key] = rel
        return [cache[key]]

    # E1 既有样本：原样复用到相同相对路径，确保 validation/test 完全等价且无多余拷贝
    rels: list[str] = []
    for rel in row["images"]:
        ck = f"e1::{rel}"
        if ck not in cache:
            src = e1_root / rel
            if not src.is_file():
                raise FileNotFoundError(f"E1 图像缺失: {src}")
            dest = out_images_dir.parent / rel
            dest.parent.mkdir(parents=True, exist_ok=True)
            if not dest.exists():
                shutil.copy2(src, dest)
            cache[ck] = rel
        rels.append(cache[ck])
    return rels


def assert_zero_leakage(train_rows: list[dict[str, Any]], heldout_rows: list[dict[str, Any]], tag: str) -> None:
    held_g = {r["groupId"] for r in heldout_rows}
    held_i = {img for r in heldout_rows for img in r["images"]}
    tr_g = {r["groupId"] for r in train_rows}
    tr_i = {img for r in train_rows for img in r["images"]}
    lg = len(tr_g & held_g)
    li = len(tr_i & held_i)
    assert lg == 0 and li == 0, f"[{tag}] 发生数据泄露: groups={lg}, images={li}"


def verify_llguidance_rows(
    all_splits: list[tuple[str, list[dict[str, Any]]]],
    model_dir: Path,
    edit_schema: Path,
    crop_schema: Path | None,
) -> dict[str, int]:
    from llguidance import LLMatcher
    from transformers import AutoTokenizer

    if not edit_schema.is_file():
        raise SystemExit(f"找不到 edit-schema.json：{edit_schema}")
    tokenizer = AutoTokenizer.from_pretrained(str(model_dir), local_files_only=True)
    edit_proc = build_logits_processor(tokenizer, json.loads(edit_schema.read_text(encoding="utf-8")))
    crop_proc = build_logits_processor(tokenizer, json.loads(crop_schema.read_text(encoding="utf-8"))) if crop_schema and crop_schema.is_file() else None

    tok_cache: dict[tuple[str, str], bool] = {}
    ok_total = 0
    bad: list[tuple[str, str, str]] = []
    for name, rows in all_splits:
        for r in rows:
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
                bad.append((name, r["id"], ans))
    if bad:
        print("FAIL: llguidance 校验未通过样本前 5 条:", bad[:5], file=sys.stderr)
        raise SystemExit(1)
    print(f"✓ llguidance 逐 token 校验通过：{ok_total} / {ok_total}（0 丢弃）")
    return {"verified": ok_total, "droppedNonCanonical": 0}


def verify_zip_integrity(zip_path: Path) -> dict[str, Any]:
    with zipfile.ZipFile(zip_path, "r") as zf:
        names = set(zf.namelist())
        for fn in REQUIRED_SCRIPTS:
            req = f"scripts/{fn}"
            assert req in names, f"ZIP 缺少脚本: {req}"
        assert "dataset-summary.json" in names, "ZIP 缺少 dataset-summary.json"
        checked_rows = 0
        for sp_file in (
            "full/train.jsonl", "full/validation.jsonl", "full/test.jsonl",
            "stage2_balanced/train.jsonl", "stage2_balanced/validation.jsonl",
            "smoke200/train.jsonl", "smoke200/validation.jsonl",
        ):
            assert sp_file in names, f"ZIP 缺少数据文件: {sp_file}"
            for ln in zf.read(sp_file).decode("utf-8").splitlines():
                if not ln.strip():
                    continue
                row = json.loads(ln)
                for img in row["images"]:
                    assert img in names, f"ZIP 缺少引用图像 {img} ({sp_file}:{row['id']})"
                ans = row["messages"][-1]["content"]
                assert ans == serialize_target(json.loads(ans)), f"ZIP 内非规范 JSON: {sp_file}:{row['id']}"
                checked_rows += 1
    return {"zipVerifiedRows": checked_rows, "missingImages": 0, "nonCanonical": 0}


def main() -> None:
    p = argparse.ArgumentParser(description="Build Phos Dataset v2 for Kaggle 2×T4")
    p.add_argument("--e1-source", type=Path, default=DEFAULT_E1)
    p.add_argument("--fivek-solved", type=Path, default=DEFAULT_FIVEK_SOLVED)
    p.add_argument("--ppr10k-solved", type=Path, default=DEFAULT_PPR10K_SOLVED)
    p.add_argument("--out", type=Path, default=DEFAULT_OUT)
    p.add_argument("--verify-llguidance", action="store_true")
    p.add_argument("--model-dir", type=Path, default=DEFAULT_MODEL_DIR)
    p.add_argument("--edit-schema", type=Path, default=DEFAULT_EDIT_SCHEMA)
    p.add_argument("--crop-schema", type=Path, default=DEFAULT_CROP_SCHEMA)
    p.add_argument("--zip", action="store_true")
    args = p.parse_args()

    e1_root = args.e1_source.resolve()
    out_root = args.out.resolve()
    if out_root.exists():
        shutil.rmtree(out_root)
    out_root.mkdir(parents=True, exist_ok=True)

    # 1. 加载 E1 原包（保留原始 val/test 边界）
    e1_train = load_jsonl(e1_root / "full/train.jsonl")
    e1_val = load_jsonl(e1_root / "full/validation.jsonl")
    e1_test = load_jsonl(e1_root / "full/test.jsonl")
    for r in e1_train + e1_val + e1_test:
        r["_domain"] = "e1"
        r["messages"][-1]["content"] = serialize_target(json.loads(r["messages"][-1]["content"]))
        r["serializationVersion"] = VERSION
        r["decoderFingerprint"] = FINGERPRINT

    prefix = extract_edit_system_prefix(e1_train)

    # 2. 加载并清洗 FiveK / PPR10K 求解结果
    fivek_all, fivek_empty, fivek_dup = load_solved_aesthetic_rows(
        args.fivek_solved.resolve(), "fivek", prefix, "fivek", "fivek_aesthetic"
    )
    ppr_all, ppr_empty, ppr_dup = load_solved_aesthetic_rows(
        args.ppr10k_solved.resolve(), "ppr10k", prefix, "ppr10k", "ppr10k_portrait"
    )
    print(
        f"FiveK: 有效={len(fivek_all)}, 剔除空计划={fivek_empty}, 去重={fivek_dup} | "
        f"PPR10K: 有效={len(ppr_all)}, 剔除空计划={ppr_empty}, 去重={ppr_dup}"
    )

    fivek_tr, fivek_va, fivek_te = split_by_group(fivek_all, val_groups_n=100, test_groups_n=100, seed=20261129)
    ppr_tr, ppr_va, ppr_te = split_by_group(ppr_all, val_groups_n=80, test_groups_n=80, seed=20261129)

    rng = random.Random(20261129)

    # 3. 构造 full / stage2_balanced / smoke200
    full_train = list(e1_train) + list(fivek_tr) + list(ppr_tr)
    full_val = list(e1_val) + list(fivek_va) + list(ppr_va)
    full_test = list(e1_test) + list(fivek_te) + list(ppr_te)
    rng.shuffle(full_train)

    e1_replay = sample_e1_replay(e1_train, target_total=1152, seed=20261129)
    fivek_s2 = sample_aesthetic_balanced(
        fivek_tr,
        quotas=[
            ("fivek-expertC-overexposed", 172),
            ("fivek-expertC-underexposed", 172),
            ("fivek-expertC-normal", 520),
        ],
        total_target=864,
    )
    ppr_s2 = sample_aesthetic_balanced(
        ppr_tr,
        quotas=[
            ("ppr10k-expertB-natural", 288),
            ("ppr10k-expertA-commercial", 576),
        ],
        total_target=864,
    )
    s2_train = e1_replay + fivek_s2 + ppr_s2
    rng.shuffle(s2_train)

    s2_val = (
        sample_e1_val(e1_val, target=32, seed=20261129)
        + sample_aesthetic_balanced(
            fivek_va,
            quotas=[("fivek-expertC-overexposed", 3), ("fivek-expertC-underexposed", 3), ("fivek-expertC-normal", 10)],
            total_target=16,
        )
        + sample_aesthetic_balanced(
            ppr_va,
            quotas=[("ppr10k-expertB-natural", 5), ("ppr10k-expertA-commercial", 11)],
            total_target=16,
        )
    )

    smoke_e1 = list(e1_replay)
    rng.shuffle(smoke_e1)
    smoke_fk = list(fivek_s2)
    rng.shuffle(smoke_fk)
    smoke_pp = list(ppr_s2)
    rng.shuffle(smoke_pp)
    smoke_train = smoke_e1[:80] + smoke_fk[:60] + smoke_pp[:60]
    rng.shuffle(smoke_train)
    smoke_val = s2_val[:20] + s2_val[32:42] + s2_val[48:58]

    # 4. 图像物化到 out_root/images/，统一路径为 images/<name>
    images_dir = out_root / "images"
    images_dir.mkdir(parents=True, exist_ok=True)
    img_cache: dict[str, str] = {}

    row_sets = [
        ("full/train", full_train),
        ("full/validation", full_val),
        ("full/test", full_test),
        ("stage2_balanced/train", s2_train),
        ("stage2_balanced/validation", s2_val),
        ("smoke200/train", smoke_train),
        ("smoke200/validation", smoke_val),
    ]
    seen_row_objs: set[int] = set()
    for _, rows in row_sets:
        for r in rows:
            oid = id(r)
            if oid not in seen_row_objs:
                seen_row_objs.add(oid)
                r["images"] = materialize_image(r, e1_root, images_dir, img_cache)

    # 5. 严格 0 泄露断言（此时全部 images 已解析到最终相对路径）
    all_trains = full_train + s2_train + smoke_train
    all_heldouts = full_val + full_test + s2_val + smoke_val
    assert_zero_leakage(all_trains, all_heldouts, "all_splits")

    # 6. llguidance 100% 校验
    llg_stats = None
    if args.verify_llguidance:
        llg_stats = verify_llguidance_rows(
            row_sets,
            args.model_dir,
            args.edit_schema,
            args.crop_schema if args.crop_schema.is_file() else None,
        )

    # 7. 写出 Clean JSONL 文件
    for rel_file, rows in row_sets:
        dest = out_root / f"{rel_file}.jsonl"
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_text(
            "".join(json.dumps(clean_row_for_export(r), ensure_ascii=False) + "\n" for r in rows),
            encoding="utf-8",
        )

    # 8. 打包最新训练与转换脚本并自检 py_compile / nb json
    scripts_out = out_root / "scripts"
    scripts_out.mkdir(parents=True, exist_ok=True)
    for fn in REQUIRED_SCRIPTS:
        src_s = SCRIPT_DIR / fn
        if not src_s.is_file():
            raise FileNotFoundError(f"缺少必打包脚本：{src_s}")
        dst_s = scripts_out / fn
        shutil.copy2(src_s, dst_s)
        if dst_s.suffix == ".py":
            py_compile.compile(str(dst_s), doraise=True)
        elif dst_s.suffix == ".ipynb":
            nb = json.loads(dst_s.read_text(encoding="utf-8"))
            for c in nb["cells"]:
                if c.get("cell_type") == "code":
                    compile("".join(c["source"]), fn, "exec")

    unique_imgs = len({img for _, rows in row_sets for r in rows for img in r["images"]})
    held_g = {r["groupId"] for r in all_heldouts}
    held_i = {img for r in all_heldouts for img in r["images"]}
    tr_g = {r["groupId"] for r in all_trains}
    tr_i = {img for r in all_trains for img in r["images"]}

    summary = {
        "version": "v2-20261129",
        "serializationVersion": VERSION,
        "decoderFingerprint": FINGERPRINT,
        "sources": {
            "e1": str(e1_root),
            "fivekSolved": str(args.fivek_solved.resolve()),
            "ppr10kSolved": str(args.ppr10k_solved.resolve()),
        },
        "droppedEmptyPlans": {"fivek": fivek_empty, "ppr10k": ppr_empty},
        "droppedDuplicateImageStyle": {"fivek": fivek_dup, "ppr10k": ppr_dup},
        "counts": {
            "full": {"train": len(full_train), "validation": len(full_val), "test": len(full_test)},
            "stage2_balanced": {"train": len(s2_train), "validation": len(s2_val)},
            "smoke200": {"train": len(smoke_train), "validation": len(smoke_val)},
        },
        "stage2BalancedComposition": {
            "e1Replay": len(e1_replay),
            "fivekSelected": len(fivek_s2),
            "fivekByStyle": dict(collections.Counter(r["_styleLabel"] for r in fivek_s2)),
            "ppr10kSelected": len(ppr_s2),
            "ppr10kByStyle": dict(collections.Counter(r["_styleLabel"] for r in ppr_s2)),
            "e1ReplayByTask": dict(collections.Counter(r.get("task", "edit") for r in e1_replay)),
            "e1ReplayByLabel": dict(collections.Counter(r.get("labelType") or "unknown" for r in e1_replay)),
        },
        "uniqueImages": unique_imgs,
        "heldoutOverlap": {"groups": len(tr_g & held_g), "images": len(tr_i & held_i)},
        "llguidance": llg_stats,
        "labelDistributionFullTrain": dict(collections.Counter(r.get("labelType") or "unknown" for r in full_train)),
        "labelDistributionStage2Train": dict(collections.Counter(r.get("labelType") or "unknown" for r in s2_train)),
    }

    summary_path = out_root / "dataset-summary.json"
    summary_path.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    if args.zip:
        zip_path = out_root.parent / f"{out_root.name}.zip"
        if zip_path.exists():
            zip_path.unlink()
        with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
            for fp in sorted(out_root.rglob("*")):
                if fp.is_file():
                    zf.write(fp, fp.relative_to(out_root))
        zip_stats = verify_zip_integrity(zip_path)
        summary["zipSelfCheck"] = {
            **zip_stats,
            "zipPath": str(zip_path),
            "mb": round(zip_path.stat().st_size / 1e6, 2),
        }
        summary_path.write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        # 更新 ZIP 内的 dataset-summary.json 让 zipSelfCheck 同步
        with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
            for fp in sorted(out_root.rglob("*")):
                if fp.is_file():
                    zf.write(fp, fp.relative_to(out_root))
        zip_stats2 = verify_zip_integrity(zip_path)
        assert zip_stats2["missingImages"] == 0 and zip_stats2["nonCanonical"] == 0
        print(f"✓ 已生成并独立复验 Kaggle Dataset v2 上传包：{zip_path} ({summary['zipSelfCheck']['mb']} MB)")

    print(json.dumps(summary, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
