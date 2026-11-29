#!/usr/bin/env python3
"""多线程调用 build/phos-colormatch-worker 对 MIT-Adobe FiveK 配对执行审美参数反解（支持断点续跑）。

功能：
1. 读取 FiveK `part1` / `part2` 目录中的 `manifest.json`，改写为本地绝对路径并生成多样化审美指令
   （normal 使用商业通透/高级影调审美指令；underexposed / overexposed 使用对应的曝光救片审美指令）。
2. 支持 `--limit 20` 试跑（统计通过率、单对耗时、平均 SSIM 与平均 OKLab ΔE）。
3. 支持 `--workers 4` 按分片并发调度 `build/phos-colormatch-worker`，每个分片独立输出至
   `shards/shard_XX/solved_pairs.jsonl`（重跑时自动跳过已存在 `_DONE` 标记的分片）。
4. 全部完成后按原序合并写入 `solved_all.jsonl`、`solved_passed.jsonl` 与 `colormatch_summary.json`。
"""
from __future__ import annotations

import argparse
import collections
import concurrent.futures
import json
import random
import statistics
import subprocess
import time
from pathlib import Path
from typing import Any


SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
DEFAULT_WORKER = REPO_ROOT / "build/phos-colormatch-worker"
DEFAULT_FIVEK_ROOT = Path("/Users/yangxiaoying/Desktop/Phos资料/datasets/MIT-Adobe-FiveK/extracted")
DEFAULT_OUT = Path("/Users/yangxiaoying/Desktop/Phos资料/datasets/MIT-Adobe-FiveK/colormatch_solved")

NORMAL_INSTRUCTIONS = [
    "优化整体明暗层次与色彩平衡，呈现自然通透的商业成片质感；保留真实肤色与质感，不要新增蒙版。",
    "按照专业后期审美重新调节影调曲线、白平衡与色彩分级，让画面更有立体通透感，不新增蒙版。",
    "Enhance tone, dynamic range, and color balance for a clean, natural professional finish without adding masks.",
    "整体调校光影反差与色彩倾向，高光柔和、暗部通透耐看，避免过度饱和，保持原有构图与零蒙版。",
]

UNDEREXPOSED_INSTRUCTIONS = [
    "画面明显偏暗欠曝，请自然提亮整体曝光与阴影细节，保留高光过渡与色彩质感，不要新增蒙版。",
    "照片整体欠曝发闷，请恢复暗部通透度与中间调层次，呈现干净自然的高级影调，不加蒙版。",
    "The photo is underexposed; lift exposure and shadows cleanly with balanced contrast and natural color, no masks.",
]

OVEREXPOSED_INSTRUCTIONS = [
    "画面整体过曝发白，请适当压低曝光并回收高光细节，还原立体影调与真实色彩，不要新增蒙版。",
    "照片亮部过曝平淡，请柔和压缩高光与白色阶并恢复层次感，保持自然色调，不新增蒙版。",
    "The image is overexposed; recover highlight detail, rebalance exposure cleanly, and restore depth without masks.",
]


def pick_instruction(kind: str, rng: random.Random) -> str:
    if kind == "underexposed":
        return rng.choice(UNDEREXPOSED_INSTRUCTIONS)
    if kind == "overexposed":
        return rng.choice(OVEREXPOSED_INSTRUCTIONS)
    return rng.choice(NORMAL_INSTRUCTIONS)


def collect_specs(roots: list[Path], limit: int) -> list[dict[str, Any]]:
    rng = random.Random(20261129)
    specs: list[dict[str, Any]] = []
    for root in roots:
        mf = root / "manifest.json"
        if not mf.is_file():
            continue
        data = json.loads(mf.read_text(encoding="utf-8"))
        for r in data.get("pairs", []):
            src = (root / r["source"]).resolve()
            tgt = (root / r["target"]).resolve()
            if not (src.is_file() and tgt.is_file()):
                continue
            kind = r.get("kind", "normal")
            specs.append({
                "id": r["id"],
                "source": str(src),
                "target": str(tgt),
                "groupId": r["groupId"],
                "styleLabel": f"fivek-expertC-{kind}",
                "instruction": pick_instruction(kind, rng),
                "protectSkinTones": True,
                "_kind": kind,
            })
    if limit > 0:
        specs = specs[:limit]
    return specs


def run_shard(task: tuple[int, list[dict[str, Any]], Path, Path, int, float, float]) -> dict[str, Any]:
    shard_idx, rows, shard_dir, worker_bin, max_edge, min_ssim, max_de = task
    shard_dir.mkdir(parents=True, exist_ok=True)
    done_flag = shard_dir / "_DONE"
    solved_path = shard_dir / "solved_pairs.jsonl"
    if done_flag.is_file() and solved_path.is_file():
        return {"shard": shard_idx, "rows": len(rows), "cached": True, "seconds": 0.0}

    t0 = time.time()
    clean_rows = [{k: v for k, v in r.items() if not k.startswith("_")} for r in rows]
    in_json = shard_dir / "pairs_input.json"
    in_json.write_text(json.dumps(clean_rows, ensure_ascii=False, indent=2), encoding="utf-8")

    subprocess.run([
        str(worker_bin),
        "--pairs", str(in_json),
        "--out-dir", str(shard_dir),
        "--max-edge", str(max_edge),
        "--min-ssim", str(min_ssim),
        "--max-de", str(max_de),
    ], check=True)
    done_flag.write_text("ok\n", encoding="utf-8")
    return {"shard": shard_idx, "rows": len(rows), "cached": False, "seconds": round(time.time() - t0, 2)}


