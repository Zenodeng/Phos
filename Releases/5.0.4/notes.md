## Phos 5.0.4 · macOS 15+ · Apple silicon

- **人像精修面板与无损修补引擎** 新增「人像」精修面板，支持磨皮、防误报去瑕疵（规避眼镜框、眉毛与纹理误判 + 泊松无缝修补）、亮眼、白牙与肤色统一，含部位蒙版预览，0% 时逐像素无损还原，支持预设与批量同步。
- **AestheticBase v2：Vision 规则构图与语义区局部蒙版** 新增「构图建议」弹窗，本机生成 3 个不重叠规则构图候选（含自动水平拉直、防黑角收缩、三分法参考线与一步撤销）；新增天空 / 主体 / 肤色 12 维语义区自动局部蒙版，兼容随包内置 7.3 MB `AestheticBase` 底座，拉回 0% 精确还原并保留手动蒙版。
- **选片网页、联系表 PDF 与社媒导出预设** 支持导出零外链离线客户选片网页（剥离 GPS/敏感 EXIF、支持匿名编号与 BOM CSV 回导）和 A4/A3/Letter 联系表 PDF；内置导出预设扩充至 8 款，新增小红书 3:4、朋友圈 4:5、短视频竖屏 9:16、方图 1:1 居中裁切预设。
- **多帧堆栈升级：星轨、中位与焦点堆叠** 新增 16-bit 星轨最大值堆栈（`maxStack`）、16-bit 中位去鬼影堆栈（`medianStack`，上限 64 帧）与链式配准 + 导向滤波焦点堆叠（`focusStack`），自动忽略对齐透明黑边并支持即时取消。
- **本机人物聚类与选片头像筛选** 基于 Vision 人脸特征向量实现本机多核并行聚类（100 张图约 2.08 s），支持人物头像筛选与星级等条件 AND 叠加，以及重命名、合并、移除与忽略状态持久化。
- **进裁剪秒开与 AI 统色防卡死修复** 进入未裁剪照片的裁剪模式直接同步复用缓存帧、退出/取消时即时恢复，解决进裁剪等待 5 秒以上问题；AI 统色探测剥离重算子与几何并补齐 `0/N` 初始进度与全链路取消，同时修复无 `photoCacheID` 时的蒙版跨图串图、后台文字水印改用线程安全 CoreText 渲染，并为 `NeuralAestheticEngine` 加锁切至 `.cpuAndGPU`。
- **可选模型安装器断点续传与容错重写** 改用清单驱动的 `.part` 续传下载器（支持 HTTP 206 续传、实时 MB/s 进度、镜像/直连故障转移、Python 3.9/3.11 HTTP 308 兼容与根证书兜底）。
- **双语词库与全量回归验证** 中英文 UI 词库扩充至 2,820 条（0 缺失），通过全部 10 套核心与新功能回归测试。

DMG 和 ZIP 中的 Phos.app 内容相同，任选其一。初修模型已经内置。LUT 和大型语言模型安装器是可选附件。本版使用本地签名，未经 Apple 公证。请核对 SHA256.txt 并将应用拖入「应用程序」后打开。

[安装帮助](https://zenodeng.com/help#download-help) · [智能挑片与初修](https://zenodeng.com/help#ai-edit)

## What’s new

- **Portrait Retouch Panel & Seamless Healing** Adds a dedicated Portrait panel with skin smoothing, false-positive-guarded blemish removal (Poisson seamless healing that avoids glasses frames, brows and wrinkles), eye brightening, teeth whitening and skin-tone unification, with mask preview, lossless 0% passthrough, presets and batch sync.
- **AestheticBase v2: Vision Crop Suggestions & Semantic Local Masks** Adds a Crop Suggestions popover generating 3 non-overlapping rule-based crops with auto horizon leveling, corner-safe shrinking, rule-of-thirds overlay and one-step undo. Adds 12-D semantic local masks (sky / subject / skin) compatible with the bundled 7.3 MB `AestheticBase` model; sliding Amount back to 0% restores manual masks exactly.
- **Client Proofing Gallery, Contact Sheet PDF & Social Presets** Exports self-contained offline proofing galleries (strips GPS/sensitive EXIF, optional anonymous numbering, BOM CSV round-trip) and A4/A3/Letter contact sheet PDFs. Expands built-in export presets to 8, including centered-crop social specs (3:4, 4:5, 9:16, 1:1).
- **Multi-Frame Stacks: Star Trails, Median & Focus Stacking** Adds 16-bit streaming max stack (`maxStack`), 16-bit ghost-removing median stack (`medianStack`, up to 64 frames) and chained-registration guided-filter focus stacking (`focusStack`), ignoring transparent borders with monotonic progress and immediate cancellation.
- **On-Device Face Clustering & People Filtering** Uses Vision face embeddings with parallel indexing (up to 4 workers, ~2.08 s for 100 photos), AND filter stacking in Browse, and persistent rename, merge, remove and ignore state.
- **Instant Crop Entry, AI Color Match & Thread-Safety Fixes** Synchronously promotes cached `.edited` frames when entering crop on uncropped photos and restores them on cancel/no-op exit, eliminating 5+ second crop stalls. Strips heavy non-color ops and geometry during AI Color Match probing and adds immediate `0/N` status plus end-to-end cancellation across batch actions. Isolates Vision mask caches when `photoCacheID` is `nil`, replaces AppKit text watermarking with thread-safe CoreText, and locks `NeuralAestheticEngine` predictions on `.cpuAndGPU`.
- **Optional Model Installer Resume & Failover** Replaces `snapshot_download` with a manifest-driven resumable downloader (HTTP 206 `.part` resume, live MB/s progress, mirror/direct failover, Python 3.9/3.11 HTTP 308 handling and macOS certificate fallback).
- **Localization & Full Regression Coverage** Expands the bilingual UI catalog to 2,820 audited entries (0 missing) and passes all 10 core and new-feature test suites.

Choose either the DMG or the ZIP. Both contain the same app and include the auto edit model. The LUT and language model installers are optional. This build is ad hoc signed and has no Apple notarization. Verify SHA256.txt, then move Phos to Applications before opening it.

[Install guide](https://zenodeng.com/en/help#download-help) · [Smart Culling and Auto](https://zenodeng.com/en/help#ai-edit)
