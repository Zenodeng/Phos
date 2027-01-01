#!/usr/bin/env python3
"""AestheticBase v3 通用审美底座神经网络定义 + 与 Swift 1:1 严格对齐的 GPU 48 维辅助特征提取器。

支持骨干网络：
  - regnet_y_1_6gf (v3 默认，IMAGENET1K_V2，纯卷积+SE，Core ML/ANE 极速且表达力强)
  - mobilenet_v3_large (v1/v2 历史兼容)
"""
from __future__ import annotations

import math
import torch
import torch.nn as nn
import torch.nn.functional as F
import torchvision.models as tv_models

from diff_phos_renderer import LUMA_W, linear_to_oklab_torch


def compute_aux_features_torch(
    img_srgb: torch.Tensor,
    face_boxes: torch.Tensor,
    iso_norm: torch.Tensor | None = None,
    is_raw: torch.Tensor | None = None,
) -> torch.Tensor:
    """与 Swift `NeuralAestheticEngine.extractInputs` 严格一致的 48 维辅助特征 [B, 48]。

    Args:
        img_srgb: [B, 3, H, W] float32 in [0, 1] (top-down H×W)
        face_boxes: [B, 5] = [has_face, minX, minY, width, height] (Vision 原点左下角归一化坐标)
    """
    bsz, _, hh, ww = img_srgb.shape
    device = img_srgb.device
    img = img_srgb.float().clamp(0.0, 1.0)
    if iso_norm is None:
        iso_norm = torch.zeros(bsz, device=device, dtype=torch.float32)
    if is_raw is None:
        is_raw = torch.ones(bsz, device=device, dtype=torch.float32)

    lw = torch.tensor(LUMA_W, device=device, dtype=torch.float32).view(1, 3, 1, 1)
    y = (img * lw).sum(dim=1).view(bsz, -1)  # [B, HW]
    n_pix = y.shape[1]

    # 1) 12 档感知亮度直方图 [B, 12]
    bin_idx = (y * 12.0).floor().long().clamp(0, 11)
    hist = torch.zeros(bsz, 12, device=device, dtype=torch.float32)
    hist.scatter_add_(1, bin_idx, torch.ones_like(y))
    hist = hist / float(max(1, n_pix))

    # 2) 5 个亮度分位点 [p05, p25, p50, p75, p95]
    y_sorted, _ = torch.sort(y, dim=1)
    q_idx = [min(n_pix - 1, max(0, int(round((n_pix - 1) * q)))) for q in (0.05, 0.25, 0.50, 0.75, 0.95)]
    quantiles = y_sorted[:, q_idx]  # [B, 5]

    # 3) 转 OKLab 统计全局/阴影/高光/肤色
    a_lin = img.clamp(min=0.0)
    lin = torch.where(a_lin <= 0.04045, a_lin / 12.92, ((a_lin + 0.055) / 1.055).clamp(min=1e-6).pow(2.4))
    lab = linear_to_oklab_torch(lin)  # [B, 3, H, W]
    L_flat = lab[:, 0].view(bsz, -1)
    A_flat = lab[:, 1].view(bsz, -1)
    B_flat = lab[:, 2].view(bsz, -1)
    mean_lab = torch.stack([L_flat.mean(dim=1), A_flat.mean(dim=1), B_flat.mean(dim=1)], dim=1)  # [B, 3]

    def masked_lab_mean(mask: torch.Tensor) -> torch.Tensor:
        cnt = mask.sum(dim=1, keepdim=True)
        has = cnt > 0.5
        denom = cnt.clamp(min=1.0)
        mL = (L_flat * mask).sum(dim=1, keepdim=True) / denom
        mA = (A_flat * mask).sum(dim=1, keepdim=True) / denom
        mB = (B_flat * mask).sum(dim=1, keepdim=True) / denom
        return torch.where(has, torch.cat([mL, mA, mB], dim=1), mean_lab)

    shadow_lab = masked_lab_mean((L_flat < 0.38).float())
    high_lab = masked_lab_mean((L_flat > 0.72).float())

    chroma = torch.sqrt(A_flat * A_flat + B_flat * B_flat + 1e-10)
    mean_chroma = chroma.mean(dim=1, keepdim=True)
    hue_deg = torch.remainder(torch.atan2(B_flat, A_flat + 1e-7) * (180.0 / math.pi), 360.0)
    skin_mask = ((hue_deg >= 22.0) & (hue_deg <= 72.0) & (chroma >= 0.025) & (chroma <= 0.16) & (L_flat >= 0.28) & (L_flat <= 0.92)).float()
    skin_share = skin_mask.mean(dim=1, keepdim=True)
    skin_lab = masked_lab_mean(skin_mask)

    # 4) 3×3 空间网格均值 OKLab L [B, 9] (top-down row-major)
    grid_L = F.adaptive_avg_pool2d(lab[:, 0:1], (3, 3)).view(bsz, 9)

    # 5) centerBorderLumaDiff [B, 1]
    r0, r1 = hh // 4, (hh * 3) // 4
    c0, c1 = ww // 4, (ww * 3) // 4
    center_mask = torch.zeros(1, 1, hh, ww, device=device, dtype=torch.float32)
    center_mask[:, :, r0:r1, c0:c1] = 1.0
    border_mask = 1.0 - center_mask
    c_mean = (lab[:, 0:1] * center_mask).sum(dim=(2, 3)) / center_mask.sum().clamp(min=1.0)
    b_mean = (lab[:, 0:1] * border_mask).sum(dim=(2, 3)) / border_mask.sum().clamp(min=1.0)
    center_border_diff = c_mean - b_mean  # [B, 1]

    # 6) Vision 人脸中心 60% ROI OKLab [hasFace, faceAreaRatio, faceL, faceA, faceB]
    ys_grid = (torch.arange(hh, device=device, dtype=torch.float32) + 0.5) / float(hh)  # top=0..1
    xs_grid = (torch.arange(ww, device=device, dtype=torch.float32) + 0.5) / float(ww)
    yy, xx = torch.meshgrid(ys_grid, xs_grid, indexing="ij")  # [H, W]

    has_face = (face_boxes[:, 0] > 0.5).float()
    bb_x = face_boxes[:, 1]
    bb_y = face_boxes[:, 2]
    bb_w = face_boxes[:, 3].clamp(min=0.0)
    bb_h = face_boxes[:, 4].clamp(min=0.0)
    face_area = (bb_w * bb_h).clamp(0.0, 1.0) * has_face

    # Vision 原点在左下角 -> top-down 行范围 [1 - (maxY - insetY), 1 - (minY + insetY)]
    r_top = (1.0 - (bb_y + 0.8 * bb_h)).view(bsz, 1, 1)
    r_bot = (1.0 - (bb_y + 0.2 * bb_h)).view(bsz, 1, 1)
    c_left = (bb_x + 0.2 * bb_w).view(bsz, 1, 1)
    c_right = (bb_x + 0.8 * bb_w).view(bsz, 1, 1)
    f_mask = (
        (yy.unsqueeze(0) >= r_top)
        & (yy.unsqueeze(0) <= r_bot)
        & (xx.unsqueeze(0) >= c_left)
        & (xx.unsqueeze(0) <= c_right)
    ).float() * has_face.view(bsz, 1, 1)
    f_cnt = f_mask.sum(dim=(1, 2), keepdim=False).unsqueeze(1)
    f_valid = (f_cnt > 0.5) & (has_face.unsqueeze(1) > 0.5)
    f_mean = torch.cat([
        (lab[:, 0] * f_mask).sum(dim=(1, 2)).unsqueeze(1) / f_cnt.clamp(min=1.0),
        (lab[:, 1] * f_mask).sum(dim=(1, 2)).unsqueeze(1) / f_cnt.clamp(min=1.0),
        (lab[:, 2] * f_mask).sum(dim=(1, 2)).unsqueeze(1) / f_cnt.clamp(min=1.0),
    ], dim=1)
    face_roi_lab = torch.where(f_valid, f_mean, skin_lab)

    # 7) EXIF 先验 [logISO_norm, isRAW]
    exif_feats = torch.stack([iso_norm.float().clamp(-1.0, 2.0), is_raw.float().clamp(0.0, 1.0)], dim=1)

    aux = torch.cat([
        hist,                    # 12
        quantiles,               # 5
        mean_lab,                # 3
        shadow_lab,              # 3
        high_lab,                # 3
        mean_chroma,             # 1
        skin_share,              # 1
        skin_lab,                # 3
        grid_L,                  # 9
        center_border_diff,      # 1
        has_face.unsqueeze(1),   # 1
        face_area.unsqueeze(1),  # 1
        face_roi_lab,            # 3
        exif_feats,              # 2
    ], dim=1)
    return aux  # [B, 48]


