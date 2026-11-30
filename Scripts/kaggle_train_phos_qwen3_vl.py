#!/usr/bin/env python3
"""Kaggle 2×T4（30 GB）专用端到端训练与采样脚本：为 Phos 微调 Qwen3-VL-4B-Instruct（SFT + DPO + Sample）。

核心特性：
1. QLoRA 4-bit NF4（compute_dtype=fp16，专为 NVIDIA T4 Turing sm_75 架构优化）+ accelerate 双卡 DDP 数据并行，
   显存峰值压在 ~9.5–11 GB/卡，双卡吞吐接近 1.9×。
2. 仅选中 language_model.layers.* 的 7 大线性投影（q/k/v/o/gate/up/down），严格冻结并排除 visual/vision_tower，
   训练产物 100% 兼容 `Scripts/convert_peft_to_phos_mlx.py` 与 Mac 端 4-bit MLX 热插拔部署。
3. Completion-Only Loss Masking：仅对最后一次 `<|im_start|>assistant\\n` 之后的 JSON 回复计算交叉熵损失。
4. 磁盘与断点保护：支持 `--resume auto` 自动找最大 `checkpoint-*` 续训、支持 `--init-adapter` 跨 Commit 接力，
   且默认在主进程保存最终权重后自动清理中间 checkpoint 避免超出 Kaggle /kaggle/working 20 GB 限制。
5. 新增 `--stage sample`：双卡 DDP 分片为 DPO 阶段高速批量生成多温度候选 JSON 计划。

示例（Kaggle 2×T4）：
  accelerate launch --num_processes=2 --mixed_precision=fp16 Scripts/kaggle_train_phos_qwen3_vl.py \\
    --stage sft --data-dir /kaggle/working/data/full --image-root /kaggle/working/data \\
    --out-dir /kaggle/working/runs/sft_full --quant 4bit --rank 32 --epochs 3
"""
from __future__ import annotations

import argparse
import inspect
import json
import os
import re
import shutil
import sys
import time
from pathlib import Path
from typing import Any

from PIL import Image, ImageOps


TARGET_MODULES_FULL = [
    "q_proj", "k_proj", "v_proj", "o_proj",
    "gate_proj", "up_proj", "down_proj",
]


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def build_language_only_targets(
    model: Any,
    modules: list[str] = TARGET_MODULES_FULL,
    last_n_layers: int | None = None,
) -> list[str]:
    """仅选中 language_model.layers.* 的线性层，严格排除 visual/vision_tower，以兼容 Phos MLX 适配器。"""
    matched: list[str] = []
    for name, _ in model.named_modules():
        if "visual" in name or "vision_tower" in name:
            continue
        if ".layers." not in name:
            continue
        if any(name.endswith(f".{m}") for m in modules):
            matched.append(name)
    if last_n_layers is not None:
        layer_ids = sorted({int(n.split(".layers.")[1].split(".")[0]) for n in matched})
        keep = set(layer_ids[-last_n_layers:])
        matched = [n for n in matched if int(n.split(".layers.")[1].split(".")[0]) in keep]
    if not matched:
        raise RuntimeError("未找到 language_model 目标层，请检查 transformers / Qwen3-VL 模型结构名称。")
    return sorted(matched)


def resolve_resume_checkpoint(out_dir: Path, resume_arg: str) -> str | None:
    """解析 `--resume` 参数；为 'auto'/'true' 时自动寻找编号最大的 checkpoint-* 目录。"""
    val = (resume_arg or "").strip()
    if not val:
        return None
    if val.lower() in ("auto", "true", "latest"):
        if not out_dir.is_dir():
            return None
        candidates: list[tuple[int, Path]] = []
        for p in out_dir.iterdir():
            if p.is_dir():
                m = re.fullmatch(r"checkpoint-(\d+)", p.name)
                if m:
                    candidates.append((int(m.group(1)), p))
        if not candidates:
            return None
        candidates.sort(key=lambda item: item[0])
        return str(candidates[-1][1])
    p = Path(val)
    if p.exists():
        return str(p)
    cand = out_dir / val
    if cand.exists():
        return str(cand)
    raise FileNotFoundError(f"指定的恢复检查点不存在：{val}")


