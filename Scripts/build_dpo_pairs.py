#!/usr/bin/env python3
"""Turn Qwen sample candidates into scored Phos DPO pairs.

Outputs `dpo_train.jsonl` and `dpo_val.jsonl` directly compatible with
`Scripts/kaggle_train_phos_qwen3_vl.py --stage dpo`:
  {"id", "groupId", "image", "prompt", "chosen", "rejected", ...}

Features:
- Real schema validation directly against `edit-schema.json` (plus optional
  real `llguidance` token validation).
- Optional invocation of headless `build/phos-colormatch-worker --score-candidates`
  or custom `--render-cmd` to obtain real `Engine.render` OKLab ΔE, SSIM, and
  shadow magenta cast (`shadowMeanA`) metrics.
- Hard rejection of schema-invalid candidates and `renderedDeltaE >= initialDeltaE`
  regressions (`chosen` must be schema-valid and non-regressive; `chosen` and
  `rejected` are guaranteed legal compact JSON strings).
- Explicit proxy fallback flagged via `"scoreMode": "proxy"` when rendered metrics
  are absent.
"""
from __future__ import annotations

import argparse
import collections
import json
import random
import re
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Any

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))
from image_stats import append_image_stats, compute_image_stats  # noqa: E402
from photo_ai_protocol import serialize_target  # noqa: E402

DEFAULT_EDIT_SCHEMA = Path("/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-P0-P1-20261018/protocol/edit-schema.json")
PURPLE_HUES = range(245, 336)
CURVE_XS = (0.0, 0.25, 0.5, 0.75, 1.0)
HSL_BANDS = {"red", "orange", "yellow", "green", "aqua", "blue", "purple", "magenta"}
GRADE_BANDS = {"shadows", "midtones", "highlights"}


def load(path: Path) -> list[dict[str, Any]]:
    return [json.loads(x) for x in path.read_text(encoding="utf-8").splitlines() if x.strip()]


def parse_response(text: str) -> dict[str, Any]:
    text = text.strip()
    if text.startswith("```"):
        text = re.sub(r"^```(?:json)?\s*|\s*```$", "", text, flags=re.S).strip()
    value = json.loads(text)
    if not isinstance(value, dict):
        raise ValueError("plan is not an object")
    return value


def is_real_number(val: Any) -> bool:
    return isinstance(val, (int, float)) and not isinstance(val, bool)


