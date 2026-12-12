Phos 5.0.2 Preview for Windows (x64)
=============================

A GPU-accelerated RAW & HDR photo editor for Windows 10/11 using a Flutter 3.50 desktop
workspace, Direct3D 11 Compute Shaders
(HLSL 5.0), LittleCMS 2 color management, DirectML ONNX acceleration, and offline AI workflows.

System Requirements
-------------------
- OS: Windows 10 Version 2004 (Build 19041) or Windows 11 (x64)
- GPU: Direct3D 11 Hardware Feature Level 11.0+
- Display: SDR or Windows HDR display

Key Capabilities
----------------
- Windows updates (5.0.2 Preview):
  * If GitHub release checks are unavailable, Phos can now check the official website
    and GitHub Pages. It still verifies the official archive URL, size and SHA-256.
- Windows workflows (5.0.1 Preview):
  * Right-click a photo to save an Adobe XMP sidecar to a chosen file. The sidecar includes
    the current edit and supported metadata.
  * More > Import from Camera Card detects drives with DCIM or accepts a folder. Browse
    directly in read-only mode, filter supported camera ratings and protected files,
    or copy selected originals to a local folder organized by date and/or rating.
  * More > Check for Updates checks GitHub Windows releases and verifies the portable ZIP
    before installation. Phos stages and starts the new build before replacing its files.
    Previous files are kept under .phos-backup-* in the extracted app folder.
  * More > Interactive Manual or F1 opens the workspace map, searchable feature guide,
    workflow checklists and shortcut reference. Open tools directly from the manual.
- Browse and Edit in one Flutter window (5.0.0 Preview):
  * Browse opens a photo grid. Double-click a photo or press Enter with a visible photo
    selected to open it in Edit. The selection and filters carry over between workspaces.
  * The filmstrip auto-docks left for portrait edits and below landscape edits. Set a fixed
    position under More or use Auto. Browse uses the bottom dock by default.
  * Select any combination of exact ratings, including Unrated. Search, picked-only and
    rejected-photo filters can be combined with rating filters.
  * Edit uses the existing D3D11 live preview. Mask handles appear when the Masks tab is active.
- RAW Decoding & Camera Profiles (v4.8.0):
  * Native LibRaw decoding (ARW, CR2, CR3, NEF, RAF, DNG, ORF, RW2...) with selectable highlight
    recovery modes (Clip / Unclip / Blend / Rebuild, default Rebuild).
  * Built-in camera profiles (Default / Flat / Vivid / Portrait) plus external Adobe `.dcp`
    profile import and strength control (0–200%).
  * Clean libheif + dav1d/libde265/libaom decoding, 16-bit PNG/TIFF, JPEG, Gain-Map Ultra HDR JPEG.
- Physical FilmPrint & Upgraded 3D LUT Engine (v4.9.0):
  * 25 HLSL CS 5.0 compute shaders + bounded GPU intermediate texture pool (16 tex / 48 MB).
  * 4 physical film print presets (Natural Negative, Cine Print, Slide Vivid, Pastel Airy) with
    Strength, Latitude, DIR Inter-layer Couplers, Pre-Flash, and Warmth controls.
  * Universal `.cube` / HALD PNG/TIFF 3D LUT loader (UTF-8 BOM, inline comments, DOMAIN_MIN/MAX,
    automatic 1D skipping), pre-LUT highlight protection shaper, folder category filtering, and
    one-click `.cube`/PNG import into `我的LUT/已导入/`.
  * Interactive 1200px draft preview during live drags with automatic crisp settle + HD Full-Res toggle.
- Crop, Level Ruler, Guided Upright & Panorama Stitching (v4.8.0):
  * Precision `-45°..+45°` sliding Level Ruler (`Alt` 0.25x fine drag, `0°` magnetic detent, inline
    numeric input, `±0.2°` nudges, canvas Straighten Line tool, auto-constrain inscribed crop with 0° rebound).
  * Multi-cue Auto-Straighten (Scharr + NMS + Radon + PCA + symmetric keystone suppression).
  * Guided Upright with 2–4 interactive cyan/amber perspective guides & zero-black-border auto-crop.
  * Aspect ratio preset grid (`Free / Original / 1:1 / 4:3 / 3:2 / 16:9 / 5:4`) with live pixel readout
    and outer-frame turntable rotation drag.
  * Multi-image Panorama Stitching (Cylindrical / Planar / Spherical, coarse-to-fine NCC, Kruskal MST,
    gain compensation, 4-level Laplacian pyramid multi-band blending, largest inscribed crop -> 16-bit TIFF).
