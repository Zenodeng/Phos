#!/usr/bin/env python3
"""Colab L4 / Kaggle 2×T4 端到端训练脚本：AestheticBase v3（可微全局+局部掩膜渲染、连拍一致性损失与语义风格嵌入）。"""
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

from diff_phos_renderer import (
    DifferentiablePhosRenderer,
    _to_linear_torch,
    apply_local_scalars_torch,
    linear_to_oklab_torch,
)
from model_aesthetic_base import AestheticBaseNet, compute_aux_features_torch


class AestheticPairDataset(Dataset):
    def __init__(
        self,
        root: Path,
        split: str,
        image_size: int = 320,
        masks_dir: Path | None = None,
    ) -> None:
        self.root = root
        self.image_size = image_size
        self.masks_dir = masks_dir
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

    def _load_masks(self, src_rel: str) -> torch.Tensor:
        if self.masks_dir is None:
            return torch.zeros(3, self.image_size, self.image_size, dtype=torch.float32)
        npz_path = self.masks_dir / f"{Path(src_rel).stem}.npz"
        if not npz_path.is_file():
            return torch.zeros(3, self.image_size, self.image_size, dtype=torch.float32)
        try:
            with np.load(npz_path) as d:
                sky = d["sky"].astype(np.float32) / 255.0
                subj = d["subject"].astype(np.float32) / 255.0
                face = d["face"].astype(np.float32) / 255.0
                stacked = np.stack([sky, subj, face], axis=0)
            t = torch.from_numpy(stacked).unsqueeze(0)
            if t.shape[-1] != self.image_size or t.shape[-2] != self.image_size:
                t = F.interpolate(t, size=(self.image_size, self.image_size), mode="bilinear", align_corners=False)
            return t.squeeze(0).contiguous()
        except Exception:
            return torch.zeros(3, self.image_size, self.image_size, dtype=torch.float32)

    def __getitem__(self, idx: int) -> dict[str, Any]:
        r = self.rows[idx]
        src = self._load_tensor(r["src_rel"])
        tgt = self._load_tensor(r["tgt_rel"])
        masks = self._load_masks(r["src_rel"])
        face_box = torch.tensor(r["face_box"], dtype=torch.float32)
        params_prior = torch.tensor(r["params_52"], dtype=torch.float32)
        style_id = int(r["style_id"])
        style_oh = torch.zeros(3, dtype=torch.float32)
        style_oh[min(2, max(0, style_id))] = 1.0
        return {
            "src": src,
            "tgt": tgt,
            "masks": masks,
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


def perturb_exposure_wb(
    src: torch.Tensor,
    ev_range: float = 0.40,
    temp_range: float = 10.0,
) -> torch.Tensor:
    """生成轻度曝光/色温扰动视角，模拟连拍中测光和自动白平衡轻微波动。"""
    bsz = src.shape[0]
    device = src.device
    lin = _to_linear_torch(src)
    p98_lin = torch.quantile(lin.flatten(1), 0.98, dim=1)
    max_pos_ev = (-torch.log2(p98_lin.clamp(min=0.40, max=0.95))).clamp(0.0, ev_range)
    u = torch.rand(bsz, device=device)
    d_ev = -ev_range + u * (max_pos_ev + ev_range)
    d_temp = (torch.rand(bsz, device=device) * 2.0 - 1.0) * temp_range
    d_tint = (torch.rand(bsz, device=device) * 2.0 - 1.0) * (temp_range * 0.4)

    target_k = (6500.0 - 25.0 * d_temp).clamp(2000.0, 20000.0)
    d_mired = 1_000_000.0 / target_k - 1_000_000.0 / 6500.0
    gr = torch.exp(0.00332 * d_mired - 0.00458 * d_tint)
    gg = torch.exp(-0.00038 * d_mired + 0.00192 * d_tint)
    gb = torch.exp(-0.00654 * d_mired - 0.00376 * d_tint)
    wb = torch.stack([gr, gg, gb], dim=1).view(bsz, 3, 1, 1)
    lin_aug = (lin * wb * torch.exp2(d_ev).view(bsz, 1, 1, 1)).clamp(0.0, 1.0)
    return torch.where(
        lin_aug <= 0.0031308,
        lin_aug * 12.92,
        1.055 * lin_aug.clamp(min=1e-7).pow(1.0 / 2.4) - 0.055,
    ).clamp(0.0, 1.0)


class TrainStepModule(nn.Module):
    """封装网络预测 + 可微 Phos 全局/局部渲染 + 像素联合损失。"""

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
        identity_norm[0, 26] = 1.0
        reg_weight = torch.ones(1, 52, dtype=torch.float32)
        reg_weight[0, 17:26] = 3.0
        reg_weight[0, 28:52] = 3.0

        local_scale = torch.tensor(
            [0.35, 25.0, 20.0, 25.0, 0.35, 25.0, 20.0, 15.0, 0.30, 17.5, 17.5, 12.5],
            dtype=torch.float32,
        ).view(1, 12)

        self.register_buffer("param_scale", param_scale)
        self.register_buffer("identity_norm", identity_norm)
        self.register_buffer("reg_weight", reg_weight)
        self.register_buffer("local_scale", local_scale)

    def _pixel_loss(self, rendered: torch.Tensor, tgt: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
        lab_pred = linear_to_oklab_torch(_to_linear_torch(rendered))
        lab_tgt = linear_to_oklab_torch(_to_linear_torch(tgt))
        de_map = torch.sqrt(((lab_pred - lab_tgt) ** 2).sum(dim=1) + 1e-8)

        diff_lab = (lab_pred - lab_tgt).abs()
        oklab_loss = (1.0 * diff_lab[:, 0].mean() + 2.6 * diff_lab[:, 1].mean() + 2.6 * diff_lab[:, 2].mean()) * 10.0

        grad_loss = multiscale_grad_loss(lab_pred[:, 0:1], lab_tgt[:, 0:1])
        ssim_vals = ssim_batch(rendered, tgt)
        ssim_loss = (1.0 - ssim_vals).mean()

        A_t, B_t, L_t = lab_tgt[:, 1], lab_tgt[:, 2], lab_tgt[:, 0]
        C_t = torch.sqrt(A_t * A_t + B_t * B_t + 1e-8)
        hue_t = torch.remainder(torch.atan2(B_t, A_t + 1e-7) * (180.0 / math.pi), 360.0)
        skin_w = ((hue_t >= 20.0) & (hue_t <= 75.0) & (C_t >= 0.02) & (C_t <= 0.17) & (L_t >= 0.25) & (L_t <= 0.92)).float()
        skin_den = skin_w.sum(dim=(1, 2)).clamp(min=1.0)
        skin_err = ((1.0 * diff_lab[:, 0] + 2.5 * diff_lab[:, 1] + 2.5 * diff_lab[:, 2]) / 3.0) * skin_w
        skin_l1 = skin_err.sum(dim=(1, 2)) / skin_den
        skin_loss = (skin_l1 * (skin_w.sum(dim=(1, 2)) > 20).float()).mean() * 10.0

        clip_pred = F.relu(rendered - 0.96).pow(2).mean(dim=(1, 2, 3))
        clip_tgt = F.relu(tgt - 0.96).pow(2).mean(dim=(1, 2, 3))
        clip_loss = F.relu(clip_pred - clip_tgt).mean() * 20.0

        dark_m = (L_t < 0.14).float()
        dark_cnt = dark_m.sum(dim=(1, 2))
        dark_den = dark_cnt.clamp(min=1.0)
        dark_valid = (dark_cnt > 25).float()
        L_p = lab_pred[:, 0]
        C_p = torch.sqrt(lab_pred[:, 1] ** 2 + lab_pred[:, 2] ** 2 + 1e-8)
        luma_lift_pen = (F.relu(L_p - L_t - 0.025) * dark_m).sum(dim=(1, 2)) / dark_den
        chroma_fog_pen = (F.relu(C_p - C_t - 0.012) * dark_m).sum(dim=(1, 2)) / dark_den
        dark_loss = ((luma_lift_pen + 2.5 * chroma_fog_pen) * dark_valid).mean() * 12.0

        # 色相保护惩罚（避免蓝天偏青、绿植发黄）
        chroma_ok = ((C_t > 0.05) & (L_t > 0.18) & (L_t < 0.92)).float()
        dot_ab = (lab_pred[:, 1] * A_t + lab_pred[:, 2] * B_t) / (
            (torch.sqrt(lab_pred[:, 1] ** 2 + lab_pred[:, 2] ** 2 + 1e-8) * C_t).clamp(min=1e-5)
        )
        hue_pen = ((1.0 - dot_ab.clamp(-1.0, 1.0)) * chroma_ok).sum(dim=(1, 2)) / chroma_ok.sum(dim=(1, 2)).clamp(min=1.0)
        hue_loss = (hue_pen * (chroma_ok.sum(dim=(1, 2)) > 40).float()).mean() * 6.0

        total = (
            1.0 * oklab_loss
            + 1.0 * grad_loss
            + 0.30 * ssim_loss
            + 0.55 * skin_loss
            + 0.30 * clip_loss
            + 0.40 * dark_loss
            + 0.25 * hue_loss
        )
        batch_de = de_map.mean(dim=(1, 2)) * 100.0
        return total, batch_de, ssim_vals

    def forward(
        self,
        src: torch.Tensor,
        tgt: torch.Tensor,
        aux: torch.Tensor,
        style_oh: torch.Tensor,
        params_prior: torch.Tensor,
        masks: torch.Tensor | None = None,
        prior_weight: float = 0.10,
    ) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor, torch.Tensor, torch.Tensor, torch.Tensor | None]:
        with torch.amp.autocast(device_type=src.device.type, dtype=torch.float16, enabled=src.is_cuda):
            out = self.net(src, aux, style_oh)
        if len(out) == 3:
            params_pred, emb_pred, local_pred = out[0].float(), out[1].float(), out[2].float()
        else:
            params_pred, emb_pred = out[0].float(), out[1].float()
            local_pred = None

        with torch.amp.autocast(device_type=src.device.type, enabled=False):
            rendered_global = self.renderer(src.float(), params_pred)
            global_loss, g_de, g_ssim = self._pixel_loss(rendered_global, tgt.float())

        if local_pred is not None and masks is not None:
            sky_m = masks[:, 0:1]
            subj_m = masks[:, 1:2]
            face_m = masks[:, 2:3]
            rendered_full = apply_local_scalars_torch(rendered_global, local_pred, sky_m, subj_m, face_m)
            full_loss, f_de, f_ssim = self._pixel_loss(rendered_full, tgt)

            # 对掩膜面积 < 1% 的语义区惩罚 local_scalars 趋零，抑制空区幻觉
            area_sky = (sky_m.mean(dim=(1, 2, 3)) < 0.01).float().unsqueeze(1)
            area_subj = (subj_m.mean(dim=(1, 2, 3)) < 0.01).float().unsqueeze(1)
            area_face = (face_m.mean(dim=(1, 2, 3)) < 0.005).float().unsqueeze(1)
            local_norm = local_pred / self.local_scale
            empty_pen = (
                (local_norm[:, 0:4] ** 2 * area_sky).mean()
                + (local_norm[:, 4:8] ** 2 * area_subj).mean()
                + (local_norm[:, 8:12] ** 2 * area_face).mean()
            )
            local_reg = (local_norm ** 2).mean() * 0.03 + empty_pen * 0.15
            pixel_loss = 0.35 * global_loss + 0.65 * full_loss + local_reg
            rendered_out = rendered_full
            batch_de = f_de
            ssim_vals = f_ssim
        else:
            pixel_loss = global_loss
            rendered_out = rendered_global
            batch_de = g_de
            ssim_vals = g_ssim

        p_norm_pred = params_pred / self.param_scale
        p_norm_prior = params_prior / self.param_scale
        prior_huber = F.smooth_l1_loss(p_norm_pred, p_norm_prior, beta=0.35)
        reg_loss = (((p_norm_pred - self.identity_norm) ** 2) * self.reg_weight).mean()

        loss = pixel_loss + float(prior_weight) * prior_huber + 0.025 * reg_loss
        return loss.unsqueeze(0), batch_de, ssim_vals, rendered_out, emb_pred, local_pred


def apply_photometric_augmentation(
    src: torch.Tensor,
    tgt: torch.Tensor,
    masks: torch.Tensor,
    face_box: torch.Tensor,
    params_prior: torch.Tensor,
) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor, torch.Tensor, torch.Tensor]:
    """GPU 批内在线物理一致增广：src/tgt/masks 同步翻转 + 基于高光余量的安全重照明。"""
    bsz = src.shape[0]
    device = src.device
    img = src.clone()
    tgt_out = tgt.clone()
    ms = masks.clone()
    fb = face_box.clone()
    prior = params_prior.clone()

    flip_mask = torch.rand(bsz, device=device) < 0.5
    if flip_mask.any():
        img[flip_mask] = torch.flip(img[flip_mask], dims=[3])
        tgt_out[flip_mask] = torch.flip(tgt_out[flip_mask], dims=[3])
        ms[flip_mask] = torch.flip(ms[flip_mask], dims=[3])
        has_f = fb[:, 0] > 0.5
        fm = flip_mask & has_f
        fb[fm, 1] = (1.0 - fb[fm, 1] - fb[fm, 3]).clamp(0.0, 1.0)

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

    return img, tgt_out, ms, fb, prior