def main() -> None:
    p = argparse.ArgumentParser(description="Multi-process ColorMatch pair solver for MIT-Adobe FiveK")
    p.add_argument("--fivek-root", type=Path, default=DEFAULT_FIVEK_ROOT)
    p.add_argument("--out-dir", type=Path, default=DEFAULT_OUT)
    p.add_argument("--worker", type=Path, default=DEFAULT_WORKER)
    p.add_argument("--limit", type=int, default=0, help=">0 仅试跑前 N 对")
    p.add_argument("--workers", type=int, default=4)
    p.add_argument("--shard-size", type=int, default=120)
    p.add_argument("--max-edge", type=int, default=512)
    p.add_argument("--min-ssim", type=float, default=0.78)
    p.add_argument("--max-de", type=float, default=12.0)
    args = p.parse_args()

    worker_bin = args.worker.resolve()
    if not worker_bin.is_file():
        subprocess.run(["bash", str(SCRIPT_DIR / "build_colormatch_worker.sh")], check=True)

    root = args.fivek_root.resolve()
    sub_roots = [d for d in sorted(root.iterdir()) if d.is_dir() and (d / "manifest.json").is_file()]
    if (root / "manifest.json").is_file():
        sub_roots = [root]
    specs = collect_specs(sub_roots, args.limit)
    if not specs:
        raise SystemExit(f"未在 {root} 找到任何 FiveK 配对清单！")

    kind_map = {r["id"]: r["_kind"] for r in specs}
    out_dir = args.out_dir.resolve()
    shards_root = out_dir / "shards"
    shards_root.mkdir(parents=True, exist_ok=True)

    chunk = max(1, min(args.shard_size, len(specs)))
    tasks = []
    for idx, start in enumerate(range(0, len(specs), chunk)):
        part = specs[start:start + chunk]
        tasks.append((idx, part, shards_root / f"shard_{idx:03d}", worker_bin, args.max_edge, args.min_ssim, args.max_de))

    t0 = time.time()
    print(f"开始反解 FiveK：{len(specs)} 对，分 {len(tasks)} 片，并发 {args.workers} worker…", flush=True)
    with concurrent.futures.ProcessPoolExecutor(max_workers=args.workers) as ex:
        for res in ex.map(run_shard, tasks):
            tag = "cached" if res["cached"] else f"{res['seconds']}s"
            print(f"  [shard {res['shard']:03d}/{len(tasks)}] {res['rows']} pairs ({tag})", flush=True)

    passed_lines: list[str] = []
    all_lines: list[str] = []
    ssims: list[float] = []
    des: list[float] = []
    passed_by_kind = collections.Counter()
    total_by_kind = collections.Counter()

    for idx in range(len(tasks)):
        sp = shards_root / f"shard_{idx:03d}" / "solved_pairs.jsonl"
        if not sp.is_file():
            continue
        for ln in sp.read_text(encoding="utf-8").splitlines():
            if not ln.strip():
                continue
            item = json.loads(ln)
            item["absSource"] = item.get("sourcePath") or item.get("source")
            item["absTarget"] = item.get("targetPath") or item.get("target")
            item["absImage"] = str((shards_root / f"shard_{idx:03d}" / item["image"]).resolve())
            k = kind_map.get(item["id"], "unknown")
            total_by_kind[k] += 1
            m = item["metrics"]
            ssims.append(float(m["renderedSSIM"]))
            des.append(float(m["renderedDeltaE"]))
            all_lines.append(json.dumps(item, ensure_ascii=False))
            if m.get("passedGate"):
                passed_by_kind[k] += 1
                passed_lines.append(json.dumps(item, ensure_ascii=False))

    (out_dir / "solved_all.jsonl").write_text("\n".join(all_lines) + ("\n" if all_lines else ""), encoding="utf-8")
    (out_dir / "solved_passed.jsonl").write_text("\n".join(passed_lines) + ("\n" if passed_lines else ""), encoding="utf-8")

    elapsed = round(time.time() - t0, 2)
    summary = {
        "totalInputPairs": len(specs),
        "solvedOutputCount": len(all_lines),
        "passedGateCount": len(passed_lines),
        "passRate": round(len(passed_lines) / max(1, len(all_lines)), 4),
        "elapsedSeconds": elapsed,
        "pairsPerSecond": round(len(all_lines) / max(0.1, elapsed), 2),
        "minSSIMGate": args.min_ssim,
        "maxDeltaEGate": args.max_de,
        "ssimMedian": round(statistics.median(ssims), 4) if ssims else None,
        "ssimMean": round(statistics.mean(ssims), 4) if ssims else None,
        "deltaEMedian": round(statistics.median(des), 3) if des else None,
        "deltaEMean": round(statistics.mean(des), 3) if des else None,
        "totalByKind": dict(total_by_kind),
        "passedByKind": dict(passed_by_kind),
    }
    (out_dir / "colormatch_summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(summary, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