class SchemaValidator:
    """Validate PhotoAIPlan strictly against edit-schema.json rules."""

    def __init__(self, schema_path: Path | None) -> None:
        self.adj_enums: dict[str, set[float]] = {}
        self.mask_variants: dict[str, dict[str, Any]] = {}
        self.curve_ys: set[float] = set()
        if schema_path and schema_path.is_file():
            raw = json.loads(schema_path.read_text(encoding="utf-8"))
            props = raw["properties"]
            for k, v in props["adjustments"]["properties"].items():
                self.adj_enums[k] = {float(x) for x in v.get("enum", [])}
            self.curve_ys = {float(x) for x in props["curves"]["properties"]["luma"]["items"]["items"].get("enum", [])}
            for var in props["masks"]["items"]["anyOf"]:
                vp = var["properties"]
                kinds = vp["kind"].get("enum") or ([vp["kind"]["const"]] if "const" in vp["kind"] else [])
                madj = {k: {float(x) for x in av.get("enum", [])} for k, av in vp["adjustments"]["properties"].items()}
                geom_props: dict[str, set[float]] = {}
                geom_req: set[str] = set()
                if "geometry" in vp:
                    geom_req = set(vp["geometry"].get("required") or [])
                    geom_props = {gk: {float(x) for x in gv.get("enum", [])} for gk, gv in vp["geometry"]["properties"].items()}
                spec = {
                    "req": set(var.get("required") or []),
                    "target": set(vp["target"].get("enum") or []),
                    "brightness": set(vp["brightness"].get("enum") or []),
                    "adj": madj,
                    "geom_req": geom_req,
                    "geom": geom_props,
                    "allowed_keys": set(vp.keys()),
                }
                for kd in kinds:
                    self.mask_variants[kd] = spec
        else:
            # Minimal fallback if schema file is not supplied
            for k in (
                "blacks", "contrast", "dehaze", "highlights", "saturation", "shadows",
                "temperature", "texture", "tint", "vibrance", "vignette", "whites",
                "gradeBalance", "calibShadowTint", "caAmount",
            ):
                self.adj_enums[k] = {float(x) for x in range(-100, 101)}
            for k in ("clarity", "denoise", "denoiseColor", "gradeBlend", "grain", "halation",
                      "halationThreshold", "hdrLimit", "purpleFringe", "refineSat", "sharpenMask"):
                self.adj_enums[k] = {float(x) for x in range(0, 101)}
            self.adj_enums["exposure"] = {round(-5.0 + 0.05 * i, 2) for i in range(201)}
            self.curve_ys = {round(0.01 * i, 2) for i in range(101)}

    def validate(self, plan: dict[str, Any]) -> list[str]:
        errors: list[str] = []
        allowed_top = {"summary", "adjustments", "masks", "curves", "hsl", "grading"}
        extra_top = set(plan.keys()) - allowed_top
        if extra_top:
            errors.append(f"top.extra:{','.join(sorted(extra_top))}")

        summary = plan.get("summary")
        if not isinstance(summary, str) or not summary.strip() or len(summary) > 160:
            errors.append("summary")

        adjustments = plan.get("adjustments")
        if not isinstance(adjustments, dict):
            errors.append("adjustments")
        else:
            for key, value in adjustments.items():
                if key not in self.adj_enums or not is_real_number(value):
                    errors.append(f"adjustments.{key}")
                    continue
                if round(float(value), 4) not in self.adj_enums[key]:
                    errors.append(f"range.{key}")

        masks = plan.get("masks")
        if not isinstance(masks, list) or len(masks) > 4:
            errors.append("masks")
        else:
            for i, mask in enumerate(masks):
                if not isinstance(mask, dict):
                    errors.append(f"mask.{i}")
                    continue
                kind = mask.get("kind")
                if self.mask_variants:
                    spec = self.mask_variants.get(str(kind))
                    if spec is None:
                        errors.append(f"mask.{i}.kind")
                        continue
                    extra_mk = set(mask.keys()) - spec["allowed_keys"]
                    if extra_mk or not spec["req"].issubset(mask.keys()):
                        errors.append(f"mask.{i}.keys")
                        continue
                    if mask.get("target") not in spec["target"] or mask.get("brightness") not in spec["brightness"]:
                        errors.append(f"mask.{i}.enum")
                    if "inverted" in mask and not isinstance(mask["inverted"], bool):
                        errors.append(f"mask.{i}.inverted")
                    madj = mask.get("adjustments")
                    if not isinstance(madj, dict):
                        errors.append(f"mask.{i}.adjustments")
                    else:
                        for ak, av in madj.items():
                            if ak not in spec["adj"] or not is_real_number(av) or round(float(av), 4) not in spec["adj"][ak]:
                                errors.append(f"mask.{i}.adj.{ak}")
                    if spec["geom_req"] or "geometry" in mask:
                        geom = mask.get("geometry")
                        if not isinstance(geom, dict) or not spec["geom_req"].issubset(geom.keys()) or not set(geom.keys()).issubset(spec["geom"].keys()):
                            errors.append(f"mask.{i}.geometry")
                        else:
                            for gk, gv in geom.items():
                                if not is_real_number(gv) or round(float(gv), 4) not in spec["geom"][gk]:
                                    errors.append(f"mask.{i}.geom.{gk}")
                            if kind == "luminanceRange" and is_real_number(geom.get("lumLow")) and is_real_number(geom.get("lumHigh")):
                                if float(geom["lumLow"]) > float(geom["lumHigh"]):
                                    errors.append(f"mask.{i}.lumOrder")
                else:
                    if not {"kind", "target", "brightness", "adjustments"}.issubset(mask) or not isinstance(mask.get("adjustments"), dict):
                        errors.append(f"mask.{i}")

        if "curves" in plan:
            curves = plan["curves"]
            if not isinstance(curves, dict):
                errors.append("curves")
            else:
                for ch, pts in curves.items():
                    if ch not in {"rgb", "luma", "red", "green", "blue"} or not isinstance(pts, list) or len(pts) != 5:
                        errors.append(f"curves.{ch}")
                        continue
                    prev_y = -1.0
                    for idx, pt in enumerate(pts):
                        if not isinstance(pt, list) or len(pt) != 2 or not is_real_number(pt[0]) or not is_real_number(pt[1]):
                            errors.append(f"curves.{ch}.pt{idx}")
                            break
                        if abs(float(pt[0]) - CURVE_XS[idx]) > 1e-6 or round(float(pt[1]), 4) not in self.curve_ys or float(pt[1]) < prev_y:
                            errors.append(f"curves.{ch}.val{idx}")
                            break
                        prev_y = float(pt[1])

        if "hsl" in plan:
            hsl = plan["hsl"]
            if not isinstance(hsl, dict):
                errors.append("hsl")
            else:
                for band, vals in hsl.items():
                    if band not in HSL_BANDS or not isinstance(vals, dict):
                        errors.append(f"hsl.{band}")
                        continue
                    for k, v in vals.items():
                        if k not in {"hue", "sat", "lum"} or not is_real_number(v):
                            errors.append(f"hsl.{band}.{k}")
                            continue
                        fv = float(v)
                        if k == "hue" and not (-60 <= fv <= 60):
                            errors.append(f"hsl.{band}.hue")
                        elif k in {"sat", "lum"} and not (-100 <= fv <= 100):
                            errors.append(f"hsl.{band}.{k}")

        if "grading" in plan:
            grading = plan["grading"]
            if not isinstance(grading, dict):
                errors.append("grading")
            else:
                for band, value in grading.items():
                    if band not in GRADE_BANDS or not isinstance(value, dict):
                        errors.append(f"grading.{band}")
                        continue
                    for k, v in value.items():
                        if k not in {"hue", "sat", "lum"} or not is_real_number(v):
                            errors.append(f"grading.{band}.{k}")
                            continue
                        fv = float(v)
                        if k == "hue" and not (0 <= fv <= 360):
                            errors.append(f"grading.{band}.hue")
                        elif k == "sat" and not (0 <= fv <= 100):
                            errors.append(f"grading.{band}.sat")
                        elif k == "lum" and not (-100 <= fv <= 100):
                            errors.append(f"grading.{band}.lum")
        return errors


