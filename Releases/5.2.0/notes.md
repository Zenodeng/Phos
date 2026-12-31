## Phos 5.2.0 · 外部精修、HDR 导出与摄影相框

- **外部精修**　从「照片 → 在外部编辑器中编辑」选择应用。Phos 把当前调整写入独立的 16 位 Display P3 TIFF，原片和编辑记录保持不变。在外部应用中保存到同一份 TIFF，缩略图、尺寸和画布会随之刷新，稍后再次保存也能同步。
- **HDR 与广色域导出**　新增 +1 至 +4 EV 的 HDR 峰值余量控制。导出 JPEG 或 HEIC 时，可选择平滑高光过渡来生成 SDR 底图。JPEG 使用 8 位底图和 ISO HDR 增益图，普通查看器可以显示 SDR 底图。HEIC 优先使用 10 位底图加增益图，编码器也可能输出 8 位底图加增益图或 10 位 PQ。PNG 和 TIFF 输出 16 位线性 Display P3，不附加增益图。HDR 效果取决于查看器和显示设备。
- **摄影相框**　在导出窗口的「相框与 EXIF 边框」中选择画廊纯留白、底部 EXIF 参数栏、拍立得相纸、35mm 胶片齿孔或氛围模糊衬底。SDR 和 HDR 共用相框配色。加框后成片尺寸会增大，有交付尺寸要求时请核对最终像素。
- **自动调整黑块**　修复在「明暗」面板点击「自动」后，部分照片的暗部偶尔出现黑色小方块的问题。预览和导出都已修复。此前导出的照片若有黑块，请用新版打开原片和已有编辑，检查后重新导出。
- **滑杆与导出恢复**　快速松开滑杆或取消调整后，画布会恢复清晰预览。修复检查未完成任务时偶尔漏列导出记录的问题。接回输出磁盘后，从「文件 → 恢复未完成导出」核对进度。
- **升级与交付**　保留 5.1.1 的客户选片核验与已有色标保护。5.1.0 及更早生成的图库仍需人工核对，或用新版重建图库并重新取得回执。外部精修 TIFF 可能保留 GPS，分享前可在最终导出时勾选「移除 GPS 位置隐私信息」。

适用于 Apple 芯片 Mac，macOS 15 或更高版本。推荐 DMG，ZIP 可作为备选。使用本地签名，未经 Apple 公证。首次打开前请核对 SHA-256。[安装与校验说明](https://zenodeng.com/help#download-help)

## English · External editing, HDR export and photo frames

- **External editing** · Choose Photos → Edit in External Editor. Phos renders your adjustments to a separate 16-bit Display P3 TIFF and preserves the original and its edit history. Save back to the same TIFF to refresh the thumbnail, dimensions and canvas in Phos, even on later saves.
- **HDR and wide-gamut export** · Set HDR Peak Headroom from +1 to +4 EV. For JPEG or HEIC, choose smooth highlight roll-off for the SDR base. JPEG pairs an 8-bit SDR base with an ISO HDR gain map. HEIC prefers a 10-bit base with a gain map. Depending on the encoder, it may use an 8-bit base with a gain map or 10-bit PQ. PNG and TIFF use 16-bit linear Display P3 without a gain map. HDR playback depends on the viewer and display.
- **Photo frames** · Under Frame & EXIF Border, choose a gallery matte, EXIF strip, instant print, 35 mm film border or blurred backdrop. SDR and HDR share the same frame colors. Frames add pixels around the image, so check the final dimensions before delivery.
- **Black squares after Auto** · Fixed intermittent black squares in dark areas after using Auto in the Light panel. The fix covers previews and exports. For affected exports, open the original with its edits in this version, review the image and export it again.
- **Sliders and export recovery** · The canvas returns to a sharp preview after a quick slider release or cancellation. Fixed an intermittent issue where unfinished exports could be missing from the list. Reconnect the destination and choose File → Resume Unfinished Export to review progress.
- **Upgrading and sharing** · The client selection checks and color label protections from 5.1.1 remain in place. For galleries created in 5.1.0 or earlier, review selections manually or recreate the gallery and obtain a new receipt. External editing TIFFs can retain GPS data. To remove it, select Strip GPS Location Privacy Data on final export.

Apple silicon, macOS 15 or later. Download the DMG or use the ZIP as a fallback. This release is ad-hoc signed and has not been notarized by Apple. Verify SHA-256 before opening. [Installation and verification](https://zenodeng.com/en/help#download-help)