def cleanup_intermediate_checkpoints(out_dir: Path) -> list[str]:
    """清理中间 checkpoint-* 目录，避免 Kaggle 20 GB /kaggle/working 上限溢出。"""
    removed: list[str] = []
    if not out_dir.is_dir():
        return removed
    for p in sorted(out_dir.iterdir()):
        if p.is_dir() and re.fullmatch(r"checkpoint-\d+", p.name):
            shutil.rmtree(p, ignore_errors=True)
            removed.append(p.name)
    return removed


def _distributed_context() -> tuple[int, int, int]:
    """返回 (rank, local_rank, world_size)。"""
    rank = int(os.environ.get("RANK", "0"))
    local_rank = int(os.environ.get("LOCAL_RANK", "-1"))
    world_size = int(os.environ.get("WORLD_SIZE", "1"))
    return rank, local_rank, world_size


def _has_native_bf16() -> bool:
    """仅当 CUDA 算力 >= sm_80 (Ampere+) 且原生支持 bf16 时返回 True，避免 T4 触发慢速软件模拟。"""
    import torch

    if not torch.cuda.is_available():
        return False
    major, _ = torch.cuda.get_device_capability()
    if major < 8:
        return False
    try:
        return bool(torch.cuda.is_bf16_supported(including_emulation=False))
    except TypeError:
        return bool(torch.cuda.is_bf16_supported())


def _compute_dtype(quant: str):
    import torch

    if quant == "bf16":
        if not _has_native_bf16():
            raise RuntimeError("当前 GPU 不支持原生 bf16 TensorCore（NVIDIA T4 请使用 --quant 4bit 或 --quant fp16）。")
        return torch.bfloat16
    if quant == "fp16":
        return torch.float16
    # 4bit QLoRA：PyTorch 2.2+ 的 is_bf16_supported() 默认包含 T4 软件模拟，必须校验原生算力
    return torch.bfloat16 if _has_native_bf16() else torch.float16


def _load_qwen3_vl_model(model_name_or_path: str, quant: str, local_rank: int):
    import torch
    from transformers import BitsAndBytesConfig, Qwen3VLForConditionalGeneration

    compute_dtype = _compute_dtype(quant)
    device_index = local_rank if local_rank >= 0 else 0
    if torch.cuda.is_available():
        torch.cuda.set_device(device_index)
        device_map: dict[str, int] | None = {"": device_index}
    else:
        device_map = None

    kwargs: dict[str, Any] = {
        "attn_implementation": "sdpa",
        "low_cpu_mem_usage": True,
    }
    if device_map is not None:
        kwargs["device_map"] = device_map

    if quant == "4bit":
        kwargs["quantization_config"] = BitsAndBytesConfig(
            load_in_4bit=True,
            bnb_4bit_quant_type="nf4",
            bnb_4bit_use_double_quant=True,
            bnb_4bit_compute_dtype=compute_dtype,
        )
        kwargs["torch_dtype"] = compute_dtype
    else:
        kwargs["torch_dtype"] = compute_dtype

    model = Qwen3VLForConditionalGeneration.from_pretrained(model_name_or_path, **kwargs)
    model.config.use_cache = False
    return model, compute_dtype


def _filter_supported_kwargs(cls: type, kwargs: dict[str, Any]) -> dict[str, Any]:
    sig = inspect.signature(cls.__init__)
    if any(p.kind == inspect.Parameter.VAR_KEYWORD for p in sig.parameters.values()):
        return kwargs
    allowed = set(sig.parameters.keys())
    return {k: v for k, v in kwargs.items() if k in allowed}


def _barrier_if_distributed() -> None:
    import torch

    if torch.distributed.is_available() and torch.distributed.is_initialized():
        torch.distributed.barrier()


def _destroy_distributed() -> None:
    import torch

    if torch.distributed.is_available() and torch.distributed.is_initialized():
        torch.distributed.destroy_process_group()


