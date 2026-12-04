# Phos 开源可复现评测套件 (`Benchmarks/`)

本目录将 `CHANGELOG.md` 与版本发布说明中的核心数值指标转化为**第三方可直接复现、可审计**的开放基准与验证脚本。

## 套件构成

| 子目录 | 验证目标 | 依赖与运行方式 |
| :--- | :--- | :--- |
| `color-science/` | **32-bit `RGBAf` 精度与 OpenDRT 科学验证**（0.18 中灰跨峰值锚定、16 档曝光单调性、+6 EV 高光无硬裁、高饱和抗偏色、HDR Gain Map SDR 底图优势） | macOS 15+ / 26+ Swift CLI + Metal GPU：<br>`bash Benchmarks/color-science/run_color_science_bench.sh` |
| `compliance-32/` | **32 题端侧 AI 指令合规基准**（单参精度、复杂编辑下受保护参数零篡改、多工具组合、越权 P 图克制拒答） | `python3 Benchmarks/compliance-32/verify_compliance.py --mode self-check`<br>实机模型评测：`--mode mlx --model <base> --adapter <adapter>` |
| `aesthetic-12/` | **12 图审美盲测指标复现（OKLab ΔE 与 SSIM）**（公开 FiveK + PPR10K 口径，支持开放 12 图离线自检与自定义 `pred/`/`gt/` 批量评测） | `python3 Benchmarks/aesthetic-12/eval_aesthetic_metrics.py --demo-open-12`<br>自有 paired 数据集：`--dataset-dir <dir>` |

## 一键复现全套基准

```bash
bash Benchmarks/run_all.sh /tmp/phos-benchmark-out
```

输出文件：
- `<out_dir>/summary.json`：三组测试的结构化汇总结果
- `<out_dir>/report.html`：可直接用浏览器打开的审计报告

## 指标计算口径说明

1. **OKLab ΔE**：先将 sRGB 非线性像素按 IEC 61966-2-1 逆传递函数还原为线性 RGB，再采用 Björn Ottosson 标准 $M_1$（线性 sRGB → LMS）、立方根非线性及 $M_2$（LMS' → OKLab）计算每像素 $(L, a, b)$ 欧氏距离均值（乘以 100 标度以便对比，或直接输出 $[0,100]$ 标度 ΔE）。
2. **SSIM**：在亮度通道 $Y \in [0, 255]$ 上按 Wang et al. (2004) 计算局部统计量（$C_1 = (0.01 \times 255)^2,\; C_2 = (0.03 \times 255)^2$）。
3. **数据集授权边界说明**：
   - `MIT-Adobe FiveK` 与 `PPR10K` 原图受各自学术协议约束，Phos 不在仓库中二次打包其原图；仓库提供精确的 **12 组样本索引、历史记录对照基线及开放 12 组无版权参考测试图生成/评测管线**，任何人只要把自备或导出的 `pred/` 与 `gt/` 目录传入即可复现同一套数值统计。
