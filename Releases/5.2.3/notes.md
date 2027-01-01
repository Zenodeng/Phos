## Phos 5.2.3 · 成片反解与个人风格学习

- **把昨天导出的 JPG 用起来**　按 A 打开「AI 修图 → 风格」。只有成片时，点「从当前目录学习」，再用「用成片对色」将图片设为参考。多张成片可自行选择。换到要修的照片，先比较效果再应用。
- **手动指定原图和成片**　打开「成片反解」，选择要调整的原图和同一画面导出的 JPG、HEIC 或 TIFF，点「估算并预览」。原图会在工作区打开。两张照片可以改过名，也可以放在不同的文件夹。
- **先看预览，再决定保存什么**　「应用到此版本」只调整当前原片或副本，之后可微调或撤销。「单独存为风格样片」会新建一份标有「成片估算」的档案，保留照片及其调色记录。切图、换参考图或将强度归零会清除旧预览。
- **识别不合适的配对**　把 RAW 选作成片时会提示检查方向。两端指向同一文件、画面或裁剪相差太多、估算无法稳定改善效果时，Phos 会说明原因。估算只能接近整体色调和明暗，无法找回当时的完整滑杆数值、蒙版或局部修饰。连拍或固定机位的照片可能很相似，应用前请核对拍摄时间和画面细节。
- **看清哪些照片可以学习**　文件夹扫描会分别列出照片和可学习的版本。风格学习读取 Phos JSON 或支持的 XMP 调色记录。没有记录、只有打星或裁剪、照片和记录损坏等情况可逐项查看。仅把同名 RAW 放在 JPG 旁边不会生成调色记录。
- **选择具体版本和记录来源**　主图与调过色的虚拟副本可分别选择。主图同时存在两份有效调色记录时，优先读取 Phos JSON。多张照片共用一份旧记录时，需指定它属于哪一张。副本被删除或重建后需重新扫描。
- **同名照片分别保留**　不同项目中的同名照片可以加入同一档案。再次追加同一张照片的相同版本会跳过，即使改过文件名也会提示原名。调色变化后可确认另加一个版本。遇到无法核对来源的旧样片，原样片会保留。
- **档案可恢复**　每份档案最多 500 个样片。超出容量时可先核对未选项，不会自动移出旧样片。追加前保留上一版，可从档案菜单恢复。删除后可在当前会话撤销。升级后可继续使用原有档案。
- **防止过期或失败的写入**　保存前会重新检查照片、调色记录和磁盘上的档案。其他窗口已经更改或删除档案时，会阻止过时的写回。取消学习、保存失败或没有新样片时，不再误报更新。
- **批量操作可以直接重试**　风格、参考图对色和自动初修在强度为零、取消或写入受阻后，会释放任务状态。调回有效强度即可重试。批量处理前请核对按钮上的范围和张数，取消前已完成的照片会保留恢复快照。
- **单张预览和批量使用同一份输入**　应用个人风格时，单张与批量沿用相同的 RAW 解码、取样尺寸和相机信息。对同一版本、起始参数、档案和强度，可先试一张，再将同样的处理应用到所选照片。
- **恢复中断的导出**　当导出文件还没生成时，macOS 有时会给同一个文件夹返回两种路径。Phos 现在会核对输出目录本身，避免把有效的续传记录误报为损坏。输出目录被替换、成片被指向其他目录或客户回执不符时，仍会停止导出。
- **修正离线评测**　修正奇数边长图片重复解码后自比出现色差的问题。评测工具用相同网格比较两张图片，并计入边缘像素。新结果标有 oklab-grid-v2，旧数据请用相同工具重测后再比较。

适用于 Apple 芯片 Mac，macOS 15 或更高版本。首选 DMG，ZIP 可备用。本版采用本地签名，未通过 Apple 公证。首次打开前请核对 SHA-256。[安装与校验](https://zenodeng.com/help#download-help)

## Phos 5.2.3 · Match Export and reliable style profiles

- **Reuse an exported JPEG**　Press A and open AI Edit → Style. If you only have finished images, choose Learn Current Folder, then Use as Reference. Pick an image, switch to the photo you want to edit and compare the preview before applying it.
- **Match an original to a finished image**　Open Match Export. Select the original you want to edit and a JPEG, HEIC or TIFF of the same frame. Choose Estimate & Preview. The original opens in the workspace. The files can have different names and live in different folders.
- **Choose what to save**　Apply to Version changes only the current original or virtual copy. You can adjust or undo the result. Save as Separate Sample creates a new profile marked Estimated from export and leaves the photo and its edits untouched. Switching photos, changing the reference or setting strength to zero clears the preview.
- **Check the pairing**　Phos flags a RAW in the finished image slot. It explains when both choices point to the same file, the frames or crops differ too much, or the estimate produces no reliable improvement. An estimate approximates global color and tone. It cannot recover the exact sliders, masks or local retouching. Frames from a burst or a fixed camera can look alike. Check the capture time and fine details before applying.
- **See which edits are available**　Folder scans count photos and eligible versions separately. Learning reads Phos JSON or supported XMP color edits. Review missing records, ratings or crops alone, damaged files and other skipped items. Placing a RAW beside a JPEG does not create an edit record.
- **Select the right version**　Choose individual edited virtual copies and originals. If both records contain usable edits for the original, Phos JSON takes precedence over XMP. Assign a shared legacy record to one photo. Rescan if a virtual copy has been deleted or recreated.
- **Keep different photos with the same name**　Photos from different projects can share a filename in a profile. Importing an identical version again skips it, even after a rename. Confirm a changed grade to add a new version. Older samples without a verifiable source are preserved.
- **Recover a profile**　Profiles hold up to 500 samples. Review the excluded items when space runs out. Existing samples stay in place. The profile menu lets you restore the previous version after an append. You can undo a deletion during the current session. Existing profiles still work after the upgrade.
- **Protect unsaved work**　Phos rechecks source files, edits and the stored profile before writing. A stale window cannot overwrite a change or recreate a deleted profile. Cancelled work, failed writes and imports with no new samples no longer report a successful update.
- **Retry batch edits**　Style, reference matching and Auto release the batch task after zero strength, cancellation or a blocked write. Set a positive strength and retry. Check the scope and count on the button first. Photos completed before cancellation keep a recovery snapshot.
- **Preview one photo before applying a style to a batch**　Single and batch style edits use the same RAW decode, sample size and camera information. The same photo version, starting settings, profile and strength now follow the same processing path.
- **Resume interrupted exports**　macOS can return different paths for the same folder before a file exists. Phos now checks the parent directory directly so a pending output can be recovered. A replacement folder, a destination outside that folder or a mismatched client receipt still blocks delivery.
- **Correct offline measurements**　The evaluation tool now measures both images on the same pixel grid, including partial edge blocks. It eliminates spurious color differences on odd-sized images compared with themselves. New results carry the oklab-grid-v2 label. Rerun older comparisons with the same tool before comparing scores.

For Apple silicon and macOS 15 or later. Download the DMG or use the ZIP fallback. This build is ad-hoc signed and has not been notarized by Apple. Check the SHA-256 digest before opening. [Installation and verification](https://zenodeng.com/en/help#download-help)

Copyright (c) 2026–2027 Zeno

[Apache License 2.0](https://github.com/Zenodeng/Phos/blob/v5.2.3/LICENSE) · [NOTICE](https://github.com/Zenodeng/Phos/blob/v5.2.3/NOTICE)
