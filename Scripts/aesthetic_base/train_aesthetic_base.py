#!/usr/bin/env python3
"""Kaggle 2×T4 / Colab L4 端到端训练脚本：使用可微 Phos 渲染层与像素级联合损失训练 `AestheticBase`。"""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import copy
import json
import math
import os
import random
import time
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image, ImageDraw, ImageStat
import torch
import torch.nn as nn
import torch.nn.functional as F
from torch.utils.data import DataLoader, Dataset, WeightedRandomSampler

from diff_phos_renderer import DifferentiablePhosRenderer, _to_linear_torch, linear_to_oklab_torch
from model_aesthetic_base import AestheticBaseNet, compute_aux_features_torch


class AestheticPairDataset(Dataset):
    def __init__(self, root: Path, split: str, image_size: int = 256) -> None:
        self.root = root
        self.image_size = image_size
        manifest = root / "manifest.jsonl"
        self.rows: list[dict[str, Any]] = []
        for line in manifest.read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            r = json.loads(line)
            if r.get("split") == split:
                self.rows.append(r)

    def __len__(self) -> int:
        return len(self.rows)

    def compute_sample_weights(self) -> list[float]:
        """为暗光/低照度与欠曝样本提升采样权重，增强夜景抗雾与提亮稳健性。"""
        def _row_weight(row: dict[str, Any]) -> float:
            label = str(row.get("style_label", ""))
            if "underexposed" in label:
                return 2.2
            try:
                with Image.open(self.root / row["src_rel"]) as im:
                    im = im.convert("RGB")
                    st = ImageStat.Stat(im).mean
                    luma = (0.2126 * st[0] + 0.7152 * st[1] + 0.0722 * st[2]) / 255.0
                    return 2.2 if luma < 0.25 else 1.0
            except Exception:
                return 1.0

        with ThreadPoolExecutor(max_workers=min(8, os.cpu_count() or 4)) as pool:
            return list(pool.map(_row_weight, self.rows))

    def _load_tensor(self, rel_path: str) -> torch.Tensor:
        with Image.open(self.root / rel_path) as im:
            im = im.convert("RGB")
            if im.size != (self.image_size, self.image_size):
                im = im.resize((self.image_size, self.image_size), Image.Resampling.BILINEAR)
            arr = np.asarray(im, dtype=np.float32) / 255.0
            return torch.from_numpy(arr).permute(2, 0, 1).contiguous()

    def __getitem__(self, idx: int) -> dict[str, Any]:
        r = self.rows[idx]
        src = self._load_tensor(r["src_rel"])
        tgt = self._load_tensor(r["tgt_rel"])
        face_box = torch.tensor(r["face_box"], dtype=torch.float32)
        params_prior = torch.tensor(r["params_52"], dtype=torch.float32)
        style_id = int(r["style_id"])
        style_oh = torch.zeros(3, dtype=torch.float32)
        style_oh[min(2, max(0, style_id))] = 1.0
        return {
            "src": src,
            "tgt": tgt,
            "face_box": face_box,
            "params_prior": params_prior,
            "style_oh": style_oh,
            "style_id": style_id,
        }


def ssim_batch(x: torch.Tensor, y: torch.Tensor) -> torch.Tensor:
    """简化快速块级 SSIM（window=7, float32，返回每张图 SSIM ∈ [-1, 1]）。"""
    lw = torch.tensor([0.2126, 0.7152, 0.0722], device=x.device, dtype=x.dtype).view(1, 3, 1, 1)
    yx = (x * lw).sum(dim=1, keepdim=True)
    yy = (y * lw).sum(dim=1, keepdim=True)
    mx = F.avg_pool2d(yx, kernel_size=7, stride=1, padding=3)
    my = F.avg_pool2d(yy, kernel_size=7, stride=1, padding=3)
    vx = (F.avg_pool2d(yx * yx, 7, 1, 3) - mx * mx).clamp(min=0.0)
    vy = (F.avg_pool2d(yy * yy, 7, 1, 3) - my * my).clamp(min=0.0)
    cov = F.avg_pool2d(yx * yy, 7, 1, 3) - mx * my
    c1, c2 = 0.01 ** 2, 0.03 ** 2
    num = (2.0 * mx * my + c1) * (2.0 * cov + c2)
    den = (mx * mx + my * my + c1) * (vx + vy + c2)
    return (num / den.clamp(min=1e-6)).mean(dim=(1, 2, 3))


