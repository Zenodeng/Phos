#!/usr/bin/env python3
"""
Phos 4.9.2 Offline Converter: macOS MLX LoRA Adapter -> HuggingFace PEFT -> llama.cpp GGUF LoRA.

Upstream Phos v4.9.2 ships a 36-layer aesthetic-enhanced Stage-2 SFT v2 + 4-bit QAT2 MLX LoRA
adapter archive (Phos-AI-Adapter-Qwen3-VL-4B-v2-QAT2.zip) containing:
  - adapters.safetensors (MLX LoRA keys: *.lora_a [in, r], *.lora_b [r, out])
  - adapter_config.json  (rank, scale / alpha, lora_parameters)
  - adapter-manifest.json / manifest.json (SHA-256 & productionEligible verification)

This helper:
  1. Extracts & validates the MLX adapter archive (checking productionEligible & SHA-256).
  2. Converts MLX LoRA safetensors into HuggingFace PEFT format (`adapter_model.safetensors`
     + `adapter_config.json`), transposing MLX weights to PyTorch [r, in] / [out, r] layout.
  3. If `--llama-cpp-dir` is passed (containing `convert_lora_to_gguf.py`) and `--base-hf-dir`
     is provided, invokes `convert_lora_to_gguf.py` to emit `phos-v2-qat2.gguf` directly;
     otherwise prints the exact conversion & `update_ai_adapter.ps1` install command.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path
from typing import Dict, Optional, Tuple


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest().upper()


def locate_adapter_files(root: Path) -> Tuple[Path, Path, Optional[Path]]:
    weights = None
    config = None
    manifest = None
    for p in root.rglob("*"):
        if not p.is_file():
            continue
        name = p.name.lower()
        if name == "adapters.safetensors" and weights is None:
            weights = p
        elif name == "adapter_config.json" and config is None:
            config = p
        elif name in ("adapter-manifest.json", "manifest.json") and manifest is None:
            manifest = p
    if weights is None or config is None:
        raise FileNotFoundError(
            f"Could not locate adapters.safetensors and adapter_config.json under {root}"
        )
    return weights, config, manifest


def validate_manifest(weights: Path, config: Path, manifest: Optional[Path]) -> Dict:
    if manifest is None or not manifest.is_file():
        return {}
    data = json.loads(manifest.read_text(encoding="utf-8"))
    if data.get("productionEligible") is False:
        raise ValueError(
            "Manifest marks productionEligible=false (research-only adapter cannot be installed)."
        )
    files_map = data.get("files") if isinstance(data.get("files"), dict) else {}
    expected_w = (
        data.get("weightsSHA256")
        or data.get("adapterSHA256")
        or files_map.get("adapters.safetensors")
    )
    if expected_w:
        actual_w = sha256_file(weights)
        if actual_w.lower() != expected_w.strip().lower():
            raise ValueError(
                f"weightsSHA256 mismatch: expected {expected_w}, got {actual_w}"
            )
    expected_c = data.get("configSHA256") or files_map.get("adapter_config.json")
    if expected_c:
        actual_c = sha256_file(config)
        if actual_c.lower() != expected_c.strip().lower():
            raise ValueError(
                f"configSHA256 mismatch: expected {expected_c}, got {actual_c}"
            )
    return data


def mlx_key_to_peft_key(mlx_key: str) -> Tuple[str, str]:
    """Map an MLX LoRA tensor name to a HuggingFace PEFT key and direction ('A' or 'B')."""
    if mlx_key.endswith(".lora_a"):
        stem = mlx_key[: -len(".lora_a")]
        direction = "A"
    elif mlx_key.endswith(".lora_b"):
        stem = mlx_key[: -len(".lora_b")]
        direction = "B"
    else:
        raise ValueError(f"Unsupported non-LoRA tensor key in MLX adapter: {mlx_key}")

    # Normalize Qwen3-VL / MLX-VLM prefix variations to HuggingFace Qwen3-VL layout
    for prefix in ("language_model.model.", "model.language_model.model.", "model.language_model."):
        if stem.startswith(prefix):
            stem = "model.language_model." + stem[len(prefix):]
            break
    if not stem.startswith("model."):
        stem = "model." + stem
    if not stem.startswith("base_model.model."):
        stem = "base_model.model." + stem
    return f"{stem}.lora_{direction}.weight", direction


def convert_mlx_to_peft(weights_path: Path, config_path: Path, peft_dir: Path) -> Tuple[int, float]:
    try:
        from safetensors.numpy import load_file, save_file
    except ImportError as exc:
        raise RuntimeError(
            "Missing Python dependency 'safetensors' (and 'numpy'). "
            "Install via: pip install safetensors numpy"
        ) from exc

    mlx_cfg = json.loads(config_path.read_text(encoding="utf-8"))
    lora_params = mlx_cfg.get("lora_parameters", mlx_cfg)
    rank = int(lora_params.get("rank", mlx_cfg.get("r", 16)))
    scale = float(lora_params.get("scale", 2.0))
    lora_alpha = float(lora_params.get("alpha", scale * rank))
    dropout = float(lora_params.get("dropout", 0.0))

    raw_tensors = load_file(str(weights_path))
    peft_tensors = {}
    target_modules = set()

    for key, arr in raw_tensors.items():
        if not (key.endswith(".lora_a") or key.endswith(".lora_b")):
            continue
        peft_key, direction = mlx_key_to_peft_key(key)
        # MLX Linear LoRA stores lora_a as [in_features, r] and lora_b as [r, out_features].
        # PEFT / PyTorch stores lora_A as [r, in_features] and lora_B as [out_features, r].
        if arr.ndim != 2:
            raise ValueError(f"Expected 2D LoRA matrix for {key}, got shape {arr.shape}")
        transposed = arr.T.copy()
        peft_tensors[peft_key] = transposed
        parts = peft_key.split(".")
        if len(parts) >= 3:
            target_modules.add(parts[-3])

    if not peft_tensors:
        raise ValueError("No .lora_a / .lora_b tensors found in adapters.safetensors")

    peft_dir.mkdir(parents=True, exist_ok=True)
    save_file(peft_tensors, str(peft_dir / "adapter_model.safetensors"))

    peft_cfg = {
        "peft_type": "LORA",
        "task_type": "CAUSAL_LM",
        "r": rank,
        "lora_alpha": lora_alpha,
        "lora_dropout": dropout,
        "bias": "none",
        "fan_in_fan_out": False,
        "target_modules": sorted(target_modules),
    }
    (peft_dir / "adapter_config.json").write_text(
        json.dumps(peft_cfg, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )
    print(f"[OK] Converted {len(peft_tensors)} LoRA tensors (rank={rank}, alpha={lora_alpha}) -> {peft_dir}")
    return rank, lora_alpha


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Convert Phos v4.9.2 MLX LoRA adapter to PEFT / llama.cpp GGUF LoRA for Windows."
    )
    parser.add_argument("input", help="Path to MLX adapter .zip or extracted adapter directory")
    parser.add_argument(
        "-o", "--output-dir", default="phos-adapter-peft",
        help="Output directory for converted PEFT files (default: ./phos-adapter-peft)"
    )
    parser.add_argument(
        "--out-gguf", default="phos-v2-qat2.gguf",
        help="Output GGUF file path when --llama-cpp-dir is provided (default: phos-v2-qat2.gguf)"
    )
    parser.add_argument(
        "--llama-cpp-dir", default=None,
        help="Optional path to llama.cpp repo containing convert_lora_to_gguf.py"
    )
    parser.add_argument(
        "--base-hf-dir", default=None,
        help="Optional path to local Qwen3-VL-4B HuggingFace model config directory (required by convert_lora_to_gguf.py)"
    )
    parser.add_argument(
        "--outtype", default="f16", choices=["f32", "f16", "bf16", "q8_0"],
        help="GGUF LoRA output quantization type (default: f16)"
    )
    args = parser.parse_args()

    src = Path(args.input).resolve()
    if not src.exists():
        print(f"Error: input path not found: {src}", file=sys.stderr)
        return 1

    tmp_dir: Optional[Path] = None
    try:
        work_root = src
        if src.is_file() and src.suffix.lower() == ".zip":
            tmp_dir = Path(tempfile.mkdtemp(prefix="phos-mlx-adapter-"))
            with zipfile.ZipFile(src, "r") as zf:
                zf.extractall(tmp_dir)
            work_root = tmp_dir

        weights, cfg, manifest = locate_adapter_files(work_root)
        meta = validate_manifest(weights, cfg, manifest)
        if meta:
            print(f"[Verified] Manifest OK: {meta.get('name', 'Phos Adapter')} v{meta.get('version', '?')}")

        peft_dir = Path(args.output_dir).resolve()
        convert_mlx_to_peft(weights, cfg, peft_dir)

        out_gguf = Path(args.out_gguf).resolve()
        if args.llama_cpp_dir:
            conv_script = Path(args.llama_cpp_dir).resolve() / "convert_lora_to_gguf.py"
            if not conv_script.is_file():
                print(f"Error: {conv_script} not found.", file=sys.stderr)
                return 2
            cmd = [sys.executable, str(conv_script), "--outfile", str(out_gguf), "--outtype", args.outtype]
            if args.base_hf_dir:
                cmd += ["--base", str(Path(args.base_hf_dir).resolve())]
            cmd.append(str(peft_dir))
            print("[Run]", " ".join(cmd))
            subprocess.run(cmd, check=True)
            digest = sha256_file(out_gguf)
            print(f"\n[Done] GGUF LoRA ready: {out_gguf}")
            print(f"SHA-256: {digest}")
            print("Install into Phos Windows with:")
            print(
                f"  powershell -ExecutionPolicy Bypass -File .\\update_ai_adapter.ps1 "
                f"-AdapterGguf \"{out_gguf}\" -ExpectedSha256 {digest}"
            )
        else:
            print("\nNext step (run with llama.cpp convert_lora_to_gguf.py):")
            print(
                f"  python <llama.cpp>/convert_lora_to_gguf.py --base <Qwen3-VL-4B-HF-dir> "
                f"--outtype {args.outtype} --outfile \"{out_gguf}\" \"{peft_dir}\""
            )
            print("Then hot-install into Phos Windows:")
            print(
                f"  powershell -ExecutionPolicy Bypass -File .\\update_ai_adapter.ps1 "
                f"-AdapterGguf \"{out_gguf}\""
            )
        return 0
    finally:
        if tmp_dir and tmp_dir.exists():
            shutil.rmtree(tmp_dir, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
