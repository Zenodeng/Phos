<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/readme/mark.png">
    <img src=".github/readme/mark-ink.png" width="72" alt="">
  </picture>
</p>

<h1 align="center">Phos</h1>

<p align="center">
  A RAW darkroom for Mac · Mac 上的 RAW 暗房<br>
  <strong>5.2.4</strong> · Apple silicon · macOS 15+ · <a href="LICENSE">Apache-2.0</a>
</p>

<p align="center">
  <a href="#english">English</a> · <a href="#中文">简体中文</a> ·
  <a href="https://zenodeng.com/">官网</a> ·
  <a href="https://zenodeng.com/help#install">首次安装</a> ·
  <a href="https://github.com/Zenodeng/Phos/releases/tag/v5.2.4">Release notes</a>
</p>

[![Phos editing a snow-covered summit with the highlights color wheel](.github/readme/en-Alpenglow.webp)](https://zenodeng.com/en/#workspace)

<p align="center">
  <a href="https://zenodeng.com/en/features#workflow"><img src=".github/readme/en-compare-sm.webp" width="32%" alt="Compare two frames"></a>
  <a href="https://zenodeng.com/en/features#local-ai"><img src=".github/readme/en-auto-sm.webp" width="32%" alt="Adjust the strength of an automatic edit"></a>
  <a href="https://zenodeng.com/en/features#masks"><img src=".github/readme/en-masks-sm.webp" width="32%" alt="Refine a local mask"></a>
</p>

## English

Open a folder or import a camera card. Compare a burst, grade one frame, then carry the look across the shoot. Phos keeps edits in sidecar files alongside your originals. You can select, edit and export offline, without an account or subscription.

**[Download Phos 5.2.4 for Mac](https://zenodeng.com/download/5.2.4/Phos-macOS-apple-silicon.dmg)** · [Install guide](https://zenodeng.com/en/help#install) · [Check your camera](https://zenodeng.com/en/help#cameras) · [PDF handbook](https://zenodeng.com/download/Phos-5.0.3-en.pdf)

**5.2.4** · Learn a look from two or more finished photos, even without originals. Share a proofing gallery by QR code or bring online picks back to your Mac. [What changed](CHANGELOG.md)

**Client proofing.** Under [File → Export Proofing Gallery…](https://zenodeng.com/en/help#cloud-proofing), choose Local Network on trusted Wi-Fi or Cloud to publish to your own Cloudflare account. Online galleries send previews and feedback to that account. Set a passcode and check its usage limits. In Client Feedback Details, review stars and jump from a note to the matching photo. Local galleries still work offline.

Import a CSV once in **Receipts** on the Mac that created the gallery. In new galleries, a heart selects a photo and stars express a preference. Choose **Client** in Batch Export. With a frame enabled, **Framed long edge** limits the entire image. [Delivery guide](https://zenodeng.com/en/help#deliver)

**Local AI.** Auto (⌘U) runs offline. A custom base model takes precedence. To use compatible local Core ML extensions, open **Extensions & Model Hub → Import Locally**. Chinese-CLIP uses a single folder containing CLIPImage, CLIPText and CLIPVocab.txt. Import FaceEmbedding and ForegroundMatting separately. The three optional model weights are supplied by the user. [Formats and setup](https://zenodeng.com/en/help#ai-model)

For proofing galleries from 5.1.0 or earlier, verify selections manually or recreate the gallery and obtain a new receipt.

### Install and open Phos

1. On an Apple silicon Mac running macOS 15 or later, download the DMG. Use the [local checksum tool](https://zenodeng.com/en/help#download-help) to compare it with the published SHA-256. Stop if it differs.
2. Save your edits and quit any older copy. Open the disk image, drag **Phos** to **Applications**, eject the image, then launch Phos from Applications.
3. **First launch** · This build is ad-hoc signed and has not been notarized by Apple. If macOS cannot verify the developer, dismiss the alert. Only if you trust the source and have verified the file, look for **Open Anyway** under **System Settings → Privacy & Security**. Stop if macOS reports damage or malware. [Apple guidance](https://support.apple.com/en-us/102445)

### A first edit in 5.2.4

| Step | In Phos | Try it online |
| --- | --- | --- |
| Select | Press **C** to compare two frames or **N** to survey a set. Smart Culling 2.0 flags possible blur and closed eyes for review. | [Rate eight photos](https://zenodeng.com/en/features#pick-trial) |
| Start a grade | Press **⌘U** for on-device Auto. The model ships with Phos. Move the strength from 0 to 150% and return to 0 to recover the previous settings. | [Compare strengths](https://zenodeng.com/en/#studio) |
| Shape the light | Adjust a curve, isolate a hue or use a feathered mask to lift a face without lifting the sky. **⌘B** compares the edit with the original. | [Move a mask](https://zenodeng.com/en/#mask-trial) |
| Reuse a look | Press **A → Style**. Choose **Learn Set → Select Exports…** to learn from several finished photos. Add originals to review pairs or use existing Phos JSON or XMP edits. | [Choose a workflow](https://zenodeng.com/en/help#style-learning) |
| Deliver | Press **⌘E** to export the visible selection. With nothing selected in view, it exports the current photo. Export JPEG, HEIC, PNG or TIFF with optional watermarking and GPS removal. | [Make a sample JPEG](https://zenodeng.com/en/features#delivery) |

[Explore all 70 tools](https://zenodeng.com/en/features) · [Watch the filmstrip change orientation](https://zenodeng.com/en/features#native) · [Release history](https://zenodeng.com/en/changelog)

## 中文

从相机卡导入，或直接打开照片文件夹。先从连拍里选出喜欢的一张，修好光和颜色，再把调整同步给整组照片。Phos 将编辑记录保存在原片旁，选片、修图和导出都能离线完成，无需账号或订阅。

**[下载 Phos 5.2.4 Mac 版](https://zenodeng.com/download/5.2.4/Phos-macOS-apple-silicon.dmg)** · [安装指南](https://zenodeng.com/help#install) · [查询相机型号](https://zenodeng.com/help#cameras) · [中文图文手册](https://zenodeng.com/download/Phos-5.0.3-zh-CN.pdf)

### 安装与首次打开

1. **打开磁盘映像**　需要 Apple 芯片 Mac 和 macOS 15 或更高版本。下载 DMG 后，用[官网校验工具](https://zenodeng.com/help#download-help)核对 SHA-256。若不一致，请停止安装。
2. **拖入「应用程序」**　如已安装旧版，先保存并退出。双击磁盘映像，把 Phos 拖入「应用程序」，复制完成后弹出磁盘映像，再从「应用程序」打开 Phos。
3. **第一次打开**　此版本使用本地签名，尚未经过 Apple 公证。如果 macOS 提示无法验证开发者，请先关闭提示。仅在信任来源且已核对文件后，到 **系统设置 → 隐私与安全性** 查看 Phos 的 **「仍要打开」** 选项。若系统提示文件损坏或包含恶意软件，请停止安装。[Apple 安全说明](https://support.apple.com/zh-cn/102445)

[![Phos 中文调色工作区，使用高光色轮为雪峰保留暖色](.github/readme/Alpenglow.webp)](https://zenodeng.com/#workspace)

**5.2.4** · 只有成片，也能用两张以上的照片学风格。现场可扫码选片，异地可分享云端相册，在 Mac 上收回客户的选择。[详细更新与升级说明](CHANGELOG.md)

**客户选片**　在[文件 → 导出选片网页…](https://zenodeng.com/help#cloud-proofing)选择「局域网扫码」或「云端发布」。局域网仅用于可信 Wi-Fi。云端相册把预览和反馈保存在你自己的 Cloudflare 账号中，请设置口令并留意额度。拉取后可在「客户反馈明细」查看星级和备注，定位到对应照片。也可继续用离线网页。

在发样的 Mac 上打开「客户回执」，用新版导入一次 CSV。新版网页用爱心入选，星级表示偏好。批量交付选「客户选择」。若有成品尺寸限制，添加相框后选「含框成品长边」。[客户交付指南](https://zenodeng.com/help#deliver)

**本地 AI**　内置自动初修（⌘U）离线可用，已安装的自定义底座优先。若有兼容的 Core ML 模型，在「扩展与模型中心」点「从本地导入」。语义搜图选择同时包含 CLIPImage、CLIPText 和 CLIPVocab.txt 的目录。人脸聚类和前景抠图分别导入 FaceEmbedding 和 ForegroundMatting。这三项可选扩展需自备模型。[格式与安装](https://zenodeng.com/help#ai-model)

5.1.0 及更早的选片图库需人工核对，或用新版重建图库并重新取得回执。

### 用 5.2.4 修一组照片

| 步骤 | 在 Phos 中操作 | 在线体验 |
| --- | --- | --- |
| 选片 | 按 **C** 并排比较，按 **N** 看一组候选。智能挑片 2.0 会列出疑似闭眼、模糊和推荐保留的画面，确认后再标记。 | [给八张样片打星](https://zenodeng.com/features#pick-trial) |
| 初修 | 按 **⌘U** 调用内置离线模型，无需另下模型。强度可在 0% 至 150% 之间调节，拉回 0% 即可恢复初修前的参数。 | [对照七档强度](https://zenodeng.com/#studio) |
| 调色与蒙版 | 用曲线提亮暗部，用 HSL 单独调整一种颜色，或用柔和的径向蒙版给人物补光。按 **⌘B** 查看原片。 | [拖动光区](https://zenodeng.com/#mask-trial) |
| 复用调色 | 按 **A** 打开「风格」。选「多张学习 → 选择多张成片…」，核对后学习并预览。有原图可逐对反解，也可从 Phos JSON 或 XMP 学习。 | [按手头的照片选择用法](https://zenodeng.com/help#style-learning) |
| 导出 | 按 **⌘E** 导出当前可见的勾选照片。没有可见勾选项时，导出当前照片。支持 JPEG、HEIC、PNG 和 TIFF，可添加水印、移除 GPS 位置。 | [制作 JPEG 分享图](https://zenodeng.com/features#delivery) |

[浏览 8 章 70 项功能](https://zenodeng.com/features) · [观看液态玻璃胶片条实录](https://zenodeng.com/features#native) · [更新日志](https://zenodeng.com/changelog)

## Files and updates · 文件与更新

Phos reads existing `.rawforge.json` sidecars and presets in `Application Support/RawForge/presets.json`. Keep sidecars with their photos when moving a folder. Phos checks for updates at launch. Optional models and LUTs are separate downloads.

Phos 兼容早期的编辑旁档和预设。迁移照片时，请把同目录的 `.rawforge.json` 和 XMP 一起保留。应用启动时会检查更新。扩展模型和 LUT 可按需下载。

To disable automatic update checks, quit Phos and run the following command. 若要关闭启动时的更新检查，退出 Phos 后在终端运行以下命令。

```sh
defaults write com.zeno.phos updateCheckDisabled -bool true
```

## Development · 开发

[Changelog](CHANGELOG.md) · [QA workflow](QA_WORKFLOW.md) · [Photo AI tooling](Tools/PhotoAIData/README.md) · [Photo credits](https://zenodeng.com/help#photo-credits)

<details>
<summary>English · Shortcuts, build, tests and architecture</summary>

### Keyboard shortcuts

| Action                         | Shortcut |
| ------------------------------ | -------- |
| Open folder                    | ⌘O       |
| Crop and geometry              | ⌘R       |
| Export visible selection or current photo | ⌘E       |
| Before / after comparison      | ⌘B       |
| Split comparison               | ⌥⌘B      |
| Multi-exposure compositing     | ⇧⌘M      |
| Copy / Sync adjustments        | ⇧⌘C / ⇧⌘V |
| Named snapshots                | ⇧⌘S      |
| Create virtual copy            | ⌘'       |
| Grid / Compare / Survey / Ref  | G / C / N / ⇧R |
| Highlight & shadow clipping    | J        |
| Reject / Colour labels         | X / 6–9  |
| Retouch pins / Delete spot     | H / Delete (in Retouch) |
| Undo / Redo                    | ⌘Z / ⇧⌘Z |

### Building from source

```sh
git clone https://github.com/Zenodeng/Phos.git
cd Phos
./Scripts/package_app.sh      # builds Phos.app in the repository root
./build.sh                    # compiles and installs to /Applications
./Scripts/make_dmg.sh         # packages Phos.app into the distributable .dmg
```

`make_dmg.sh` produces the disk image users download: a background image, an arrow pointing at an
**Applications** shortcut, and a `首次打开必读.txt` explaining the one-time Gatekeeper step. The layout
is written with [`dmgbuild`](https://github.com/dmgbuild/dmgbuild) (`pip install dmgbuild`) rather than
Finder AppleScript, so it works headless and on CI. `Scripts/dmg/background.png` and its `@2x` sibling
are generated by `Tools/DMGBackground.swift`.

`Scripts/package_app.sh` compiles with `swiftc` with a deployment target of macOS 15.0. On macOS 26 or later, Phos can use native Liquid Glass. Earlier systems use standard materials.
It requires a macOS 26+ SDK and a successful core glass API probe. Set `RF_SDK` to select an SDK explicitly;
an invalid selection or probe failure stops the build. Frontend/linker SDK versions, the binary minimum,
and the signed bundle metadata are verified before delivery. A `Package.swift` is provided for use with SwiftPM-aware
editors; the release pipeline does not depend on it.

`build.sh` installs to `/Applications/Phos.app` by default (override with `APP_PATH=`), and stages and
signs the bundle before swapping it in. It deliberately does **not** keep a second copy inside the
repository — a `.app` sitting in a project folder is picked up by LaunchServices and shows up as a
duplicate in Launchpad. Set `KEEP_LOCAL_APP=1` if you want one anyway.

### Tests

```sh
bash Scripts/test_p012_upgrade.sh    # 16-bit Metal, OKLCH, boolean masks, LaMa, XMP, lens & batch export
bash Scripts/test_mask_drag.sh        # mask handle geometry, no photo needed, runs in seconds
bash Scripts/test_update.sh           # version comparison, offline, runs in milliseconds
bash Scripts/test_autotone.sh         # scene-aware auto tone regression
bash Scripts/test_clut.sh             # film LUT & HALD consistency
bash Scripts/test_performance.sh      # rendering, caches, undo/redo, async export
bash Scripts/test_workspace_r4.sh     # workspace shell, R2/R3/R4 workflows & localization
python3 Scripts/audit_localization.py # verify direct UI translation literal coverage
bash Scripts/test_studio.sh <fixture-image> <output-directory> [render-baseline-directory]
bash Scripts/test_real_photos.sh <output-directory> <soak-seconds> <photo> [more-photos...]
bash Scripts/test_workflow.sh <photo> <flat-copy> [more-photos...]
```

`test_mask_drag.sh` is a pure-geometry regression suite for the mask control points. Its key invariant is
that the result must not drift with the number of mouse events — 5, 61 and 1200 events must all produce
the same mask.

The render suite checks for nonblank output; pass a baseline pixel directory to require byte-identical
rendering and curve LUT data. RAW camera samples and Vision subject/person segmentation still require
separate real-photo testing.

### Architecture

| File                                      | Responsibility                                                                               |
| ----------------------------------------- | -------------------------------------------------------------------------------------------- |
| `Sources/Phos/Engine.swift`               | Decoding, colour pipeline integration, LUT construction, masking, Vision-backed analysis    |
| `Sources/Phos/MetalEngine.swift`          | 16-bit `.RGBAh` Metal compute orchestration, AgX / OKLCH / Guided Filter kernel dispatch    |
| `Sources/Phos/MetalShaders.swift`         | Metal compute kernels (toning, OKLCH HSL & Point Color, boolean masks, halo/grain/halations)|
| `Sources/Phos/MetalCanvasView.swift`      | HDR/EDR extended dynamic range Metal preview view with `CGImage` fallback                    |
| `Sources/Phos/MaskEngine.swift`           | Boolean mask compositing, sky segmentation (zero-model + optional Core ML) & portrait parts |
| `Sources/Phos/MaskAdvancedControls.swift` | Boolean component editor, sky model importer, local CurveEditor & local Point Color UI      |
| `Sources/Phos/RetouchEngine.swift`        | Heal (Poisson), Clone, 4-level PatchMatch Remove, Core ML `LaMa.mlmodelc` & `suggestSource` |
| `Sources/Phos/RetouchPane.swift`          | Spot retouch inspector controls, model installation/management & selected spot binding       |
| `Sources/Phos/ColorMatchEngine.swift`     | Reference-to-editable-params OKLab/OKLCH solver with 0%–150% blend & skin protection         |
| `Sources/Phos/ColorMatchPane.swift`       | Reference Colour Match inspector subsection & options                                        |
| `Sources/Phos/DepthEngine.swift`          | Zero-model hybrid Vision depth estimation, click sampling & optional `DepthAnythingV2`       |
| `Sources/Phos/BokehPane.swift`            | Optical bokeh (focus, range, polygon blades, HDR specular boost, cat-eye) & AI NR/2x SR UI  |
| `Sources/Phos/NeuralDenoiseEngine.swift`  | Linear YCoCg edge-preserving RAW denoise, export 2x Super Resolution & tiled Core ML inference |
| `Sources/Phos/SmartCullingEngine.swift`   | Face EAR eye-closure, ROI sharpness, burst feature clustering & persistent index cache       |
| `Sources/Phos/SemanticSearchEngine.swift` | Bilingual 120+ concept-group query expansion & `VNFeaturePrint` visual similarity ranking    |
| `Sources/Phos/NativePhotoPlanner.swift`   | Pure-Swift zero-Python AI retouching planner with closed-loop verification                   |
| `Sources/Phos/AIModelHub.swift`           | Unified 5-slot Core ML model hub (`lama`, `sky`, `depth`, `denoise`, `superRes`)             |
| `Sources/Phos/NativeAISheet.swift`        | 3-tab Native AI Workbench (AI Retouch, Reference Colour Match & Core ML Model Hub)           |
| `Sources/Phos/PointColorPane.swift`       | Global OKLCH Point Color swatch inspector                                                    |
| `Sources/Phos/MultiViewCanvas.swift`      | Grid, Side-by-Side / Survey / Before-After compare, Reference view & interactive Retouch overlay |
| `Sources/Phos/MetadataIO.swift`           | ImageIO EXIF/IPTC/GPS preservation, HDR HEIC & Gain-Map JPEG / 16-bit TIFF export           |
| `Sources/Phos/XMPSidecar.swift`           | XXE-safe bidirectional Adobe XMP sidecars & Lightroom `.xmp` preset parser                  |
| `Sources/Phos/LensProfiles.swift`         | Lensfun XML loader & bundled/extended 82-profile lens database                               |
| `Sources/Phos/Alignment.swift`            | Frame registration, quality gating, canvas normalisation for compositing                     |
| `Sources/Phos/Models.swift`               | Parameter model, virtual copies, scaled presets & tolerant decoding                          |
| `Sources/Phos/AppMain.swift`              | Application state, render scheduling, undo stack, XMP sync, export and batch processing      |
| `Sources/Phos/Performance.swift`          | Bounded thread-safe caches and latest-request background scheduling                          |
| `Sources/Phos/Workflow.swift`             | Batch synchronisation, snapshots, grey-point sampling, sidecar migration, mask geometry      |
| `Sources/Phos/WorkflowViews.swift`        | Workflow panels: sync targets, snapshots, mask tool & auto-mask controls                     |
| `Sources/Phos/Views.swift`                | Browser, canvas, mask overlay, crop overlay, toolbars                                        |
| `Sources/Phos/Inspector.swift`            | Adjustment panels, curve editor, colour wheels, mask panels                                  |
| `Sources/Phos/Theme.swift`                | Adaptive colour palette                                                                      |
| `Sources/Phos/CLUT.swift`                 | Film LUT loading and baking                                                                  |
| `Sources/Phos/Update.swift`               | External network call: version check against the project's own website                       |

The application is non-destructive by design: all parameters are serialised to a sidecar file, and
rendering is a pure function of (source image, parameters).

### Release pipeline

`.github/workflows/release.yml` builds, packages and publishes on GitHub Actions macOS runners. Pushing
a `v*` tag produces a release containing the zip and its SHA256, and the workflow can also be dispatched
manually from the Actions tab.

> Before the first run, make sure *Settings → Actions → General → Workflow permissions* is set to **Read and write permissions**; otherwise uploading release assets returns 403.

</details>

<details>
<summary>中文 · 快捷键、构建、测试与架构</summary>

### 快捷键

| 操作                         | 快捷键      |
| ---------------------------- | ----------- |
| 打开文件夹                   | ⌘O          |
| 裁剪与几何                   | ⌘R          |
| 导出可见勾选项或当前照片      | ⌘E          |
| 前后对比 / 同几何分割        | ⌘B / ⌥⌘B    |
| 多重曝光合成                 | ⇧⌘M         |
| 复制 / 同步调整              | ⇧⌘C / ⇧⌘V   |
| 命名快照 / 创建虚拟副本      | ⇧⌘S / ⌘'    |
| 网格 / 双图 / 多图同屏 / 参考| G / C / N / ⇧R |
| 高光/暗部溢出警示            | J           |
| 淘汰 / 颜色标签              | X / 6–9     |
| 修补标记显隐 / 删除选中点    | H / Delete（修补模式）|
| 撤销 / 重做                  | ⌘Z / ⇧⌘Z    |

### 从源码构建

```sh
git clone https://github.com/Zenodeng/Phos.git
cd Phos
./Scripts/package_app.sh      # 在仓库根目录打出 Phos.app
./build.sh                    # 编译并安装到 /Applications
./Scripts/make_dmg.sh         # 把 Phos.app 打成可发布的 .dmg
```

`make_dmg.sh` 产出用户实际下载的磁盘映像：带背景图、指向「应用程序」的箭头，以及一份说明
Gatekeeper 步骤的 `首次打开必读.txt`。窗口布局用
[`dmgbuild`](https://github.com/dmgbuild/dmgbuild)（`pip install dmgbuild`）写 `.DS_Store`，
**不用 Finder AppleScript** —— 后者需要图形会话与自动化权限，无头环境和 CI 上不可靠。
背景图（`Scripts/dmg/background.png` 与 `@2x`）由 `Tools/DMGBackground.swift` 生成。

`Scripts/package_app.sh` 将最低运行版本设为 macOS 15.0。macOS 26 及以上可使用原生液态玻璃，早期系统使用标准材质。脚本直接调用 `swiftc`，要求 macOS 26+
SDK 和核心玻璃 API 探针通过。可用 `RF_SDK` 显式选择 SDK；选择无效或探针失败会停止构建。
出包前核对编译/链接 SDK 版本、二进制最低系统以及签名包的 metadata。
仓库同时提供 `Package.swift` 供支持 SwiftPM 的编辑器使用，但发布流程不依赖它。

`build.sh` 默认安装到 `/Applications/Phos.app`（可用 `APP_PATH=` 覆盖），
先在暂存目录组装并签名再整体替换。它**刻意不在仓库里再留一份副本** ——
项目目录里的 `.app` 会被 LaunchServices 收录，在启动台里显示成一个重复的应用。
确实需要时加 `KEEP_LOCAL_APP=1`。

### 测试

```sh
bash Scripts/test_p012_upgrade.sh    # 16-bit Metal、OKLCH、蒙版布尔、LaMa、XMP、镜头与批量导出回归
bash Scripts/test_mask_drag.sh        # 蒙版控制点几何，不需要照片，秒级
bash Scripts/test_update.sh           # 版本号比较，不联网，毫秒级
bash Scripts/test_autotone.sh         # 场景感知自动影调回归
bash Scripts/test_clut.sh             # 胶片 LUT 与 HALD 等价一致性
bash Scripts/test_performance.sh      # 渲染、缓存、撤销重做、异步导出
bash Scripts/test_workspace_r4.sh     # 工作区壳、R2/R3/R4 端到端与多语言回归
python3 Scripts/audit_localization.py # 校验直译 UI 词条覆盖率
bash Scripts/test_studio.sh <fixture-image> <output-directory> [render-baseline-directory]
bash Scripts/test_real_photos.sh <output-directory> <soak-seconds> <photo> [more-photos...]
bash Scripts/test_workflow.sh <实拍照片> <实拍纸面照片> [其他照片...]
```

`test_mask_drag.sh` 是蒙版控制点的纯几何回归。关键判据是**结果不随鼠标事件数漂移** ——
5 次、61 次、1200 次事件必须给出同一个蒙版。

渲染测试会拒绝空白结果；传入基准像素目录时会逐字节比较渲染结果与曲线 LUT。
真实相机 RAW 和 Vision 主体 / 人物识别还需要单独用实拍照片验证。

### 架构

| 文件                                       | 职责                                                               |
| ------------------------------------------ | ------------------------------------------------------------------ |
| `Sources/Phos/Engine.swift`                | 解码、渲染管线集成、LUT 构建、蒙版、视觉分析                       |
| `Sources/Phos/MetalEngine.swift`           | 16-bit `.RGBAh` Metal Compute 调度与 AgX / OKLCH / Guided Filter   |
| `Sources/Phos/MetalShaders.swift`          | Metal 计算核（影调、OKLCH HSL 与点颜色、布尔蒙版、颗粒、光晕）     |
| `Sources/Phos/MetalCanvasView.swift`       | 支持 HDR / EDR 扩展动态范围直通的 Metal 预览画布（含 CGImage 回退）|
| `Sources/Phos/MaskEngine.swift`            | 布尔蒙版组合、天空分割（零模型 + 可选 Core ML）与人像部位分割      |
| `Sources/Phos/MaskAdvancedControls.swift`  | 子蒙版布尔编辑器、天空模型导入、局部曲线编辑器与局部点颜色控件     |
| `Sources/Phos/RetouchEngine.swift`         | 污点修复（泊松融合）、克隆、PatchMatch、Core ML LaMa 与推荐源点    |
| `Sources/Phos/RetouchPane.swift`           | 修补检查器面板、模型安装管理和选中斑点参数绑定                     |
| `Sources/Phos/ColorMatchEngine.swift`      | 参考图 → 全可编辑参数反解引擎（OKLab/OKLCH 坐标下降 + 肤色保护）   |
| `Sources/Phos/ColorMatchPane.swift`        | 参考图色彩匹配检查器分区与混合强度控件                             |
| `Sources/Phos/DepthEngine.swift`           | 零模型 Vision 混合单目深度、画布点击采样与可选 `DepthAnythingV2`   |
| `Sources/Phos/BokehPane.swift`             | 物理光学散景高级面板及 AI 降噪 / 2x 超分开关                       |
| `Sources/Phos/NeuralDenoiseEngine.swift`   | 线性 YCoCg 保边 RAW 降噪、导出 2x 超分与分块 Core ML 推理          |
| `Sources/Phos/SmartCullingEngine.swift`    | EAR 闭眼检测、ROI 锐度评分、连拍特征聚类与磁盘索引缓存             |
| `Sources/Phos/SemanticSearchEngine.swift`  | 120+ 组双语摄影概念语义扩展与视觉相似图排序                        |
| `Sources/Phos/NativePhotoPlanner.swift`    | 纯 Swift 零 Python AI 修图编排器（图像统计 + 意图 + 局部蒙版）     |
| `Sources/Phos/AIModelHub.swift`            | 统一 5 槽位 Core ML 模型中心（`lama/sky/depth/denoise/superRes`）  |
| `Sources/Phos/NativeAISheet.swift`         | 三标签原生 AI 工作台（AI 润色、参考图调色与模型中心）              |
| `Sources/Phos/PointColorPane.swift`        | 全局 OKLCH 点颜色色板检查器                                        |
| `Sources/Phos/MultiViewCanvas.swift`       | 网格看片、双图/多图同屏对比、参考视图与交互式修补覆盖层            |
| `Sources/Phos/MetadataIO.swift`            | ImageIO EXIF/IPTC/GPS 保留、Gain-Map JPEG / 10-bit PQ HEIC 导出    |
| `Sources/Phos/XMPSidecar.swift`            | 防 XXE 的双向 Adobe XMP 旁档与 Lightroom `.xmp` 预设解析           |
| `Sources/Phos/LensProfiles.swift`          | Lensfun XML 读取与 82 组内置/扩展镜头配置库                        |
| `Sources/Phos/Alignment.swift`             | 帧配准、质量门、合成画幅归一化                                     |
| `Sources/Phos/Models.swift`                | 参数模型、虚拟副本、预设强度缩放与宽容解码                         |
| `Sources/Phos/AppMain.swift`               | 应用状态、渲染调度、撤销栈、XMP 同步、导出与批处理                 |
| `Sources/Phos/Performance.swift`           | 有界线程安全缓存、最新请求后台调度                                 |
| `Sources/Phos/Workflow.swift`              | 批量同步、快照、灰点取样、副档迁移、蒙版几何                       |
| `Sources/Phos/WorkflowViews.swift`         | 工作流面板：同步目标、快照、画笔自动吸附开关                       |
| `Sources/Phos/Views.swift`                 | 浏览器、画布、蒙版叠加层、裁剪叠加层、工具条                       |
| `Sources/Phos/Inspector.swift`             | 调整面板、曲线编辑器、色轮、蒙版面板                               |
| `Sources/Phos/Theme.swift`                 | 自适应调色板                                                       |
| `Sources/Phos/CLUT.swift`                  | 胶片 LUT 读取与烘焙                                                |
| `Sources/Phos/Update.swift`                | 外网请求：向官网查版本号                                           |

设计上不可变：所有参数序列化到副档，渲染是关于「源图 + 参数」的纯函数。

### 发布流程

手动触发 `.github/workflows/release.yml` 可在 macOS 上生成测试构建。正式发布前，请运行 `Scripts/test_phos_521.sh` 和已有回归套件。使用两份 Sony 样片执行放行检查时，设置 `PHOS_RELEASE_GATE=1` 并将样片目录作为脚本的第一个参数。

#### 复现原片替换测试 / Reproduce the source replacement checks

普通运行会创建临时样片，不访问个人图库，缺少以下两份 Sony 样片时会明确跳过 S03。完整放行测试从 [raw.pixls.us](https://raw.pixls.us/) 选用以下两份 CC0 样片。请保留文件内容，按表格命名并放进同一目录。测试会检查 SHA-256，换源操作只发生在临时副本上。

The default run uses temporary fixtures and reports S03 as skipped. For a release run, save these two original CC0 samples from raw.pixls.us under the listed names in one folder. The runner verifies the SHA-256 digests before testing copies of the files.

| 文件 / File | 相机 / Camera | SHA-256 |
| --- | --- | --- |
| [2414.ARW](<https://raw.pixls.us/getfile.php/2414/nice/Sony%20-%20ILCE-7M3%20-%2014bit%2014bit%20compressed%20(3:2).ARW>) | Sony ILCE-7M3 | `250784580ea527442c09004417bb0eead484f2bf3ee8f9121a776ac65bb50d0f` |
| [6735.ARW](<https://raw.pixls.us/getfile.php/6735/nice/Sony%20-%20ILCE-6700%20-%2014bit%20(3:2).ARW>) | Sony ILCE-6700 | `501666fd94cbc28176e9c03a40c1d8121319df6542bfcbef0ffcfebeb04a32bf` |

~~~sh
bash Scripts/test_phos_521.sh
PHOS_RELEASE_GATE=1 bash Scripts/test_phos_521.sh /path/to/cc0-sony
~~~

正式版的 DMG、ZIP 和两个可选安装包先放入官网对应的版本目录。推送 `v*` 标签后，发布工作流核对标签、应用版本和两份 SHA-256 清单，再将已验证的文件与校验清单发布到 GitHub Release。

</details>

## License · 开源许可

Copyright (c) 2026–2027 Zeno

`SPDX-License-Identifier: Apache-2.0`

Phos uses the [Apache License 2.0](LICENSE) from 5.2.1. [NOTICE](NOTICE) includes the original MIT terms and third-party credits. Earlier versions and the [Windows preview](https://github.com/Zenodeng/Phos/releases/tag/windows-5.0.2) retain their original terms.

Phos 主项目从 5.2.1 起采用 [Apache License 2.0](LICENSE)。[NOTICE](NOTICE) 保留原有 MIT 授权和第三方声明。历史版本和 [Windows 预览版](https://github.com/Zenodeng/Phos/releases/tag/windows-5.0.2) 沿用各自的许可。
