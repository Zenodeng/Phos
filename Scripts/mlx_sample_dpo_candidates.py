#!/usr/bin/env python3
"""Mac 本机 4-bit MLX DPO 多温度候选批量采样脚本（支持 --seed-jsonl 与 --resume 断点续采）。"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
from pathlib import Path
from typing import Any

os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["TRANSFORMERS_OFFLINE"] = "1"
os.environ["TOKENIZERS_PARALLELISM"] = "false"

DEFAULT_MODEL = Path.home() / "Library/Application Support/Phos/MLX/model"
DEFAULT_ADAPTER = Path(
    "/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-Kaggle-SFT-v3-20261202/mlx_adapter_v3"
)
DEFAULT_INPUT = Path(
    "/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-Kaggle-Ready-v3-20261130/stage3_balanced/dpo_prompts.jsonl"
)
DEFAULT_IMAGE_ROOT = Path(
    "/Users/yangxiaoying/Desktop/Phos资料/outputs/Phos-Kaggle-Ready-v3-20261130"
)
SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))
from image_stats import append_image_stats  # noqa: E402


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    if not path.is_file():
        return []
    return [json.loads(ln) for ln in path.read_text(encoding="utf-8").splitlines() if ln.strip()]


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description="Local Apple Silicon 4-bit MLX batched DPO candidate sampler")
    p.add_argument("--input-file", type=Path, default=DEFAULT_INPUT)
    p.add_argument("--image-root", type=Path, default=DEFAULT_IMAGE_ROOT)
    p.add_argument("--model", type=Path, default=DEFAULT_MODEL)
    p.add_argument("--adapter", type=Path, default=DEFAULT_ADAPTER)
    p.add_argument("--out-file", type=Path, required=True)
    p.add_argument("--seed-jsonl", type=Path, default=None, help="先导入已有候选行并自动跳过对应 id")
    p.add_argument("--resume", action="store_true", help="读取 --out-file 已有 id 断点续采")
    p.add_argument("--max-rows", type=int, default=300, help="输出目标总行数（含 seed 与续采）；<=0 表示全量")
    p.add_argument("--skip-rows", type=int, default=0, help="跳过 input-file 前 N 条（用于预热/分段）")
    p.add_argument("--chunk-size", type=int, default=4, help="每次 batch_generate 并发处理的图片数")
    p.add_argument("--temperatures", type=str, default="0.0,0.45,0.80,1.05")
    p.add_argument("--max-tokens", type=int, default=340)
    p.add_argument("--top-p", type=float, default=0.92)
    p.add_argument("--prefill-step-size", type=int, default=512)
    p.add_argument("--memory-limit-gb", type=float, default=10.0)
    p.add_argument("--append-image-stats", action="store_true", help="注入确定性 [ImageStats] 到输入与输出 prompt")
    return p.parse_args()


def is_valid_json(text: str) -> bool:
    try:
        obj = json.loads(text)
        return isinstance(obj, dict)
    except Exception:
        return False


def main() -> int:
    args = parse_args()
    import mlx.core as mx
    from mlx_vlm import batch_generate, load, sample_utils
    from mlx_vlm.prompt_utils import apply_chat_template

    mx.set_cache_limit(256 * 1024**2)
    mx.set_memory_limit(int(args.memory_limit_gb * 1_000_000_000))

    input_rows = load_jsonl(args.input_file)
    if args.skip_rows > 0:
        input_rows = input_rows[args.skip_rows :]
    input_ids = {r["id"] for r in input_rows}

    args.out_file.parent.mkdir(parents=True, exist_ok=True)
    done_ids: set[str] = set()
    existing_rows: list[dict[str, Any]] = []

    if args.resume and args.out_file.is_file():
        existing_rows = load_jsonl(args.out_file)
        done_ids = {r["id"] for r in existing_rows}
        print(f"[mlx-sample] --resume loaded {len(existing_rows)} existing rows from {args.out_file}", flush=True)
    elif args.out_file.exists() and not args.resume:
        args.out_file.unlink()

    if args.seed_jsonl is not None and args.seed_jsonl.is_file():
        seed_rows = [r for r in load_jsonl(args.seed_jsonl) if r.get("id") in input_ids and r.get("id") not in done_ids]
        if args.max_rows > 0:
            room = max(0, args.max_rows - len(done_ids))
            seed_rows = seed_rows[:room]
        if seed_rows:
            with args.out_file.open("a", encoding="utf-8") as fh:
                for sr in seed_rows:
                    fh.write(json.dumps(sr, ensure_ascii=False) + "\n")
                    done_ids.add(sr["id"])
                fh.flush()
            print(f"[mlx-sample] imported {len(seed_rows)} seed rows -> total done={len(done_ids)}", flush=True)

    pending = [r for r in input_rows if r["id"] not in done_ids]
    if args.max_rows > 0:
        need = max(0, args.max_rows - len(done_ids))
        pending = pending[:need]

    print(
        f"[mlx-sample] target_total={args.max_rows if args.max_rows > 0 else len(input_rows)} | "
        f"already_done={len(done_ids)} | to_sample={len(pending)} | chunk_size={args.chunk_size} | "
        f"temps={args.temperatures} | max_tokens={args.max_tokens}",
        flush=True,
    )
    if not pending:
        print("[mlx-sample] Nothing left to sample. Done!", flush=True)
        return 0

    temps = [float(x.strip()) for x in args.temperatures.split(",") if x.strip()]
    t_load = time.time()
    model, processor = load(str(args.model), adapter_path=str(args.adapter) if args.adapter else None)
    model.eval()
    print(
        f"[mlx-sample] model+adapter loaded in {time.time() - t_load:.2f}s | active_mem={mx.get_active_memory() / 1e9:.2f}GB",
        flush=True,
    )

    samplers = [
        (t, sample_utils.make_sampler(temp=t, top_p=args.top_p if t > 0.0 else 0.0))
        for t in temps
    ]

    t_start = time.time()
    sampled_now = 0
    total_gens = 0
    valid_json_gens = 0

    for offset in range(0, len(pending), args.chunk_size):
        chunk = pending[offset : offset + args.chunk_size]
        chunk_imgs: list[str] = []
        chunk_chats: list[str] = []
        chunk_prompts: list[str] = []
        for r in chunk:
            img_rel = (r.get("images") or [r.get("image")])[0]
            img_p = Path(img_rel)
            if not img_p.is_absolute():
                img_p = args.image_root / img_rel
            if not img_p.is_file():
                raise FileNotFoundError(f"Missing image: {img_p}")
            prompt_text = r["messages"][0]["content"] if "messages" in r else r["prompt"]
            if args.append_image_stats and r.get("task", "edit") == "edit":
                prompt_text = append_image_stats(prompt_text, img_p)
            chat = apply_chat_template(
                processor,
                model.config,
                [{"role": "user", "content": prompt_text}],
                add_generation_prompt=True,
                num_images=1,
            )
            chunk_imgs.append(str(img_p))
            chunk_chats.append(chat)
            chunk_prompts.append(prompt_text)

        t_chunk = time.time()
        per_item_cands: list[list[dict[str, Any]]] = [[] for _ in chunk]
        chunk_valid = 0
        chunk_gens = 0

        for temp_val, sampler in samplers:
            res = batch_generate(
                model,
                processor,
                images=chunk_imgs,
                prompts=chunk_chats,
                max_tokens=args.max_tokens,
                sampler=sampler,
                prefill_step_size=args.prefill_step_size,
                group_by_shape=True,
                verbose=False,
            )
            if len(res.texts) != len(chunk):
                raise RuntimeError(f"batch_generate returned {len(res.texts)} texts for {len(chunk)} inputs")
            for i, raw_txt in enumerate(res.texts):
                cleaned = raw_txt.strip()
                per_item_cands[i].append({"temperature": temp_val, "response": cleaned})
                chunk_gens += 1
                total_gens += 1
                if is_valid_json(cleaned):
                    chunk_valid += 1
                    valid_json_gens += 1

        with args.out_file.open("a", encoding="utf-8") as fh:
            for i, r in enumerate(chunk):
                rec = {
                    "id": r.get("id"),
                    "task": r.get("task", "edit"),
                    "groupId": r.get("groupId"),
                    "labelType": r.get("labelType"),
                    "image": (r.get("images") or [r.get("image")])[0],
                    "prompt": chunk_prompts[i],
                    "reference": r["messages"][-1]["content"] if "messages" in r else r.get("reference"),
                    "candidates": per_item_cands[i],
                }
                fh.write(json.dumps(rec, ensure_ascii=False) + "\n")
                done_ids.add(rec["id"])
                sampled_now += 1
            fh.flush()

        mx.clear_cache()
        chunk_s = time.time() - t_chunk
        total_elapsed = time.time() - t_start
        avg_s = total_elapsed / max(sampled_now, 1)
        eta_min = (len(pending) - sampled_now) * avg_s / 60.0
        peak_gb = mx.get_peak_memory() / 1e9
        distinct_counts = [len({c["response"] for c in cands}) for cands in per_item_cands]
        print(
            f"[mlx-sample] {sampled_now}/{len(pending)} (total={len(done_ids)}) | "
            f"chunk={len(chunk)} in {chunk_s:.1f}s | avg={avg_s:.2f}s/row | "
            f"json={chunk_valid}/{chunk_gens} (cum={valid_json_gens}/{total_gens}) | "
            f"distinct={distinct_counts} | peak={peak_gb:.2f}GB | eta={eta_min:.1f}m",
            flush=True,
        )

    print(
        f"[mlx-sample] COMPLETE: sampled={sampled_now}, total_file_rows={len(done_ids)}, "
        f"elapsed={time.time() - t_start:.1f}s, valid_json={valid_json_gens}/{total_gens}",
        flush=True,
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