- Soft Proofing & Custom ICC Export (v4.8.0):
  * LittleCMS 2 (`lcms2`, MIT) real-time Soft Proofing (`Shift+S`) for sRGB, Display P3, Adobe RGB,
    Generic CMYK (Windows SWOP), and imported `.icc`/`.icm` profiles with Perceptual / Relative Colorimetric
    intent, paper/ink simulation, and cyan out-of-gamut warning.
  * Export supports custom `.icc`/`.icm` profile conversion and Exiv2 ICC profile embedding.
- Bidirectional Adobe XMP & macOS Sidecar Compatibility (v4.9.2):
  * Full `.rawforge.json` and Adobe `.xmp` round-trip including CameraProfile, UprightFourSegments0..3,
    LR-aligned CropAngle, and `<crs:MaskGroupBasedCorrections>` (local masks & adjustments).
- Local AI Photo Edit & 36-Layer Aesthetic SFT v2 + QAT2 Adapter Support (v4.9.2):
  * Synced to upstream v4.9.2 Stage-2 36-layer aesthetic SFT v2 + 4-bit QAT2 adapter
    (`Phos-AI-Adapter-Qwen3-VL-4B-v2-QAT2.zip`, SHA-256 verified via `adapter-manifest.json`),
    with hot-loaded priority (`PHOS_PHOTO_AI_ADAPTER` -> `%LOCALAPPDATA%\Phos\AI\Adapter\` ->
    `%LOCALAPPDATA%\Phos\AI\Prepared\` -> bundled), Model Hub live detection, and enhanced
    offline NativePhotoPlanner with portrait/curve/HSL aesthetic presets.

Quick Start & Companion Scripts
-------------------------------
Launch `Phos.exe` directly — no installation or MSYS2 runtime is required.

1. Download optional SHA-256 verified ONNX AI models (`%LOCALAPPDATA%\Phos\Models\`):
   powershell -ExecutionPolicy Bypass -File .\fetch_models.ps1
   (Add `-Mirror` to use hf-mirror.com)

2. Install 34 curated sRGB-adapted film LUTs (`Documents\RawTherapee\HaldCLUT\`, streamed via HTTP Range):
   powershell -ExecutionPolicy Bypass -File .\fetch_luts.ps1
   (Add `-SkipIwltbap` to skip freeware IWLTBAP LUTs; `-Mode clean` backs up old folder and keeps `我的LUT`)

3. Hot-update v4.9.2 Qwen3-VL-4B QAT2 GGUF LoRA adapter (`%LOCALAPPDATA%\Phos\AI\Adapter\`):
   powershell -ExecutionPolicy Bypass -File .\update_ai_adapter.ps1 -AdapterGguf <path-to-phos-v2-qat2.gguf>
   (For upstream macOS MLX `Phos-AI-Adapter-Qwen3-VL-4B-v2-QAT2.zip`, convert offline first with `convert_mlx_adapter_to_gguf.py`; official hashes are in `adapter-manifest.json`)

Licensing Note (HEIC Export)
----------------------------
Per MIT/open-source licensing rules, GPL libx265/libx264 codecs are strictly excluded.
HEIC encoding probes Microsoft's Windows WIC HEIF/HEVC extension if installed; otherwise
Gain-Map Ultra HDR JPEG and 16-bit Display P3/Custom-ICC PNG/TIFF are provided natively.

Keyboard Shortcuts
------------------
Ctrl+O          Open Folder             Ctrl+Shift+O   Open Photos
Ctrl+Z          Undo                    Ctrl+Shift+Z   Redo
Ctrl+C / Ctrl+V Copy / Paste Edits       Ctrl+E         Export
Ctrl+1 / Ctrl+2 Browse / Edit           G              Grid / Single Photo
Enter           Edit Selected Photo     R              Crop (in Edit)
Backslash       Before / After          J              Clipping Warning
Shift+S         Toggle Soft Proofing    Esc            Exit Active Canvas Tool
0-5 / P / X     Rate / Pick / Reject

Build the Portable ZIP from Source
----------------------------------
Run the root GitHub Actions workflow "Windows x64 Build & Verify" or use an x64 Windows
host with Flutter 3.50.2, Visual Studio with Desktop development with C++, and the MSYS2
UCRT64 packages listed in .github/workflows/windows-build.yml.

From the windows directory, run these commands in PowerShell. Set PHOS_UCRT_BIN to the
actual ucrt64/bin directory used by your MSYS2 installation.

   $env:PHOS_UCRT_BIN = 'C:\msys64\ucrt64\bin'
   $env:PATH = "$env:PHOS_UCRT_BIN;$env:PATH"
   cmake -S engine -B engine/build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++
   cmake --build engine/build --parallel
   .\scripts\package_release.ps1

The package and checksum are generated in windows/dist. Extract the complete archive and
run its root Phos.exe with --smoke-ui to check the launcher, Flutter app and native engine startup.
