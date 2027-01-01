#!/usr/bin/env python3
"""在 Colab GPU 上为 AestheticBase v3 训练集离线预计算 128×128 uint8 软语义掩膜 (.npz)。

掩膜通道：
  - sky:     ADE20K class 2 (sky) 概率
  - subject: person/animal/vehicle/foreground 类别概率融合中心显著先验
  - face:    Apple Vision 人脸框椭圆 × OKLab 肤色权重

使用开源模型 `nvidia/segformer-b0-finetuned-ade-512-512`（MIT / Apache-2.0 友好）。
"""
from __future__ import annotations

import argparse
import json
import math
import time
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image
import torch
import torch.nn.functional as F
from transformers import AutoImageProcessor, AutoModelForSemanticSegmentation


# ADE20K 150 类中常见摄影前景/主体类别索引（0-indexed）
ADE_SKY_IDX = 2
ADE_SUBJECT_INDICES = [
    12,   # person
    15,   # table (still life)
    19,   # chair
    20,   # car
    31,   # armchair
    33,   # desk
    43,   # signboard
    67,   # food
    72,   # boat
    76,   # bus
    80,   # truck
    83,   # airplane
    90,   # vase
    98,   # bicycle
    102,  # skyscraper/statue
    108,  # animal
    115,  # bag
    116,  # motorcycle
    126,  # animal/cat/dog/bird (ADE20K idx 126=animal)
    127,  # bicycle
    136,  # bottle
]


def _srgb_to_oklab_np(rgb: np.ndarray) -> np.ndarray:
    a = np.clip(rgb, 0.0, 1.0)
    lin = np.where(a <= 0.04045, a / 12.92, np.power(np.maximum((a + 0.055) / 1.055, 1e-6), 2.4))
    r, g, b = lin[..., 0], lin[..., 1], lin[..., 2]
    l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
    m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
    s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
    l_ = np.cbrt(np.maximum(l, 0.0))
    m_ = np.cbrt(np.maximum(m, 0.0))
    s_ = np.cbrt(np.maximum(s, 0.0))
    return np.stack([
        0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
        1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
        0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_,
    ], axis=-1)


def build_face_mask(rgb_128: np.ndarray, face_box: list[float], mask_size: int = 128) -> np.ndarray:
    if len(face_box) < 5 or face_box[0] <= 0.5:
        return np.zeros((mask_size, mask_size), dtype=np.uint8)
    bx, by, bw, bh = [float(v) for v in face_box[1:5]]
    if bw < 0.02 or bh < 0.02:
        return np.zeros((mask_size, mask_size), dtype=np.uint8)
    # Vision 左下原点 -> top-down
    cx = bx + 0.5 * bw
    cy = 1.0 - (by + 0.5 * bh)
    rx = max(0.02, 0.55 * bw)
    ry = max(0.02, 0.60 * bh)
    ys = (np.arange(mask_size, dtype=np.float32) + 0.5) / float(mask_size)
    xs = (np.arange(mask_size, dtype=np.float32) + 0.5) / float(mask_size)
    yy, xx = np.meshgrid(ys, xs, indexing="ij")
    d2 = ((xx - cx) / rx) ** 2 + ((yy - cy) / ry) ** 2
    ellipse = np.clip((1.15 - np.sqrt(d2)) / 0.35, 0.0, 1.0)

    lab = _srgb_to_oklab_np(rgb_128)
    L, A, B = lab[..., 0], lab[..., 1], lab[..., 2]
    C = np.sqrt(A * A + B * B + 1e-8)
    hue = np.mod(np.degrees(np.arctan2(B, A + 1e-7)), 360.0)
    skin_soft = (
        np.clip((L - 0.16) / 0.12, 0.0, 1.0)
        * np.clip((0.96 - L) / 0.08, 0.0, 1.0)
        * np.clip((C - 0.012) / 0.025, 0.0, 1.0)
        * np.clip((0.20 - C) / 0.04, 0.0, 1.0)
        * ((hue >= 12.0) & (hue <= 85.0)).astype(np.float32)
    )
    # 人脸框内允许部分非肤色兜底（0.25）避免逆光肤色偏差过小
    combined = ellipse * (0.25 + 0.75 * skin_soft)
    return np.clip(np.round(combined * 255.0), 0, 255).astype(np.uint8)