def purple_penalty(plan: dict[str, Any], metrics: dict[str, Any]) -> float:
    adj = plan.get("adjustments") or {}
    exp = float(adj.get("exposure", 0.0))
    hi = float(adj.get("highlights", 0.0))
    if exp > -0.10 and hi > -25.0:
        return 0.0
    penalty = 0.0
    tint = float(adj.get("tint", 0.0))
    if tint < -3.0:
        penalty += 12.0 + 2.5 * (abs(tint) - 3.0)
    for band in (plan.get("grading") or {}).values():
        if isinstance(band, dict) and float(band.get("sat", 0.0)) >= 5.0 and int(round(float(band.get("hue", 0.0)))) % 360 in PURPLE_HUES:
            penalty += 25.0
    if "shadowMeanA" in metrics and float(metrics["shadowMeanA"]) > 0.015:
        penalty += (float(metrics["shadowMeanA"]) - 0.015) * 400.0
    return penalty


def plan_distance(a: dict[str, Any], b: dict[str, Any]) -> float:
    aa, bb = a.get("adjustments") or {}, b.get("adjustments") or {}
    keys = set(aa) | set(bb)
    scale_map = {"exposure": 1.0, "sharpen": 0.5, "sharpenRadius": 0.8, "sharpenDetail": 0.4,
                 "grainSize": 0.4, "halationRadius": 0.4, "vignetteStart": 0.4}
    dist = sum(abs(float(aa.get(k, 0.0)) - float(bb.get(k, 0.0))) / scale_map.get(k, 50.0) for k in keys)
    dist += 0.6 * abs(len(a.get("masks") or []) - len(b.get("masks") or []))
    for k in ("curves", "hsl", "grading"):
        if bool(a.get(k)) != bool(b.get(k)):
            dist += 0.35
    return dist


def _extract_luma_y0(plan: Any) -> float:
    if not isinstance(plan, dict):
        return 0.0
    curves = plan.get("curves")
    if not isinstance(curves, dict):
        return 0.0
    lu = curves.get("luma")
    if isinstance(lu, list) and lu and isinstance(lu[0], list) and len(lu[0]) >= 2 and is_real_number(lu[0][1]):
        return float(lu[0][1])
    return 0.0


def _num_adj(adj: Any, key: str) -> float:
    if not isinstance(adj, dict):
        return 0.0
    val = adj.get(key, 0.0)
    return float(val) if is_real_number(val) else 0.0


def _has_purple_hl_grading(plan: Any) -> bool:
    if not isinstance(plan, dict):
        return False
    grading = plan.get("grading")
    if not isinstance(grading, dict):
        return False
    hl = grading.get("highlights")
    if not isinstance(hl, dict):
        return False
    hue = hl.get("hue")
    sat = hl.get("sat")
    return is_real_number(hue) and is_real_number(sat) and 240.0 <= float(hue) <= 335.0 and float(sat) >= 5.0


def _is_purple_failure(plan: Any, is_over_bucket: bool = False) -> bool:
    """Return True if candidate exhibits Phos purple-highlight grading or negative-tint magenta failure."""
    if _has_purple_hl_grading(plan):
        return True
    adj = plan.get("adjustments") if isinstance(plan, dict) else None
    exp = _num_adj(adj, "exposure")
    hi = _num_adj(adj, "highlights")
    tint = _num_adj(adj, "tint")
    if tint <= -6.0:
        return True
    return (exp <= -0.10 or hi <= -25.0 or is_over_bucket) and tint <= -4.0


def _clean_chosen_tint_ok(plan: Any, is_overexposed_row: bool) -> bool:
    """Ensure chosen never carries negative-tint purple cast (Phos tint < 0 = magenta/purple) or extreme green cast."""
    adj = plan.get("adjustments") if isinstance(plan, dict) else None
    tint = _num_adj(adj, "tint")
    if not (-3.0 <= tint <= 6.0):
        return False
    exp = _num_adj(adj, "exposure")
    hi = _num_adj(adj, "highlights")
    if is_overexposed_row or exp <= -0.10 or hi <= -25.0:
        return tint >= -2.0
    return True


