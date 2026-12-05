#!/usr/bin/env python3
"""Deterministic image histogram & white-balance telemetry ([ImageStats]) for Phos training and eval.

Must remain numerically aligned with Swift `PhotoAIImageStats` in `Sources/Phos/LocalPhotoAI.swift`.
"""

from __future__ import annotations

import functools
import os
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image, ImageOps


def is_image_stats_disabled() -> bool:
    return os.environ.get("PHOS_DISABLE_IMAGE_STATS", "") == "1"


@functools.lru_cache(maxsize=4096)
def _compute_cached(resolved_path: str, mtime_ns: int, file_size: int) -> dict[str, float]:
    del mtime_ns, file_size
    with Image.open(resolved_path) as raw:
        im = ImageOps.exif_transpose(raw).convert("RGB")
        if max(im.size) > 256:
            im.thumbnail((256, 256), Image.Resampling.LANCZOS)
        arr = np.asarray(im, dtype=np.float32) / 255.0

    r = arr[..., 0]
    g = arr[..., 1]
    b = arr[..., 2]
    y = 0.299 * r + 0.587 * g + 0.114 * b

    p05, p50, p95 = np.percentile(y, [5.0, 50.0, 95.0])
    hi_clip = float(np.mean(y >= 0.96) * 100.0)
    lo_clip = float(np.mean(y <= 0.04) * 100.0)

    mr = float(np.mean(r))
    mg = float(np.mean(g))
    mb = float(np.mean(b))
    denom = max(mg, 1e-4)
    wb_rg = mr / denom
    wb_bg = mb / denom

    return {
        "p05": round(float(p05), 2),
        "p50": round(float(p50), 2),
        "p95": round(float(p95), 2),
        "hi_clip": round(hi_clip, 1),
        "lo_clip": round(lo_clip, 1),
        "wb_rg": round(wb_rg, 2),
        "wb_bg": round(wb_bg, 2),
    }


def compute_image_stats(image_path: Path | str) -> dict[str, float]:
    p = Path(image_path).resolve()
    st = p.stat()
    return dict(_compute_cached(str(p), st.st_mtime_ns, st.st_size))


def format_image_stats(stats: dict[str, Any]) -> str:
    return (
        f"[ImageStats] p05={float(stats['p05']):.2f} p50={float(stats['p50']):.2f} "
        f"p95={float(stats['p95']):.2f} hi_clip={float(stats['hi_clip']):.1f}% "
        f"lo_clip={float(stats['lo_clip']):.1f}% wb_rg={float(stats['wb_rg']):.2f} "
        f"wb_bg={float(stats['wb_bg']):.2f}"
    )


def append_image_stats(prompt: str, image_path: Path | str) -> str:
    """Idempotently append `[ImageStats] ...` to the prompt unless disabled via env."""
    if is_image_stats_disabled() or "[ImageStats]" in prompt:
        return prompt
    line = format_image_stats(compute_image_stats(image_path))
    sep = "" if (not prompt or prompt.endswith("\n")) else "\n"
    return f"{prompt}{sep}{line}"