def build_wall_clock_callback(max_hours: float, start_time: float):
    """创建软时间止损回调：超时后跨 DDP rank 同步停机并保存权重，防止撞 Kaggle 12h 硬限丢档。"""
    import torch
    from transformers import TrainerCallback

    class WallClockLimitCallback(TrainerCallback):
        def __init__(self) -> None:
            self.max_seconds = max_hours * 3600.0
            self.start_time = start_time
            self.triggered = False

        def on_step_end(self, args, state, control, **kwargs):
            if self.max_seconds <= 0 or self.triggered:
                return control
            rank, _, world_size = _distributed_context()
            hit = 1 if (rank == 0 and (time.time() - self.start_time) >= self.max_seconds) else 0
            if world_size > 1 and torch.distributed.is_available() and torch.distributed.is_initialized():
                dev = torch.device("cuda", torch.cuda.current_device()) if torch.cuda.is_available() else torch.device("cpu")
                flag = torch.tensor([hit], dtype=torch.int32, device=dev)
                torch.distributed.broadcast(flag, src=0)
                hit = int(flag.item())
            if hit:
                self.triggered = True
                if rank == 0:
                    elapsed_h = (time.time() - self.start_time) / 3600.0
                    print(f"⚠ 已达到软时间止损上限 ({elapsed_h:.2f}h >= {max_hours:.2f}h)，正在同步保存并安全结束训练。")
                control.should_save = True
                control.should_training_stop = True
            return control

    return WallClockLimitCallback()


class PhosVLMCollator:
    """严格实现 Completion-Only Loss Masking：仅监督最后一条 assistant JSON 回复。"""

    def __init__(self, processor: Any, image_root: Path, max_length: int = 2048, image_max_edge: int = 640):
        self.processor = processor
        self.image_root = Path(image_root)
        self.max_length = max_length
        self.image_max_edge = image_max_edge
        self.assistant_marker = "<|im_start|>assistant\n"
        self.marker_ids = processor.tokenizer.encode(self.assistant_marker, add_special_tokens=False)

    def _resolve_image(self, img_path: str) -> Image.Image:
        p = Path(img_path)
        if not p.is_absolute():
            p = self.image_root / p
        with Image.open(p) as im:
            im = ImageOps.exif_transpose(im).convert("RGB")
            if max(im.size) > self.image_max_edge:
                im.thumbnail((self.image_max_edge, self.image_max_edge), Image.Resampling.LANCZOS)
            return im.copy()

    def __call__(self, batch: list[dict[str, Any]]) -> dict[str, Any]:
        texts: list[str] = []
        images: list[Image.Image] = []
        for row in batch:
            imgs = [self._resolve_image(x) for x in row.get("images", [])]
            if not imgs:
                raise ValueError(f"样本缺少图像：{row.get('id')}")
            images.extend(imgs)

            msgs = []
            for m in row["messages"]:
                if m["role"] == "user":
                    content = [{"type": "image"} for _ in imgs] + [{"type": "text", "text": m["content"]}]
                    msgs.append({"role": "user", "content": content})
                else:
                    msgs.append({"role": m["role"], "content": [{"type": "text", "text": m["content"]}]})
            text = self.processor.apply_chat_template(msgs, tokenize=False, add_generation_prompt=False)
            texts.append(text)

        enc = self.processor(
            text=texts,
            images=images,
            padding=True,
            truncation=True,
            max_length=self.max_length,
            return_tensors="pt",
        )
        labels = enc["input_ids"].clone()
        pad_id = self.processor.tokenizer.pad_token_id
        m_len = len(self.marker_ids)

        for i in range(labels.size(0)):
            ids = labels[i].tolist()
            start_pos = -1
            for j in range(len(ids) - m_len, -1, -1):
                if ids[j:j + m_len] == self.marker_ids:
                    start_pos = j + m_len
                    break
            if start_pos < 0:
                raise ValueError("未在对话模板中定位到 assistant 回复起始标记")
            labels[i, :start_pos] = -100
            if pad_id is not None:
                labels[i, enc["input_ids"][i] == pad_id] = -100
        enc["labels"] = labels
        return enc


def _make_processor(model_name_or_path: str, max_pixels_patches: int):
    from transformers import AutoProcessor

    return AutoProcessor.from_pretrained(
        model_name_or_path,
        min_pixels=196 * 28 * 28,
        max_pixels=max_pixels_patches * 28 * 28,
    )