def perceptual_penalty_v4(
    plan: dict[str, Any],
    reference: dict[str, Any],
    image_stats: dict[str, float] | None,
    row_id: str = "",
) -> float:
    """Stage-4 perceptual penalty countering low-contrast/black-lift/warm-drift, overexposure direction, and underexposure/cool-cast overshoot."""
    adj = plan.get("adjustments") if isinstance(plan.get("adjustments"), dict) else {}
    ref_adj = reference.get("adjustments") if isinstance(reference.get("adjustments"), dict) else {}
    penalty = 0.0

    # 1. Anti-flat & anti-black-lift
    cand_con = _num_adj(adj, "contrast")
    ref_con = _num_adj(ref_adj, "contrast")
    if ref_con >= -2.0 and cand_con < -4.0:
        penalty += min(3.0, 0.18 * (max(0.0, ref_con) - cand_con))
    if cand_con > 18.0:
        penalty += (cand_con - 18.0) * 0.15

    cand_y0 = _extract_luma_y0(plan)
    if cand_y0 > 0.03:
        penalty += min(3.5, (cand_y0 - 0.02) * 60.0)

    cand_hi = _num_adj(adj, "highlights")
    cand_sh = _num_adj(adj, "shadows")
    ref_hi = _num_adj(ref_adj, "highlights")
    ref_sh = _num_adj(ref_adj, "shadows")
    cand_flat_combo = (cand_hi <= -10.0 and cand_sh >= 10.0 and cand_con <= -6.0)
    ref_flat_combo = (ref_hi <= -10.0 and ref_sh >= 10.0 and ref_con <= -6.0)
    if cand_flat_combo and not ref_flat_combo:
        penalty += 1.5

    # 2. Anti-warm-drift, anti-purple negative-tint (Phos tint < 0 = magenta/purple), anti-green overshoot
    cand_temp = _num_adj(adj, "temperature")
    ref_temp = _num_adj(ref_adj, "temperature")
    cand_tint = _num_adj(adj, "tint")
    ref_tint = _num_adj(ref_adj, "tint")
    if cand_temp - ref_temp > 4.0 and cand_temp > 2.0:
        penalty += min(2.5, 0.18 * (cand_temp - max(ref_temp, 0.0)))
    if cand_tint > 6.0 and cand_tint - ref_tint > 4.0:
        penalty += min(2.2, 0.18 * (cand_tint - max(ref_tint, 4.0)))
    if ref_hi <= 0.0 and cand_hi > 10.0:
        penalty += min(2.2, 0.10 * cand_hi)

    has_stats = image_stats is not None
    p50 = float(image_stats.get("p50", 0.5)) if image_stats is not None else 0.5
    hi_clip = float(image_stats.get("hi_clip", 0.0)) if image_stats is not None else 0.0
    wb_rg = float(image_stats.get("wb_rg", 1.0)) if image_stats is not None else 1.0
    wb_bg = float(image_stats.get("wb_bg", 1.0)) if image_stats is not None else 1.0

    # 3. Overexposure-direction, highlight-pull anti-purple & non-overexposed underexposure guards
    ref_exp = _num_adj(ref_adj, "exposure")
    cand_exp = _num_adj(adj, "exposure")
    is_p1_id = ("-P1" in row_id or "-P1.5" in row_id or "_P1" in row_id)
    is_overexposed = is_p1_id or ref_exp <= -0.20 or (has_stats and (p50 >= 0.62 or hi_clip >= 6.0))
    is_pulling_highlights = is_overexposed or cand_exp <= -0.10 or cand_hi <= -25.0

    if cand_temp < -10.0 and wb_rg <= 1.15:
        penalty += (abs(cand_temp) - 10.0) * 0.12
    if cand_tint < -3.0 and not (wb_rg > 1.12 and wb_bg > 1.12):
        penalty += min(5.0, (abs(cand_tint) - 2.0) * 0.55)
    if is_pulling_highlights and cand_tint < -2.0:
        penalty += min(5.5, (abs(cand_tint) - 1.5) * 0.65)
    if _has_purple_hl_grading(plan):
        penalty += 14.0 if is_pulling_highlights else 6.0
    if (p50 >= 0.65 or hi_clip >= 8.0 or ref_exp <= -0.25 or is_p1_id) and cand_exp > 0.05:
        penalty += 6.0 + 4.0 * cand_exp
    if ref_exp <= -0.35 and cand_exp > -0.05:
        penalty += 2.5
    if not is_overexposed:
        if cand_exp < -0.05:
            penalty += (abs(cand_exp) - 0.05) * 4.5
        if has_stats and p50 < 0.35 and cand_exp <= 0.05:
            penalty += 2.5

    return penalty