def stem_key(src_rel: str) -> str:
    return Path(src_rel).stem


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("--data-dir", type=Path, required=True)
    p.add_argument("--out-dir", type=Path, required=True)
    p.add_argument("--mask-size", type=int, default=128)
    p.add_argument("--batch-size", type=int, default=32)
    p.add_argument("--model-id", type=str, default="nvidia/segformer-b0-finetuned-ade-512-512")
    args = p.parse_args()

    t0 = time.time()
    args.out_dir.mkdir(parents=True, exist_ok=True)
    manifest = args.data_dir / "manifest.jsonl"
    unique_sources: dict[str, list[float]] = {}
    for line in manifest.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        r = json.loads(line)
        rel = r["src_rel"]
        if rel not in unique_sources:
            unique_sources[rel] = r.get("face_box", [0.0, 0.0, 0.0, 0.0, 0.0])

    items = sorted(unique_sources.items())
    print(f"Precomputing semantic masks for {len(items)} unique sources...", flush=True)

    device = torch.device("cuda" if torch.cuda.is_available() else "cpu")
    processor = AutoImageProcessor.from_pretrained(args.model_id)
    model = AutoModelForSemanticSegmentation.from_pretrained(args.model_id).to(device).eval()

    # 校验标签索引（若词表包含 sky / person 动态确定）
    id2label = {int(k): str(v).lower() for k, v in model.config.id2label.items()}
    sky_ids = [i for i, lbl in id2label.items() if "sky" in lbl] or [ADE_SKY_IDX]
    subj_keywords = ("person", "man", "woman", "child", "cat", "dog", "animal", "bird", "horse", "cow", "sheep",
                     "car", "bus", "truck", "bicycle", "motorcycle", "boat", "airplane", "flower", "food", "plate")
    subj_ids = sorted({i for i, lbl in id2label.items() if any(k in lbl for k in subj_keywords)} | set(ADE_SUBJECT_INDICES))
    subj_ids = [i for i in subj_ids if i < int(model.config.num_labels)]
    print(f"  device={device} sky_ids={sky_ids} subject_classes={len(subj_ids)}", flush=True)

    done = 0
    sky_hit = 0
    subj_hit = 0
    face_hit = 0
    pending: list[tuple[str, list[float], Path]] = []
    for rel, fb in items:
        out_path = args.out_dir / f"{stem_key(rel)}.npz"
        if out_path.is_file():
            done += 1
            continue
        pending.append((rel, fb, out_path))

    for start in range(0, len(pending), args.batch_size):
        batch = pending[start : start + args.batch_size]
        pil_imgs: list[Image.Image] = []
        rgb_128_list: list[np.ndarray] = []
        for rel, _, _ in batch:
            with Image.open(args.data_dir / rel) as im:
                rgb = im.convert("RGB")
                pil_imgs.append(rgb.copy())
                arr128 = np.asarray(rgb.resize((args.mask_size, args.mask_size), Image.Resampling.BILINEAR), dtype=np.float32) / 255.0
                rgb_128_list.append(arr128)

        inputs = processor(images=pil_imgs, return_tensors="pt")
        pixel_values = inputs["pixel_values"].to(device, non_blocking=True)
        with torch.no_grad(), torch.amp.autocast(device_type=device.type, enabled=device.type == "cuda"):
            logits = model(pixel_values=pixel_values).logits  # [B, C, H', W']
        probs = F.softmax(logits.float(), dim=1)
        probs = F.interpolate(probs, size=(args.mask_size, args.mask_size), mode="bilinear", align_corners=False)

        sky_prob = probs[:, sky_ids, :, :].sum(dim=1).clamp(0.0, 1.0).cpu().numpy()
        subj_prob = probs[:, subj_ids, :, :].sum(dim=1).clamp(0.0, 1.0).cpu().numpy()

        for i, (rel, fb, out_path) in enumerate(batch):
            sky_u8 = np.clip(np.round(sky_prob[i] * 255.0), 0, 255).astype(np.uint8)
            face_u8 = build_face_mask(rgb_128_list[i], fb, args.mask_size)
            # 若人脸检测到但 ADE20K person 漏掉，补充轻微中心先验
            subj_arr = subj_prob[i]
            if face_u8.max() > 64:
                subj_arr = np.maximum(subj_arr, (face_u8.astype(np.float32) / 255.0) * 0.85)
            subj_u8 = np.clip(np.round(subj_arr * 255.0), 0, 255).astype(np.uint8)
            if (sky_u8 > 80).mean() > 0.02:
                sky_hit += 1
            if (subj_u8 > 80).mean() > 0.02:
                subj_hit += 1
            if (face_u8 > 64).mean() > 0.005:
                face_hit += 1
            np.savez(out_path, sky=sky_u8, subject=subj_u8, face=face_u8)
            done += 1

        if done % 1024 == 0 or start + args.batch_size >= len(pending):
            print(f"  [{done}/{len(items)}] elapsed={time.time() - t0:.1f}s (sky={sky_hit}, subj={subj_hit}, face={face_hit})", flush=True)

    meta = {
        "model_id": args.model_id,
        "mask_size": args.mask_size,
        "total_sources": len(items),
        "sky_hit": sky_hit,
        "subject_hit": subj_hit,
        "face_hit": face_hit,
        "elapsed_s": round(time.time() - t0, 1),
    }
    (args.out_dir / "masks_meta.json").write_text(json.dumps(meta, indent=2, ensure_ascii=False), encoding="utf-8")
    print("MASKS_DONE:", json.dumps(meta, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