def run_sft(args: argparse.Namespace) -> None:
    import torch
    from datasets import Dataset
    from peft import LoraConfig, PeftModel, get_peft_model, prepare_model_for_kbit_training
    from transformers import Trainer, TrainingArguments

    rank, local_rank, world_size = _distributed_context()
    is_main = (rank == 0)
    t0 = time.time()

    processor = _make_processor(args.model, args.max_pixels_patches)
    model, compute_dtype = _load_qwen3_vl_model(args.model, args.quant, local_rank)

    if args.quant == "4bit":
        model = prepare_model_for_kbit_training(
            model,
            use_gradient_checkpointing=True,
            gradient_checkpointing_kwargs={"use_reentrant": False},
        )
    else:
        model.gradient_checkpointing_enable(gradient_checkpointing_kwargs={"use_reentrant": False})

    if args.init_adapter:
        if is_main:
            print(f"[SFT] 从已有 PEFT 适配器接力初始化：{args.init_adapter}")
        model = PeftModel.from_pretrained(model, str(args.init_adapter), is_trainable=True)
    else:
        targets = build_language_only_targets(model, last_n_layers=args.last_n_layers)
        lora_cfg = LoraConfig(
            r=args.rank,
            lora_alpha=args.rank * 2,
            lora_dropout=args.dropout,
            bias="none",
            task_type="CAUSAL_LM",
            target_modules=targets,
        )
        model = get_peft_model(model, lora_cfg)

    eval_batch_size = args.eval_batch_size if args.eval_batch_size > 0 else max(1, args.batch_size)
    if is_main:
        model.print_trainable_parameters()
        print(
            f"[SFT] quant={args.quant} compute_dtype={compute_dtype} "
            f"fp16={compute_dtype == torch.float16} bf16={compute_dtype == torch.bfloat16} "
            f"world_size={world_size} batch_per_gpu={args.batch_size} eval_batch_per_gpu={eval_batch_size} "
            f"grad_accum={args.grad_accum} effective_batch={args.batch_size * max(1, world_size) * args.grad_accum}"
        )

    train_rows = load_jsonl(args.data_dir / "train.jsonl")
    val_rows = load_jsonl(args.data_dir / "validation.jsonl")
    if args.max_train_samples > 0:
        train_rows = train_rows[:args.max_train_samples]
    if args.max_val_samples > 0:
        val_rows = val_rows[:args.max_val_samples]

    train_ds = Dataset.from_list(train_rows)
    val_ds = Dataset.from_list(val_rows)

    optim_name = args.optim or ("paged_adamw_8bit" if args.quant == "4bit" else "adamw_torch")
    resume_ckpt = resolve_resume_checkpoint(args.out_dir, args.resume)
    if is_main and resume_ckpt:
        print(f"[SFT] 从本地检查点恢复训练：{resume_ckpt}")

    collator = PhosVLMCollator(
        processor,
        image_root=args.image_root,
        max_length=args.max_seq_length,
        image_max_edge=args.image_max_edge,
    )

    targ_kwargs: dict[str, Any] = {
        "output_dir": str(args.out_dir),
        "num_train_epochs": args.epochs,
        "max_steps": args.max_steps,
        "per_device_train_batch_size": args.batch_size,
        "per_device_eval_batch_size": eval_batch_size,
        "gradient_accumulation_steps": args.grad_accum,
        "learning_rate": args.lr,
        "lr_scheduler_type": "cosine",
        "warmup_ratio": 0.06,
        "weight_decay": 0.01,
        "optim": optim_name,
        "bf16": (compute_dtype == torch.bfloat16),
        "fp16": (compute_dtype == torch.float16),
        "max_grad_norm": 1.0,
        "gradient_checkpointing": True,
        "gradient_checkpointing_kwargs": {"use_reentrant": False},
        "logging_steps": 10,
        "eval_strategy": "steps",
        "eval_steps": args.eval_steps,
        "save_strategy": "steps",
        "save_steps": args.save_steps,
        "save_total_limit": args.save_total_limit,
        "load_best_model_at_end": True,
        "metric_for_best_model": "eval_loss",
        "greater_is_better": False,
        "remove_unused_columns": False,
        "dataloader_num_workers": args.num_workers,
        "dataloader_pin_memory": True,
        "report_to": "none",
        "seed": args.seed,
    }
    if world_size > 1:
        targ_kwargs["ddp_find_unused_parameters"] = False

    targs = TrainingArguments(**_filter_supported_kwargs(TrainingArguments, targ_kwargs))
    wall_cb = build_wall_clock_callback(args.max_train_hours, t0) if args.max_train_hours > 0 else None
    trainer = Trainer(
        model=model,
        args=targs,
        train_dataset=train_ds,
        eval_dataset=val_ds,
        data_collator=collator,
        callbacks=[wall_cb] if wall_cb is not None else None,
    )
    try:
        train_result = trainer.train(resume_from_checkpoint=resume_ckpt)
        _barrier_if_distributed()

        if trainer.is_world_process_zero():
            args.out_dir.mkdir(parents=True, exist_ok=True)
            final_dir = args.out_dir / "final_peft_adapter"
            unwrapped = trainer.model
            unwrapped.save_pretrained(str(final_dir))
            processor.save_pretrained(str(final_dir))

            removed = cleanup_intermediate_checkpoints(args.out_dir) if args.clean_checkpoints_after_save else []
            summary = {
                "stage": "sft",
                "model": args.model,
                "initAdapter": str(args.init_adapter) if args.init_adapter else None,
                "quant": args.quant,
                "rank": args.rank,
                "worldSize": world_size,
                "batchSize": args.batch_size,
                "gradAccum": args.grad_accum,
                "imageMaxEdge": args.image_max_edge,
                "maxPixelsPatches": args.max_pixels_patches,
                "trainRows": len(train_rows),
                "valRows": len(val_rows),
                "epochs": args.epochs,
                "lr": args.lr,
                "stoppedByTimeLimit": bool(wall_cb.triggered) if wall_cb is not None else False,
                "elapsedSeconds": round(time.time() - t0, 2),
                "metrics": dict(train_result.metrics),
                "bestCheckpoint": trainer.state.best_model_checkpoint,
                "bestMetric": trainer.state.best_metric,
                "cleanedCheckpoints": removed,
                "finalAdapterDir": str(final_dir),
            }
            (args.out_dir / "train_summary.json").write_text(
                json.dumps(summary, ensure_ascii=False, indent=2) + "\n",
                encoding="utf-8",
            )
            print(f"✓ SFT 完成（{summary['elapsedSeconds']}s），PEFT 权重已保存至：{final_dir}")
    finally:
        _destroy_distributed()