def score(
    plan: dict[str, Any],
    metrics: dict[str, Any],
    reference: dict[str, Any],
    initial: float | None,
    image_stats: dict[str, float] | None = None,
    perceptual_v4: bool = False,
    row_id: str = "",
) -> tuple[float, str, bool]:
    """Return (score, mode, is_regression)."""
    purp = purple_penalty(plan, metrics)
    perc = perceptual_penalty_v4(plan, reference, image_stats, row_id=row_id) if perceptual_v4 else 0.0
    if "renderedDeltaE" in metrics:
        de = float(metrics.get("renderedDeltaE", 99.0))
        ssim = float(metrics.get("renderedSSIM", 0.0))
        init_eff = float(metrics["initialDeltaE"]) if "initialDeltaE" in metrics else initial
        regression = (init_eff is not None and de >= init_eff)
        val = -de + 2.5 * ssim - purp - perc
        if regression:
            val -= 200.0
        return val, "real-metrics", regression

    val = -5.0 * plan_distance(plan, reference)
    exp = float((plan.get("adjustments") or {}).get("exposure", 0.0))
    if initial is not None and initial > 8.0 and abs(exp) < 0.1:
        val -= 1.5
    if initial is not None and initial < 3.0 and abs(exp) > 0.8:
        val -= 1.0
    return val - purp - perc, "proxy", False


def to_legal_json_str(plan: dict[str, Any], valid_schema: bool) -> str:
    if valid_schema:
        return serialize_target(plan)
    return json.dumps(plan, ensure_ascii=False, separators=(",", ":"), allow_nan=False)


def resolve_image_path(image_val: str | None, image_root: Path | None) -> Path | None:
    if not image_val:
        return None
    p = Path(image_val)
    if p.is_file():
        return p
    if image_root is not None and (image_root / p).is_file():
        return image_root / p
    return None


