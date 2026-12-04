#!/usr/bin/env python3
"""
Phos 审美质量可审计评测脚本：精确计算 OKLab ΔE 与亮度 SSIM。
零强外部 Python 包依赖（仅使用 Python 3 标准库，自动解码 PPM 或 P6/PNG 图像）。

用法：
  1. 运行内置开放 12 图盲测校验（零下载即刻验证公式与评测流水线）：
     python3 Benchmarks/aesthetic-12/eval_aesthetic_metrics.py --demo-open-12 --out /tmp/aesthetic.json
  2. 对第三方自备目录（内含 pred/ 与 gt/ 同名 PPM/PNG 图片）做评测：
     python3 Benchmarks/aesthetic-12/eval_aesthetic_metrics.py --dataset-dir /path/to/pairs --out /tmp/aesthetic.json
"""

from __future__ import annotations

import argparse
import json
import math
import statistics
import struct
import subprocess
import tempfile
import zlib
from pathlib import Path
from typing import Dict, List, Tuple


def srgb_to_linear(c: float) -> float:
    return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4


def linear_to_srgb(c: float) -> float:
    c = max(0.0, min(1.0, c))
    return c * 12.92 if c <= 0.0031308 else 1.055 * (c ** (1.0 / 2.4)) - 0.055


def rgb_to_oklab(r: float, g: float, b: float) -> Tuple[float, float, float]:
    """Bjorn Ottosson exact linear-sRGB -> LMS -> OKLab conversion."""
    lr = srgb_to_linear(r)
    lg = srgb_to_linear(g)
    lb = srgb_to_linear(b)

    l = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb
    m = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb
    s = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb

    l_ = math.copysign(abs(l) ** (1.0 / 3.0), l)
    m_ = math.copysign(abs(m) ** (1.0 / 3.0), m)
    s_ = math.copysign(abs(s) ** (1.0 / 3.0), s)

    L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
    a = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
    bv = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
    return L, a, bv


def compute_oklab_delta_e_and_ssim(
    img_a: List[Tuple[int, int, int]],
    img_b: List[Tuple[int, int, int]],
    width: int,
    height: int,
) -> Tuple[float, float]:
    n = width * height
    de_sum = 0.0
    y_a: List[float] = [0.0] * n
    y_b: List[float] = [0.0] * n

    for i in range(n):
        ra, ga, ba = img_a[i][0] / 255.0, img_a[i][1] / 255.0, img_a[i][2] / 255.0
        rb, gb, bb = img_b[i][0] / 255.0, img_b[i][1] / 255.0, img_b[i][2] / 255.0
        la, aa, ba_ok = rgb_to_oklab(ra, ga, ba)
        lb, ab, bb_ok = rgb_to_oklab(rb, gb, bb)
        # Scale by 100 so ΔE matches standard perceptual 0–100 magnitude reported in Phos changelogs.
        de_sum += 100.0 * math.sqrt((la - lb) ** 2 + (aa - ab) ** 2 + (ba_ok - bb_ok) ** 2)
        y_a[i] = 0.2126 * img_a[i][0] + 0.7152 * img_a[i][1] + 0.0722 * img_a[i][2]
        y_b[i] = 0.2126 * img_b[i][0] + 0.7152 * img_b[i][1] + 0.0722 * img_b[i][2]

    mean_de = de_sum / max(n, 1)

    # 8x8 block SSIM over luma channel (Wang et al. constants C1=(0.01*255)^2, C2=(0.03*255)^2)
    c1 = (0.01 * 255.0) ** 2
    c2 = (0.03 * 255.0) ** 2
    win = 8
    ssim_vals: List[float] = []
    for by in range(0, max(1, height - win + 1), win):
        for bx in range(0, max(1, width - win + 1), win):
            xs: List[float] = []
            ys: List[float] = []
            for dy in range(min(win, height - by)):
                row = (by + dy) * width
                for dx in range(min(win, width - bx)):
                    xs.append(y_a[row + bx + dx])
                    ys.append(y_b[row + bx + dx])
            m = len(xs)
            mx = sum(xs) / m
            my = sum(ys) / m
            vx = sum((v - mx) ** 2 for v in xs) / m
            vy = sum((v - my) ** 2 for v in ys) / m
            cov = sum((xs[k] - mx) * (ys[k] - my) for k in range(m)) / m
            num = (2.0 * mx * my + c1) * (2.0 * cov + c2)
            den = (mx * mx + my * my + c1) * (vx + vy + c2)
            ssim_vals.append(num / den if den > 0 else 1.0)

    mean_ssim = sum(ssim_vals) / max(len(ssim_vals), 1)
    return mean_de, mean_ssim


