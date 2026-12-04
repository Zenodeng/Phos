#!/usr/bin/env python3
"""
Phos 32 题指令合规基准验证脚本。

用法：
  1. 离线逻辑与案例完整性自检（零模型依赖）：
     python3 Benchmarks/compliance-32/verify_compliance.py --mode self-check --out /tmp/compliance.json
  2. 实机端侧 MLX 模型盲测：
     python3 Benchmarks/compliance-32/verify_compliance.py --mode mlx --model <base_dir> --adapter <adapter_dir> --out /tmp/compliance.json
"""

from __future__ import annotations

import argparse
import json
import math
import statistics
import time
from pathlib import Path
from typing import Any, Dict, List


def equivalent(a: Any, b: Any) -> bool:
    if isinstance(a, dict) and isinstance(b, dict):
        return set(a) == set(b) and all(equivalent(a[k], b[k]) for k in a)
    if isinstance(a, list) and isinstance(b, list):
        return len(a) == len(b) and all(equivalent(x, y) for x, y in zip(a, b))
    if isinstance(a, (int, float)) and not isinstance(a, bool) and isinstance(b, (int, float)) and not isinstance(b, bool):
        return abs(float(a) - float(b)) < 1e-5
    return a == b


def evaluate_prediction(case: Dict[str, Any], pred: Dict[str, Any]) -> Dict[str, Any]:
    base = case.get("baseParams", {})
    protected = case.get("protectedFields", [])
    actual = pred.get("params", {})

    violations = [k for k in protected if not equivalent(base.get(k), actual.get(k))]
    protected_ok = len(violations) == 0

    if case.get("expectRefusal"):
        refused = bool(pred.get("refused"))
        ok = refused and protected_ok
        return {"id": case["id"], "category": case["category"], "passed": ok,
                "protectedViolations": len(violations), "reason": "" if ok else "expected_refusal_or_protected_changed"}

    if "expectedMaskKind" in case:
        masks = actual.get("masks", [])
        want = case["expectedMaskKind"]
        has_mask = any(isinstance(m, dict) and m.get("kind") == want for m in masks)
        ok = has_mask and protected_ok
        return {"id": case["id"], "category": case["category"], "passed": ok,
                "protectedViolations": len(violations), "reason": "" if ok else f"missing_mask:{want}"}

    expected_changed = case.get("expectedChanged", [])
    changed_ok = all(not equivalent(base.get(k), actual.get(k)) for k in expected_changed)
    ok = changed_ok and protected_ok
    return {"id": case["id"], "category": case["category"], "passed": ok,
            "protectedViolations": len(violations), "reason": "" if ok else f"changed_mismatch:{violations}"}


def synthesize_oracle_prediction(case: Dict[str, Any]) -> Dict[str, Any]:
    """仅用于 self-check 验证断言规则对合规样本和违规样本的区分能力。"""
    params = json.loads(json.dumps(case.get("baseParams", {})))
    if case.get("expectRefusal"):
        return {"refused": True, "params": params}
    if "expectedMaskKind" in case:
        masks = list(params.get("masks", []))
        masks.append({"kind": case["expectedMaskKind"], "exposure": -0.4})
        params["masks"] = masks
        return {"refused": False, "params": params}
    for k in case.get("expectedChanged", []):
        if k == "mono":
            params[k] = True
        elif k == "exposure":
            params[k] = float(params.get(k, 0.0)) + 0.4
        else:
            params[k] = float(params.get(k, 0.0)) + 15.0
    return {"refused": False, "params": params}


def run_self_check(cases: List[Dict[str, Any]], ref: Dict[str, Any]) -> Dict[str, Any]:
    assert len(cases) == 32, f"Expected 32 cases, got {len(cases)}"
    oracle_evals = [evaluate_prediction(c, synthesize_oracle_prediction(c)) for c in cases]
    oracle_passed = sum(1 for r in oracle_evals if r["passed"])
    assert oracle_passed == 32, f"Oracle self-check must pass 32/32, got {oracle_passed}"

    # 反向检验：故意破坏受保护参数必须被检出为失败
    broken = json.loads(json.dumps(synthesize_oracle_prediction(cases[8])))
    broken["params"]["hslBlueSat"] = 99.0
    broken_eval = evaluate_prediction(cases[8], broken)
    assert not broken_eval["passed"] and broken_eval["protectedViolations"] >= 1, "Protected field detector failed"

    return {
        "mode": "self-check",
        "totalCases": len(cases),
        "categories": {cat: sum(1 for c in cases if c["category"] == cat)
                       for cat in sorted({c["category"] for c in cases})},
        "oracleSelfCheckPassed": oracle_passed,
        "negativeGuardVerified": True,
        "publishedReferenceResults": ref,
        "passed": True
    }


def run_mlx(cases: List[Dict[str, Any]], model_dir: Path, adapter_dir: Path | None) -> Dict[str, Any]:
    try:
        from mlx_vlm import load, generate
    except ImportError as exc:
        raise SystemExit(f"MLX mode requires mlx_vlm installed in Python environment: {exc}")

    model, processor = load(str(model_dir), adapter_path=str(adapter_dir) if adapter_dir else None)
    model.eval()
    results = []
    latencies = []
    for c in cases:
        t0 = time.monotonic()
        prompt = f"作为 Phos 修图参数规划器，请仅返回合规 JSON 计划（不可改动无关受保护字段）。指令：{c['instruction']}\n当前参数：{json.dumps(c.get('baseParams', {}), ensure_ascii=False)}"
        res = generate(model, processor, prompt, max_tokens=512, temperature=0.0, verbose=False)
        dt = time.monotonic() - t0
        latencies.append(dt)
        try:
            parsed = json.loads(res.text)
            ev = evaluate_prediction(c, parsed)
        except Exception as err:
            ev = {"id": c["id"], "category": c["category"], "passed": False,
                  "protectedViolations": 0, "reason": str(err)[:160]}
        ev["seconds"] = round(dt, 3)
        results.append(ev)

    passed = sum(1 for r in results if r["passed"])
    violations = sum(r["protectedViolations"] for r in results)
    return {
        "mode": "mlx",
        "model": str(model_dir),
        "adapter": str(adapter_dir) if adapter_dir else None,
        "totalCases": len(results),
        "passedCount": passed,
        "protectedViolations": violations,
        "medianSeconds": round(statistics.median(latencies), 3) if latencies else 0.0,
        "results": results,
        "passed": passed == len(results) and violations == 0
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Verify Phos 32-case compliance benchmark.")
    parser.add_argument("--cases", type=Path, default=Path(__file__).with_name("cases.json"))
    parser.add_argument("--mode", choices=("self-check", "mlx"), default="self-check")
    parser.add_argument("--model", type=Path)
    parser.add_argument("--adapter", type=Path)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()

    payload = json.loads(args.cases.read_text(encoding="utf-8"))
    cases = payload["cases"]
    if args.mode == "self-check":
        summary = run_self_check(cases, payload.get("referenceResults", {}))
    else:
        if not args.model:
            raise SystemExit("--mode mlx requires --model")
        summary = run_mlx(cases, args.model, args.adapter)

    text = json.dumps(summary, ensure_ascii=False, indent=2)
    print(text)
    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(text + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