class _RegNetFeatureExtractor(nn.Module):
    def __init__(self, regnet: nn.Module) -> None:
        super().__init__()
        self.stem = regnet.stem
        self.trunk_output = regnet.trunk_output

    def forward(self, x: torch.Tensor) -> torch.Tensor:
        return self.trunk_output(self.stem(x))


class AestheticBaseNet(nn.Module):
    """通用审美底座网络：可切换视觉骨干 + 48 维摄影测光语义分支 + 3 风格 FiLM 调制。

    输入:
      - image: Float32 [B, 3, S, S] sRGB [0, 1] (S=320 for v3, 256 for v1/v2)
      - aux_features: Float32 [B, 48]
      - style_weights: Float32 [B, 3]
    输出:
      - params_52: Float32 [B, 52] Phos 物理单位滑杆与 5 点单调亮度曲线
      - embedding_256: Float32 [B, 256] L2 归一化高语义风格特征
      - local_scalars (optional): Float32 [B, 12] 天空/主体/肤色局部标量
    """

    def __init__(
        self,
        pretrained: bool = True,
        enable_local_head: bool = False,
        backbone: str = "mobilenet_v3_large",
    ) -> None:
        super().__init__()
        self.enable_local_head = bool(enable_local_head)
        self.backbone_name = str(backbone)

        if self.backbone_name == "regnet_y_1_6gf":
            weights = tv_models.RegNet_Y_1_6GF_Weights.IMAGENET1K_V2 if pretrained else None
            net = tv_models.regnet_y_1_6gf(weights=weights)
            self.vis_features = _RegNetFeatureExtractor(net)
            feat_ch = 888
            spatial_ch = 128
            self.spatial_conv = nn.Sequential(
                nn.Conv2d(feat_ch, spatial_ch, kernel_size=1, bias=False),
                nn.BatchNorm2d(spatial_ch),
                nn.SiLU(inplace=True),
            )
            # 1x1 global (888) + 2x2 grid (4 * 128 = 512) + 4x4 grid (16 * 128 = 2048)? 保持轻量: 2x2 + 1x1
            self.use_v3_pool = True
            vis_dim = feat_ch + spatial_ch * 4 + spatial_ch * 1  # 888 + 512 + 128 = 1528
        elif self.backbone_name == "mobilenet_v3_large":
            weights = tv_models.MobileNet_V3_Large_Weights.IMAGENET1K_V2 if pretrained else None
            net = tv_models.mobilenet_v3_large(weights=weights)
            self.vis_features = net.features
            feat_ch = 960
            spatial_ch = 128
            self.spatial_conv = nn.Sequential(
                nn.Conv2d(feat_ch, spatial_ch, kernel_size=1, bias=False),
                nn.BatchNorm2d(spatial_ch),
                nn.Hardswish(),
            )
            self.use_v3_pool = False
            vis_dim = feat_ch + 512
        else:
            raise ValueError(f"Unsupported backbone: {self.backbone_name}")

        self.register_buffer("im_mean", torch.tensor([0.485, 0.456, 0.406], dtype=torch.float32).view(1, 3, 1, 1))
        self.register_buffer("im_std", torch.tensor([0.229, 0.224, 0.225], dtype=torch.float32).view(1, 3, 1, 1))

        self.vis_proj = nn.Sequential(
            nn.Linear(vis_dim, 256),
            nn.LayerNorm(256),
            nn.Hardswish(),
        )
        self.aux_proj = nn.Sequential(
            nn.Linear(48, 128),
            nn.LayerNorm(128),
            nn.GELU(),
            nn.Linear(128, 128),
            nn.LayerNorm(128),
            nn.GELU(),
        )
        self.fusion = nn.Sequential(
            nn.Linear(256 + 128, 256),
            nn.LayerNorm(256),
            nn.GELU(),
        )
        # 3 风格 FiLM 条件调制 (gamma delta + beta)
        self.style_film = nn.Linear(3, 512)
        self.res_mlp = nn.Sequential(
            nn.Linear(256, 256),
            nn.LayerNorm(256),
            nn.GELU(),
            nn.Dropout(0.12),
            nn.Linear(256, 256),
        )
        self.head = nn.Linear(256, 53)
        nn.init.normal_(self.head.weight, mean=0.0, std=0.02)
        nn.init.zeros_(self.head.bias)
        self.local_head: nn.Linear | None = None
        if self.enable_local_head:
            self.local_head = nn.Linear(256, 12)
            nn.init.normal_(self.local_head.weight, mean=0.0, std=0.01)
            nn.init.zeros_(self.local_head.bias)

    def forward(
        self,
        image: torch.Tensor,
        aux_features: torch.Tensor,
        style_weights: torch.Tensor,
    ) -> tuple[torch.Tensor, torch.Tensor] | tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
        x = (image - self.im_mean) / self.im_std
        feat_map = self.vis_features(x)  # [B, C, H', W']
        g1 = feat_map.mean(dim=(2, 3))
        sp = self.spatial_conv(feat_map)
        if self.use_v3_pool:
            # 固定自适应池化尺寸：兼容 256 / 320 / 384，且 Core ML 导出为固定 avg_pool
            g2 = F.adaptive_avg_pool2d(sp, (2, 2)).flatten(1)
            g3 = F.adaptive_avg_pool2d(sp, (1, 1)).flatten(1)
            vis = torch.cat([g1, g2, g3], dim=1)
        else:
            g2 = F.adaptive_avg_pool2d(sp, (2, 2)).flatten(1)
            vis = torch.cat([g1, g2], dim=1)

        v_emb = self.vis_proj(vis)
        a_emb = self.aux_proj(aux_features)

        h = self.fusion(torch.cat([v_emb, a_emb], dim=1))
        film = self.style_film(style_weights)
        gamma, beta = torch.chunk(film, 2, dim=1)
        h_mod = h * (1.0 + 0.5 * torch.tanh(gamma)) + 0.5 * beta
        feat_256 = h_mod + self.res_mlp(h_mod)
        embedding_256 = F.normalize(feat_256, p=2, dim=1)

        raw = self.head(feat_256)
        params_52 = self._decode_head(raw)
        if self.local_head is not None:
            local_scalars = self._decode_local_head(self.local_head(feat_256))
            return params_52, embedding_256, local_scalars
        return params_52, embedding_256

    @staticmethod
    def _decode_local_head(raw: torch.Tensor) -> torch.Tensor:
        """与 Swift `AestheticLocalScalars.decode12` 严格一致的安全包络 [B, 12]。"""
        # 天空: exp [-0.45, 0.25], hi [-35, 15], sat [-15, 25], dehaze [0, 25]
        sky_exp = -0.10 + 0.35 * torch.tanh(raw[:, 0:1])
        sky_hi = -10.0 + 25.0 * torch.tanh(raw[:, 1:2])
        sky_sat = 5.0 + 20.0 * torch.tanh(raw[:, 2:3])
        sky_dehaze = 25.0 * torch.sigmoid(raw[:, 3:4] - 2.0)
        # 主体: exp [-0.30, 0.40], sh [-15, 35], contrast [-15, 25], clarity [-10, 20]
        sub_exp = 0.05 + 0.35 * torch.tanh(raw[:, 4:5])
        sub_sh = 10.0 + 25.0 * torch.tanh(raw[:, 5:6])
        sub_con = 5.0 + 20.0 * torch.tanh(raw[:, 6:7])
        sub_cla = 5.0 + 15.0 * torch.tanh(raw[:, 7:8])
        # 人像肤色: exp [-0.25, 0.35], sh [-10, 25], hi [-25, 10], sat [-15, 10]
        face_exp = 0.05 + 0.30 * torch.tanh(raw[:, 8:9])
        face_sh = 7.5 + 17.5 * torch.tanh(raw[:, 9:10])
        face_hi = -7.5 + 17.5 * torch.tanh(raw[:, 10:11])
        face_sat = -2.5 + 12.5 * torch.tanh(raw[:, 11:12])
        return torch.cat([
            sky_exp, sky_hi, sky_sat, sky_dehaze,
            sub_exp, sub_sh, sub_con, sub_cla,
            face_exp, face_sh, face_hi, face_sat,
        ], dim=1)

    @staticmethod
    def _decode_head(raw: torch.Tensor) -> torch.Tensor:
        """将无约束头输出映射为安全克制的 Phos 物理单位，杜绝发灰起雾与过度色偏，并保证 5 点亮度曲线严格单调。"""
        exposure = 2.0 * torch.tanh(raw[:, 0:1])
        temperature = 40.0 * torch.tanh(raw[:, 1:2])
        tint = 30.0 * torch.tanh(raw[:, 2:3])
        contrast = 45.0 * torch.tanh(raw[:, 3:4])
        contrast_pivot = 20.0 * torch.tanh(raw[:, 4:5])
        highlight_rolloff = 45.0 * torch.sigmoid(raw[:, 5:6] - 1.5)
        highlights = 75.0 * torch.tanh(raw[:, 6:7])
        shadows = 70.0 * torch.tanh(raw[:, 7:8])
        whites = 45.0 * torch.tanh(raw[:, 8:9])
        blacks = 35.0 * torch.tanh(raw[:, 9:10])
        vibrance = 38.0 * torch.tanh(raw[:, 10:11])
        saturation = 24.0 * torch.tanh(raw[:, 11:12])

        y0 = 0.04 * torch.sigmoid(raw[:, 12:13] - 4.0)
        y4 = 1.0 - 0.04 * torch.sigmoid(raw[:, 52:53] - 4.0)
        deltas = F.softmax(raw[:, 13:17] * 0.55, dim=1)
        span = (y4 - y0).clamp(min=0.25)
        y1 = y0 + span * deltas[:, 0:1]
        y2 = y1 + span * deltas[:, 1:2]
        y3 = y2 + span * deltas[:, 2:3]
        y4_final = y3 + span * deltas[:, 3:4]
        luma_curve = torch.cat([y0, y1, y2, y3, y4_final], dim=1)

        grades_list = []
        for gi in range(3):
            b = 17 + gi * 3
            gx = 14.0 * torch.tanh(raw[:, b : b + 1])
            gy = 14.0 * torch.tanh(raw[:, b + 1 : b + 2])
            gl = 8.0 * torch.tanh(raw[:, b + 2 : b + 3])
            grades_list.extend([gx, gy, gl])
        grades = torch.cat(grades_list, dim=1)

        grade_blend = 15.0 + 70.0 * torch.sigmoid(raw[:, 26:27])
        grade_balance = 50.0 * torch.tanh(raw[:, 27:28])

        hsl_list = []
        for bi in range(8):
            b = 28 + bi * 3
            hh = 18.0 * torch.tanh(raw[:, b : b + 1])
            hs = 32.0 * torch.tanh(raw[:, b + 1 : b + 2])
            hl = 22.0 * torch.tanh(raw[:, b + 2 : b + 3])
            hsl_list.extend([hh, hs, hl])
        hsl = torch.cat(hsl_list, dim=1)

        return torch.cat([
            exposure, temperature, tint, contrast, contrast_pivot,
            highlight_rolloff, highlights, shadows, whites, blacks,
            vibrance, saturation,
            luma_curve,
            grades,
            grade_blend, grade_balance,
            hsl,
        ], dim=1)