def make_pair(
    record: dict[str, Any],
    validator: SchemaValidator,
    llg_checker: Any | None = None,
    image_stats: dict[str, float] | None = None,
    perceptual_v4: bool = False,
    append_stats_path: Path | None = None,
    valid_rejected_only: bool = False,
    strict_clean_chosen: bool = False,
    balanced_negative_origins: bool = False,
    balance_state: dict[str, int] | None = None,
) -> tuple[dict[str, Any] | None, dict[str, Any]]:
    try:
        reference = parse_response(record.get("reference") or "{}")
    except Exception:
        reference = {}
    candidates = record.get("candidates") or []
    scored: list[dict[str, Any]] = []
    for index, item in enumerate(candidates):
        raw_text = str(item.get("response") or "")
        origin = str(item.get("origin") or "model")
        try:
            plan = parse_response(raw_text)
        except Exception as exc:
            # 不可解析成合法 JSON 的候选不能作为 chosen 或 JSON rejected，仅做计数记录
            continue
        errors = validator.validate(plan)
        if not errors and llg_checker is not None:
            canon = serialize_target(plan)
            if not llg_checker(canon, record.get("task", "edit")):
                errors.append("llguidance")
        metrics = item.get("metrics") or {}
        if errors:
            s = -1000.0 - 10.0 * len(errors)
            mode = "real-metrics" if "renderedDeltaE" in metrics else "proxy"
            scored.append({
                "score": s,
                "label": f"candidate-{index}:invalid({','.join(errors)})",
                "plan": plan,
                "mode": mode,
                "valid": False,
                "regression": True,
                "metrics": metrics,
                "origin": origin,
            })
            continue
        s, mode, regression = score(
            plan,
            metrics,
            reference,
            record.get("initialDeltaE"),
            image_stats=image_stats,
            perceptual_v4=perceptual_v4,
            row_id=str(record.get("id") or ""),
        )
        scored.append({
            "score": s,
            "label": f"candidate-{index}:{mode}" + (":regression" if regression else ""),
            "plan": plan,
            "mode": mode,
            "valid": True,
            "regression": regression,
            "metrics": metrics,
            "origin": origin,
        })

    if len(scored) < 2:
        return None, {"id": record.get("id"), "reason": "fewer_than_two_json_candidates"}

    scored.sort(key=lambda x: x["score"], reverse=True)
    row_id = str(record.get("id") or "")
    ref_exp = _num_adj(reference.get("adjustments"), "exposure")
    is_overexposed_row = (
        "-P1" in row_id
        or "-P1.5" in row_id
        or "_P1" in row_id
        or ref_exp <= -0.35
    )
    if strict_clean_chosen:
        positives = [
            c
            for c in scored
            if c["valid"]
            and not c["regression"]
            and _extract_luma_y0(c["plan"]) <= 0.03
            and not _has_purple_hl_grading(c["plan"])
            and _num_adj(c["plan"].get("adjustments"), "contrast") >= -4.0
            and _clean_chosen_tint_ok(c["plan"], is_overexposed_row)
            and ((not is_overexposed_row) or _num_adj(c["plan"].get("adjustments"), "exposure") <= -0.15)
        ]
    else:
        positives = [c for c in scored if c["valid"] and not c["regression"]]
    if not positives:
        return None, {"id": record.get("id"), "reason": "no_valid_nonregressive_chosen"}

    chosen = positives[0]
    if valid_rejected_only:
        valid_rejs = [
            c
            for c in scored
            if c["valid"] and c is not chosen and c["origin"] != "sanitized_ref"
        ]
        if not valid_rejs:
            return None, {"id": record.get("id"), "reason": "no_valid_model_rejected"}
        if balanced_negative_origins:
            if balance_state is None:
                balance_state = {"d4": 0, "ov3": 0, "neg": 0}
            balance_state.setdefault("neg", 0)
            by_ori: dict[str, dict[str, Any]] = {}
            for c in valid_rejs:
                # valid_rejs is sorted descending by score, so last occurrence per origin is lowest-scoring
                by_ori[c["origin"]] = c
            is_over_bucket = ("-P1" in row_id or "-P1.5" in row_id or "_P1" in row_id)
            is_ppr = (str(record.get("dpoBucket") or "") == "ppr10k" or row_id.startswith("ppr10k-"))
            s4d_rej = by_ori.get("sft_v4d")
            purple_dpo4b = [
                c for c in valid_rejs
                if c["origin"] == "dpo_v4b"
                and _is_purple_failure(c["plan"], is_over_bucket)
                and (chosen["score"] - c["score"]) >= 1.0
            ]
            purple_dpo4b_neg = [
                c for c in purple_dpo4b
                if _num_adj(c["plan"].get("adjustments"), "tint") <= 0.0
            ]
            neg_s4b = [
                c for c in valid_rejs
                if c["origin"] == "sft_v4b"
                and _num_adj(c["plan"].get("adjustments"), "tint") <= -2.0
                and (chosen["score"] - c["score"]) >= 1.0
            ]
            purple_sft4b = [
                c for c in valid_rejs
                if c["origin"] == "sft_v4b"
                and _is_purple_failure(c["plan"], is_over_bucket)
                and (chosen["score"] - c["score"]) >= 1.0
            ]
            if purple_dpo4b:
                rejected = purple_dpo4b_neg[-1] if purple_dpo4b_neg else purple_dpo4b[-1]
            elif s4d_rej is not None and (chosen["score"] - s4d_rej["score"]) >= 1.0 and (is_ppr or (balance_state["neg"] % 2 == 0)):
                rejected = s4d_rej
                balance_state["neg"] += 1
            elif "dpo_v4" in by_ori and (chosen["score"] - by_ori["dpo_v4"]["score"]) >= 1.0:
                mod = balance_state["d4"] % 2
                balance_state["d4"] += 1
                if mod == 0:
                    rejected = by_ori["dpo_v4"]
                elif s4d_rej is not None and (chosen["score"] - s4d_rej["score"]) >= 1.0:
                    rejected = s4d_rej
                elif "dpo_v3" in by_ori and (chosen["score"] - by_ori["dpo_v3"]["score"]) >= 1.0:
                    rejected = by_ori["dpo_v3"]
                else:
                    rejected = valid_rejs[-1]
            elif is_over_bucket and neg_s4b:
                rejected = neg_s4b[-1]
            elif s4d_rej is not None and (chosen["score"] - s4d_rej["score"]) >= 1.0:
                rejected = s4d_rej
            elif purple_sft4b:
                rejected = purple_sft4b[-1]
            else:
                rejected = valid_rejs[-1]
        else:
            rejected = valid_rejs[-1]
    else:
        rejected = scored[-1]
        if rejected is chosen:
            return None, {"id": record.get("id"), "reason": "single_distinct_candidate"}

    chosen_str = to_legal_json_str(chosen["plan"], True)
    rejected_str = to_legal_json_str(rejected["plan"], rejected["valid"])
    if chosen_str == rejected_str:
        return None, {"id": record.get("id"), "reason": "identical_chosen_and_rejected"}

    # 强制确认输出 chosen 和 rejected 均为合法 JSON 字符串
    json.loads(chosen_str)
    json.loads(rejected_str)

    gap = chosen["score"] - rejected["score"]
    if rejected["valid"] and not rejected["regression"] and gap < 0.35:
        return None, {"id": record.get("id"), "reason": "score_gap_too_small", "gap": round(gap, 4)}

    prompt_text = record.get("prompt", "")
    if append_stats_path is not None and record.get("task", "edit") == "edit":
        prompt_text = append_image_stats(prompt_text, append_stats_path)

    pair = {
        "id": record.get("id"),
        "groupId": record.get("groupId"),
        "image": record.get("image"),
        "prompt": prompt_text,
        "chosen": chosen_str,
        "rejected": rejected_str,
        "chosenScore": round(chosen["score"], 5),
        "rejectedScore": round(rejected["score"], 5),
        "scoreMode": chosen["mode"],
        "chosenOrigin": chosen["origin"],
        "rejectedOrigin": rejected["origin"],
        "chosenMetrics": chosen["metrics"],
        "rejectedMetrics": rejected["metrics"],
    }
    return pair, {
        "id": record.get("id"),
        "chosen": chosen["label"],
        "rejected": rejected["label"],
        "gap": round(gap, 4),
    }