def _grad_l1(p_l: torch.Tensor, t_l: torch.Tensor) -> torch.Tensor:
    dx_p = p_l[:, :, :, 1:] - p_l[:, :, :, :-1]
    dx_t = t_l[:, :, :, 1:] - t_l[:, :, :, :-1]
    dy_p = p_l[:, :, 1:, :] - p_l[:, :, :-1, :]
    dy_t = t_l[:, :, 1:, :] - t_l[:, :, :-1, :]
    return 0.5 * ((dx_p - dx_t).abs().mean() + (dy_p - dy_t).abs().mean())


def multiscale_grad_loss(pred_l: torch.Tensor, tgt_l: torch.Tensor) -> torch.Tensor:
    """多尺度亮度梯度保真损失：直接惩罚对比发平、局部发灰。"""
    p2 = F.avg_pool2d(pred_l, kernel_size=2, stride=2)
    t2 = F.avg_pool2d(tgt_l, kernel_size=2, stride=2)
    return (0.5 * _grad_l1(pred_l, tgt_l) + 0.5 * _grad_l1(p2, t2)) * 8.0


class TrainStepModule(nn.Module):
    """封装网络预测 + 可微 Phos 渲染 + 像素联合损失，天然适配 `nn.DataParallel` 与单卡 L4。"""

    def __init__(self, net: AestheticBaseNet, renderer: DifferentiablePhosRenderer) -> None:
        super().__init__()
        self.net = net
        self.renderer = renderer

        param_scale = torch.tensor(
            [2.0, 40.0, 30.0, 45.0, 20.0, 45.0, 75.0, 70.0, 45.0, 35.0, 38.0, 24.0]
            + [0.35] * 5
            + [14.0, 14.0, 8.0] * 3
            + [50.0, 50.0]
            + [18.0, 32.0, 22.0] * 8,
            dtype=torch.float32,
        ).view(1, 52)
        identity_norm = torch.zeros(1, 52, dtype=torch.float32)
        identity_norm[0, 12:17] = torch.tensor([0.0, 0.25, 0.5, 0.75, 1.0], dtype=torch.float32) / 0.35
        identity_norm[0, 26] = 1.0  # gradeBlend 50 / 50
        reg_weight = torch.ones(1, 52, dtype=torch.float32)
        reg_weight[0, 17:26] = 3.0  # 严厉约束三轮调色防暗部染脏色
        reg_weight[0, 28:52] = 3.0  # 克制 HSL 自由度优先走主影调

        self.register_buffer("param_scale", param_scale)
        self.register_buffer("identity_norm", identity_norm)
        self.register_buffer("reg_weight", reg_weight)

    def forward(
        self,
        src: torch.Tensor,
        tgt: torch.Tensor,
        aux: torch.Tensor,
        style_oh: torch.Tensor,
        params_prior: torch.Tensor,
        prior_weight: float = 0.10,
    ) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor, torch.Tensor]:
        params_pred, _ = self.net(src, aux, style_oh)
        rendered = self.renderer(src, params_pred)

        lab_pred = linear_to_oklab_torch(_to_linear_torch(rendered))
        lab_tgt = linear_to_oklab_torch(_to_linear_torch(tgt))
        de_map = torch.sqrt(((lab_pred - lab_tgt) ** 2).sum(dim=1) + 1e-8)

        # 1) OKLab 通道重加权（提高 a/b 色度 2.6x 权重，强化白平衡纠偏）
        diff_lab = (lab_pred - lab_tgt).abs()
        oklab_loss = (1.0 * diff_lab[:, 0].mean() + 2.6 * diff_lab[:, 1].mean() + 2.6 * diff_lab[:, 2].mean()) * 10.0

        # 2) 多尺度亮度梯度保真 + SSIM
        grad_loss = multiscale_grad_loss(lab_pred[:, 0:1], lab_tgt[:, 0:1])
        ssim_vals = ssim_batch(rendered, tgt)
        ssim_loss = (1.0 - ssim_vals).mean()

        # 3) 肤色掩膜精准保护（同样放大 a/b 权重防黄绿偏色）
        A_t, B_t, L_t = lab_tgt[:, 1], lab_tgt[:, 2], lab_tgt[:, 0]
        C_t = torch.sqrt(A_t * A_t + B_t * B_t + 1e-8)
        hue_t = torch.remainder(torch.atan2(B_t, A_t + 1e-7) * (180.0 / math.pi), 360.0)
        skin_w = ((hue_t >= 20.0) & (hue_t <= 75.0) & (C_t >= 0.02) & (C_t <= 0.17) & (L_t >= 0.25) & (L_t <= 0.92)).float()
        skin_den = skin_w.sum(dim=(1, 2)).clamp(min=1.0)
        skin_err = ((1.0 * diff_lab[:, 0] + 2.5 * diff_lab[:, 1] + 2.5 * diff_lab[:, 2]) / 3.0) * skin_w
        skin_l1 = skin_err.sum(dim=(1, 2)) / skin_den
        skin_loss = (skin_l1 * (skin_w.sum(dim=(1, 2)) > 20).float()).mean() * 10.0

        # 4) 校准高光死白惩罚（不过度压暗正常亮背景/天空）
        clip_pred = F.relu(rendered - 0.96).pow(2).mean(dim=(1, 2, 3))
        clip_tgt = F.relu(tgt - 0.96).pow(2).mean(dim=(1, 2, 3))
        clip_loss = F.relu(clip_pred - clip_tgt).mean() * 20.0

        # 5) 暗部黑位与杂色防护损失（杜绝夜景抬灰起红雾）
        dark_m = (L_t < 0.14).float()
        dark_cnt = dark_m.sum(dim=(1, 2))
        dark_den = dark_cnt.clamp(min=1.0)
        dark_valid = (dark_cnt > 25).float()
        L_p = lab_pred[:, 0]
        C_p = torch.sqrt(lab_pred[:, 1] ** 2 + lab_pred[:, 2] ** 2 + 1e-8)
        luma_lift_pen = (F.relu(L_p - L_t - 0.025) * dark_m).sum(dim=(1, 2)) / dark_den
        chroma_fog_pen = (F.relu(C_p - C_t - 0.012) * dark_m).sum(dim=(1, 2)) / dark_den
        dark_loss = ((luma_lift_pen + 2.5 * chroma_fog_pen) * dark_valid).mean() * 12.0

        # 6) 退火先验引导 + 调色克制正则
        p_norm_pred = params_pred / self.param_scale
        p_norm_prior = params_prior / self.param_scale
        prior_huber = F.smooth_l1_loss(p_norm_pred, p_norm_prior, beta=0.35)
        reg_loss = (((p_norm_pred - self.identity_norm) ** 2) * self.reg_weight).mean()

        loss = (
            1.0 * oklab_loss
            + 1.0 * grad_loss
            + 0.30 * ssim_loss
            + 0.55 * skin_loss
            + 0.30 * clip_loss
            + 0.40 * dark_loss
            + float(prior_weight) * prior_huber
            + 0.025 * reg_loss
        )
        batch_de = de_map.mean(dim=(1, 2)) * 100.0
        return loss.unsqueeze(0), batch_de, ssim_vals, rendered