def run_dpo(args: argparse.Namespace) -> None:
    """阶段 3：使用 TRL DPOTrainer 对「Phos 渲染评分优胜 vs 翻车」成对样本做偏好对齐（兼容 Kaggle 2×T4）。"""
    import torch
    from datasets import Dataset
    from peft import PeftModel, prepare_model_for_kbit_training
    from trl import DPOConfig, DPOTrainer

    rank, local_rank, world_size = _distributed_context()
    is_main = (rank == 0)
    t0 = time.time()

    if not args.init_adapter:
        raise SystemExit("DPO 阶段必须通过 --init-adapter 指定 SFT 产出的 PEFT 目录。")

    processor = _make_processor(args.model, args.max_pixels_patches)
    base, compute_dtype = _load_qwen3_vl_model(args.model, args.quant, local_rank)

    if args.quant == "4bit":
        base = prepare_model_for_kbit_training(
            base,
            use_gradient_checkpointing=True,
            gradient_checkpointing_kwargs={"use_reentrant": False},
        )
    else:
        base.gradient_checkpointing_enable(gradient_checkpointing_kwargs={"use_reentrant": False})

    model = PeftModel.from_pretrained(base, str(args.init_adapter), is_trainable=True)

    raw_pairs = load_jsonl(args.data_dir / "dpo_train.jsonl")
    val_pairs = load_jsonl(args.data_dir / "dpo_val.jsonl")
    if args.max_train_samples > 0:
        raw_pairs = raw_pairs[:args.max_train_samples]
    if args.max_val_samples > 0:
        val_pairs = val_pairs[:args.max_val_samples]

    def prep(rows: list[dict[str, Any]]) -> Dataset:
        out: list[dict[str, Any]] = []
        for r in rows:
            p = Path(r["image"])
            if not p.is_absolute():
                p = args.image_root / p
            with Image.open(p) as im:
                im = ImageOps.exif_transpose(im).convert("RGB")
                if max(im.size) > args.image_max_edge:
                    im.thumbnail((args.image_max_edge, args.image_max_edge), Image.Resampling.LANCZOS)
                pil = im.copy()
            out.append({
                "images": [pil],
                "prompt": [{"role": "user", "content": [{"type": "image"}, {"type": "text", "text": r["prompt"]}]}],
                "chosen": [{"role": "assistant", "content": [{"type": "text", "text": r["chosen"]}]}],
                "rejected": [{"role": "assistant", "content": [{"type": "text", "text": r["rejected"]}]}],
            })
        return Dataset.from_list(out)

    optim_name = args.optim or ("paged_adamw_8bit" if args.quant == "4bit" else "adamw_torch")
    resume_ckpt = resolve_resume_checkpoint(args.out_dir, args.resume)

    dpo_kwargs: dict[str, Any] = {
        "output_dir": str(args.out_dir),
        "num_train_epochs": args.epochs,
        "max_steps": args.max_steps,
        "per_device_train_batch_size": 1,
        "per_device_eval_batch_size": 1,
        "gradient_accumulation_steps": args.grad_accum,
        "learning_rate": args.lr,
        "beta": args.dpo_beta,
        "lr_scheduler_type": "cosine",
        "warmup_ratio": 0.1,
        "optim": optim_name,
        "bf16": (compute_dtype == torch.bfloat16),
        "fp16": (compute_dtype == torch.float16),
        "max_grad_norm": 1.0,
        "gradient_checkpointing": True,
        "gradient_checkpointing_kwargs": {"use_reentrant": False},
        "precompute_ref_log_probs": args.precompute_ref_log_probs,
        "logging_steps": 10,
        "eval_strategy": "steps",
        "eval_steps": args.eval_steps,
        "save_strategy": "steps",
        "save_steps": args.save_steps,
        "save_total_limit": args.save_total_limit,
        "max_length": args.max_seq_length,
        "max_prompt_length": max(512, args.max_seq_length - 512),
        "remove_unused_columns": False,
        "dataloader_num_workers": args.num_workers,
        "report_to": "none",
        "seed": args.seed,
    }
    if world_size > 1:
        dpo_kwargs["ddp_find_unused_parameters"] = False

    dpo_cfg = DPOConfig(**_filter_supported_kwargs(DPOConfig, dpo_kwargs))
    trainer_sig = inspect.signature(DPOTrainer.__init__).parameters
    trainer_kwargs: dict[str, Any] = {
        "model": model,
        "ref_model": None,
        "args": dpo_cfg,
        "train_dataset": prep(raw_pairs),
        "eval_dataset": prep(val_pairs),
    }
    if "processing_class" in trainer_sig:
        trainer_kwargs["processing_class"] = processor
    elif "tokenizer" in trainer_sig:
        trainer_kwargs["tokenizer"] = processor.tokenizer

    wall_cb = build_wall_clock_callback(args.max_train_hours, t0) if args.max_train_hours > 0 else None
    if wall_cb is not None:
        trainer_kwargs["callbacks"] = [wall_cb]

    trainer = DPOTrainer(**trainer_kwargs)
    try:
        train_result = trainer.train(resume_from_checkpoint=resume_ckpt)
        _barrier_if_distributed()

        if trainer.is_world_process_zero():
            args.out_dir.mkdir(parents=True, exist_ok=True)
            final_dir = args.out_dir / "final_dpo_peft_adapter"
            trainer.model.save_pretrained(str(final_dir))
            processor.save_pretrained(str(final_dir))

            removed = cleanup_intermediate_checkpoints(args.out_dir) if args.clean_checkpoints_after_save else []
            summary = {
                "stage": "dpo",
                "model": args.model,
                "quant": args.quant,
                "worldSize": world_size,
                "batchSize": 1,
                "imageMaxEdge": args.image_max_edge,
                "maxPixelsPatches": args.max_pixels_patches,
                "trainPairs": len(raw_pairs),
                "valPairs": len(val_pairs),
                "epochs": args.epochs,
                "lr": args.lr,
                "beta": args.dpo_beta,
                "precomputeRefLogProbs": args.precompute_ref_log_probs,
                "stoppedByTimeLimit": bool(wall_cb.triggered) if wall_cb is not None else False,
                "elapsedSeconds": round(time.time() - t0, 2),
                "metrics": dict(train_result.metrics),
                "cleanedCheckpoints": removed,
                "finalAdapterDir": str(final_dir),
            }
            (args.out_dir / "train_summary.json").write_text(
                json.dumps(summary, ensure_ascii=False, indent=2) + "\n",
                encoding="utf-8",
            )
            print(f"✓ DPO 完成（{summary['elapsedSeconds']}s），PEFT 权重已保存至：{final_dir}")
    finally:
        _destroy_distributed()