def maybe_render_candidates(args: argparse.Namespace) -> Path:
    if args.render_worker is None and not args.render_cmd:
        return args.candidates
    tmp_dir = Path(tempfile.mkdtemp(prefix="phos_dpo_render_"))
    scored_path = tmp_dir / "candidates_scored.jsonl"
    if args.render_worker is not None:
        cmd = [
            str(args.render_worker),
            "--score-candidates", str(args.candidates),
            "--out", str(scored_path),
            "--max-edge", str(args.max_edge),
        ]
        if args.image_root is not None:
            cmd.extend(["--image-root", str(args.image_root)])
        subprocess.run(cmd, check=True)
    else:
        formatted = args.render_cmd.format(input=str(args.candidates), output=str(scored_path))
        subprocess.run(formatted, shell=True, check=True)
    return scored_path


def group_split(pairs: list[dict[str, Any]], seed: int) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    groups = sorted({str(x.get("groupId") or x.get("id")) for x in pairs})
    rng = random.Random(seed)
    rng.shuffle(groups)
    if len(groups) <= 1:
        cut = max(1, int(len(pairs) * 0.9)) if len(pairs) > 1 else len(pairs)
        return pairs[:cut], pairs[cut:]
    val_n = max(1, int(round(len(groups) * 0.1)))
    val_groups = set(groups[:val_n])
    tr = [p for p in pairs if str(p.get("groupId") or p.get("id")) not in val_groups]
    va = [p for p in pairs if str(p.get("groupId") or p.get("id")) in val_groups]
    rng.shuffle(tr)
    rng.shuffle(va)
    return tr, va


def build_llg_checker(model_dir: Path | None, schema_path: Path | None):
    if not model_dir or not schema_path or not schema_path.is_file():
        return None
    try:
        from llguidance import LLMatcher
        from transformers import AutoTokenizer
        from photo_ai_protocol import build_logits_processor
    except ImportError:
        return None
    tokenizer = AutoTokenizer.from_pretrained(str(model_dir), local_files_only=True)
    edit_proc = build_logits_processor(tokenizer, json.loads(schema_path.read_text(encoding="utf-8")))

    def check(text: str, task: str = "edit") -> bool:
        if task != "edit":
            return True
        ids = tokenizer.encode(text, add_special_tokens=False)
        return LLMatcher(edit_proc.llg_tokenizer, edit_proc.grammar).validate_tokens(ids) == len(ids)

    return check


def summarize_pair_biases(
    pairs: list[dict[str, Any]],
    stats_by_id: dict[str, dict[str, float] | None],
) -> dict[str, Any]:
    if not pairs:
        return {}

    def side_stats(key: str) -> dict[str, float]:
        cons, temps, tints, y0s, over_exps = [], [], [], [], []
        for p in pairs:
            obj = json.loads(p[key])
            adj = obj.get("adjustments") if isinstance(obj.get("adjustments"), dict) else {}
            cons.append(_num_adj(adj, "contrast"))
            temps.append(_num_adj(adj, "temperature"))
            tints.append(_num_adj(adj, "tint"))
            y0s.append(_extract_luma_y0(obj))
            st = stats_by_id.get(str(p.get("id")))
            rid = str(p.get("id") or "")
            is_over = (
                "-P1" in rid
                or "-P1.5" in rid
                or "_P1" in rid
                or (st is not None and (st.get("p50", 0.0) >= 0.65 or st.get("hi_clip", 0.0) >= 8.0))
            )
            if is_over:
                over_exps.append(_num_adj(adj, "exposure"))
        n = float(len(pairs))
        out = {
            "meanContrast": round(sum(cons) / n, 3),
            "meanTemp": round(sum(temps) / n, 3),
            "meanTint": round(sum(tints) / n, 3),
            "meanLumaY0": round(sum(y0s) / n, 4),
            "overexposedCount": len(over_exps),
        }
        if over_exps:
            out["overexposedMeanExp"] = round(sum(over_exps) / float(len(over_exps)), 3)
        return out

    return {"chosen": side_stats("chosen"), "rejected": side_stats("rejected")}