def apply_photometric_augmentation(
    src: torch.Tensor,
    tgt: torch.Tensor,
    face_box: torch.Tensor,
    params_prior: torch.Tensor,
) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor, torch.Tensor]:
    """GPU 批内在线物理一致增广：src 与 tgt 严格同步水平翻转 + 基于高光余量的安全重照明。"""
    bsz = src.shape[0]
    device = src.device
    img = src.clone()
    tgt_out = tgt.clone()
    fb = face_box.clone()
    prior = params_prior.clone()

    # 1) 水平翻转 p=0.5（src 与 tgt 同步翻转，并同步翻转 Vision 坐标 x = 1 - x - w）
    flip_mask = torch.rand(bsz, device=device) < 0.5
    if flip_mask.any():
        img[flip_mask] = torch.flip(img[flip_mask], dims=[3])
        tgt_out[flip_mask] = torch.flip(tgt_out[flip_mask], dims=[3])
        has_f = fb[:, 0] > 0.5
        fm = flip_mask & has_f
        fb[fm, 1] = (1.0 - fb[fm, 1] - fb[fm, 3]).clamp(0.0, 1.0)

    # 2) 高光余量感知的物理安全重照明 p=0.45（避免高光死白硬截断）
    aug_mask = torch.rand(bsz, device=device) < 0.45
    if aug_mask.any():
        lin = _to_linear_torch(img)
        p98_lin = torch.quantile(lin.flatten(1), 0.98, dim=1)
        max_pos_ev = (-torch.log2(p98_lin.clamp(min=0.35, max=0.95))).clamp(0.0, 0.55)
        u_ev = torch.rand(bsz, device=device)
        d_ev = (-0.75 + u_ev * (max_pos_ev + 0.75)) * aug_mask.float()
        d_temp = (torch.rand(bsz, device=device) * 28.0 - 14.0) * aug_mask.float()
        d_tint = (torch.rand(bsz, device=device) * 16.0 - 8.0) * aug_mask.float()

        target_k = (6500.0 - 25.0 * d_temp).clamp(2000.0, 20000.0)
        d_mired = 1_000_000.0 / target_k - 1_000_000.0 / 6500.0
        gr = torch.exp(0.00332 * d_mired - 0.00458 * d_tint)
        gg = torch.exp(-0.00038 * d_mired + 0.00192 * d_tint)
        gb = torch.exp(-0.00654 * d_mired - 0.00376 * d_tint)
        wb = torch.stack([gr, gg, gb], dim=1).view(bsz, 3, 1, 1)
        lin_aug = (lin * wb * torch.exp2(d_ev).view(bsz, 1, 1, 1)).clamp(0.0, 1.0)

        a = lin_aug
        img = torch.where(a <= 0.0031308, a * 12.92, 1.055 * a.clamp(min=1e-7).pow(1.0 / 2.4) - 0.055).clamp(0.0, 1.0)
        prior[:, 0] = (prior[:, 0] - d_ev).clamp(-2.0, 2.0)
        prior[:, 1] = (prior[:, 1] - d_temp).clamp(-40.0, 40.0)
        prior[:, 2] = (prior[:, 2] - d_tint).clamp(-30.0, 30.0)

    return img, tgt_out, fb, prior