@torch.no_grad()
def evaluate(
    step_mod: nn.Module,
    loader: DataLoader,
    device: torch.device,
    save_grid: Path | None = None,
    use_masks: bool = True,
) -> dict[str, Any]:
    step_mod.eval()
    all_de: list[float] = []
    all_ssim: list[float] = []
    style_des: dict[int, list[float]] = {0: [], 1: [], 2: []}
    clip_excess_count = 0
    total_count = 0
    grid_triples: list[tuple[np.ndarray, np.ndarray, np.ndarray]] = []
    local_abs_acc: list[np.ndarray] = []

    for batch in loader:
        src = batch["src"].to(device, non_blocking=True)
        tgt = batch["tgt"].to(device, non_blocking=True)
        ms = batch["masks"].to(device, non_blocking=True) if use_masks else None
        fb = batch["face_box"].to(device, non_blocking=True)
        style_oh = batch["style_oh"].to(device, non_blocking=True)
        prior = batch["params_prior"].to(device, non_blocking=True)
        sids = batch["style_id"].tolist()

        aux = compute_aux_features_torch(src, fb)
        _, b_de, b_ssim, rendered, _, local_pred = step_mod(src, tgt, aux, style_oh, prior, masks=ms)
        if local_pred is not None:
            local_abs_acc.append(local_pred.abs().cpu().numpy())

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

    local_mean_abs: list[float] = []
    if local_abs_acc:
        cat = np.concatenate(local_abs_acc, axis=0)
        local_mean_abs = [round(float(x), 4) for x in cat.mean(axis=0).tolist()]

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
        "local_scalars_mean_abs": local_mean_abs,
    }