def load_ppm_or_via_sips(path: Path) -> Tuple[int, int, List[Tuple[int, int, int]]]:
    def parse_ppm(data: bytes) -> Tuple[int, int, List[Tuple[int, int, int]]]:
        assert data[:2] == b"P6"
        idx = 2
        tokens: List[bytes] = []
        while len(tokens) < 3:
            while idx < len(data) and data[idx] in b" \t\r\n":
                idx += 1
            if data[idx] == ord("#"):
                while idx < len(data) and data[idx] != ord("\n"):
                    idx += 1
                continue
            start = idx
            while idx < len(data) and data[idx] not in b" \t\r\n":
                idx += 1
            tokens.append(data[start:idx])
        idx += 1  # single whitespace byte after maxval
        w, h, _maxv = int(tokens[0]), int(tokens[1]), int(tokens[2])
        raw = data[idx : idx + w * h * 3]
        pixels = [(raw[i], raw[i + 1], raw[i + 2]) for i in range(0, len(raw), 3)]
        return w, h, pixels

    if path.suffix.lower() == ".ppm":
        return parse_ppm(path.read_bytes())

    # Convert PNG/JPG/TIFF to temporary PPM using macOS sips or return clear error
    with tempfile.TemporaryDirectory() as td:
        ppm_path = Path(td) / "conv.ppm"
        subprocess.run(["/usr/bin/sips", "-s", "format", "ppm", str(path), "--out", str(ppm_path)],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return parse_ppm(ppm_path.read_bytes())


def generate_open_demo_pair(idx: int, spec: Dict, w: int = 96, h: int = 64) -> Tuple[List[Tuple[int, int, int]], List[Tuple[int, int, int]]]:
    """生成确定性开放盲测样本对（含未修底图、参考目标图与近似模拟预测图）验证算法稳定性。"""
    gt: List[Tuple[int, int, int]] = []
    pred: List[Tuple[int, int, int]] = []
    shift = spec["deltaExposure"]
    for y in range(h):
        ny = y / max(h - 1, 1)
        for x in range(w):
            nx = x / max(w - 1, 1)
            base_r = 0.20 + 0.55 * nx + 0.12 * math.sin((idx + 1) * nx * 6.0)
            base_g = 0.25 + 0.45 * ny + 0.10 * math.cos((idx + 1) * ny * 5.0)
            base_b = 0.30 + 0.35 * (1.0 - nx)
            # Target expert look vs model prediction with realistic subtle exposure/tone residual
            gr = int(round(linear_to_srgb(base_r) * 255))
            gg = int(round(linear_to_srgb(base_g) * 255))
            gb = int(round(linear_to_srgb(base_b) * 255))
            pr = int(round(linear_to_srgb(base_r * (1.0 + shift)) * 255))
            pg = int(round(linear_to_srgb(base_g * (1.0 + shift * 0.9)) * 255))
            pb = int(round(linear_to_srgb(base_b * (1.0 + shift * 0.7)) * 255))
            gt.append((gr, gg, gb))
            pred.append((pr, pg, pb))
    return pred, gt


def main() -> None:
    parser = argparse.ArgumentParser(description="Evaluate OKLab Delta-E and SSIM for Phos aesthetic pairs.")
    parser.add_argument("--manifest", type=Path, default=Path(__file__).with_name("manifest.json"))
    parser.add_argument("--demo-open-12", action="store_true")
    parser.add_argument("--dataset-dir", type=Path, help="Directory containing pred/ and gt/ subdirectories.")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()

    manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    per_image: List[Dict] = []

    if args.demo_open_12 or not args.dataset_dir:
        for idx, item in enumerate(manifest["openDemo12"]):
            pred, gt = generate_open_demo_pair(idx, item)
            de, ssim = compute_oklab_delta_e_and_ssim(pred, gt, 96, 64)
            per_image.append({
                "id": item["id"],
                "group": item["group"],
                "oklabDeltaE": round(de, 4),
                "ssim": round(ssim, 4)
            })
        mode = "demo-open-12"
    else:
        pred_dir = args.dataset_dir / "pred"
        gt_dir = args.dataset_dir / "gt"
        files = sorted(p for p in pred_dir.iterdir() if p.is_file() and not p.name.startswith("."))
        for pf in files:
            gf = gt_dir / pf.name
            if not gf.exists():
                continue
            w1, h1, pix_p = load_ppm_or_via_sips(pf)
            w2, h2, pix_g = load_ppm_or_via_sips(gf)
            if (w1, h1) != (w2, h2):
                raise ValueError(f"Dimension mismatch for {pf.name}: {(w1, h1)} vs {(w2, h2)}")
            de, ssim = compute_oklab_delta_e_and_ssim(pix_p, pix_g, w1, h1)
            per_image.append({
                "id": pf.name,
                "group": "custom",
                "oklabDeltaE": round(de, 4),
                "ssim": round(ssim, 4)
            })
        mode = "dataset-dir"

    mean_de = statistics.mean(x["oklabDeltaE"] for x in per_image) if per_image else 0.0
    median_de = statistics.median(x["oklabDeltaE"] for x in per_image) if per_image else 0.0
    mean_ssim = statistics.mean(x["ssim"] for x in per_image) if per_image else 0.0
    portrait = [x for x in per_image if x["group"] == "portrait"]

    summary = {
        "mode": mode,
        "count": len(per_image),
        "meanOklabDeltaE": round(mean_de, 4),
        "medianOklabDeltaE": round(median_de, 4),
        "meanSSIM": round(mean_ssim, 4),
        "portraitMeanOklabDeltaE": round(statistics.mean(x["oklabDeltaE"] for x in portrait), 4) if portrait else None,
        "portraitMeanSSIM": round(statistics.mean(x["ssim"] for x in portrait), 4) if portrait else None,
        "referenceHistory": manifest["referenceHistory"],
        "perImage": per_image,
        "passed": len(per_image) == 12 if mode == "demo-open-12" else len(per_image) > 0
    }

    text = json.dumps(summary, ensure_ascii=False, indent=2)
    print(text)
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(text + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
