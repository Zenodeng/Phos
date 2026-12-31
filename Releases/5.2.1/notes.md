## Phos 5.2.1 · 原片变化检查与客户交付

- **请先检查旧成片**　如果在 5.2.0 中打开照片或导入客户回执后，曾用同名文件替换原片，旧成片可能混用画面和相机信息，批量交付也可能包含替换后的照片。请对照原片核查成片、相机型号和位置，必要时重新导出。分享时若需隐藏位置，请勾选「移除 GPS 位置隐私信息」。
- **单张与快捷导出**　已打开的原片丢失或发生变化时，Phos 会停止导出并保留当前调整。普通导出、上次设置、右键预设和主体抠图都会检查原片。请先保护未保存的调整，找回原片并核对后再打开文件夹。
- **客户选择**　回执中的每张照片都按图库、编号、原片内容和虚拟副本核对，已有红标或绿标的照片也一样。重新扫描目录或打开批量导出时会复核客户选择。同名文件、主图或同名新副本都不能替代选中的版本。原片不变时，可以继续精修。在 Phos 中改名或撤销改名会保留编辑。如果已选照片改名，请恢复原路径并重新导入回执，或重发图库确认。
- **导出范围**　在批量导出中选择「客户选择」，核对已通过、需确认和跳过的数量。找回缺失的原片或副本后，重新导入原回执。如果没有可交付的照片，客户导出会停止。主动选择「全部」会按普通方式导出整个目录，包含客户未选的照片。
- **多轮回执**　收到空表、缺少图库编号或混合多个图库的 CSV 时，上一轮选择仅供核对，原色标保持不变。重新导入有效回执后即可继续。若需退出客户核对，请在筛选菜单选择「结束客户核对，切回普通导出」。
- **重试与恢复**　5.2.1 新建的客户任务在重试和恢复时沿用最初核对的原片与副本信息。原片在导出期间发生变化时，出错的照片不会替换已有成品。早期任务没有这份客户核对记录，请重新导入回执并新建交付任务。5.1.0 及更早的图库请人工核对，或重新发图库确认。
- **开源许可**　Phos 主项目从 5.2.1 起采用 Apache License 2.0。原有 MIT 授权和声明保留在 NOTICE 中。历史版本、现有 Windows 预览版和第三方资源沿用各自的许可。

适用于 Apple 芯片 Mac 和 macOS 15 或更高版本。请优先使用 DMG，ZIP 可备用。本版采用本地签名，未通过 Apple 公证。请核对 SHA-256 后再打开。[安装和校验](https://zenodeng.com/help#download-help)

## Phos 5.2.1 · Original file checks and client delivery

- **Review earlier deliveries**　If you replaced a file under the same name after opening it or importing a client receipt in 5.2.0, an earlier export may have mixed image and camera data or included the replacement in a batch. Compare the delivered photos, camera model and location with the originals. Export again if needed. Select Strip GPS Location Privacy Data to omit the location.
- **Single and quick exports**　If the open original changes or disappears, Phos stops the export and keeps your adjustments. These checks also apply to last-used settings, context menu presets and subject cutouts. Protect unsaved edits, restore the original and check it before reopening the folder.
- **Client selections**　Phos checks the gallery, sequence number, source contents and virtual copy for each selected photo, including photos you already labeled red or green. It rechecks the selection on a folder rescan and in Batch Export. A file with the same name, the master or a recreated copy cannot stand in for the selected version. You can keep editing an unchanged original. Renaming a file in Phos or undoing a rename preserves edits. For a renamed client selection, restore its original path and reimport the receipt, or send a new gallery for confirmation.
- **Export scope**　Choose Client in Batch Export and check the verified, review and skipped counts. Restore missing originals or copies and reimport the receipt. If no selection can be verified, client export stops. Choosing All explicitly exports the entire folder as a regular batch, including photos the client did not select.
- **Multiple receipts**　If the CSV contains only a header, lacks the gallery ID or combines galleries, previous selections remain available for review only. Color labels stay intact. Import a valid receipt to continue, or choose End Client Review and Return to Regular Export in the filter menu.
- **Retries and recovery**　Client jobs created in 5.2.1 keep their original verification records across retries and recovery. If a source changes during export, the affected photo cannot overwrite an existing delivery. For older jobs, reimport the receipt and start a fresh delivery. For galleries created in 5.1.0 or earlier, review manually or send a new gallery for confirmation.
- **Open source license**　Starting with 5.2.1, the Phos project uses the Apache License 2.0. NOTICE preserves the original MIT permissions and notices. Previous releases, the existing Windows preview and third-party resources keep their respective terms.

Apple silicon, macOS 15 or later. Use the DMG or the ZIP fallback. This release is ad-hoc signed and has not been notarized by Apple. Verify SHA-256 before opening. [Installation and verification](https://zenodeng.com/en/help#download-help)

[Apache License 2.0](https://github.com/Zenodeng/Phos/blob/v5.2.1/LICENSE) · [NOTICE](https://github.com/Zenodeng/Phos/blob/v5.2.1/NOTICE)
