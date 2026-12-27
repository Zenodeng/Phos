#!/usr/bin/env python3
"""打包本地 FiveK (6,251 对) + PPR10K (4,819 对) 为 Kaggle 专属训练集（含 Apple Vision 人脸框与 384px 去重图库）。"""
from __future__ import annotations

import concurrent.futures
import hashlib
import json
import os
import shutil
import subprocess
import time
import zipfile
from pathlib import Path
from typing import Any

from PIL import Image, ImageOps

from diff_phos_renderer import encode_plan_to_params52

REPO_ROOT = Path(__file__).resolve().parents[2]
FIVEK_JSONL = Path("/Users/yangxiaoying/Desktop/Phos资料/datasets/MIT-Adobe-FiveK/colormatch_solved/merged/solved_passed.jsonl")
PPR10K_JSONL = Path("/Users/yangxiaoying/Desktop/Phos资料/datasets/PPR10K/colormatch_solved/merged/solved_passed.jsonl")
DEFAULT_OUT_ZIP = Path("/Users/yangxiaoying/Desktop/Phos资料/datasets/Phos_AestheticBase_Kaggle_v1.zip")
STAGE_DIR = Path("/tmp/phos-kaggle-stage")


def assign_split(group_key: str) -> str:
    h = int(hashlib.sha256(group_key.encode("utf-8")).hexdigest()[:8], 16) % 100
    if h < 88:
        return "train"
    if h < 94:
        return "val"
    return "test"


def map_style_id(style_label: str) -> int:
    if style_label.startswith("ppr10k-expertA"):
        return 1
    if style_label.startswith("ppr10k-expertB"):
        return 2
    return 0


def load_dataset_records() -> list[dict[str, Any]]:
    records: list[dict[str, Any]] = []
    for ds_name, jsonl_path in (("fivek", FIVEK_JSONL), ("ppr10k", PPR10K_JSONL)):
        if not jsonl_path.is_file():
            raise SystemExit(f"Dataset missing: {jsonl_path}")
        for line in jsonl_path.read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            obj = json.loads(line)
            src = obj.get("absSource") or obj.get("sourcePath") or ""
            tgt = obj.get("absTarget") or obj.get("targetPath") or ""
            plan = obj.get("plan")
            if not src or not tgt or not plan:
                continue
            if not (os.path.isfile(src) and os.path.isfile(tgt)):
                continue
            gid = f"{ds_name}:{obj.get('groupId', obj.get('id', ''))}"
            style_label = str(obj.get("styleLabel", ds_name))
            records.append({
                "id": str(obj.get("id", "")),
                "dataset": ds_name,
                "groupId": gid,
                "split": assign_split(gid),
                "style_id": map_style_id(style_label),
                "style_label": style_label,
                "src_abs": src,
                "tgt_abs": tgt,
                "params_52": encode_plan_to_params52(plan),
            })
    return records


def extract_vision_faces(unique_sources: list[str], stage: Path) -> dict[str, list[float]]:
    sdk = subprocess.check_output(["xcrun", "--show-sdk-path"], text=True).strip()
    bin_path = stage / "phos-extract-faces"
    subprocess.run([
        "swiftc", "-O", "-suppress-warnings", "-parse-as-library",
        "-sdk", sdk, "-target", "arm64-apple-macosx15.0",
        str(REPO_ROOT / "Tools/ExtractFaceBoxes.swift"),
        "-o", str(bin_path),
    ], check=True)

    in_json = stage / "unique_sources.json"
    out_json = stage / "face_boxes.json"
    in_json.write_text(json.dumps(unique_sources, ensure_ascii=False), encoding="utf-8")
    subprocess.run([str(bin_path), "--input", str(in_json), "--output", str(out_json)], check=True)
    return json.loads(out_json.read_text(encoding="utf-8"))


def resize_save_task(task: tuple[str, Path, int]) -> bool:
    src_path, dst_path, max_edge = task
    if dst_path.is_file():
        return True
    dst_path.parent.mkdir(parents=True, exist_ok=True)
    with Image.open(src_path) as im:
        im = ImageOps.exif_transpose(im).convert("RGB")
        w, h = im.size
        long_edge = max(w, h)
        if long_edge > max_edge:
            scale = max_edge / float(long_edge)
            nw = max(1, int(round(w * scale)))
            nh = max(1, int(round(h * scale)))
            im = im.resize((nw, nh), Image.Resampling.LANCZOS)
        im.save(dst_path, format="JPEG", quality=90, subsampling=0)
    return True


