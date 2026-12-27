#!/usr/bin/env python3
"""验证可微 Phos 渲染层 (`diff_phos_renderer.py`) 与真实 Swift/Metal `Engine.render` 的像素对齐度。"""
from __future__ import annotations

import json
import math
import subprocess
import tempfile
from pathlib import Path

import numpy as np
from PIL import Image

from diff_phos_renderer import encode_plan_to_params52, render_phos_numpy, _linear_to_oklab_np, _to_linear_np

REPO_ROOT = Path(__file__).resolve().parents[2]
DATASETS = [
    (
        "ppr10k",
        Path("/Users/yangxiaoying/Desktop/Phos资料/datasets/PPR10K/colormatch_solved/merged/solved_passed.jsonl"),
    ),
    (
        "fivek",
        Path("/Users/yangxiaoying/Desktop/Phos资料/datasets/MIT-Adobe-FiveK/colormatch_solved/merged/solved_passed.jsonl"),
    ),
]


def compile_oracle(tmp: Path) -> Path:
    bin_path = tmp / "phos-diff-oracle"
    sdk = subprocess.check_output(["xcrun", "--show-sdk-path"], text=True).strip()
    sources = (REPO_ROOT / "Scripts/render_sources.rsp").read_text(encoding="utf-8").splitlines()
    sources.append("Tools/DiffRendererOracle.swift")
    cmd = [
        "swiftc",
        "-O",
        "-suppress-warnings",
        "-D",
        "PHOS_TESTING",
        "-sdk",
        sdk,
        "-target",
        "arm64-apple-macosx15.0",
        "-module-cache-path",
        str(tmp / "cache"),
        *[str(REPO_ROOT / s) for s in sources],
        "-o",
        str(bin_path),
    ]
    subprocess.run(cmd, check=True)
    return bin_path


def compute_metrics(pred_srgb: np.ndarray, ref_srgb: np.ndarray) -> tuple[float, float]:
    lab_a = _linear_to_oklab_np(_to_linear_np(pred_srgb))
    lab_b = _linear_to_oklab_np(_to_linear_np(ref_srgb))
    de = float(np.sqrt(np.sum((lab_a - lab_b) ** 2, axis=-1)).mean() * 100.0)

    w = np.array([0.2126, 0.7152, 0.0722], dtype=np.float64)
    ya = np.sum(pred_srgb * w, axis=-1)
    yb = np.sum(ref_srgb * w, axis=-1)
    ma, mb = ya.mean(), yb.mean()
    va, vb = ya.var(), yb.var()
    cov = np.mean((ya - ma) * (yb - mb))
    c1, c2 = 0.01 ** 2, 0.03 ** 2
    ssim = ((2 * ma * mb + c1) * (2 * cov + c2)) / ((ma * ma + mb * mb + c1) * (va + vb + c2))
    return de, float(ssim)


def collect_cases(per_suite: int = 12) -> list[dict]:
    cases: list[dict] = []
    for tag, jsonl in DATASETS:
        if not jsonl.is_file():
            continue
        cnt = 0
        seen = set()
        for line in jsonl.read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            obj = json.loads(line)
            gid = obj.get("groupId", "")
            src = obj.get("absSource") or obj.get("sourcePath") or ""
            plan = obj.get("plan")
            if not gid or gid in seen or not src or not Path(src).is_file() or not plan:
                continue
            seen.add(gid)
            cases.append({
                "id": f"{tag}_{cnt:02d}",
                "source": src,
                "params52": encode_plan_to_params52(plan),
            })
            cnt += 1
            if cnt >= per_suite:
                break
    return cases


def main() -> None:
    cases = collect_cases(per_suite=12)
    if len(cases) < 6:
        raise SystemExit(f"Insufficient test cases found: {len(cases)}")

    with tempfile.TemporaryDirectory(prefix="phos-diff-verify-") as td:
        tmp = Path(td)
        oracle = compile_oracle(tmp)
        spec_path = tmp / "cases.json"
        spec_path.write_text(json.dumps(cases, indent=2), encoding="utf-8")
        out_dir = tmp / "out"
        subprocess.run([str(oracle), "--cases", str(spec_path), "--out-dir", str(out_dir)], check=True)

        des: list[float] = []
        ssims: list[float] = []
        for c in cases:
            cid = c["id"]
            src_img = np.asarray(Image.open(out_dir / f"{cid}_src.png").convert("RGB"), dtype=np.float32) / 255.0
            ref_img = np.asarray(Image.open(out_dir / f"{cid}_ref.png").convert("RGB"), dtype=np.float32) / 255.0
            pred_img = render_phos_numpy(src_img, c["params52"])
            de, ssim = compute_metrics(pred_img, ref_img)
            des.append(de)
            ssims.append(ssim)
            print(f"  [{cid}] ΔE={de:.3f}  SSIM={ssim:.4f}")

        med_de = float(np.median(des))
        mean_de = float(np.mean(des))
        mean_ssim = float(np.mean(ssims))
        print(f"SUMMARY: count={len(des)} median_dE={med_de:.3f} mean_dE={mean_de:.3f} mean_SSIM={mean_ssim:.4f}")
        if med_de >= 1.5 or mean_de >= 2.2 or mean_ssim <= 0.985:
            raise SystemExit(f"FAIL: Alignment outside gate (median_dE={med_de:.3f}, mean_dE={mean_de:.3f}, SSIM={mean_ssim:.4f})")
        print("PASS: Differentiable Phos renderer aligns tightly with Engine.render!")


if __name__ == "__main__":
    main()
