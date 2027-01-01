#!/usr/bin/env python3
"""可微 Phos 52 维渲染管线（PyTorch 训练层 + 纯 NumPy 离线验证镜像）。

严格复现 `Sources/Phos/Engine.swift` 与 `Sources/Phos/MetalShaders.swift` 中的顺序与数学公式：
  1. sRGB -> Extended Linear sRGB
  2. 白平衡（CITemperatureAndTint mired 增益逼近）
  3. 曝光（2 ** EV）
  4. 鲜艳度（CIVibrance 保肤色低饱和提升）
  5. 对数中灰对比度 + AgX 高光柔滑滚降（contrast_agx）
  6. 饱和度（CIColorControls linear luma mix）
  7. Fast Guided Filter 局部影调 Highlights / Shadows + Whites / Blacks（local_tone_apply）
  8. 5 点单调三次样条 lumaCurve + 三轮 ColorGrading（curves_grading_apply）
  9. 8 色区 OKLCH HSL（oklch_color_apply）
 10. Linear sRGB -> sRGB（clamp [0, 1]）

参数 `params_52` 物理单位定义：
  [0] exposure (-2.5..2.5)
  [1] temperature (-55..55)
  [2] tint (-45..45)
  [3] contrast (-60..60)
  [4] contrastPivot (-30..30)
  [5] highlightRolloff (0..60)
  [6..9] highlights, shadows, whites, blacks
  [10] vibrance
  [11] saturation
  [12..16] lumaCurve ys at x=[0, 0.25, 0.5, 0.75, 1.0]
  [17..25] gradeShadow, gradeMid, gradeHigh 各 [sat*cos, sat*sin, lum]
  [26..27] gradeBlend, gradeBalance
  [28..51] 8 色区 HSL (red..magenta) 各 [hue, sat, lum]
"""
from __future__ import annotations

import math
from typing import Any

import numpy as np

try:
    import torch
    import torch.nn as nn
    import torch.nn.functional as F
    HAS_TORCH = True
except ImportError:  # 允许无 torch 的 Mac 本机直接用 NumPy 校验
    torch = None  # type: ignore
    nn = object  # type: ignore
    F = None  # type: ignore
    HAS_TORCH = False


LUMA_W = (0.2126, 0.7152, 0.0722)
OKLCH_CENTERS_DEG = (29.0, 58.0, 102.0, 142.0, 195.0, 258.0, 305.0, 345.0)
HSL_ORDER = ("red", "orange", "yellow", "green", "aqua", "blue", "purple", "magenta")


def encode_plan_to_params52(plan: dict[str, Any]) -> list[float]:
    """将 ColorMatchDataWorker 产出的 `plan` 字典编码为训练监督用 52 维先验。"""
    v = [0.0] * 52
    v[12:17] = [0.0, 0.25, 0.5, 0.75, 1.0]
    v[26] = 50.0  # gradeBlend default

    adj = plan.get("adjustments", {}) or {}
    v[0] = float(np.clip(adj.get("exposure", 0.0), -2.5, 2.5))
    v[1] = float(np.clip(adj.get("temperature", 0.0), -55.0, 55.0))
    v[2] = float(np.clip(adj.get("tint", 0.0), -45.0, 45.0))
    v[3] = float(np.clip(adj.get("contrast", 0.0), -60.0, 60.0))
    v[4] = float(np.clip(adj.get("contrastPivot", 0.0), -30.0, 30.0))
    v[5] = float(np.clip(adj.get("highlightRolloff", 0.0), 0.0, 60.0))
    v[6] = float(np.clip(adj.get("highlights", 0.0), -80.0, 80.0))
    v[7] = float(np.clip(adj.get("shadows", 0.0), -80.0, 80.0))
    v[8] = float(np.clip(adj.get("whites", 0.0), -60.0, 60.0))
    v[9] = float(np.clip(adj.get("blacks", 0.0), -60.0, 60.0))
    v[10] = float(np.clip(adj.get("vibrance", 0.0), -45.0, 45.0))
    v[11] = float(np.clip(adj.get("saturation", 0.0), -35.0, 35.0))

    curves = plan.get("curves", {}) or {}
    luma_pts = curves.get("luma")
    if isinstance(luma_pts, list) and len(luma_pts) == 5:
        prev = 0.0
        for i, pair in enumerate(luma_pts):
            if isinstance(pair, (list, tuple)) and len(pair) == 2:
                y = float(np.clip(max(prev, float(pair[1])), 0.0, 1.0))
                v[12 + i] = y
                prev = y

    grading = plan.get("grading", {}) or {}
    for gi, key in enumerate(("shadows", "midtones", "highlights")):
        g = grading.get(key)
        if isinstance(g, dict):
            hue_deg = float(g.get("hue", 0.0))
            sat = float(np.clip(g.get("sat", 0.0), 0.0, 40.0))
            lum = float(np.clip(g.get("lum", 0.0), -30.0, 30.0))
            rad = math.radians(hue_deg)
            base = 17 + gi * 3
            v[base] = sat * math.cos(rad)
            v[base + 1] = sat * math.sin(rad)
            v[base + 2] = lum

    hsl = plan.get("hsl", {}) or {}
    for bi, name in enumerate(HSL_ORDER):
        b = hsl.get(name)
        if isinstance(b, dict):
            base = 28 + bi * 3
            v[base] = float(np.clip(b.get("hue", 0.0), -30.0, 30.0))
            v[base + 1] = float(np.clip(b.get("sat", 0.0), -45.0, 45.0))
            v[base + 2] = float(np.clip(b.get("lum", 0.0), -35.0, 35.0))
    return v


# ==============================================================================
# NumPy 实现（供本地 macOS 无 PyTorch 验证 & 误差标定）
# ==============================================================================

def _to_linear_np(v: np.ndarray) -> np.ndarray:
    a = np.maximum(v, 0.0)
    return np.where(a <= 0.04045, a / 12.92, np.power((a + 0.055) / 1.055, 2.4))


def _to_perceptual_np(v: np.ndarray) -> np.ndarray:
    a = np.maximum(v, 0.0)
    return np.where(a <= 0.0031308, a * 12.92, 1.055 * np.power(np.maximum(a, 1e-8), 1.0 / 2.4) - 0.055)