def main() -> None:
    t0 = time.time()
    if STAGE_DIR.exists():
        shutil.rmtree(STAGE_DIR)
    pkg_dir = STAGE_DIR / "pkg"
    img_dir = pkg_dir / "images"
    img_dir.mkdir(parents=True, exist_ok=True)

    records = load_dataset_records()
    print(f"Loaded {len(records)} pairs (FiveK + PPR10K)")

    unique_sources = sorted({r["src_abs"] for r in records})
    unique_images = sorted({r["src_abs"] for r in records} | {r["tgt_abs"] for r in records})
    print(f"Unique sources={len(unique_sources)}, total unique images={len(unique_images)}")

    # 1) Apple Vision 提取同源人脸框
    face_map = extract_vision_faces(unique_sources, STAGE_DIR)
    detected_faces = sum(1 for v in face_map.values() if v[0] > 0.5)
    print(f"Faces detected in unique sources: {detected_faces}/{len(unique_sources)}")

    # 2) 为唯一原图/目标图分配稳定短路径并并发缩放到 384px JPEG
    rel_map: dict[str, str] = {}
    tasks: list[tuple[str, Path, int]] = []
    for abs_path in unique_images:
        digest = hashlib.sha1(abs_path.encode("utf-8")).hexdigest()[:16]
        rel = f"images/{digest[:2]}/{digest}.jpg"
        rel_map[abs_path] = rel
        tasks.append((abs_path, pkg_dir / rel, 384))

    max_workers = min(8, os.cpu_count() or 4)
    with concurrent.futures.ThreadPoolExecutor(max_workers=max_workers) as pool:
        ok = sum(1 for r in pool.map(resize_save_task, tasks) if r)
    print(f"Resized & saved {ok}/{len(tasks)} unique 384px JPEGs")

    # 3) 写入 manifest.jsonl 与 dataset_summary.json
    split_counts = {"train": 0, "val": 0, "test": 0}
    style_counts = {0: 0, 1: 0, 2: 0}
    manifest_lines: list[str] = []
    for r in records:
        split_counts[r["split"]] += 1
        style_counts[r["style_id"]] += 1
        row = {
            "id": r["id"],
            "groupId": r["groupId"],
            "split": r["split"],
            "style_id": r["style_id"],
            "style_label": r["style_label"],
            "src_rel": rel_map[r["src_abs"]],
            "tgt_rel": rel_map[r["tgt_abs"]],
            "face_box": face_map.get(r["src_abs"], [0.0, 0.0, 0.0, 0.0, 0.0]),
            "params_52": [round(float(x), 4) for x in r["params_52"]],
        }
        manifest_lines.append(json.dumps(row, ensure_ascii=False, separators=(",", ":")))

    (pkg_dir / "manifest.jsonl").write_text("\n".join(manifest_lines) + "\n", encoding="utf-8")
    summary = {
        "total_pairs": len(records),
        "unique_images": len(unique_images),
        "unique_sources": len(unique_sources),
        "sources_with_face": detected_faces,
        "splits": split_counts,
        "styles": {
            "0_fivek_expertC": style_counts[0],
            "1_ppr10k_expertA_commercial": style_counts[1],
            "2_ppr10k_expertB_natural": style_counts[2],
        },
        "max_edge_px": 384,
    }
    (pkg_dir / "dataset_summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False), encoding="utf-8")

    # 4) 打包为单个 ZIP（JPEG 已压缩，STORED 速度最快、Kaggle 解压零负担）
    DEFAULT_OUT_ZIP.parent.mkdir(parents=True, exist_ok=True)
    tmp_zip = STAGE_DIR / DEFAULT_OUT_ZIP.name
    with zipfile.ZipFile(tmp_zip, "w", compression=zipfile.ZIP_STORED) as zf:
        for file_path in sorted(pkg_dir.rglob("*")):
            if file_path.is_file():
                zf.write(file_path, arcname=file_path.relative_to(pkg_dir).as_posix())
    shutil.move(str(tmp_zip), str(DEFAULT_OUT_ZIP))
    size_mb = DEFAULT_OUT_ZIP.stat().st_size / (1024.0 * 1024.0)

    # 清理临时目录释放本机磁盘
    shutil.rmtree(STAGE_DIR, ignore_errors=True)
    print(f"DONE in {time.time() - t0:.1f}s -> {DEFAULT_OUT_ZIP} ({size_mb:.1f} MB)")
    print("SUMMARY:", json.dumps(summary, ensure_ascii=False))


if __name__ == "__main__":
    main()