def run_sample(args: argparse.Namespace) -> None:
    """双卡 DDP 分片推理：为每张图按多组温度采样候选 JSON，用于第 2 周 Mac 无头渲染构建 DPO 对。"""
    import torch
    from peft import PeftModel

    rank, local_rank, world_size = _distributed_context()
    t0 = time.time()

    input_path = args.input_file if args.input_file else (args.data_dir / "test.jsonl")
    rows = load_jsonl(input_path)
    if args.max_train_samples > 0:
        rows = rows[:args.max_train_samples]

    shard_rows = [r for idx, r in enumerate(rows) if idx % max(1, world_size) == rank]
    temps = [float(x.strip()) for x in args.temperatures.split(",") if x.strip()]

    processor = _make_processor(args.model, args.max_pixels_patches)
    model, _ = _load_qwen3_vl_model(args.model, args.quant, local_rank)
    if args.init_adapter:
        model = PeftModel.from_pretrained(model, str(args.init_adapter), is_trainable=False)
    model.eval()
    device = model.device

    args.out_dir.mkdir(parents=True, exist_ok=True)
    shard_out = args.out_dir / f"candidates_shard_{rank}.jsonl"

    records: list[dict[str, Any]] = []
    for r in shard_rows:
        img_rel = (r.get("images") or [r.get("image")])[0]
        p = Path(img_rel)
        if not p.is_absolute():
            p = args.image_root / p
        with Image.open(p) as im:
            im = ImageOps.exif_transpose(im).convert("RGB")
            if max(im.size) > args.image_max_edge:
                im.thumbnail((args.image_max_edge, args.image_max_edge), Image.Resampling.LANCZOS)
            pil = im.copy()

        user_text = r["messages"][0]["content"] if "messages" in r else r["prompt"]
        msgs = [{"role": "user", "content": [{"type": "image"}, {"type": "text", "text": user_text}]}]
        prompt_text = processor.apply_chat_template(msgs, tokenize=False, add_generation_prompt=True)
        inputs = processor(text=[prompt_text], images=[pil], return_tensors="pt").to(device)
        prompt_len = inputs["input_ids"].shape[1]

        candidates: list[dict[str, Any]] = []
        with torch.inference_mode():
            for temp in temps:
                gen_kwargs: dict[str, Any] = {
                    "max_new_tokens": args.max_new_tokens,
                    "pad_token_id": processor.tokenizer.pad_token_id,
                    "eos_token_id": processor.tokenizer.eos_token_id,
                }
                if temp > 0.0:
                    gen_kwargs.update({"do_sample": True, "temperature": temp, "top_p": 0.92})
                else:
                    gen_kwargs.update({"do_sample": False})
                out_ids = model.generate(**inputs, **gen_kwargs)
                decoded = processor.tokenizer.decode(out_ids[0, prompt_len:], skip_special_tokens=True).strip()
                candidates.append({"temperature": temp, "response": decoded})

        records.append({
            "id": r.get("id"),
            "task": r.get("task", "edit"),
            "groupId": r.get("groupId"),
            "image": img_rel,
            "prompt": user_text,
            "reference": r["messages"][-1]["content"] if "messages" in r else r.get("reference"),
            "candidates": candidates,
        })

    shard_out.write_text("".join(json.dumps(x, ensure_ascii=False) + "\n" for x in records), encoding="utf-8")
    try:
        _barrier_if_distributed()

        if rank == 0:
            merged: list[str] = []
            for r_idx in range(max(1, world_size)):
                sp = args.out_dir / f"candidates_shard_{r_idx}.jsonl"
                if sp.is_file():
                    merged.extend([ln for ln in sp.read_text(encoding="utf-8").splitlines() if ln.strip()])
                    sp.unlink()
            out_file = args.out_dir / "candidates.jsonl"
            out_file.write_text("\n".join(merged) + ("\n" if merged else ""), encoding="utf-8")
            print(f"✓ 并行采样完成：共 {len(merged)} 组候选，耗时 {time.time() - t0:.1f}s -> {out_file}")
    finally:
        _destroy_distributed()