def set_seed(seed: int) -> None:
    random.seed(seed)
    np.random.seed(seed)
    torch.manual_seed(seed)
    torch.cuda.manual_seed_all(seed)


def main() -> None:
    p = argparse.ArgumentParser(description="Train Phos AestheticBase v3 with Differentiable Global+Local Renderer")
    p.add_argument("--data-dir", type=Path, required=True)
    p.add_argument("--out-dir", type=Path, required=True)
    p.add_argument("--masks-dir", type=Path, default=None)
    p.add_argument("--backbone", type=str, default="regnet_y_1_6gf", choices=["regnet_y_1_6gf", "mobilenet_v3_large"])
    p.add_argument("--image-size", type=int, default=320)
    p.add_argument("--enable-local-head", action="store_true")
    p.add_argument("--consistency-weight", type=float, default=0.25)
    p.add_argument("--emb-consistency-weight", type=float, default=0.08)
    p.add_argument("--epochs", type=int, default=40)
    p.add_argument("--stop-after-epoch", type=int, default=0, help="If >0, stop cleanly after this 1-indexed epoch while keeping full scheduler horizon --epochs")
    p.add_argument("--batch-size", type=int, default=48)
    p.add_argument("--workers", type=int, default=4)
    p.add_argument("--patience", type=int, default=10)
    p.add_argument("--seed", type=int, default=20261231)
    p.add_argument("--resume", type=str, default="auto")
    p.add_argument("--no-pretrained", action="store_true")
    p.add_argument("--export-coreml", action="store_true")
    args = p.parse_args()

    set_seed(args.seed)
    args.out_dir.mkdir(parents=True, exist_ok=True)
    device = torch.device("cuda" if torch.cuda.is_available() else ("mps" if torch.backends.mps.is_available() else "cpu"))
    use_local = bool(args.enable_local_head and args.masks_dir is not None and args.masks_dir.is_dir())
    print(
        f"Device={device}, CUDA count={torch.cuda.device_count()}, "
        f"backbone={args.backbone}, image_size={args.image_size}, local_head={use_local}, "
        f"consist_w={args.consistency_weight}, emb_consist_w={args.emb_consistency_weight}",
        flush=True,
    )

    train_ds = AestheticPairDataset(args.data_dir, "train", args.image_size, masks_dir=args.masks_dir if use_local else None)
    val_ds = AestheticPairDataset(args.data_dir, "val", args.image_size, masks_dir=args.masks_dir if use_local else None)
    test_ds = AestheticPairDataset(args.data_dir, "test", args.image_size, masks_dir=args.masks_dir if use_local else None)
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

    net = AestheticBaseNet(pretrained=not args.no_pretrained, enable_local_head=use_local, backbone=args.backbone)
    renderer = DifferentiablePhosRenderer()
    base_step_mod = TrainStepModule(net, renderer).to(device)
    step_mod: nn.Module = base_step_mod
    if device.type == "cuda" and torch.cuda.device_count() > 1:
        step_mod = nn.DataParallel(step_mod)

    base_net = base_step_mod.net
    ema_net = copy.deepcopy(base_net).to(device).eval()
    for p_ema in ema_net.parameters():
        p_ema.requires_grad_(False)
    ema_step_mod: nn.Module = TrainStepModule(ema_net, renderer).to(device)
    if device.type == "cuda" and torch.cuda.device_count() > 1:
        ema_step_mod = nn.DataParallel(ema_step_mod)

    bb_lr = 1.2e-4 if args.backbone == "regnet_y_1_6gf" else 1.5e-4
    optimizer = torch.optim.AdamW([
        {"params": base_net.vis_features.parameters(), "lr": bb_lr},
        {"params": [param for name, param in base_net.named_parameters() if not name.startswith("vis_features.")], "lr": 7e-4},
    ], weight_decay=1e-2)
    use_amp = device.type == "cuda"
    scaler = torch.amp.GradScaler("cuda", enabled=use_amp)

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
        ema_net.load_state_dict(ck.get("ema_model", ck["model"]))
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
        cons_losses: list[float] = []
        prior_w = 0.10 - 0.08 * (float(epoch) / float(max(1, args.epochs - 1)))

        for batch in train_loader:
            src = batch["src"].to(device, non_blocking=True)
            tgt = batch["tgt"].to(device, non_blocking=True)
            ms = batch["masks"].to(device, non_blocking=True) if use_local else None
            fb = batch["face_box"].to(device, non_blocking=True)
            style_oh = batch["style_oh"].to(device, non_blocking=True)
            prior = batch["params_prior"].to(device, non_blocking=True)

            dummy_ms = ms if ms is not None else torch.zeros(src.shape[0], 3, src.shape[2], src.shape[3], device=device)
            src_aug, tgt_aug, ms_aug, fb_aug, prior_aug = apply_photometric_augmentation(src, tgt, dummy_ms, fb, prior)
            ms_in = ms_aug if use_local else None
            mix_mask = torch.rand(src.shape[0], device=device) < 0.15
            if mix_mask.any():
                smooth = torch.tensor([0.34, 0.33, 0.33], device=device, dtype=style_oh.dtype).view(1, 3)
                style_oh = torch.where(mix_mask.unsqueeze(1), 0.88 * style_oh + 0.12 * smooth, style_oh)

            iso_norm = torch.zeros(src.shape[0], device=device)
            is_raw = (torch.rand(src.shape[0], device=device) > 0.3).float()
            aux = compute_aux_features_torch(src_aug, fb_aug, iso_norm=iso_norm, is_raw=is_raw)

            optimizer.zero_grad(set_to_none=True)
            loss_vec, b_de, _, rendered_a, emb_a, _ = step_mod(
                src_aug, tgt_aug, aux, style_oh, prior_aug, masks=ms_in, prior_weight=prior_w
            )
            loss = loss_vec.mean()
            if not torch.isfinite(loss):
                raise RuntimeError(f"Non-finite loss encountered at epoch {epoch + 1} step {global_step}: {loss.item()}")
            main_loss_val = float(loss.item())
            b_de_list = b_de.detach().cpu().tolist()

            use_cons = (args.consistency_weight > 0 or args.emb_consistency_weight > 0) and src.shape[0] >= 4
            half = min(12, src.shape[0] // 2)
            if use_cons:
                ref_ren_a = rendered_a[:half].detach().float()
                ref_emb_a = emb_a[:half].detach().float()
            del loss_vec, b_de, rendered_a, emb_a
            # 先反向释放主前向整张计算图（~7-8 GB），再做连拍一致性反传（梯度累加数学 100% 等价）
            scaler.scale(loss).backward()
            del loss

            c_val = 0.0
            if use_cons:
                src_b = perturb_exposure_wb(src_aug[:half], ev_range=0.40, temp_range=10.0)
                aux_b = compute_aux_features_torch(src_b, fb_aug[:half], iso_norm=iso_norm[:half], is_raw=is_raw[:half])
                with torch.amp.autocast(device_type=device.type, dtype=torch.float16, enabled=use_amp):
                    out_b = base_net(src_b, aux_b, style_oh[:half])
                p52_b, emb_b = out_b[0].float(), out_b[1].float()
                with torch.amp.autocast(device_type=device.type, enabled=False):
                    ren_b = renderer(src_b.float(), p52_b)
                    if len(out_b) == 3 and ms_in is not None:
                        ren_b = apply_local_scalars_torch(ren_b, out_b[2].float(), ms_in[:half, 0:1], ms_in[:half, 1:2], ms_in[:half, 2:3])
                    lab_a = linear_to_oklab_torch(_to_linear_torch(ref_ren_a))
                    lab_b = linear_to_oklab_torch(_to_linear_torch(ren_b.float()))
                    cons_img = (lab_a - lab_b).abs().mean() * 10.0
                    cons_emb = (1.0 - (ref_emb_a * emb_b).sum(dim=1)).mean()
                    cons_total = args.consistency_weight * cons_img + args.emb_consistency_weight * cons_emb
                if not torch.isfinite(cons_total):
                    raise RuntimeError(f"Non-finite consistency loss at epoch {epoch + 1} step {global_step}: {cons_total.item()}")
                c_val = float(cons_total.item())
                scaler.scale(cons_total).backward()
                del cons_total, ren_b, out_b, ref_ren_a, ref_emb_a, lab_a, lab_b, src_b, aux_b

            scaler.unscale_(optimizer)
            torch.nn.utils.clip_grad_norm_(base_net.parameters(), max_norm=2.0)
            scaler.step(optimizer)
            scaler.update()
            scheduler.step()

            decay = min(0.992, float(global_step + 1) / float(global_step + 10))
            with torch.no_grad():
                for p_ema, p_cur in zip(ema_net.parameters(), base_net.parameters()):
                    p_ema.mul_(decay).add_(p_cur.data, alpha=1.0 - decay)
                for b_ema, b_cur in zip(ema_net.buffers(), base_net.buffers()):
                    b_ema.copy_(b_cur)
            global_step += 1

            losses.append(main_loss_val + c_val)
            cons_losses.append(c_val)
            train_des.extend(b_de_list)

        val_metrics = evaluate(ema_step_mod, val_loader, device, save_grid=tmp_val_grid, use_masks=use_local)
        val_de = float(val_metrics["mean_dE"])
        dt = time.time() - t0
        improved = val_de < best_val_de
        if improved:
            best_val_de = val_de
            no_improve_epochs = 0
            torch.save({
                "epoch": epoch,
                "backbone": args.backbone,
                "image_size": args.image_size,
                "enable_local_head": use_local,
                "model": ema_net.state_dict(),
                "val_metrics": val_metrics,
            }, best_ckpt)
            if tmp_val_grid.is_file():
                tmp_val_grid.replace(best_val_grid)
        else:
            no_improve_epochs += 1

        print(
            f"[Epoch {epoch + 1:02d}/{args.epochs:02d}] {dt:.1f}s | prior_w={prior_w:.3f} | "
            f"loss={np.mean(losses):.4f} cons={np.mean(cons_losses):.4f} train_dE={np.mean(train_des):.3f} | "
            f"ema_val_dE={val_de:.3f} (med={val_metrics['median_dE']:.3f}) "
            f"SSIM={val_metrics['mean_SSIM']:.4f} overexp={val_metrics['overexposure_rate']:.3f}"
            + (" *BEST*" if improved else f" (patience {no_improve_epochs}/{args.patience})"),
            flush=True,
        )

        torch.save({
            "epoch": epoch,
            "global_step": global_step,
            "backbone": args.backbone,
            "image_size": args.image_size,
            "enable_local_head": use_local,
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
        if args.stop_after_epoch > 0 and (epoch + 1) >= args.stop_after_epoch:
            print(f"Reached stop_after_epoch={args.stop_after_epoch}, exiting cleanly for resume.", flush=True)
            return

    tmp_val_grid.unlink(missing_ok=True)

    if best_ckpt.is_file():
        best_state = torch.load(best_ckpt, map_location="cpu", weights_only=False)["model"]
        ema_net.load_state_dict(best_state)
    test_metrics = evaluate(ema_step_mod, test_loader, device, save_grid=args.out_dir / "test_preview_grid.jpg", use_masks=use_local)
    test_global_metrics = evaluate(ema_step_mod, test_loader, device, save_grid=None, use_masks=False)
    summary = {
        "backbone": args.backbone,
        "image_size": args.image_size,
        "enable_local_head": use_local,
        "best_val_mean_dE": round(best_val_de, 3),
        "test_metrics": test_metrics,
        "test_global_only_metrics": test_global_metrics,
    }
    (args.out_dir / "metrics_summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False), encoding="utf-8")
    print("FINAL_TEST:", json.dumps(summary, ensure_ascii=False), flush=True)

    if args.export_coreml and best_ckpt.is_file():
        from export_coreml_aesthetic import export_checkpoint
        export_checkpoint(
            best_ckpt,
            args.out_dir / "coreml",
            v2_local_head=use_local,
            backbone=args.backbone,
            image_size=args.image_size,
        )


if __name__ == "__main__":
    main()