def main() -> None:
    ap = argparse.ArgumentParser(description="Build Phos DPO training pairs with optional headless Engine.render scoring")
    ap.add_argument("--candidates", type=Path, required=True)
    ap.add_argument("--out-dir", type=Path, required=True)
    ap.add_argument("--image-root", type=Path, default=None)
    ap.add_argument("--edit-schema", type=Path, default=DEFAULT_EDIT_SCHEMA)
    ap.add_argument("--render-worker", type=Path, default=None, help="Path to phos-colormatch-worker binary")
    ap.add_argument("--render-cmd", type=str, default="", help="Optional shell command template using {input} and {output}")
    ap.add_argument("--max-edge", type=int, default=512)
    ap.add_argument("--verify-llguidance", action="store_true")
    ap.add_argument("--perceptual-v4", action="store_true", help="Enable Stage-4 anti-flat/anti-warm/overexposure guard scoring")
    ap.add_argument("--append-image-stats", action="store_true", help="Append deterministic [ImageStats] telemetry to DPO prompt")
    ap.add_argument("--valid-rejected-only", action="store_true", help="Only pick valid non-sanitized_ref candidates as rejected")
    ap.add_argument("--strict-clean-chosen", action="store_true", help="Require clean y0/purple/contrast/exposure invariants on chosen")
    ap.add_argument("--balanced-negative-origins", action="store_true", help="Balance rejected origins between cold/dark dpo_v4 and warm/soft sft_v4b/dpo_v3 negatives")
    ap.add_argument("--model-dir", type=Path, default=Path.home() / "Library/Application Support/Phos/MLX/model")
    ap.add_argument("--max-rows", type=int, default=-1)
    ap.add_argument("--seed", type=int, default=20261130)
    args = ap.parse_args()

    scored_input = maybe_render_candidates(args)
    rows = load(scored_input)
    if args.max_rows > 0:
        rows = rows[:args.max_rows]

    validator = SchemaValidator(args.edit_schema if args.edit_schema.is_file() else None)
    llg_checker = build_llg_checker(args.model_dir, args.edit_schema) if args.verify_llguidance else None

    pairs, reports = [], []
    stats_by_id: dict[str, dict[str, float] | None] = {}
    drop_reasons: collections.Counter[str] = collections.Counter()
    balance_state: dict[str, int] = {"d4": 0, "ov3": 0, "neg": 0}
    for row in rows:
        img_p = resolve_image_path(row.get("image"), args.image_root)
        img_stats = compute_image_stats(img_p) if (img_p is not None and (args.perceptual_v4 or args.append_image_stats)) else None
        if args.append_image_stats and row.get("task", "edit") == "edit" and img_p is None:
            raise FileNotFoundError(f"Cannot compute [ImageStats], image not found: {row.get('image')} (image_root={args.image_root})")
        stats_by_id[str(row.get("id"))] = img_stats
        pair, report = make_pair(
            row,
            validator,
            llg_checker=llg_checker,
            image_stats=img_stats,
            perceptual_v4=args.perceptual_v4,
            append_stats_path=img_p if args.append_image_stats else None,
            valid_rejected_only=args.valid_rejected_only,
            strict_clean_chosen=args.strict_clean_chosen,
            balanced_negative_origins=args.balanced_negative_origins,
            balance_state=balance_state,
        )
        if pair is not None:
            pairs.append(pair)
        else:
            drop_reasons[report.get("reason", "dropped")] += 1
        reports.append(report)

    train_pairs, val_pairs = group_split(pairs, args.seed)
    tr_g = {p.get("groupId") for p in train_pairs if p.get("groupId")}
    va_g = {p.get("groupId") for p in val_pairs if p.get("groupId")}
    assert len(tr_g & va_g) == 0, "DPO train/val 存在 groupId 泄露"

    args.out_dir.mkdir(parents=True, exist_ok=True)
    for name, values in (("dpo_train.jsonl", train_pairs), ("dpo_val.jsonl", val_pairs)):
        (args.out_dir / name).write_text("".join(json.dumps(x, ensure_ascii=False) + "\n" for x in values), encoding="utf-8")

    bias_diag = summarize_pair_biases(pairs, stats_by_id)
    stats = {
        "input": len(rows),
        "paired": len(pairs),
        "train": len(train_pairs),
        "val": len(val_pairs),
        "realMetrics": sum(1 for x in pairs if x.get("scoreMode") == "real-metrics"),
        "proxyScores": sum(1 for x in pairs if x.get("scoreMode") == "proxy"),
        "groupOverlap": len(tr_g & va_g),
        "dropReasons": dict(drop_reasons),
        "llguidanceChecked": bool(llg_checker is not None),
        "perceptualV4": bool(args.perceptual_v4),
        "appendImageStats": bool(args.append_image_stats),
        "biasDiagnostics": bias_diag,
        "reports": reports,
    }
    (args.out_dir / "dpo_report.json").write_text(json.dumps(stats, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({k: stats[k] for k in ("input", "paired", "train", "val", "realMetrics", "proxyScores", "groupOverlap", "dropReasons", "biasDiagnostics")}, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