@torch.no_grad()
def evaluate(
    step_mod: nn.Module,
    loader: DataLoader,
    device: torch.device,
    save_grid: Path | None = None,
) -> dict[str, Any]:
    step_mod.eval()
    all_de: list[float] = []
    all_ssim: list[float] = []
    style_des: dict[int, list[float]] = {0: [], 1: [], 2: []}
    clip_excess_count = 0
    total_count = 0
    grid_triples: list[tuple[np.ndarray, np.ndarray, np.ndarray]] = []

    for batch in loader:
        src = batch["src"].to(device, non_blocking=True)
        tgt = batch["tgt"].to(device, non_blocking=True)
        fb = batch["face_box"].to(device, non_blocking=True)
        style_oh = batch["style_oh"].to(device, non_blocking=True)
        prior = batch["params_prior"].to(device, non_blocking=True)
        sids = batch["style_id"].tolist()

        aux = compute_aux_features_torch(src, fb)
        _, b_de, b_ssim, rendered = step_mod(src, tgt, aux, style_oh, prior)

        for i, (de_v, ss_v, sid) in enumerate(zip(b_de.tolist(), b_ssim.tolist(), sids)):
            all_de.append(de_v)
            all_ssim.append(ss_v)
            style_des.setdefault(sid, []).append(de_v)
            pred_clip = float((rendered[i].max(dim=0).values > 0.985).float().mean().item())
            tgt_clip = float((tgt[i].max(dim=0).values > 0.985).float().mean().item())
            if pred_clip - tgt_clip > 0.02:
                clip_excess_count += 1
            total_count += 1
            if save_grid is not None and len(grid_triples) < 8:
                def to_u8(t: torch.Tensor) -> np.ndarray:
                    return (t.clamp(0.0, 1.0).permute(1, 2, 0).cpu().numpy() * 255.0).round().astype(np.uint8)
                grid_triples.append((to_u8(src[i]), to_u8(rendered[i]), to_u8(tgt[i])))

    if save_grid is not None and grid_triples:
        sz = grid_triples[0][0].shape[0]
        canvas = Image.new("RGB", (sz * 3, sz * len(grid_triples)))
        draw = ImageDraw.Draw(canvas)
        for row_idx, (a, b, c) in enumerate(grid_triples):
            y = row_idx * sz
            canvas.paste(Image.fromarray(a), (0, y))
            canvas.paste(Image.fromarray(b), (sz, y))
            canvas.paste(Image.fromarray(c), (sz * 2, y))
            draw.text((8, y + 6), "Source", fill=(255, 255, 0))
            draw.text((sz + 8, y + 6), "Pred", fill=(0, 255, 180))
            draw.text((sz * 2 + 8, y + 6), "Expert GT", fill=(255, 200, 100))
        canvas.save(save_grid, quality=90)

    return {
        "count": total_count,
        "mean_dE": round(float(np.mean(all_de)), 3),
        "median_dE": round(float(np.median(all_de)), 3),
        "mean_SSIM": round(float(np.mean(all_ssim)), 4),
        "overexposure_rate": round(clip_excess_count / max(1, total_count), 4),
        "style_mean_dE": {
            "fivek_expertC": round(float(np.mean(style_des[0])), 3) if style_des[0] else None,
            "ppr10k_commercial": round(float(np.mean(style_des[1])), 3) if style_des[1] else None,
            "ppr10k_natural": round(float(np.mean(style_des[2])), 3) if style_des[2] else None,
        },
    }


