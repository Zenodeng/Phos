#!/usr/bin/env python3
"""导出训练完成的 `AestheticBaseNet` 为 Core ML `.mlpackage`（FP16 与 INT8 量化双版本）。

自动读取 checkpoint 中的 `backbone`、`image_size` 与 `enable_local_head` 元信息。
"""
from __future__ import annotations

import argparse
import json
import zipfile
from pathlib import Path

import numpy as np
import torch
import torch.nn as nn

from model_aesthetic_base import AestheticBaseNet


class CoreMLInferenceWrapper(nn.Module):
    """锁定输出签名: v1 `(params_52, embedding_256)`，v2/v3 附加 `local_scalars [B, 12]`。"""

    def __init__(self, net: AestheticBaseNet) -> None:
        super().__init__()
        self.net = net.eval()

    def forward(
        self,
        image: torch.Tensor,
        aux_features: torch.Tensor,
        style_weights: torch.Tensor,
    ):
        return self.net(image, aux_features, style_weights)


def zip_dir(src_dir: Path, dst_zip: Path) -> float:
    with zipfile.ZipFile(dst_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for p in sorted(src_dir.rglob("*")):
            if p.is_file():
                zf.write(p, arcname=f"{src_dir.name}/{p.relative_to(src_dir).as_posix()}")
    return dst_zip.stat().st_size / (1024.0 * 1024.0)


def quantize_int8_mlmodel(mlmodel: "ct.models.MLModel") -> "ct.models.MLModel":
    import coremltools.optimize.coreml as cto

    op_cfg = cto.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", weight_threshold=2048)
    cfg = cto.OptimizationConfig(global_config=op_cfg)
    return cto.linear_quantize_weights(mlmodel, config=cfg)


def export_checkpoint(
    ckpt_path: Path,
    out_dir: Path,
    v2_local_head: bool = False,
    backbone: str | None = None,
    image_size: int | None = None,
) -> dict[str, object]:
    import coremltools as ct

    out_dir.mkdir(parents=True, exist_ok=True)
    ckpt = torch.load(ckpt_path, map_location="cpu", weights_only=False)
    state = ckpt.get("model", ckpt)
    clean_state = {k.replace("module.", "", 1): v for k, v in state.items()}

    resolved_backbone = str(backbone or ckpt.get("backbone") or ("regnet_y_1_6gf" if any("trunk_output" in k for k in clean_state) else "mobilenet_v3_large"))
    resolved_image_size = int(image_size or ckpt.get("image_size") or (320 if resolved_backbone == "regnet_y_1_6gf" else 256))
    has_local_head = bool(v2_local_head or ckpt.get("enable_local_head") or ("local_head.weight" in clean_state))

    net = AestheticBaseNet(pretrained=False, enable_local_head=has_local_head, backbone=resolved_backbone)
    net.load_state_dict(clean_state, strict=True)
    net.eval()

    wrapper = CoreMLInferenceWrapper(net).eval()
    ex_img = torch.rand(1, 3, resolved_image_size, resolved_image_size, dtype=torch.float32)
    ex_aux = torch.zeros(1, 48, dtype=torch.float32)
    ex_aux[:, 0:12] = 1.0 / 12.0
    ex_aux[:, 12:17] = torch.tensor([[0.05, 0.25, 0.45, 0.70, 0.92]])
    ex_style = torch.tensor([[1.0, 0.0, 0.0]], dtype=torch.float32)

    with torch.no_grad():
        raw_out = wrapper(ex_img, ex_aux, ex_style)
        ref_p52, ref_emb = raw_out[0], raw_out[1]
        assert ref_p52.shape == (1, 52) and torch.isfinite(ref_p52).all()
        assert ref_emb.shape == (1, 256) and torch.isfinite(ref_emb).all()
        if has_local_head:
            ref_local = raw_out[2]
            assert ref_local.shape == (1, 12) and torch.isfinite(ref_local).all()
        traced = torch.jit.trace(wrapper, (ex_img, ex_aux, ex_style))

    inputs = [
        ct.TensorType(name="image", shape=(1, 3, resolved_image_size, resolved_image_size), dtype=np.float32),
        ct.TensorType(name="aux_features", shape=(1, 48), dtype=np.float32),
        ct.TensorType(name="style_weights", shape=(1, 3), dtype=np.float32),
    ]
    outputs = [
        ct.TensorType(name="params_52", dtype=np.float32),
        ct.TensorType(name="embedding_256", dtype=np.float32),
    ]
    if has_local_head:
        outputs.append(ct.TensorType(name="local_scalars", dtype=np.float32))

    fp16_model = ct.convert(
        traced,
        inputs=inputs,
        outputs=outputs,
        convert_to="mlprogram",
        minimum_deployment_target=ct.target.macOS15,
        compute_precision=ct.precision.FLOAT16,
    )
    fp16_model.short_description = f"Phos AestheticBase v3 ({resolved_backbone}, {resolved_image_size}px, local_head={has_local_head})"
    fp16_model.author = "Phos"

    fp16_pkg = out_dir / "AestheticBase_FP16.mlpackage"
    fp16_model.save(str(fp16_pkg))
    fp16_zip = out_dir / "AestheticBase_FP16.mlpackage.zip"
    fp16_mb = zip_dir(fp16_pkg, fp16_zip)

    report: dict[str, object] = {
        "backbone": resolved_backbone,
        "image_size": resolved_image_size,
        "fp16_zip": str(fp16_zip),
        "fp16_zip_mb": round(fp16_mb, 2),
        "v2_local_head": has_local_head,
        "sample_params_52_first6": [round(float(x), 4) for x in ref_p52[0, :6].tolist()],
        "sample_local_scalars_first6": [round(float(x), 4) for x in raw_out[2][0, :6].tolist()] if has_local_head else [],
    }

    try:
        int8_model = quantize_int8_mlmodel(fp16_model)
        int8_pkg = out_dir / "AestheticBase.mlpackage"
        int8_model.save(str(int8_pkg))
        int8_zip = out_dir / "AestheticBase_INT8.mlpackage.zip"
        int8_mb = zip_dir(int8_pkg, int8_zip)
        report["int8_zip"] = str(int8_zip)
        report["int8_zip_mb"] = round(int8_mb, 2)
    except Exception as exc:
        report["int8_error"] = str(exc)

    summary_path = out_dir / "export_report.json"
    summary_path.write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8")
    print("COREML_EXPORT:", json.dumps(report, ensure_ascii=False))
    return report


def main() -> None:
    p = argparse.ArgumentParser(description="Export AestheticBase checkpoint to Core ML mlpackage (FP16 & INT8)")
    p.add_argument("--checkpoint", type=Path, required=True)
    p.add_argument("--out-dir", type=Path, required=True)
    p.add_argument("--v2-local-head", action="store_true", help="Force 12-D semantic local_scalars head")
    p.add_argument("--backbone", type=str, default=None)
    p.add_argument("--image-size", type=int, default=None)
    args = p.parse_args()
    export_checkpoint(
        args.checkpoint,
        args.out_dir,
        v2_local_head=args.v2_local_head,
        backbone=args.backbone,
        image_size=args.image_size,
    )


if __name__ == "__main__":
    main()
