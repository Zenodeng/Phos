#!/usr/bin/env python3
"""多线程调用 build/phos-colormatch-worker 对 PPR10K 人像配对执行审美参数反解（支持断点续跑）。

功能：
1. 读取 PPR10K `part1` / `part2` 目录中的 `manifest.json`，改写为本地绝对路径，并根据专家标签
   区分风格指令：
   - `expertA-commercial` -> `ppr10k-expertA-commercial`（商业质感人像通透修图）
   - `expertB-natural`    -> `ppr10k-expertB-natural`（自然克制人像精修）
   所有配对固定开启 `protectSkinTones=True`。
2. 支持 `--limit 20` 试跑校准（统计通过率、initialDeltaE 分布、SSIM 与 OKLab ΔE）。
3. 支持 `--workers 4` 按分片并发调度 `build/phos-colormatch-worker`（支持 `_DONE` 断点续跑）。
4. 全部完成后按原序合并写入 `merged/solved_all.jsonl`、`merged/solved_passed.jsonl` 与
   `merged/colormatch_summary.json`。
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
DEFAULT_PPR10K_ROOT = Path("/Users/yangxiaoying/Desktop/Phos资料/datasets/PPR10K/extracted")
DEFAULT_OUT = Path("/Users/yangxiaoying/Desktop/Phos资料/datasets/PPR10K/colormatch_solved")

EXPERT_A_INSTRUCTIONS = [
    "商业人像精修：提亮并呈现通透干净的肤色质感，柔和皮肤高光过渡，增强人物立体影调与高级色彩表现，不要新增蒙版。",
    "按照商业棚拍/人像成片审美调校曝光、反差与色彩倾向，皮肤通透红润、层次细腻耐看，避免过曝死白，不加蒙版。",
    "Commercial portrait retouching: brighten and clarify skin tones cleanly with soft highlight roll-off, dimensional contrast, and polished color without masks.",
    "提升人像整体通透度与立体光影，温和优化肤色均匀度与背景色彩对比，保留真实皮肤细节，不要新增蒙版。",
]

EXPERT_B_INSTRUCTIONS = [
    "自然克制人像精修：保留真实皮肤纹理与现场环境光氛围，轻柔平衡肤色明暗与白平衡，避免过度修饰或过高饱和，不新增蒙版。",
    "以自然耐看的日常人像审美微调影调与色彩平衡，温和还原肤色与柔和光影，保持自然质朴观感，不要加蒙版。",
    "Natural restrained portrait retouching: gently balance skin exposure and white balance while preserving authentic skin texture and ambient mood, no masks.",
    "轻柔调整人像明暗层次与偏色，肤色自然干净、不过度磨皮或艳丽，留住原有光影情绪，不要新增蒙版。",
]


def pick_instruction(kind: str, rng: random.Random) -> str:
    if kind == "expertB-natural":
        return rng.choice(EXPERT_B_INSTRUCTIONS)
    return rng.choice(EXPERT_A_INSTRUCTIONS)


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
            kind = r.get("kind", "expertA-commercial")
            style_label = f"ppr10k-{kind}"
            specs.append({
                "id": r["id"],
                "source": str(src),
                "target": str(tgt),
                "groupId": r["groupId"],
                "styleLabel": style_label,
                "instruction": pick_instruction(kind, rng),
                "protectSkinTones": True,
                "_kind": kind,
                "_styleLabel": style_label,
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
    p = argparse.ArgumentParser(description="Multi-process ColorMatch pair solver for PPR10K")
    p.add_argument("--ppr10k-root", type=Path, default=DEFAULT_PPR10K_ROOT)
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

    root = args.ppr10k_root.resolve()
    sub_roots = [d for d in sorted(root.iterdir()) if d.is_dir() and (d / "manifest.json").is_file()]
    if (root / "manifest.json").is_file():
        sub_roots = [root]
    specs = collect_specs(sub_roots, args.limit)
    if not specs:
        raise SystemExit(f"未在 {root} 找到任何 PPR10K 配对清单！")

    style_map = {r["id"]: r["_styleLabel"] for r in specs}
    out_dir = args.out_dir.resolve()
    shards_root = out_dir / "shards"
    shards_root.mkdir(parents=True, exist_ok=True)
    merged_dir = out_dir / "merged"
    merged_dir.mkdir(parents=True, exist_ok=True)

    chunk = max(1, min(args.shard_size, len(specs)))
    tasks = []
    for idx, start in enumerate(range(0, len(specs), chunk)):
        part = specs[start:start + chunk]
        tasks.append((idx, part, shards_root / f"shard_{idx:03d}", worker_bin, args.max_edge, args.min_ssim, args.max_de))

    t0 = time.time()
    print(f"开始反解 PPR10K：{len(specs)} 对，分 {len(tasks)} 片，并发 {args.workers} worker…", flush=True)
    with concurrent.futures.ProcessPoolExecutor(max_workers=args.workers) as ex:
        for res in ex.map(run_shard, tasks):
            tag = "cached" if res["cached"] else f"{res['seconds']}s"
            print(f"  [shard {res['shard']:03d}/{len(tasks)}] {res['rows']} pairs ({tag})", flush=True)

    passed_lines: list[str] = []
    all_lines: list[str] = []
    ssims: list[float] = []
    des: list[float] = []
    init_des: list[float] = []
    passed_groups: set[str] = set()
    passed_by_style = collections.Counter()
    total_by_style = collections.Counter()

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
            sl = item.get("styleLabel") or style_map.get(item["id"], "unknown")
            total_by_style[sl] += 1
            m = item["metrics"]
            ssims.append(float(m["renderedSSIM"]))
            des.append(float(m["renderedDeltaE"]))
            init_des.append(float(m["initialDeltaE"]))
            all_lines.append(json.dumps(item, ensure_ascii=False))
            if m.get("passedGate"):
                passed_by_style[sl] += 1
                passed_groups.add(str(item["groupId"]))
                passed_lines.append(json.dumps(item, ensure_ascii=False))

    (merged_dir / "solved_all.jsonl").write_text("\n".join(all_lines) + ("\n" if all_lines else ""), encoding="utf-8")
    (merged_dir / "solved_passed.jsonl").write_text("\n".join(passed_lines) + ("\n" if passed_lines else ""), encoding="utf-8")

    elapsed = round(time.time() - t0, 2)
    summary = {
        "totalInputPairs": len(specs),
        "solvedOutputCount": len(all_lines),
        "passedGateCount": len(passed_lines),
        "uniquePassedPortraitGroups": len(passed_groups),
        "passRate": round(len(passed_lines) / max(1, len(all_lines)), 4),
        "elapsedSeconds": elapsed,
        "pairsPerSecond": round(len(all_lines) / max(0.1, elapsed), 2),
        "minSSIMGate": args.min_ssim,
        "maxDeltaEGate": args.max_de,
        "initialDeltaEMedian": round(statistics.median(init_des), 3) if init_des else None,
        "initialDeltaEMean": round(statistics.mean(init_des), 3) if init_des else None,
        "ssimMedian": round(statistics.median(ssims), 4) if ssims else None,
        "ssimMean": round(statistics.mean(ssims), 4) if ssims else None,
        "deltaEMedian": round(statistics.median(des), 3) if des else None,
        "deltaEMean": round(statistics.mean(des), 3) if des else None,
        "totalByStyle": dict(total_by_style),
        "passedByStyle": dict(passed_by_style),
    }
    (merged_dir / "colormatch_summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(summary, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
