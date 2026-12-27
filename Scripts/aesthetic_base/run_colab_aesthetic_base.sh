#!/bin/bash
# 使用已安装的 google-colab-cli (v0.8.1) 一键在 Google Colab GPU (L4，不可用时自动降级 T4) 上训练与导出 AestheticBase v2。
# 使用前请确保已运行一次 `colab usage` 登录 Google AI Pro 账号；切换账号可先运行 `colab logout`。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
DATA_ZIP="${1:-/Users/yangxiaoying/Desktop/Phos资料/datasets/Phos_AestheticBase_Kaggle_v1.zip}"
GPU_TYPE="${COLAB_GPU:-L4}"
SESSION="${COLAB_SESSION:-phos-aesthetic-base-v2}"
OUT_DIR="${2:-/Users/yangxiaoying/Desktop/Phos资料/outputs/aesthetic_base_colab_v2}"
COLAB_BIN="${COLAB_BIN:-$(command -v colab || echo "$HOME/.local/bin/colab")}"

if [[ ! -x "$COLAB_BIN" ]]; then
    echo "错误：未找到 colab CLI（$COLAB_BIN）" >&2
    exit 1
fi
if [[ ! -f "$DATA_ZIP" ]]; then
    echo "错误：未找到训练数据集压缩包 $DATA_ZIP，请先运行 python3 Scripts/aesthetic_base/pack_kaggle_dataset.py" >&2
    exit 1
fi

mkdir -p "$OUT_DIR"
# 若存在同名旧会话先清理，避免状态干扰
"$COLAB_BIN" stop -s "$SESSION" >/dev/null 2>&1 || true

cleanup() {
    echo "→ 释放 Colab 会话 $SESSION..."
    "$COLAB_BIN" stop -s "$SESSION" >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo "→ 创建 Colab 会话 $SESSION (GPU=$GPU_TYPE)..."
if ! "$COLAB_BIN" new -s "$SESSION" --gpu "$GPU_TYPE"; then
    if [[ "$GPU_TYPE" != "T4" ]]; then
        echo "→ $GPU_TYPE 暂不可用，自动降级为 T4..."
        GPU_TYPE="T4"
        "$COLAB_BIN" new -s "$SESSION" --gpu "T4"
    else
        exit 1
    fi
fi

echo "→ 安装 coremltools..."
"$COLAB_BIN" install -s "$SESSION" coremltools
"$COLAB_BIN" exec -s "$SESSION" --timeout 120 --env PYTHONUNBUFFERED=1 <<'PY'
import torch
print('PyTorch:', torch.__version__, 'CUDA:', torch.cuda.is_available(), torch.cuda.get_device_name(0) if torch.cuda.is_available() else 'CPU', flush=True)
PY

echo "→ 上传训练代码与数据集..."
for pyf in diff_phos_renderer.py model_aesthetic_base.py train_aesthetic_base.py export_coreml_aesthetic.py; do
    "$COLAB_BIN" upload -s "$SESSION" "$SCRIPT_DIR/$pyf" "/content/$pyf"
done
"$COLAB_BIN" upload -s "$SESSION" "$DATA_ZIP" "/content/Phos_AestheticBase_Kaggle_v1.zip"

echo "→ 解压数据并启动 AestheticBase v2 训练（40 Epoch / EMA / Early Stop）与 Core ML 导出..."
"$COLAB_BIN" exec -s "$SESSION" --timeout 0 --env PYTHONUNBUFFERED=1 <<'PY'
import os, zipfile, subprocess, sys
from pathlib import Path
data_dir = Path('/content/data')
if not (data_dir / 'manifest.jsonl').is_file():
    print('Extracting dataset -> /content/data ...', flush=True)
    with zipfile.ZipFile('/content/Phos_AestheticBase_Kaggle_v1.zip') as zf:
        zf.extractall(data_dir)
env = dict(os.environ, PYTHONPATH='/content', PYTHONUNBUFFERED='1')
subprocess.run([
    sys.executable, '-u', '/content/train_aesthetic_base.py',
    '--data-dir', '/content/data',
    '--out-dir', '/content/run',
    '--epochs', '40',
    '--batch-size', '64',
    '--workers', '4',
    '--patience', '10',
    '--resume', 'none',
    '--export-coreml',
], env=env, check=True)
PY

echo "→ 下载产出模型与评测报告至 $OUT_DIR..."
for f in AestheticBase_INT8.mlpackage.zip AestheticBase_FP16.mlpackage.zip export_report.json; do
    "$COLAB_BIN" download -s "$SESSION" "/content/run/coreml/$f" "$OUT_DIR/$f"
done
for f in metrics_summary.json val_preview_grid.jpg test_preview_grid.jpg best_aesthetic_base.pt; do
    "$COLAB_BIN" download -s "$SESSION" "/content/run/$f" "$OUT_DIR/$f"
done

echo "✓ 全部完成！模型输出目录：$OUT_DIR"