def build_arg_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description="Kaggle 2×T4 QLoRA + DDP trainer for Phos Qwen3-VL-4B")
    p.add_argument("--stage", choices=("sft", "dpo", "sample"), required=True)
    p.add_argument("--model", default="Qwen/Qwen3-VL-4B-Instruct")
    p.add_argument("--quant", choices=("4bit", "fp16", "bf16"), default="4bit", help="T4 推荐 4bit QLoRA")
    p.add_argument("--data-dir", type=Path, required=True)
    p.add_argument("--image-root", type=Path, required=True)
    p.add_argument("--out-dir", type=Path, required=True)
    p.add_argument("--init-adapter", type=Path, default=None, help="接力/DPO/采样时加载的 PEFT 权重目录")
    p.add_argument("--resume", type=str, default="auto", help="'auto' 自动从最大 checkpoint-* 恢复，空串禁用")
    p.add_argument("--rank", type=int, default=32)
    p.add_argument("--dropout", type=float, default=0.05)
    p.add_argument("--last-n-layers", type=int, default=None, help="留空=全 36 层语言模型")
    p.add_argument("--epochs", type=float, default=3.0)
    p.add_argument("--max-steps", type=int, default=-1)
    p.add_argument("--max-train-hours", type=float, default=9.5, help="软时间止损上限(小时)，<=0 不限制")
    p.add_argument("--batch-size", type=int, default=1, help="2×T4 下每卡 batch=1 + grad_accum=8 -> effective=16")
    p.add_argument("--eval-batch-size", type=int, default=0, help="<=0 时自动跟随 --batch-size")
    p.add_argument("--grad-accum", type=int, default=8)
    p.add_argument("--lr", type=float, default=1.2e-4)
    p.add_argument("--optim", type=str, default="", help="留空时 4bit 默认 paged_adamw_8bit")
    p.add_argument("--dpo-beta", type=float, default=0.1)
    p.add_argument("--precompute-ref-log-probs", dest="precompute_ref_log_probs", action="store_true", default=True)
    p.add_argument("--no-precompute-ref-log-probs", dest="precompute_ref_log_probs", action="store_false")
    p.add_argument("--max-seq-length", type=int, default=2048)
    p.add_argument("--image-max-edge", type=int, default=640)
    p.add_argument("--max-pixels-patches", type=int, default=512, help="Qwen3-VL max_pixels = N * 28 * 28")
    p.add_argument("--num-workers", type=int, default=2)
    p.add_argument("--eval-steps", type=int, default=150)
    p.add_argument("--save-steps", type=int, default=150)
    p.add_argument("--save-total-limit", type=int, default=2)
    p.add_argument("--seed", type=int, default=1702)
    p.add_argument("--max-train-samples", type=int, default=-1)
    p.add_argument("--max-val-samples", type=int, default=-1)
    p.add_argument("--clean-checkpoints-after-save", dest="clean_checkpoints_after_save", action="store_true", default=True)
    p.add_argument("--no-clean-checkpoints-after-save", dest="clean_checkpoints_after_save", action="store_false")
    # sample 专用参数
    p.add_argument("--input-file", type=Path, default=None, help="sample 模式输入 JSONL（默认 data-dir/test.jsonl）")
    p.add_argument("--temperatures", type=str, default="0.35,0.65,0.85,1.0")
    p.add_argument("--max-new-tokens", type=int, default=384)
    return p


def main() -> None:
    args = build_arg_parser().parse_args()
    os.environ["TOKENIZERS_PARALLELISM"] = "false"
    if args.stage == "sft":
        run_sft(args)
    elif args.stage == "dpo":
        run_dpo(args)
    else:
        run_sample(args)


if __name__ == "__main__":
    main()