def set_seed(seed: int) -> None:
    random.seed(seed)
    np.random.seed(seed)
    torch.manual_seed(seed)
    torch.cuda.manual_seed_all(seed)


def main() -> None:
    p = argparse.ArgumentParser(description="Train Phos AestheticBase v2 with Differentiable Renderer")
    p.add_argument("--data-dir", type=Path, required=True)
    p.add_argument("--out-dir", type=Path, required=True)
    p.add_argument("--epochs", type=int, default=40)
    p.add_argument("--batch-size", type=int, default=64)
    p.add_argument("--workers", type=int, default=4)
    p.add_argument("--patience", type=int, default=10)
    p.add_argument("--seed", type=int, default=20261213)
    p.add_argument("--resume", type=str, default="auto")
    p.add_argument("--no-pretrained", action="store_true")
    p.add_argument("--export-coreml", action="store_true")
    args = p.parse_args()

    set_seed(args.seed)
    args.out_dir.mkdir(parents=True, exist_ok=True)
    device = torch.device("cuda" if torch.cuda.is_available() else ("mps" if torch.backends.mps.is_available() else "cpu"))
    print(f"Device={device}, CUDA count={torch.cuda.device_count()}", flush=True)

    train_ds = AestheticPairDataset(args.data_dir, "train", 256)
    val_ds = AestheticPairDataset(args.data_dir, "val", 256)
    test_ds = AestheticPairDataset(args.data_dir, "test", 256)
    print(f"Dataset splits: train={len(train_ds)}, val={len(val_ds)}, test={len(test_ds)}", flush=True)

    train_weights = train_ds.compute_sample_weights()
    dark_oversampled = sum(1 for w in train_weights if w > 1.1)
    print(f"Dark/underexposed oversampled pairs (2.2x): {dark_oversampled}/{len(train_weights)}", flush=True)
    train_sampler = WeightedRandomSampler(train_weights, num_samples=len(train_weights), replacement=True)

    pin = device.type == "cuda"
    persist = args.workers > 0
    train_loader = DataLoader(
        train_ds, batch_size=args.batch_size, sampler=train_sampler,
        num_workers=args.workers, pin_memory=pin, drop_last=True, persistent_workers=persist,
    )
    val_loader = DataLoader(
        val_ds, batch_size=args.batch_size, shuffle=False,
        num_workers=args.workers, pin_memory=pin, persistent_workers=persist,
    )
    test_loader = DataLoader(
        test_ds, batch_size=args.batch_size, shuffle=False,
        num_workers=args.workers, pin_memory=pin, persistent_workers=persist,
    )

    net = AestheticBaseNet(pretrained=not args.no_pretrained)
    renderer = DifferentiablePhosRenderer()
    step_mod: nn.Module = TrainStepModule(net, renderer).to(device)
    if device.type == "cuda" and torch.cuda.device_count() > 1:
        step_mod = nn.DataParallel(step_mod)

    base_net = step_mod.module.net if isinstance(step_mod, nn.DataParallel) else step_mod.net
    ema_net = copy.deepcopy(base_net).to(device).eval()
    for p_ema in ema_net.parameters():
        p_ema.requires_grad_(False)
    ema_step_mod: nn.Module = TrainStepModule(ema_net, renderer).to(device)
    if device.type == "cuda" and torch.cuda.device_count() > 1:
        ema_step_mod = nn.DataParallel(ema_step_mod)

    optimizer = torch.optim.AdamW([
        {"params": base_net.vis_features.parameters(), "lr": 1.5e-4},
        {"params": [param for name, param in base_net.named_parameters() if not name.startswith("vis_features.")], "lr": 8e-4},
    ], weight_decay=1e-2)

    total_steps = max(1, args.epochs * len(train_loader))
    warmup_steps = min(total_steps // 10, 2 * len(train_loader))

    def lr_lambda(step: int) -> float:
        if step < warmup_steps:
            return float(step + 1) / float(max(1, warmup_steps))
        prog = float(step - warmup_steps) / float(max(1, total_steps - warmup_steps))
        return 0.05 + 0.95 * 0.5 * (1.0 + math.cos(math.pi * prog))

    scheduler = torch.optim.lr_scheduler.LambdaLR(optimizer, lr_lambda)

    last_ckpt = args.out_dir / "last_checkpoint.pt"
    best_ckpt = args.out_dir / "best_aesthetic_base.pt"
    tmp_val_grid = args.out_dir / "_tmp_val_preview_grid.jpg"
    best_val_grid = args.out_dir / "val_preview_grid.jpg"
    start_epoch = 0
    global_step = 0
    best_val_de = float("inf")
    no_improve_epochs = 0

    if args.resume == "auto" and last_ckpt.is_file():
        ck = torch.load(last_ckpt, map_location="cpu", weights_only=False)
        base_net.load_state_dict(ck["model"])
        if "ema_model" in ck:
            ema_net.load_state_dict(ck["ema_model"])
        else:
            ema_net.load_state_dict(ck["model"])
        optimizer.load_state_dict(ck["optimizer"])
        scheduler.load_state_dict(ck["scheduler"])
        start_epoch = int(ck["epoch"]) + 1
        global_step = int(ck.get("global_step", start_epoch * len(train_loader)))
        best_val_de = float(ck.get("best_val_de", best_val_de))
        no_improve_epochs = int(ck.get("no_improve_epochs", 0))
        print(f"Resumed from epoch {start_epoch}, best_val_dE={best_val_de:.3f}", flush=True)

    for epoch in range(start_epoch, args.epochs):
        t0 = time.time()
        step_mod.train()
        losses: list[float] = []
        train_des: list[float] = []
        prior_w = 0.10 - 0.08 * (float(epoch) / float(max(1, args.epochs - 1)))

        for batch in train_loader:
            src = batch["src"].to(device, non_blocking=True)
            tgt = batch["tgt"].to(device, non_blocking=True)
            fb = batch["face_box"].to(device, non_blocking=True)
            style_oh = batch["style_oh"].to(device, non_blocking=True)
            prior = batch["params_prior"].to(device, non_blocking=True)

            src_aug, tgt_aug, fb_aug, prior_aug = apply_photometric_augmentation(src, tgt, fb, prior)
            mix_mask = torch.rand(src.shape[0], device=device) < 0.15
            if mix_mask.any():
                smooth = torch.tensor([0.34, 0.33, 0.33], device=device, dtype=style_oh.dtype).view(1, 3)
                style_oh = torch.where(mix_mask.unsqueeze(1), 0.88 * style_oh + 0.12 * smooth, style_oh)

            iso_norm = torch.zeros(src.shape[0], device=device)
            is_raw = (torch.rand(src.shape[0], device=device) > 0.3).float()
            aux = compute_aux_features_torch(src_aug, fb_aug, iso_norm=iso_norm, is_raw=is_raw)

            optimizer.zero_grad(set_to_none=True)
            loss_vec, b_de, _, _ = step_mod(src_aug, tgt_aug, aux, style_oh, prior_aug, prior_weight=prior_w)
            loss = loss_vec.mean()
            loss.backward()
            torch.nn.utils.clip_grad_norm_(base_net.parameters(), max_norm=2.0)
            optimizer.step()
            scheduler.step()

            decay = min(0.992, float(global_step + 1) / float(global_step + 10))
            with torch.no_grad():
                for p_ema, p_cur in zip(ema_net.parameters(), base_net.parameters()):
                    p_ema.mul_(decay).add_(p_cur.data, alpha=1.0 - decay)
                for b_ema, b_cur in zip(ema_net.buffers(), base_net.buffers()):
                    b_ema.copy_(b_cur)
            global_step += 1

            losses.append(float(loss.item()))
            train_des.extend(b_de.detach().tolist())

        val_metrics = evaluate(ema_step_mod, val_loader, device, save_grid=tmp_val_grid)
        val_de = float(val_metrics["mean_dE"])
        dt = time.time() - t0
        improved = val_de < best_val_de
        if improved:
            best_val_de = val_de
            no_improve_epochs = 0
            torch.save({"epoch": epoch, "model": ema_net.state_dict(), "val_metrics": val_metrics}, best_ckpt)
            if tmp_val_grid.is_file():
                tmp_val_grid.replace(best_val_grid)
        else:
            no_improve_epochs += 1

        print(
            f"[Epoch {epoch + 1:02d}/{args.epochs:02d}] {dt:.1f}s | prior_w={prior_w:.3f} | "
            f"loss={np.mean(losses):.4f} train_dE={np.mean(train_des):.3f} | "
            f"ema_val_dE={val_de:.3f} (med={val_metrics['median_dE']:.3f}) "
            f"SSIM={val_metrics['mean_SSIM']:.4f} overexp={val_metrics['overexposure_rate']:.3f}"
            + (" *BEST*" if improved else f" (patience {no_improve_epochs}/{args.patience})"),
            flush=True,
        )

        torch.save({
            "epoch": epoch,
            "global_step": global_step,
            "model": base_net.state_dict(),
            "ema_model": ema_net.state_dict(),
            "optimizer": optimizer.state_dict(),
            "scheduler": scheduler.state_dict(),
            "best_val_de": best_val_de,
            "no_improve_epochs": no_improve_epochs,
        }, last_ckpt)

        if args.patience > 0 and no_improve_epochs >= args.patience:
            print(f"Early stopping triggered at epoch {epoch + 1} (best_val_dE={best_val_de:.3f}).", flush=True)
            break

    tmp_val_grid.unlink(missing_ok=True)

    # 使用最佳 EMA 权重评估未见 Test 集
    if best_ckpt.is_file():
        best_state = torch.load(best_ckpt, map_location="cpu", weights_only=False)["model"]
        ema_net.load_state_dict(best_state)
    test_metrics = evaluate(ema_step_mod, test_loader, device, save_grid=args.out_dir / "test_preview_grid.jpg")
    summary = {"best_val_mean_dE": round(best_val_de, 3), "test_metrics": test_metrics}
    (args.out_dir / "metrics_summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False), encoding="utf-8")
    print("FINAL_TEST:", json.dumps(summary, ensure_ascii=False), flush=True)

    if args.export_coreml and best_ckpt.is_file():
        from export_coreml_aesthetic import export_checkpoint
        export_checkpoint(best_ckpt, args.out_dir / "coreml")


if __name__ == "__main__":
    main()
