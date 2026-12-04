#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

OUT_DIR="${1:-/tmp/phos-benchmark-out}"
mkdir -p "$OUT_DIR"

echo "==> [1/3] Color Science & OpenDRT 32-bit Benchmark"
bash Benchmarks/color-science/run_color_science_bench.sh "$OUT_DIR/color-science.json"

echo "==> [2/3] 32-Case Compliance Self-Check"
python3 Benchmarks/compliance-32/verify_compliance.py --mode self-check --out "$OUT_DIR/compliance-32.json"

echo "==> [3/3] 12-Image OKLab Delta-E & SSIM Pipeline Check"
python3 Benchmarks/aesthetic-12/eval_aesthetic_metrics.py --demo-open-12 --out "$OUT_DIR/aesthetic-12.json"

python3 - "$OUT_DIR" << 'PYEOF'
import json
import sys
from pathlib import Path

out_dir = Path(sys.argv[1])
cs = json.loads((out_dir / "color-science.json").read_text(encoding="utf-8"))
cp = json.loads((out_dir / "compliance-32.json").read_text(encoding="utf-8"))
ae = json.loads((out_dir / "aesthetic-12.json").read_text(encoding="utf-8"))

summary = {
    "colorSciencePassed": cs["allPassed"],
    "compliancePassed": cp["passed"],
    "aestheticPassed": ae["passed"],
    "allPassed": bool(cs["allPassed"] and cp["passed"] and ae["passed"]),
    "colorScience": cs,
    "compliance32": cp,
    "aesthetic12": ae,
}
(out_dir / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

rows_cs = "\n".join(
    f"<tr><td>{c['id']}</td><td>{c['title']}</td><td>{'PASS' if c['passed'] else 'FAIL'}</td><td><code>{c['detail']}</code></td></tr>"
    for c in cs["checks"]
)
html = f"""<!DOCTYPE html>
<html lang="zh-CN">
<head><meta charset="utf-8"><title>Phos Benchmark Audit Report</title>
<style>
body {{ font-family: -apple-system, sans-serif; background:#0d0e11; color:#e6e8ec; margin:32px; line-height:1.5; }}
h1, h2 {{ color:#f5c451; }}
table {{ border-collapse:collapse; width:100%; margin:16px 0 28px; }}
th, td {{ border:1px solid #2b2f38; padding:8px 12px; text-align:left; font-size:13px; }}
th {{ background:#161920; }}
code {{ color:#8be9fd; }}
.ok {{ color:#50fa7b; font-weight:700; }}
</style></head>
<body>
<h1>Phos 开源可审计基准报告</h1>
<p>总体状态：<span class="ok">{'全部通过 (ALL PASSED)' if summary['allPassed'] else '存在失败'}</span></p>
<h2>1. 32-bit 场景线性 &amp; OpenDRT 色彩科学验证 ({cs['passedCount']}/{cs['totalCount']})</h2>
<table><tr><th>ID</th><th>检测项</th><th>状态</th><th>实测详情</th></tr>{rows_cs}</table>
<h2>2. 32 题合规基准自检 ({cp['oracleSelfCheckPassed']}/{cp['totalCases']})</h2>
<p>分类计数：<code>{json.dumps(cp['categories'], ensure_ascii=False)}</code> · 受保护字段拦截校验：<code>{cp['negativeGuardVerified']}</code></p>
<h2>3. 12 图 OKLab ΔE / SSIM 评测流水线 ({ae['count']} 张)</h2>
<p>开放 12 图自检均值：OKLab ΔE = <code>{ae['meanOklabDeltaE']}</code>，SSIM = <code>{ae['meanSSIM']}</code></p>
</body></html>"""
(out_dir / "report.html").write_text(html, encoding="utf-8")
print(f"Summary written to {out_dir / 'summary.json'} and {out_dir / 'report.html'}")
PYEOF
