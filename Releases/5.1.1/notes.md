## Phos 5.1.1 · 选片与交付可靠性

- **客户选片**　逐行核对图库编号，结合本地原片摘要和虚拟副本身份检查客户回执。缺少编号、混入其他图库或原片被替换时，无法确认的选择不会写入色标。
- **保留摄影师标记**　只给无色标照片加绿标。用「仅显示本次客户选择」查看已核实的照片。切换文件夹或退出前，可在文件菜单撤销上次导入新增的绿标。原有绿标和后来更改的颜色会保留。
- **批量导出**　记录未完成的任务。中断后接回原输出磁盘，选择「文件 → 恢复未完成导出」，核对结果后继续。已完成的成片会校验内容，遇到同名文件会另取文件名。原片或编辑发生变化时请重新核对并发起新任务。
- **交互修复**　色调滑杆左侧为洋红、右侧为绿色，与实际调色方向一致。修复拖动窗口时重复设置位置导致的抖动。

**旧图库升级提示**　5.1.0 及更早生成的选片图库缺少原片内容摘要。保留原网页、CSV 和本地映射，人工核对客户选择。需要自动匹配时，请用新版重新生成图库，并从该图库重新导出回执。

适用于 Apple 芯片 Mac，macOS 15 或更高版本。推荐 DMG，ZIP 可作为备选。使用本地签名，未经 Apple 公证。首次打开前请核对 SHA-256。[安装与校验说明](https://zenodeng.com/help#download-help)

## English

- **Client proofing** · Phos checks gallery IDs across the receipt and verifies originals and virtual copies against the local gallery map. Unverified rows stay unchanged.
- **Color labels** · Only unlabeled photos receive a green label. Filter the latest client selection independently of color. Before switching folders or quitting, use the File menu to undo the newly added green labels. Existing green labels and later color changes are preserved.
- **Batch export** · Reconnect the destination and choose **File → Resume Unfinished Export** to review an interrupted job. Phos checks completed files, avoids overwriting existing files and flags changed originals or edits for review.
- **Interaction** · The tint track now matches the rendered effect, with magenta on the left and green on the right. Fixed jitter caused by applying a window drag twice.

**Older galleries** · Maps from 5.1.0 and earlier lack original-file checksums. Keep the original gallery, CSV and local map for manual review. For automatic matching, create a new gallery and export a new receipt from it.

Apple silicon, macOS 15 or later. Download the DMG or use the ZIP as a fallback. This release is ad-hoc signed and has not been notarized by Apple. Verify SHA-256 before opening. [Installation and verification](https://zenodeng.com/en/help#download-help)