def _smoothstep_np(edge0: float, edge1: float, x: np.ndarray | float) -> np.ndarray | float:
    t = np.clip((x - edge0) / max(edge1 - edge0, 1e-6), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def _fritsch_carlson_lut_np(ys: np.ndarray, samples: int = 256) -> np.ndarray:
    """严格复现 ToneCurve.swift 中的单调三次样条插值。"""
    xs = np.array([0.0, 0.25, 0.5, 0.75, 1.0], dtype=np.float64)
    p = ys.astype(np.float64)
    d = (p[1:] - p[:-1]) / 0.25
    tan = np.array([
        d[0],
        (p[2] - p[0]) / 0.5,
        (p[3] - p[1]) / 0.5,
        (p[4] - p[2]) / 0.5,
        d[3],
    ])
    m0 = tan[:-1].copy()
    m1 = tan[1:].copy()
    for k in range(4):
        if abs(d[k]) < 1e-9:
            m0[k] = 0.0
            m1[k] = 0.0
        else:
            a = max(m0[k] / d[k], 0.0)
            b = max(m1[k] / d[k], 0.0)
            if m0[k] / d[k] < 0.0:
                m0[k] = 0.0
            if m1[k] / d[k] < 0.0:
                m1[k] = 0.0
            s2 = a * a + b * b
            if s2 > 9.0:
                t = 3.0 / math.sqrt(s2)
                m0[k] = t * a * d[k]
                m1[k] = t * b * d[k]
    qx = np.linspace(0.0, 1.0, samples)
    k_idx = np.clip((qx * 4.0).astype(np.int64), 0, 3)
    t = (qx - xs[k_idx]) / 0.25
    t2 = t * t
    t3 = t2 * t
    h00 = 2.0 * t3 - 3.0 * t2 + 1.0
    h10 = t3 - 2.0 * t2 + t
    h01 = -2.0 * t3 + 3.0 * t2
    h11 = t3 - t2
    out = h00 * p[k_idx] + h10 * 0.25 * m0[k_idx] + h01 * p[k_idx + 1] + h11 * 0.25 * m1[k_idx]
    return np.clip(out, 0.0, 1.0).astype(np.float32)


def _box_filter_np(arr: np.ndarray, radius: int) -> np.ndarray:
    """快速可分离积分图均值滤波（支持 2D [H, W]）。"""
    h, w = arr.shape
    r = max(1, min(radius, min(h, w) // 2))
    # edge pad
    p = np.pad(arr, ((r, r), (r, r)), mode="edge")
    # 水平滑窗
    cs = np.cumsum(np.pad(p, ((0, 0), (1, 0)), mode="constant"), axis=1)
    win = 2 * r + 1
    horz = (cs[:, win:] - cs[:, :-win]) / float(win)
    # 垂直滑窗
    cs2 = np.cumsum(np.pad(horz, ((1, 0), (0, 0)), mode="constant"), axis=0)
    return (cs2[win:, :] - cs2[:-win, :]) / float(win)


def _grade_color_np(gx: float, gy: float) -> tuple[np.ndarray, float]:
    sat = min(max(math.hypot(gx, gy), 0.0), 100.0)
    if sat <= 0.0:
        return np.array([0.5, 0.5, 0.5], dtype=np.float32), 0.0
    hue_deg = (math.degrees(math.atan2(gy, gx)) % 360.0 + 360.0) % 360.0
    h = hue_deg / 360.0
    s = min(max(sat / 100.0, 0.0), 1.0)
    l = 0.5
    q = l * (1.0 + s)
    pp = 2.0 * l - q

    def hue2(t: float) -> float:
        tt = t % 1.0
        if tt < 1.0 / 6.0:
            return pp + (q - pp) * 6.0 * tt
        if tt < 0.5:
            return q
        if tt < 2.0 / 3.0:
            return pp + (q - pp) * (2.0 / 3.0 - tt) * 6.0
        return pp

    rgb = np.array([hue2(h + 1.0 / 3.0), hue2(h), hue2(h - 1.0 / 3.0)], dtype=np.float32)
    return rgb, float(s)


def _linear_to_oklab_np(rgb: np.ndarray) -> np.ndarray:
    r, g, b = rgb[..., 0], rgb[..., 1], rgb[..., 2]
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


def _oklab_to_linear_np(lab: np.ndarray) -> np.ndarray:
    L, A, B = lab[..., 0], lab[..., 1], lab[..., 2]
    l_ = L + 0.3963377774 * A + 0.2158037573 * B
    m_ = L - 0.1055613458 * A - 0.0638541728 * B
    s_ = L - 0.0894841775 * A - 1.2914855480 * B
    l = l_ * l_ * l_
    m = m_ * m_ * m_
    s = s_ * s_ * s_
    return np.stack([
        +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
    ], axis=-1)


def _wb_gains_from_temp_tint(temp: float, tint: float) -> tuple[float, float, float]:
    """根据实地探针标定的 Apple CITemperatureAndTint mired 指数逼近模型。"""
    target_k = float(np.clip(6500.0 - 25.0 * temp, 2000.0, 20000.0))
    d_mired = 1_000_000.0 / target_k - 1_000_000.0 / 6500.0
    g_r = math.exp(0.00332 * d_mired - 0.00458 * tint)
    g_g = math.exp(-0.00038 * d_mired + 0.00192 * tint)
    g_b = math.exp(-0.00654 * d_mired - 0.00376 * tint)
    return g_r, g_g, g_b


def render_phos_numpy(img_srgb: np.ndarray, params_52: np.ndarray | list[float]) -> np.ndarray:
    """NumPy 版 Phos 52 维渲染器（输入/输出皆为 float32 HWC [0, 1] sRGB）。"""
    p = np.asarray(params_52, dtype=np.float64)
    rgb = _to_linear_np(img_srgb.astype(np.float64))
    h, w, _ = rgb.shape

    # 1) 白平衡 & 2) 曝光
    temp, tint = float(p[1]), float(p[2])
    if abs(temp) > 1e-4 or abs(tint) > 1e-4:
        gr, gg, gb = _wb_gains_from_temp_tint(temp, tint)
        rgb = rgb * np.array([gr, gg, gb], dtype=np.float64)

    exposure = float(p[0])
    if abs(exposure) > 1e-4:
        rgb = rgb * (2.0 ** exposure)

    # 3) CIVibrance（护肤色感知饱和微调近似）
    vibrance = float(p[10])
    if abs(vibrance) > 1e-3:
        amt = vibrance / 100.0
        mx = np.maximum(rgb[..., 0], np.maximum(rgb[..., 1], rgb[..., 2]))
        mn = np.minimum(rgb[..., 0], np.minimum(rgb[..., 1], rgb[..., 2]))
        avg = (rgb[..., 0] + rgb[..., 1] + rgb[..., 2]) / 3.0
        y_l = LUMA_W[0] * rgb[..., 0] + LUMA_W[1] * rgb[..., 1] + LUMA_W[2] * rgb[..., 2]
        sat_est = (mx - mn) / np.maximum(mx, 1e-4)
        # 肤色方向（橙红）保护，蓝青响应更强
        rg_skin = np.clip((rgb[..., 0] - rgb[..., 1]) / np.maximum(mx - mn, 1e-4), 0.0, 1.0)
        skin_prot = 1.0 - 0.58 * rg_skin * _smoothstep_np(0.0, 0.5, rgb[..., 0] - rgb[..., 2])
        if amt >= 0.0:
            scale = 1.0 + amt * 0.55 * (1.0 - 0.72 * sat_est) * skin_prot
        else:
            scale = 1.0 + amt * 0.45 * skin_prot
        scale = np.clip(scale, 0.1, 2.2)[..., None]
        rgb = np.maximum(y_l[..., None] + (rgb - y_l[..., None]) * scale, 0.0)

    # 4) 对数中灰对比度 + AgX 高光柔滑滚降
    contrast = float(p[3]) / 100.0
    pivot_off = float(p[4]) / 50.0
    rolloff = float(np.clip(p[5] / 100.0, 0.0, 1.0))
    if abs(contrast) > 1e-4:
        pivot = 0.18 * (2.0 ** pivot_off)
        slope = (1.0 + contrast * 0.85) if contrast >= 0.0 else (1.0 / (1.0 - contrast * 0.72))
        shoulder = contrast * 0.28 if contrast >= 0.0 else 0.0

        def curve_log(v: np.ndarray) -> np.ndarray:
            x = np.log2(np.maximum(v, 1e-5) / pivot)
            s = x * slope / (1.0 + np.abs(x) * shoulder)
            return pivot * np.exp2(np.clip(s, -12.0, 12.0))

        y0 = np.maximum(LUMA_W[0] * rgb[..., 0] + LUMA_W[1] * rgb[..., 1] + LUMA_W[2] * rgb[..., 2], 1e-5)
        y1 = curve_log(y0)
        luma_scale = (y1 / y0)[..., None]
        by_luma = rgb * luma_scale
        by_chan = np.where(rgb < 0.0, rgb * luma_scale, curve_log(np.maximum(rgb, 1e-6)))
        chan_mix = 0.28 if contrast >= 0.0 else 0.45
        rgb = by_luma * (1.0 - chan_mix) + by_chan * chan_mix

    if rolloff > 1e-4:
        mx = np.maximum(rgb[..., 0], np.maximum(rgb[..., 1], rgb[..., 2]))
        knee = 0.65 - rolloff * 0.25
        mask = mx > knee
        if np.any(mask):
            excess = np.maximum(mx - knee, 0.0)
            headroom = max(1.0 - knee, 0.12) * (1.0 + 0.35 * (1.0 - rolloff))
            compressed = knee + excess * headroom / np.maximum(headroom + excess * (0.75 + rolloff * 0.45), 1e-5)
            scale = compressed / np.maximum(mx, 1e-5)
            desat = np.clip(excess / (excess + 0.85) * rolloff * 0.45, 0.0, 0.55)
            avg = np.mean(rgb, axis=-1, keepdims=True)
            rolled = (rgb * (1.0 - desat[..., None]) + avg * desat[..., None]) * scale[..., None]
            rgb = np.where(mask[..., None], rolled, rgb)

    # 5) 饱和度 (CIColorControls saturation)
    saturation = float(p[11])
    if abs(saturation) > 1e-4:
        sat_scale = max(0.0, 1.0 + saturation / 100.0) if saturation < 0 else (1.0 + saturation / 100.0 * 0.85)
        y_s = (LUMA_W[0] * rgb[..., 0] + LUMA_W[1] * rgb[..., 1] + LUMA_W[2] * rgb[..., 2])[..., None]
        rgb = np.maximum(y_s + (rgb - y_s) * sat_scale, 0.0)

    # 6) Guided Filter 局部影调 (highlights / shadows / whites / blacks)
    hl = float(p[6]) / 100.0
    sh = float(p[7]) / 100.0
    wh = float(p[8]) / 100.0
    bl = float(p[9]) / 100.0
    if abs(hl) > 1e-4 or abs(sh) > 1e-4 or abs(wh) > 1e-4 or abs(bl) > 1e-4:
        y = LUMA_W[0] * rgb[..., 0] + LUMA_W[1] * rgb[..., 1] + LUMA_W[2] * rgb[..., 2]
        if (abs(hl) > 1e-4 or abs(sh) > 1e-4):
            L = np.clip((np.log2(np.maximum(y, 1e-4)) + 10.0) / 14.0, 0.0, 1.5)
            rad = max(2, int(round(24.0 * max(0.15, max(h, w) / 2200.0))))
            mean_L = _box_filter_np(L, rad)
            mean_L2 = _box_filter_np(L * L, rad)
            var_L = np.maximum(mean_L2 - mean_L * mean_L, 0.0)
            a = var_L / (var_L + 0.0025)
            b = mean_L - a * mean_L
            mean_a = _box_filter_np(a, rad)
            mean_b = _box_filter_np(b, rad)
            base_L = mean_a * L + mean_b
            detail_L = L - base_L

            base_lin = np.exp2(base_L * 14.0 - 10.0)
            base_perc = _to_perceptual_np(base_lin)

            delta = np.zeros_like(base_perc)
            if abs(hl) > 1e-4:
                hw = _smoothstep_np(0.38, 0.92, base_perc)
                if hl < 0.0:
                    extra = np.clip(np.log2(np.maximum(base_lin, 1.0)) * 0.35, 0.0, 1.5) / 14.0
                    delta += hl * (0.10 + extra) * hw
                else:
                    delta += hl * 0.085 * hw
            if abs(sh) > 1e-4:
                sw = 1.0 - _smoothstep_np(0.08, 0.58, base_perc)
                delta += sh * 0.13 * sw

            new_base_L = base_L + delta
            detail_keep = 1.0 + (0.08 * (-hl) * _smoothstep_np(0.5, 1.0, base_perc) if hl < 0.0 else 0.0)
            new_L = new_base_L + detail_L * detail_keep
            new_Y = np.exp2(np.clip(new_L * 14.0 - 10.0, -13.5, 4.5))
            gain = np.where(y > 1e-5, np.clip(new_Y / np.maximum(y, 1e-6), 0.05, 12.0), 1.0)
            rgb = rgb * gain[..., None]

        if abs(wh) > 1e-4:
            y2 = np.maximum(LUMA_W[0] * rgb[..., 0] + LUMA_W[1] * rgb[..., 1] + LUMA_W[2] * rgb[..., 2], 0.0)
            pY = _to_perceptual_np(y2)
            ww = _smoothstep_np(0.45, 0.98, pY)
            g_w = np.maximum(1.0 + wh * 0.42 * ww, 0.15)
            rgb = rgb * g_w[..., None]

        if abs(bl) > 1e-4:
            safe_rgb = np.maximum(rgb, 0.0)
            perc = _to_perceptual_np(safe_rgb)
            perc_orig = perc
            if bl > 0.0:
                lift = bl * 0.095
                w_bl = 1.0 - _smoothstep_np(0.0, 0.45, perc)
                perc = perc + lift * w_bl
            else:
                crush = -bl * 0.11
                w_bl = 1.0 - _smoothstep_np(0.0, 0.38, perc)
                perc = np.maximum(perc - crush * w_bl, 0.0)
            delta_lin = _to_linear_np(np.minimum(perc, 1.0)) - _to_linear_np(np.minimum(perc_orig, 1.0))
            in_gamut = (rgb <= 1.0) & (rgb >= -0.0001)
            rgb = np.where(in_gamut, rgb + delta_lin, rgb)

    # 7) 5 点 lumaCurve + 三轮 ColorGrading
    ys_curve = np.array(p[12:17], dtype=np.float64)
    luma_active = bool(np.max(np.abs(ys_curve - np.array([0.0, 0.25, 0.5, 0.75, 1.0]))) > 0.004)
    sh_rgb, sh_sat = _grade_color_np(p[17], p[18])
    md_rgb, md_sat = _grade_color_np(p[20], p[21])
    hi_rgb, hi_sat = _grade_color_np(p[23], p[24])
    sh_lum, md_lum, hi_lum = float(p[19]) / 100.0, float(p[22]) / 100.0, float(p[25]) / 100.0
    grade_blend = float(np.clip(p[26], 0.0, 100.0))
    grade_balance = float(np.clip(p[27], -100.0, 100.0))
    grading_active = (
        sh_sat > 0 or md_sat > 0 or hi_sat > 0
        or abs(sh_lum) > 1e-4 or abs(md_lum) > 1e-4 or abs(hi_lum) > 1e-4
        or abs(grade_blend - 50.0) > 1e-3
    )
    if luma_active or grading_active:
        lin = np.maximum(rgb, 0.0)
        if luma_active:
            lut_l = _fritsch_carlson_lut_np(ys_curve, 256)
            y_c = LUMA_W[0] * lin[..., 0] + LUMA_W[1] * lin[..., 1] + LUMA_W[2] * lin[..., 2]
            py = _to_perceptual_np(y_c)
            idx_f = np.clip(py, 0.0, 1.0) * 255.0
            i0 = np.clip(np.floor(idx_f).astype(np.int64), 0, 254)
            frac = idx_f - i0
            sampled_py = lut_l[i0] * (1.0 - frac) + lut_l[i0 + 1] * frac
            target_y = _to_linear_np(np.maximum(sampled_py, 0.0))
            lin = np.where((y_c > 0.0005)[..., None], lin * (target_y / np.maximum(y_c, 1e-6))[..., None], target_y[..., None])
        p_col = _to_perceptual_np(lin)
        if grading_active:
            y_g = np.clip(LUMA_W[0] * p_col[..., 0] + LUMA_W[1] * p_col[..., 1] + LUMA_W[2] * p_col[..., 2], 0.0, 1.0)
            bal = grade_balance / 100.0 * 0.18
            blend_k = min(max(grade_blend / 50.0, 0.0), 2.0)
            b1, b2 = 0.33 - bal, 0.67 - bal
            wS = 1.0 - np.clip((y_g - (b1 - 0.16)) / 0.32, 0.0, 1.0)
            wH = np.clip((y_g - (b2 - 0.16)) / 0.32, 0.0, 1.0)
            wM = 1.0 - np.minimum(np.abs(y_g - 0.5) / 0.34, 1.0)

            def gvec(col_rgb: np.ndarray, col_sat: float, w_zone: np.ndarray) -> np.ndarray:
                if col_sat <= 0.0:
                    return np.zeros((*w_zone.shape, 3), dtype=np.float64)
                k = w_zone[..., None] * col_sat * 0.42 * blend_k
                d = (col_rgb[None, None, :] - 0.5) * k
                ly = LUMA_W[0] * d[..., 0] + LUMA_W[1] * d[..., 1] + LUMA_W[2] * d[..., 2]
                return d - ly[..., None]

            d_tot = gvec(sh_rgb, sh_sat, wS) + gvec(md_rgb, md_sat, wM) + gvec(hi_rgb, hi_sat, wH)
            dl = (sh_lum * wS + md_lum * wM + hi_lum * wH) * 0.28
            p_col = np.maximum(p_col + d_tot + dl[..., None], 0.0)
        rgb = np.maximum(_to_linear_np(p_col), 0.0)

    # 8) 8 色区 OKLCH HSL
    hsl_block = p[28:52].reshape(8, 3)
    if np.any(np.abs(hsl_block) > 1e-4):
        peak = np.maximum(1.0, np.max(rgb, axis=-1))
        norm_rgb = rgb / peak[..., None]
        lab = _linear_to_oklab_np(norm_rgb)
        L = lab[..., 0]
        A = lab[..., 1]
        B = lab[..., 2]
        C = np.hypot(A, B)
        h_rad = np.arctan2(B, A)
        h_deg = np.degrees(h_rad) % 360.0

        w_sum = np.zeros_like(C)
        dH = np.zeros_like(C)
        dS = np.zeros_like(C)
        dL = np.zeros_like(C)
        for bi, center in enumerate(OKLCH_CENTERS_DEG):
            d_ang = np.abs(h_deg - center)
            d_ang = np.where(d_ang > 180.0, 360.0 - d_ang, d_ang)
            w_ang = np.maximum(0.0, 1.0 - d_ang / 46.0)
            w_ang = w_ang * w_ang * (3.0 - 2.0 * w_ang)
            w_sum += w_ang
            dH += hsl_block[bi, 0] * w_ang
            dS += (hsl_block[bi, 1] / 100.0) * w_ang
            dL += (hsl_block[bi, 2] / 100.0) * w_ang

        active_c = (C > 0.008) & (w_sum > 0.0)
        safe_w = np.where(w_sum > 1e-6, w_sum, 1.0)
        sat_mask = _smoothstep_np(0.008, 0.04, C)
        h_new = np.where(active_c, h_rad + (dH / safe_w) * 0.36 * (math.pi / 180.0) * sat_mask, h_rad)
        C_new = np.where(active_c, np.maximum(0.0, C * (1.0 + dS / safe_w)), C)
        L_new = np.where(active_c, np.clip(L + (dL / safe_w) * 0.22 * sat_mask, 0.0, 1.0), L)
        out_lab = np.stack([L_new, C_new * np.cos(h_new), C_new * np.sin(h_new)], axis=-1)
        rgb = np.maximum(_oklab_to_linear_np(out_lab) * peak[..., None], 0.0)

    out_srgb = _to_perceptual_np(np.clip(rgb, 0.0, 1.0))
    return np.clip(out_srgb, 0.0, 1.0).astype(np.float32)


# ==============================================================================
# PyTorch 可微渲染层（Kaggle/Colab 端到端梯度反传专用，全程 float32 防 AMP 溢出）
# ==============================================================================

if HAS_TORCH:
    def _to_linear_torch(v: torch.Tensor) -> torch.Tensor:
        a = v.clamp(min=0.0)
        return torch.where(a <= 0.04045, a / 12.92, ((a + 0.055) / 1.055).clamp(min=1e-6).pow(2.4))

    def _to_perceptual_torch(v: torch.Tensor) -> torch.Tensor:
        a = v.clamp(min=0.0)
        return torch.where(a <= 0.0031308, a * 12.92, 1.055 * a.clamp(min=1e-7).pow(1.0 / 2.4) - 0.055)

    def _smoothstep_torch(edge0: float, edge1: float, x: torch.Tensor) -> torch.Tensor:
        t = ((x - edge0) / max(edge1 - edge0, 1e-6)).clamp(0.0, 1.0)
        return t * t * (3.0 - 2.0 * t)

    def _box_filter_torch(x: torch.Tensor, radius: int) -> torch.Tensor:
        r = max(1, min(radius, min(x.shape[-2], x.shape[-1]) // 2))
        xp = F.pad(x, (r, r, r, r), mode="replicate")
        return F.avg_pool2d(xp, kernel_size=2 * r + 1, stride=1)

    def _fritsch_carlson_eval_torch(py: torch.Tensor, ys: torch.Tensor) -> torch.Tensor:
        """批次可微 Fritsch-Carlson 单调三次样条求值：py [B, 1, H, W], ys [B, 5]。"""
        d = (ys[:, 1:] - ys[:, :-1]) / 0.25  # [B, 4]
        tan = torch.stack([
            d[:, 0],
            (ys[:, 2] - ys[:, 0]) / 0.5,
            (ys[:, 3] - ys[:, 1]) / 0.5,
            (ys[:, 4] - ys[:, 2]) / 0.5,
            d[:, 3],
        ], dim=1)  # [B, 5]
        m0 = tan[:, :-1]
        m1 = tan[:, 1:]
        d_safe = torch.where(d >= 0, d.clamp(min=1e-6), d.clamp(max=-1e-6))
        same_sign = d.abs() >= 1e-6
        m0_clean = torch.where(m0 * d < 0, torch.zeros_like(m0), m0)
        m1_clean = torch.where(m1 * d < 0, torch.zeros_like(m1), m1)
        a = (m0_clean / d_safe).clamp(min=0.0)
        b = (m1_clean / d_safe).clamp(min=0.0)
        s2 = a * a + b * b
        scale = torch.where(s2 > 9.0, 3.0 / s2.clamp(min=9.0).sqrt(), torch.ones_like(s2))
        m0 = torch.where(same_sign, m0_clean * scale, torch.zeros_like(m0))
        m1 = torch.where(same_sign, m1_clean * scale, torch.zeros_like(m1))

        x_c = py.clamp(0.0, 1.0)
        k = (x_c * 4.0).floor().long().clamp(0, 3)  # [B, 1, H, W]
        bsz, _, hh, ww = x_c.shape
        k_flat = k.view(bsz, -1)

        def gather_k(tbl: torch.Tensor) -> torch.Tensor:
            return torch.gather(tbl, 1, k_flat).view(bsz, 1, hh, ww)

        x0 = k.float() * 0.25
        t = (x_c - x0) / 0.25
        t2 = t * t
        t3 = t2 * t
        h00 = 2.0 * t3 - 3.0 * t2 + 1.0
        h10 = t3 - 2.0 * t2 + t
        h01 = -2.0 * t3 + 3.0 * t2
        h11 = t3 - t2
        p0 = gather_k(ys)
        p1 = torch.gather(ys, 1, (k_flat + 1).clamp(max=4)).view(bsz, 1, hh, ww)
        mk0 = gather_k(m0)
        mk1 = gather_k(m1)
        out = h00 * p0 + h10 * 0.25 * mk0 + h01 * p1 + h11 * 0.25 * mk1
        return out.clamp(0.0, 1.0)

    def _hsl_to_rgb_half_l_torch(gx: torch.Tensor, gy: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        sat = torch.sqrt(gx * gx + gy * gy + 1e-8).clamp(0.0, 100.0)
        s = (sat / 100.0).clamp(0.0, 1.0)
        hue_deg = torch.atan2(gy, gx + 1e-7) * (180.0 / math.pi)
        hue_deg = torch.remainder(hue_deg, 360.0)
        h = hue_deg / 360.0
        q = 0.5 * (1.0 + s)
        pp = 1.0 - q

        def hue2(t: torch.Tensor) -> torch.Tensor:
            tt = torch.remainder(t, 1.0)
            c1 = pp + (q - pp) * 6.0 * tt
            c2 = q
            c3 = pp + (q - pp) * (2.0 / 3.0 - tt) * 6.0
            res = torch.where(tt < 1.0 / 6.0, c1, torch.where(tt < 0.5, c2, torch.where(tt < 2.0 / 3.0, c3, pp)))
            return res

        rgb = torch.stack([hue2(h + 1.0 / 3.0), hue2(h), hue2(h - 1.0 / 3.0)], dim=1)  # [B, 3]
        return rgb, s

    def linear_to_oklab_torch(rgb: torch.Tensor) -> torch.Tensor:
        r, g, b = rgb[:, 0:1], rgb[:, 1:2], rgb[:, 2:3]
        l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
        m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
        s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
        l_ = l.clamp(min=1e-7).pow(1.0 / 3.0)
        m_ = m.clamp(min=1e-7).pow(1.0 / 3.0)
        s_ = s.clamp(min=1e-7).pow(1.0 / 3.0)
        L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
        A = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
        B = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        return torch.cat([L, A, B], dim=1)

    def oklab_to_linear_torch(lab: torch.Tensor) -> torch.Tensor:
        L, A, B = lab[:, 0:1], lab[:, 1:2], lab[:, 2:3]
        l_ = L + 0.3963377774 * A + 0.2158037573 * B
        m_ = L - 0.1055613458 * A - 0.0638541728 * B
        s_ = L - 0.0894841775 * A - 1.2914855480 * B
        l = l_ * l_ * l_
        m = m_ * m_ * m_
        s = s_ * s_ * s_
        r = +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        return torch.cat([r, g, b], dim=1)

    class DifferentiablePhosRenderer(nn.Module):
        """全程可微、与 Swift `Engine.render` 精确对齐的 52 维渲染层（强制 float32 计算）。"""

        def __init__(self) -> None:
            super().__init__()
            self.register_buffer("luma_w", torch.tensor(LUMA_W, dtype=torch.float32).view(1, 3, 1, 1))
            self.register_buffer("centers_deg", torch.tensor(OKLCH_CENTERS_DEG, dtype=torch.float32).view(1, 8, 1, 1))

        def forward(self, img_srgb: torch.Tensor, params_52: torch.Tensor) -> torch.Tensor:
            img_srgb = img_srgb.float()
            p = params_52.float()
            bsz, _, hh, ww = img_srgb.shape
            lw = self.luma_w

            rgb = _to_linear_torch(img_srgb)

            # 1) 白平衡
            temp = p[:, 1].view(bsz, 1, 1)
            tint = p[:, 2].view(bsz, 1, 1)
            target_k = (6500.0 - 25.0 * temp).clamp(2000.0, 20000.0)
            d_mired = 1_000_000.0 / target_k - 1_000_000.0 / 6500.0
            gr = torch.exp(0.00332 * d_mired - 0.00458 * tint)
            gg = torch.exp(-0.00038 * d_mired + 0.00192 * tint)
            gb = torch.exp(-0.00654 * d_mired - 0.00376 * tint)
            rgb = rgb * torch.stack([gr, gg, gb], dim=1)

            # 2) 曝光
            exposure = p[:, 0].view(bsz, 1, 1, 1)
            rgb = rgb * torch.exp2(exposure)

            # 3) 鲜艳度 CIVibrance 护肤色逼近
            amt = (p[:, 10] / 100.0).view(bsz, 1, 1, 1)
            mx = rgb.max(dim=1, keepdim=True).values
            mn = rgb.min(dim=1, keepdim=True).values
            y_l = (rgb * lw).sum(dim=1, keepdim=True)
            sat_est = (mx - mn) / mx.clamp(min=1e-4)
            rg_skin = ((rgb[:, 0:1] - rgb[:, 1:2]) / (mx - mn).clamp(min=1e-4)).clamp(0.0, 1.0)
            skin_prot = 1.0 - 0.58 * rg_skin * _smoothstep_torch(0.0, 0.5, rgb[:, 0:1] - rgb[:, 2:3])
            scale_pos = 1.0 + amt * 0.55 * (1.0 - 0.72 * sat_est) * skin_prot
            scale_neg = 1.0 + amt * 0.45 * skin_prot
            vib_scale = torch.where(amt >= 0.0, scale_pos, scale_neg).clamp(0.1, 2.2)
            rgb = (y_l + (rgb - y_l) * vib_scale).clamp(min=0.0)

            # 4) 对数中灰对比度 + AgX 高光滚降
            contrast = (p[:, 3] / 100.0).view(bsz, 1, 1, 1)
            pivot_off = (p[:, 4] / 50.0).view(bsz, 1, 1, 1)
            rolloff = (p[:, 5] / 100.0).clamp(0.0, 1.0).view(bsz, 1, 1, 1)
            pivot = 0.18 * torch.exp2(pivot_off)
            slope = torch.where(contrast >= 0.0, 1.0 + contrast * 0.85, 1.0 / (1.0 - contrast * 0.72).clamp(min=0.1))
            shoulder = torch.where(contrast >= 0.0, contrast * 0.28, torch.zeros_like(contrast))

            def curve_log(v: torch.Tensor) -> torch.Tensor:
                x = torch.log2(v.clamp(min=1e-5) / pivot)
                s = x * slope / (1.0 + x.abs() * shoulder)
                return pivot * torch.exp2(s.clamp(-12.0, 12.0))

            y0 = (rgb * lw).sum(dim=1, keepdim=True).clamp(min=1e-5)
            y1 = curve_log(y0)
            by_luma = rgb * (y1 / y0)
            by_chan = curve_log(rgb)
            chan_mix = torch.where(contrast >= 0.0, torch.full_like(contrast, 0.28), torch.full_like(contrast, 0.45))
            rgb = by_luma * (1.0 - chan_mix) + by_chan * chan_mix

            mx = rgb.max(dim=1, keepdim=True).values
            knee = 0.65 - rolloff * 0.25
            excess = (mx - knee).clamp(min=0.0)
            headroom = (1.0 - knee).clamp(min=0.12) * (1.0 + 0.35 * (1.0 - rolloff))
            compressed = knee + excess * headroom / (headroom + excess * (0.75 + rolloff * 0.45)).clamp(min=1e-5)
            r_scale = compressed / mx.clamp(min=1e-5)
            desat = (excess / (excess + 0.85) * rolloff * 0.45).clamp(0.0, 0.55)
            avg = rgb.mean(dim=1, keepdim=True)
            rolled = (rgb * (1.0 - desat) + avg * desat) * r_scale
            rgb = torch.where(mx > knee, rolled, rgb)

            # 5) 饱和度
            sat = p[:, 11].view(bsz, 1, 1, 1)
            sat_scale = torch.where(sat < 0.0, (1.0 + sat / 100.0).clamp(min=0.0), 1.0 + sat / 100.0 * 0.85)
            y_s = (rgb * lw).sum(dim=1, keepdim=True)
            rgb = (y_s + (rgb - y_s) * sat_scale).clamp(min=0.0)

            # 6) Guided Filter 局部影调
            hl = (p[:, 6] / 100.0).view(bsz, 1, 1, 1)
            sh = (p[:, 7] / 100.0).view(bsz, 1, 1, 1)
            wh = (p[:, 8] / 100.0).view(bsz, 1, 1, 1)
            bl = (p[:, 9] / 100.0).view(bsz, 1, 1, 1)

            y_lt = (rgb * lw).sum(dim=1, keepdim=True)
            L_log = ((torch.log2(y_lt.clamp(min=1e-4)) + 10.0) / 14.0).clamp(0.0, 1.5)
            rad = max(2, int(round(24.0 * max(0.15, max(hh, ww) / 2200.0))))
            mean_L = _box_filter_torch(L_log, rad)
            mean_L2 = _box_filter_torch(L_log * L_log, rad)
            var_L = (mean_L2 - mean_L * mean_L).clamp(min=0.0)
            a_gf = var_L / (var_L + 0.0025)
            b_gf = mean_L - a_gf * mean_L
            base_L = _box_filter_torch(a_gf, rad) * L_log + _box_filter_torch(b_gf, rad)
            detail_L = L_log - base_L

            base_lin = torch.exp2(base_L * 14.0 - 10.0)
            base_perc = _to_perceptual_torch(base_lin)

            hw = _smoothstep_torch(0.38, 0.92, base_perc)
            extra_hl = (torch.log2(base_lin.clamp(min=1.0)) * 0.35).clamp(0.0, 1.5) / 14.0
            delta_hl = torch.where(hl < 0.0, hl * (0.10 + extra_hl) * hw, hl * 0.085 * hw)
            sw = 1.0 - _smoothstep_torch(0.08, 0.58, base_perc)
            delta_sh = sh * 0.13 * sw

            detail_keep = 1.0 + torch.where(hl < 0.0, 0.08 * (-hl) * _smoothstep_torch(0.5, 1.0, base_perc), torch.zeros_like(hl))
            new_L = base_L + delta_hl + delta_sh + detail_L * detail_keep
            new_Y = torch.exp2((new_L * 14.0 - 10.0).clamp(-13.5, 4.5))
            lt_gain = torch.where(y_lt > 1e-5, (new_Y / y_lt.clamp(min=1e-5)).clamp(0.05, 12.0), torch.ones_like(y_lt))
            rgb = rgb * lt_gain

            y2 = (rgb * lw).sum(dim=1, keepdim=True).clamp(min=0.0)
            pY = _to_perceptual_torch(y2)
            ww_m = _smoothstep_torch(0.45, 0.98, pY)
            rgb = rgb * (1.0 + wh * 0.42 * ww_m).clamp(min=0.15)

            perc_bl = _to_perceptual_torch(rgb)
            w_bl_pos = 1.0 - _smoothstep_torch(0.0, 0.45, perc_bl)
            w_bl_neg = 1.0 - _smoothstep_torch(0.0, 0.38, perc_bl)
            perc_after_bl = torch.where(bl >= 0.0, perc_bl + (bl * 0.095) * w_bl_pos, (perc_bl - (-bl * 0.11) * w_bl_neg).clamp(min=0.0))
            delta_bl_lin = _to_linear_torch(perc_after_bl.clamp(max=1.0)) - _to_linear_torch(perc_bl.clamp(max=1.0))
            in_gamut = (rgb <= 1.0) & (rgb >= -0.0001)
            rgb = torch.where(in_gamut, rgb + delta_bl_lin, rgb).clamp(min=0.0)

            # 7) 5 点单调 lumaCurve + 三轮 ColorGrading
            ys_curve = p[:, 12:17]
            y_c = (rgb * lw).sum(dim=1, keepdim=True)
            py = _to_perceptual_torch(y_c)
            target_py = _fritsch_carlson_eval_torch(py, ys_curve)
            target_y = _to_linear_torch(target_py)
            rgb = torch.where(y_c > 0.0005, rgb * (target_y / y_c.clamp(min=1e-5)), target_y)

            p_col = _to_perceptual_torch(rgb)
            y_g = (p_col * lw).sum(dim=1, keepdim=True).clamp(0.0, 1.0)
            blend_k = (p[:, 26] / 50.0).clamp(0.0, 2.0).view(bsz, 1, 1, 1)
            bal = (p[:, 27].clamp(-100.0, 100.0) / 100.0 * 0.18).view(bsz, 1, 1, 1)
            b1 = 0.33 - bal
            b2 = 0.67 - bal
            wS = 1.0 - ((y_g - (b1 - 0.16)) / 0.32).clamp(0.0, 1.0)
            wH = ((y_g - (b2 - 0.16)) / 0.32).clamp(0.0, 1.0)
            wM = 1.0 - ((y_g - 0.5).abs() / 0.34).clamp(max=1.0)

            sh_rgb, sh_s = _hsl_to_rgb_half_l_torch(p[:, 17], p[:, 18])
            md_rgb, md_s = _hsl_to_rgb_half_l_torch(p[:, 20], p[:, 21])
            hi_rgb, hi_s = _hsl_to_rgb_half_l_torch(p[:, 23], p[:, 24])

            def gvec_t(c_rgb: torch.Tensor, c_s: torch.Tensor, w_z: torch.Tensor) -> torch.Tensor:
                k = w_z * c_s.view(bsz, 1, 1, 1) * 0.42 * blend_k
                d = (c_rgb.view(bsz, 3, 1, 1) - 0.5) * k
                ly = (d * lw).sum(dim=1, keepdim=True)
                return d - ly

            d_tot = gvec_t(sh_rgb, sh_s, wS) + gvec_t(md_rgb, md_s, wM) + gvec_t(hi_rgb, hi_s, wH)
            dl = (
                (p[:, 19] / 100.0).view(bsz, 1, 1, 1) * wS
                + (p[:, 22] / 100.0).view(bsz, 1, 1, 1) * wM
                + (p[:, 25] / 100.0).view(bsz, 1, 1, 1) * wH
            ) * 0.28
            p_col = (p_col + d_tot + dl).clamp(min=0.0)
            rgb = _to_linear_torch(p_col).clamp(min=0.0)

            # 8) 8 色区 OKLCH HSL
            peak = rgb.max(dim=1, keepdim=True).values.clamp(min=1.0)
            lab = linear_to_oklab_torch(rgb / peak)
            L_k, A_k, B_k = lab[:, 0:1], lab[:, 1:2], lab[:, 2:3]
            C_k = torch.sqrt(A_k * A_k + B_k * B_k + 1e-8)
            h_rad = torch.atan2(B_k, A_k + 1e-7)
            h_deg = torch.remainder(h_rad * (180.0 / math.pi), 360.0)  # [B, 1, H, W]

            d_ang = (h_deg - self.centers_deg).abs()  # [B, 8, H, W]
            d_ang = torch.where(d_ang > 180.0, 360.0 - d_ang, d_ang)
            w_ang = (1.0 - d_ang / 46.0).clamp(min=0.0)
            w_ang = w_ang * w_ang * (3.0 - 2.0 * w_ang)
            w_sum = w_ang.sum(dim=1, keepdim=True)
            safe_w = w_sum.clamp(min=1e-5)

            hsl_bands = p[:, 28:52].view(bsz, 8, 3, 1, 1)
            dH = (w_ang * hsl_bands[:, :, 0, :, :]).sum(dim=1, keepdim=True) / safe_w
            dS = (w_ang * (hsl_bands[:, :, 1, :, :] / 100.0)).sum(dim=1, keepdim=True) / safe_w
            dL = (w_ang * (hsl_bands[:, :, 2, :, :] / 100.0)).sum(dim=1, keepdim=True) / safe_w

            active_c = (C_k > 0.008) & (w_sum > 1e-4)
            sat_mask = _smoothstep_torch(0.008, 0.04, C_k)
            h_new = torch.where(active_c, h_rad + dH * 0.36 * (math.pi / 180.0) * sat_mask, h_rad)
            C_new = torch.where(active_c, (C_k * (1.0 + dS)).clamp(min=0.0), C_k)
            L_new = torch.where(active_c, (L_k + dL * 0.22 * sat_mask).clamp(0.0, 1.0), L_k)
            out_lab = torch.cat([L_new, C_new * torch.cos(h_new), C_new * torch.sin(h_new)], dim=1)
            rgb = (oklab_to_linear_torch(out_lab) * peak).clamp(min=0.0)

            out_srgb = _to_perceptual_torch(rgb.clamp(0.0, 1.0))
            return out_srgb.clamp(0.0, 1.0)

    def apply_local_scalars_torch(
        rendered_srgb: torch.Tensor,
        local_scalars: torch.Tensor,
        sky_mask: torch.Tensor,
        subject_mask: torch.Tensor,
        face_mask: torch.Tensor,
    ) -> torch.Tensor:
        """在可微线性/感知空间按 `AestheticLocalScalars` 12 维顺序叠加天空/主体/人脸局部调整。

        `local_scalars`: [B, 12]
          0..3  sky:     exposure, highlights, saturation, dehaze
          4..7  subject: exposure, shadows, contrast, clarity
          8..11 face:    exposure, shadows, highlights, saturation
        """
        img = rendered_srgb.float().clamp(0.0, 1.0)
        ls = local_scalars.float()
        bsz = img.shape[0]
        lw = torch.tensor(LUMA_W, device=img.device, dtype=torch.float32).view(1, 3, 1, 1)

        def _apply_region(
            rgb_lin: torch.Tensor,
            mask: torch.Tensor,
            exp_ev: torch.Tensor,
            shadows: torch.Tensor,
            highlights: torch.Tensor,
            contrast: torch.Tensor,
            sat: torch.Tensor,
            clarity: torch.Tensor,
            dehaze: torch.Tensor,
        ) -> torch.Tensor:
            m = mask.float().clamp(0.0, 1.0)
            if m.ndim == 3:
                m = m.unsqueeze(1)
            out = rgb_lin * torch.exp2(exp_ev.view(bsz, 1, 1, 1))
            y = (out * lw).sum(dim=1, keepdim=True).clamp(min=1e-5)
            p_y = _to_perceptual_torch(y)

            # 阴影 / 高光软区间调整（与 Swift LocalAdjust 近似一致）
            sh_w = 1.0 - _smoothstep_torch(0.08, 0.58, p_y)
            hi_w = _smoothstep_torch(0.38, 0.92, p_y)
            tone_scale = torch.exp2(
                ((shadows.view(bsz, 1, 1, 1) / 100.0) * 0.75 * sh_w)
                + ((highlights.view(bsz, 1, 1, 1) / 100.0) * 0.65 * hi_w)
            )
            out = out * tone_scale

            # 对比度
            con = (contrast.view(bsz, 1, 1, 1) / 100.0) * 0.55
            out_p = _to_perceptual_torch(out.clamp(min=0.0))
            out_p = 0.5 + (out_p - 0.5) * (1.0 + con).clamp(0.4, 1.6)

            # 去雾（温和压低暗雾并略增对比与微饱和）
            dh = (dehaze.view(bsz, 1, 1, 1) / 100.0).clamp(0.0, 0.4)
            out_p = ((out_p - dh * 0.08) / (1.0 - dh * 0.14).clamp(min=0.7)).clamp(0.0, 1.0)

            # 清晰度（局部高频微反差）
            cl = (clarity.view(bsz, 1, 1, 1) / 100.0) * 0.35
            blur = F.avg_pool2d(out_p, kernel_size=7, stride=1, padding=3)
            out_p = (out_p + (out_p - blur) * cl).clamp(0.0, 1.0)

            out = _to_linear_torch(out_p)
            # 饱和度
            sat_s = (1.0 + (sat.view(bsz, 1, 1, 1) / 100.0) * 0.75).clamp(0.2, 1.8)
            y_s = (out * lw).sum(dim=1, keepdim=True)
            out = (y_s + (out - y_s) * sat_s).clamp(0.0, 1.0)
            return rgb_lin * (1.0 - m) + out * m

        zeros = torch.zeros(bsz, device=img.device, dtype=torch.float32)
        rgb = _to_linear_torch(img)
        rgb = _apply_region(
            rgb, sky_mask,
            exp_ev=ls[:, 0], shadows=zeros, highlights=ls[:, 1],
            contrast=zeros, sat=ls[:, 2], clarity=zeros, dehaze=ls[:, 3],
        )
        rgb = _apply_region(
            rgb, subject_mask,
            exp_ev=ls[:, 4], shadows=ls[:, 5], highlights=zeros,
            contrast=ls[:, 6], sat=zeros, clarity=ls[:, 7], dehaze=zeros,
        )
        rgb = _apply_region(
            rgb, face_mask,
            exp_ev=ls[:, 8], shadows=ls[:, 9], highlights=ls[:, 10],
            contrast=zeros, sat=ls[:, 11], clarity=zeros, dehaze=zeros,
        )
        return _to_perceptual_torch(rgb.clamp(0.0, 1.0)).clamp(0.0, 1.0)
