## Phos 5.0.5 · macOS 15+ · Apple silicon

- **多选照片批量粘贴调整** 修复多选照片时 `⌘V` 与菜单粘贴仅作用于最后一张的问题，Browse / Edit 态均按可见勾选范围批量粘贴并写入恢复快照，筛选隐藏全部勾选时严格保护不误改；复制调整前自动刷新待提交按键微调。
- **旋转 / 翻转 / 消除 / 平移对齐几何修复** 修正 90° 旋转方向与裁剪框 180° 翻转（含水平翻转组合），同步变换消除/修复点与源采样坐标；修复多帧堆栈平移对齐矩阵缩放方向反转（大图回归 `score=0.998, mae=0.74`）。
- **交付物安全与原子取消保护** 选片网页补齐 `gallery_id` 路径遍历校验、`safeJSON` XSS 转义、CSV 公式中和、单遍 `unicodeScalars` RFC-4180 CSV 解析器、防位置误匹配及非 toggle 精确标绿导入；联系表 PDF/JPEG 改为临时文件原子替换防止取消误删原文件，支持单页逐图取消、10 行网格自适应排版与极端 EXIF 防溢出。
- **人像、消除与人物聚类稳定性** 修复 Core ML LaMa 非正方形 ROI 下采样崩溃、长条手动源点 ROI 偏移与多格式像素解包；修复人像「检测瑕疵」切图卡在运行态、黑白画面污染蒙版缓存与 Hessian 内存抖动；人物聚类优化为 $O(N^2 \cdot D)$ 支持取消、`visibleCache` 失效与跨目录簇保留。
- **AI 统色、自动初修、本地 AI 环境与细节修复** AI 统色 Stage 3 改为分布级 OKLab 回验并尊重 `matchHSL`/`matchColorGrade` 开关；修复 `install_model.py` 在官方 Python 3.11.9 下的空证书库 SSL 回退与分片续传重试计数；优化 `LocalPhotoAI` 异步缓存哈希与即时重启服务；统一 `contrastPivot` 为 `-50...50`，补齐 `toggleCropMode` 预设悬停校验、`refreshSynchronizedRecord` 撤销清理、`jobRunning` 并发守卫、4096px 水印上限及 `MergeSheet` 目录缓存。
- **双语词库与全量回归验证** 中英文 UI 词库扩充至 2,830 条（0 缺失），全部通过 `test_install_model.py` 与 11 套 Swift 回归测试（含 5.0.5 专项回归）。

DMG 和 ZIP 中的 Phos.app 内容相同，任选其一。初修模型已经内置。LUT 和大型语言模型安装器是可选附件。本版使用本地签名，未经 Apple 公证。请核对 SHA256.txt 并将应用拖入「应用程序」后打开。

[安装帮助](https://zenodeng.com/help#download-help) · [智能挑片与初修](https://zenodeng.com/help#ai-edit)

## What’s new

- **Multi-Select Paste Adjustments** Fixes `⌘V` and menu paste affecting only the last selected photo, applying scoped batch paste with recovery snapshots in both Browse and Edit, protecting hidden selections and flushing pending nudges before copy.
- **Rotation, Flip, Retouch & Translation Alignment Fixes** Matches 90° rotation and crop transforms to `Engine.oriented` (including flipped states), transforms retouch spots and source coordinates with rotation/flip, and fixes inverted proxy-to-full scale order in translation alignment (`score=0.998, mae=0.74`).
- **Deliverables Security & Atomic Cancellation** Adds `gallery_id` validation and path-traversal guards, XSS-safe JSON escaping, CSV formula neutralization, a single-pass `unicodeScalars` RFC-4180 CSV parser, safe fallback rules and non-toggle green-label import matching batch export parameters. Contact sheets write atomically via temp files so cancellation preserves existing PDFs, with per-photo cancellation, adaptive 9–10 row layout and safe EXIF integer formatting.
- **Portrait, Retouch & Face Clustering Stability** Fixes Core ML LaMa non-square downsampling crashes, long manual-source clone ROIs, multi-format pixel unpacking and engine epochs/locks; clears portrait blemish state on switch, isolates mask analysis from monochrome/dark grading, removes `hessianRatio` copies, and upgrades face clustering to $O(N^2 \cdot D)$ with cancellation, `visibleCache` invalidation and sibling-folder preservation.
- **ColorMatch, AutoTone, Optional Model Installer & Hardening** Uses distribution-based OKLab Stage 3 checks and honors `matchHSL`/`matchColorGrade`; fixes `install_model.py` SSL fallback on empty `capath`, resumable progress retries, completed `.part` reuse and `.phos-ready` markers; adds async cached SHA-256, immediate server restarts and EOF-serialized pipes in `LocalPhotoAI`; aligns `contrastPivot` to `-50...50`, guards `toggleCropMode`, `refreshSynchronizedRecord`, `jobRunning`, `4096 px` text watermarks and `MergeSheet` directory lookup.
- **Localization & Full Regression Coverage** Expands the bilingual UI catalog to 2,830 audited entries (0 missing) and passes `test_install_model.py` plus all 11 Swift regression suites.

Choose either the DMG or the ZIP. Both contain the same app and include the auto edit model. The LUT and language model installers are optional. This build is ad hoc signed and has no Apple notarization. Verify SHA256.txt, then move Phos to Applications before opening it.

[Install guide](https://zenodeng.com/en/help#download-help) · [Smart Culling and Auto](https://zenodeng.com/en/help#ai-edit)
