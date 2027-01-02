# 更新日志 / Changelog

本项目遵循语义化版本。日期为发布日（Asia/Shanghai）。

## [5.2.4] — 2027-01-02

### 多张成片学习与云端选片 / Learn Set and cloud proofing

- **只有 JPG 也能学风格**　按 A 打开「AI 修图 → 风格 → 多张学习」，点「选择多张成片…」。至少选两张不同的成片，建议先用三张色调接近的照片。核对样片，点「学习并预览」，满意后再保存。无需原图、JSON 或 XMP。
- **看清学到了什么**　成片参考提取一组照片共同的色彩、明暗和对比度。近似重复和风格偏离的照片会提示复核。每份档案最多 500 张。它不能推回原始滑杆、蒙版和局部修饰。「样片相似度」表示画面与样片的接近程度。
- **多对原图和成片一起估算**　在「多张学习」里点「选择多张原图…」，添加对应成片。原图和成片可以改名或分开放。对照缩略图，逐对确认原图、版本与成片方向。未确认的候选不会作为配对样片入档。只处理一对时仍可用「成片反解」。
- **同图可复用，换图可适配**　在原图、版本、解码和调整都一致时，「同图复用」以 1.00 强度重新使用保存的估算值。其他画面可用「按画面适配」。切换版本、替换同名文件或改变编辑后，旧预览失效。从副本切回主图前需要确认。
- **找回可用的风格档案**　区分成片估算、手动修改与已有调色记录，保留来源不明的旧样片。遇到档案损坏会列出问题，可核对有效备份再决定是否恢复。取消、空间不足或其他窗口已更新时，旧任务不会覆盖新版本。
- **重开照片还能调自动强度**　新版「明暗 → 自动」保存调整前的起点。没有继续手动修改时，重开后拉回 0% 可还原，再调高可重现效果。缺少起点的旧记录和之后的人工修改会受到保护。
- **云端选片**　在「文件 → 导出选片网页… → 云端发布」连接自己的 Cloudflare 账号。设置有效期和可选口令后分享相册。客户可在手机上点爱心、打星、写备注。回到发样的 Mac，进「在线相册…」点「拉取并导入」。爱心表示入选，只打星不会入选，重复拉取相同反馈不会增加轮次。可在「客户反馈明细」里按备注定位照片，管理在线相册。选片图加载失败后会自动重试。
- **发布前了解数据去向**　云端选片将预览、展示信息和客户反馈保存在你的 Cloudflare 账号中，服务用量和费用按该账号的方案计算。API 令牌保存在本机钥匙串。未设口令时，持链接者可查看相册。请先取得分享授权，交付后可在「在线相册…」清理相册。
- **现场扫码选片**　同一可信 Wi-Fi 下选「局域网扫码」，保持 Mac 和 Phos 在线。客户用浏览器打开，按需开启全尺寸 JPEG 成片下载，默认关闭。局域网使用未加密的 HTTP，离场前请停止分享。原有本地网页和 CSV 回执仍可用。

适用于 Apple 芯片 Mac 和 macOS 15 或更高版本。下载 DMG，或选用完整 ZIP 备用包。此版本使用本地签名，未通过 Apple 公证。打开前请核对 SHA-256。[安装与校验](https://zenodeng.com/help#download-help) · [多张学习](https://zenodeng.com/help#style-learning) · [云端选片](https://zenodeng.com/help#cloud-proofing)

### English

- **Start with finished images alone**　Press A and open **AI Edit → Style → Learn Set → Select Exports…**. Pick at least two distinct exports. Three with a consistent look make a good first set. Review the samples, preview the result and save when ready. No originals, JSON or XMP required.
- **Know what the profile captures**　Phos learns shared color, brightness and contrast. Review similar frames and outliers before saving up to 500 samples per profile. A finished image cannot reveal the original sliders, masks or local retouching. Sample similarity shows how closely the photo resembles the samples.
- **Estimate adjustments from multiple pairs**　Choose **Select Originals…** in Learn Set and add the matching exports. Files can be renamed or stored in separate folders. Compare the previews and confirm each original, version and export in the correct order. Only confirmed pairs can enter the profile. **Match Export** still works for one pair.
- **Reuse an estimate on the original**　At strength 1.00, **Reuse on Original** restores the saved estimate when the file, version, decoding and edits match. Use **Adapt to Photo** for a different scene. Replacing a file or changing versions or edits invalidates the old preview. Switching from a copy to the main photo requires confirmation.
- **Recover a damaged profile**　See which samples came from estimates, subsequent edits or existing records. Older samples with unknown origins stay intact. Review a valid backup before restoring. A cancelled task, a full disk or an edit in another window cannot overwrite the newer profile.
- **Revisit Auto after reopening**　New Auto edits keep their starting point. If you have made no further manual edits, move the strength back to 0% to undo Auto and raise it again to recover the result. Phos protects later adjustments and older records without a saved baseline.
- **Collect picks online**　Choose **File → Export Proofing Gallery… → Cloud** and connect your own Cloudflare account. Set an expiry and an optional passcode. Clients can heart, rate and annotate photos on their phones. On the original Mac, open **Galleries… → Pull & Import**. Hearts select photos. Stars alone do not select them. Pulling identical feedback twice keeps one round. Use Client Feedback Details to jump from a note to its photo. Manage galleries from the Mac. Failed previews retry automatically.
- **Decide what to share**　Your Cloudflare account hosts previews, display information and feedback. Its usage limits and charges apply. The API token stays in the Mac keychain. Anyone with the link can open a gallery without a passcode. Get permission before sharing and remove galleries after delivery.
- **Share on location**　Choose **Local Network** on trusted Wi-Fi and keep Phos running. Clients can scan a QR code. Full-size JPEG downloads are off by default. Local sharing uses unencrypted HTTP. Stop sharing before leaving. Local galleries and CSV receipts remain available.

For Apple silicon and macOS 15 or later. Download the DMG or the complete ZIP fallback. This build is ad-hoc signed and has not been notarized by Apple. Check the SHA-256 digest before opening. [Installation and verification](https://zenodeng.com/en/help#download-help) · [Learn Set](https://zenodeng.com/en/help#style-learning) · [Cloud proofing](https://zenodeng.com/en/help#cloud-proofing)

## [5.2.3] — 2027-01-01

### 成片反解与个人风格学习 / Match Export and reliable style profiles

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

### English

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

## [5.2.2] — 2027-01-01

### 客户回执、成品尺寸与本地 AI / Client receipts, export dimensions and local AI

- **重新打开文件夹，继续上次交付**　在导出选片网页的 Mac 上，用 5.2.2 导入一次客户 CSV。下次打开同一照片文件夹，Phos 会恢复上次启用的回执，重新核对图库映射、原片内容和虚拟副本。原片被替换或副本缺失时，对应照片会列为待确认。重开文件夹不会再次写入绿标。
- **爱心入选，星级表达偏好**　新版选片网页、CSV 和 Mac 采用同一规则。只打星或只写备注的照片可以查看反馈，交付清单只收录点了爱心的照片。旧网页仍按原规则将爱心或星级计为入选。请保留原网页和每轮 CSV。
- **逐轮核对新增和取消**　从选片区的「客户回执」或编辑区的筛选菜单进入「客户回执与备注」。每份回执代表一轮完整选择。切换轮次可查看同一图库相对上轮新增和取消的照片，也能逐条标记已处理的备注。再次导入同一份 CSV 会回到原轮次。
- **确认零入选回执**　客户取消全部选择后，新网页仍能导出带图库和轮次编号的回执。确认启用后，当前清单变为 0 张，历史记录和色标保留。仅有表头、混合图库或轮次冲突的文件会暂停交付。编号残缺、星级无效或同一编号自相矛盾的行需人工核对。
- **按轮撤销新增绿标**　已有的色标会保留。撤销只针对该轮实际新增、且仍能核实来源的绿标。手动改过的色标会保留。客户入选与色标分开，点击「查看入选照片」可以一起查看带不同色标的入选照片。
- **对照发给客户的小样**　使用新版生成选片网页时，Phos 会在本机保留一份不含原片元数据的小样。精修后可在回执中对照小样和最新调整，在客户交付前确认使用的版本。再次改动后需重新确认。旧图库无法补回当时的小样。
- **导出前看成品尺寸**　单张导出显示成品像素，批量导出显示首张成品。修改长边、裁切或相框样式后，尺寸随之更新。旧预设继续按「照片长边」计算。开启相框后选「含框成品长边」，即可把边框和参数栏一起限制在目标尺寸内。
- **相框文字与位置隐私**　相框开关控制画面中印出的文字，导出设置单独说明文件是否保留 GPS。需要去掉文件中的坐标时，勾选「移除 GPS 位置隐私信息」。
- **升级前后的注意事项**　回执历史、备注进度和小样保存在这台 Mac。换机或移动文件夹前请保留原片、旁档、图库映射和 CSV。5.1.0 及更早的图库需人工核对或重新发样。批量导出的「全部」会包含客户未选的照片，交付时请确认范围为「客户选择」。
- **新一代离线初修**　在「明暗」里点「自动」或按 ⌘U，即可使用随应用安装的 AestheticBase v3。新版会参考脸部、天空和主体的亮度与颜色做局部调整，仍可手动微调。若已导入自定义底座，Phos 会优先沿用它。
- **少量样片学习个人风格**　使用带有初修参数的样片时，Phos 会先为目标照片估算曝光，再参考样片的调整幅度。即使几张样片都偏暗，也会限制它们对整组照片曝光的影响。
- **三项可选本地模型**　在「扩展与模型中心」选择「从本地导入」，可分别使用中英文语义搜图、512 维人脸聚类和精细前景抠图。三项扩展需要自备兼容模型，应用和独立安装器都不含这些权重。没有安装时仍可使用关键词搜索、系统人脸特征和前景分割。

### English

- **Resume a delivery when you reopen a folder**　On the Mac that created the gallery, import the client CSV once in 5.2.2. Reopen the same photo folder and Phos restores the active receipt, then checks the gallery map, original contents and virtual copies again. Replaced originals and missing copies are flagged for review. Reopening a folder never reapplies green labels.
- **Hearts select photos. Stars express a preference.**　New galleries, their CSV files and the Mac app count picks the same way. Stars and notes remain visible as feedback. Only hearts add photos to the delivery list. Older galleries still count either a heart or a star rating as a pick. Keep the original gallery and each CSV.
- **Compare rounds and track notes**　Open Receipts in Browse, or choose Client Receipts & Notes in the Edit filter menu. Each receipt represents a complete selection. Switch rounds to see additions and withdrawals since the previous round in the same gallery. Mark individual notes as handled. Reimporting an identical CSV returns to the saved round.
- **Confirm an empty selection**　If the client clears every pick, a new gallery can still export a receipt with gallery and round IDs. Confirm it to clear the delivery list while keeping previous rounds and labels. A header alone, mixed galleries or a conflicting round pauses client delivery. Incomplete IDs, invalid ratings and conflicting rows need review.
- **Undo green labels by round**　Existing color labels stay in place. Undo removes only green labels Phos can trace to that round and skips labels you changed later. Show Picks includes all verified selections regardless of label color.
- **Compare the proof with your latest edits**　When creating a new gallery, Phos keeps a small copy of the sent JPEG on this Mac without the original metadata. Compare it with your latest edits in the receipt and confirm the edits for delivery. Another edit prompts a new review. Older galleries have no saved proof to display.
- **See the finished dimensions**　Export shows the final pixel dimensions for one photo or the first photo in a batch. The numbers update with the long edge, crop and frame. Existing presets keep using Photo long edge. With a frame enabled, choose Framed long edge to fit the entire result, including borders and captions, within the limit.
- **Check location data separately**　Frame controls govern text printed on the photo. Export settings indicate whether the file keeps GPS metadata. Choose Strip GPS Location Privacy Data to remove coordinates from the exported file.
- **Before you move or upgrade**　Receipt history, note progress and proofs stay on this Mac. Keep your originals, sidecars, gallery maps and CSV files. For galleries created in 5.1.0 or earlier, check picks manually or send a fresh gallery. Choose Client in Batch Export for delivery. All includes photos the client did not pick.
- **Updated offline Auto**　Click Auto in Light or press ⌘U to use the bundled AestheticBase v3. It considers faces, sky and the main subject when adjusting local light and color. You can refine the result by hand. If you installed a custom base model, Phos continues to prefer it.
- **Personal styles from a few photos**　With examples that include base adjustments, Phos estimates the exposure for each photo before applying a portion of the change learned from your examples. This limits how much a few dark examples can darken an entire set.
- **Three optional local models**　Choose Import Locally in Extensions & Model Hub for Chinese and English semantic search, 512-dimensional face clustering or finer foreground masks. Supply compatible models separately. The app and the optional installer exclude these weights. Keyword search, system face features and foreground segmentation still work without them.

## [5.2.1] — 2026-12-31

### 原片变化检查与客户交付 / Original file checks and client delivery

- **请先检查旧成片**　如果在 5.2.0 中打开照片或导入客户回执后，曾用同名文件替换原片，旧成片可能混用画面和相机信息，批量交付也可能包含替换后的照片。请对照原片核查成片、相机型号和位置，必要时重新导出。分享时若需隐藏位置，请勾选「移除 GPS 位置隐私信息」。
- **单张与快捷导出**　已打开的原片丢失或发生变化时，Phos 会停止导出并保留当前调整。普通导出、上次设置、右键预设和主体抠图都会检查原片。请先保护未保存的调整，找回原片并核对后再打开文件夹。
- **客户选择**　回执中的每张照片都按图库、编号、原片内容和虚拟副本核对，已有红标或绿标的照片也一样。重新扫描目录或打开批量导出时会复核客户选择。同名文件、主图或同名新副本都不能替代选中的版本。原片不变时，可以继续精修。在 Phos 中改名或撤销改名会保留编辑。如果已选照片改名，请恢复原路径并重新导入回执，或重发图库确认。
- **导出范围**　在批量导出中选择「客户选择」，核对已通过、需确认和跳过的数量。找回缺失的原片或副本后，重新导入原回执。如果没有可交付的照片，客户导出会停止。主动选择「全部」会按普通方式导出整个目录，包含客户未选的照片。
- **多轮回执**　收到空表、缺少图库编号或混合多个图库的 CSV 时，上一轮选择仅供核对，原色标保持不变。重新导入有效回执后即可继续。若需退出客户核对，请在筛选菜单选择「结束客户核对，切回普通导出」。
- **重试与恢复**　5.2.1 新建的客户任务在重试和恢复时沿用最初核对的原片与副本信息。原片在导出期间发生变化时，出错的照片不会替换已有成品。早期任务没有这份客户核对记录，请重新导入回执并新建交付任务。5.1.0 及更早的图库请人工核对，或重新发图库确认。
- **开源许可**　Phos 主项目从 5.2.1 起采用 Apache License 2.0。原有 MIT 授权和声明保留在 NOTICE 中。历史版本、现有 Windows 预览版和第三方资源沿用各自的许可。

### English

- **Review earlier deliveries**　If you replaced a file under the same name after opening it or importing a client receipt in 5.2.0, an earlier export may have mixed image and camera data or included the replacement in a batch. Compare the delivered photos, camera model and location with the originals. Export again if needed. Select Strip GPS Location Privacy Data to omit the location.
- **Single and quick exports**　If the open original changes or disappears, Phos stops the export and keeps your adjustments. These checks also apply to last-used settings, context menu presets and subject cutouts. Protect unsaved edits, restore the original and check it before reopening the folder.
- **Client selections**　Phos checks the gallery, sequence number, source contents and virtual copy for each selected photo, including photos you already labeled red or green. It rechecks the selection on a folder rescan and in Batch Export. A file with the same name, the master or a recreated copy cannot stand in for the selected version. You can keep editing an unchanged original. Renaming a file in Phos or undoing a rename preserves edits. For a renamed client selection, restore its original path and reimport the receipt, or send a new gallery for confirmation.
- **Export scope**　Choose Client in Batch Export and check the verified, review and skipped counts. Restore missing originals or copies and reimport the receipt. If no selection can be verified, client export stops. Choosing All explicitly exports the entire folder as a regular batch, including photos the client did not select.
- **Multiple receipts**　If the CSV contains only a header, lacks the gallery ID or combines galleries, previous selections remain available for review only. Color labels stay intact. Import a valid receipt to continue, or choose End Client Review and Return to Regular Export in the filter menu.
- **Retries and recovery**　Client jobs created in 5.2.1 keep their original verification records across retries and recovery. If a source changes during export, the affected photo cannot overwrite an existing delivery. For older jobs, reimport the receipt and start a fresh delivery. For galleries created in 5.1.0 or earlier, review manually or send a new gallery for confirmation.
- **Open source license**　Starting with 5.2.1, the Phos project uses the Apache License 2.0. NOTICE preserves the original MIT permissions and notices. Previous releases, the existing Windows preview and third-party resources keep their respective terms.

## [5.2.0] — 2026-12-31

### 外部精修、HDR 导出与摄影相框 / External editing, HDR export and photo frames

- **外部精修**　从「照片 → 在外部编辑器中编辑」选择应用。Phos 把当前调整写入独立的 16 位 Display P3 TIFF，原片和编辑记录保持不变。在外部应用中保存到同一份 TIFF，缩略图、尺寸和画布会随之刷新，稍后再次保存也能同步。
- **HDR 与广色域导出**　新增 +1 至 +4 EV 的 HDR 峰值余量控制。导出 JPEG 或 HEIC 时，可选择平滑高光过渡来生成 SDR 底图。JPEG 使用 8 位底图和 ISO HDR 增益图，普通查看器可以显示 SDR 底图。HEIC 优先使用 10 位底图加增益图，编码器也可能输出 8 位底图加增益图或 10 位 PQ。PNG 和 TIFF 输出 16 位线性 Display P3，不附加增益图。HDR 效果取决于查看器和显示设备。
- **摄影相框**　在导出窗口的「相框与 EXIF 边框」中选择画廊纯留白、底部 EXIF 参数栏、拍立得相纸、35mm 胶片齿孔或氛围模糊衬底。SDR 和 HDR 共用相框配色。加框后成片尺寸会增大，有交付尺寸要求时请核对最终像素。
- **自动调整黑块**　修复在「明暗」面板点击「自动」后，部分照片的暗部偶尔出现黑色小方块的问题。预览和导出都已修复。此前导出的照片若有黑块，请用新版打开原片和已有编辑，检查后重新导出。
- **滑杆与导出恢复**　快速松开滑杆或取消调整后，画布会恢复清晰预览。修复检查未完成任务时偶尔漏列导出记录的问题。接回输出磁盘后，从「文件 → 恢复未完成导出」核对进度。
- **升级与交付**　保留 5.1.1 的客户选片核验与已有色标保护。5.1.0 及更早生成的图库仍需人工核对，或用新版重建图库并重新取得回执。外部精修 TIFF 可能保留 GPS，分享前可在最终导出时勾选「移除 GPS 位置隐私信息」。

### English

- **External editing** · Choose Photos → Edit in External Editor. Phos renders your adjustments to a separate 16-bit Display P3 TIFF and preserves the original and its edit history. Save back to the same TIFF to refresh the thumbnail, dimensions and canvas in Phos, even on later saves.
- **HDR and wide-gamut export** · Set HDR Peak Headroom from +1 to +4 EV. For JPEG or HEIC, choose smooth highlight roll-off for the SDR base. JPEG pairs an 8-bit SDR base with an ISO HDR gain map. HEIC prefers a 10-bit base with a gain map. Depending on the encoder, it may use an 8-bit base with a gain map or 10-bit PQ. PNG and TIFF use 16-bit linear Display P3 without a gain map. HDR playback depends on the viewer and display.
- **Photo frames** · Under Frame & EXIF Border, choose a gallery matte, EXIF strip, instant print, 35 mm film border or blurred backdrop. SDR and HDR share the same frame colors. Frames add pixels around the image, so check the final dimensions before delivery.
- **Black squares after Auto** · Fixed intermittent black squares in dark areas after using Auto in the Light panel. The fix covers previews and exports. For affected exports, open the original with its edits in this version, review the image and export it again.
- **Sliders and export recovery** · The canvas returns to a sharp preview after a quick slider release or cancellation. Fixed an intermittent issue where unfinished exports could be missing from the list. Reconnect the destination and choose File → Resume Unfinished Export to review progress.
- **Upgrading and sharing** · The client selection checks and color label protections from 5.1.1 remain in place. For galleries created in 5.1.0 or earlier, review selections manually or recreate the gallery and obtain a new receipt. External editing TIFFs can retain GPS data. To remove it, select Strip GPS Location Privacy Data on final export.

## [5.1.1] — 2026-12-29

### 选片与交付可靠性 / Proofing and delivery

- **客户选片**　逐行核对图库编号，结合本地原片摘要和虚拟副本身份检查客户回执。缺少编号、混入其他图库或原片被替换时，无法确认的选择不会写入色标。
- **保留摄影师标记**　只给无色标照片加绿标。用「仅显示本次客户选择」查看已核实的照片。切换文件夹或退出前，可在文件菜单撤销上次导入新增的绿标。原有绿标和后来更改的颜色会保留。
- **批量导出**　记录未完成的任务。中断后接回原输出磁盘，选择「文件 → 恢复未完成导出」，核对结果后继续。已完成的成片会校验内容，遇到同名文件会另取文件名。原片或编辑发生变化时请重新核对并发起新任务。
- **交互修复**　色调滑杆左侧为洋红、右侧为绿色，与实际调色方向一致。修复拖动窗口时重复设置位置导致的抖动。

**旧图库升级提示**　5.1.0 及更早生成的选片图库缺少原片内容摘要。保留原网页、CSV 和本地映射，人工核对客户选择。需要自动匹配时，请用新版重新生成图库，并从该图库重新导出回执。

### English


- **Client proofing** · Phos checks gallery IDs across the receipt and verifies originals and virtual copies against the local gallery map. Unverified rows stay unchanged.
- **Color labels** · Only unlabeled photos receive a green label. Filter the latest client selection independently of color. Before switching folders or quitting, use the File menu to undo the newly added green labels. Existing green labels and later color changes are preserved.
- **Batch export** · Reconnect the destination and choose **File → Resume Unfinished Export** to review an interrupted job. Phos checks completed files, avoids overwriting existing files and flags changed originals or edits for review.
- **Interaction** · The tint track now matches the rendered effect, with magenta on the left and green on the right. Fixed jitter caused by applying a window drag twice.

**Older galleries** · Maps from 5.1.0 and earlier lack original-file checksums. Keep the original gallery, CSV and local map for manual review. For automatic matching, create a new gallery and export a new receipt from it.

## [5.1.0] — 2026-12-27

### 底层核心性能优化 / Core Performance Benchmarks

| 测试项目 | 优化前 | 优化后 | 耗时降低 |
| --- | ---: | ---: | ---: |
| 5,000 条图库记录调色保存及列表更新 | 337.46 ms | 1.01 ms | 99.7% |
| 智能选片单条更新 | 29.50 ms | 0.92 ms | 96.9% |
| 3,000 个同名导出文件自动命名 | 441.84 ms | 35.92 ms | 91.9% |
| 串行 JPEG 导出，长边 2,200 像素 | 87.75 ms | 52.89 ms | 39.7% |
| 编辑工作区首次显示 | 758.14 ms | 567.01 ms | 25.2% |
| 10 张景深合成，固定已对齐帧 | 4,083.50 ms | 1,949.24 ms | 52.3% |

### 核心更新 / Highlights

- **底层可靠性与内存优化**：
  - 虚拟副本缩略图、重命名与跨窗口编辑完全隔离，旧异步请求不再回填到新记录；
  - 批量编辑与打星期间的手动调色改为基于快照并发安全合并，保留冲突快照，绝不覆盖损坏的 JSON 旁档；
  - 复杂编辑记录（蒙版、快照、副本、修复点 ≥ 8 项）移至后台合并准备，退出及切换前完整落盘；
  - 目录扫描支持即时取消；智能选片索引升级为 SQLite 事务增量写入（保留旧版 JSON 只读迁移）；
  - LibRaw 完整解码去除大尺寸浮点中间拷贝，Sony α6700/α7 III、Nikon Z6、Canon EOS R6 等样片峰值常驻内存降低 290–469 MiB；
  - 批量导出冻结选区、来源身份与目标命名，保护同名与运行中新出现的文件，支持安全取消与续跑。
- **交互动效与动态主题（`WorkspaceMotion`、`ThemeCustomization`）**：
  - 新增统一动效基元 `WorkspaceMotion` 与 SF Symbol 语义动效，`reduceMotion` 由静态闸门 100% 校验覆盖；
  - 新增 8 套预设主题色（香槟金、琥珀金、冰川蓝、青黛、鸢尾紫、珊瑚玫瑰、钛灰、跟随系统）与自定义强调色实时切换。
- **我的 Agent 连接（Codex / WorkBuddy / MCP）**：
  - 支持在 Phos 内开启或接续 Codex 共享对话，或通过本机 MCP 连接 WorkBuddy 等客户端；显式分项授权选片、调色与安全导出，支持一键撤销批调与随时断开。
- **云端视觉 API 与 Qwen 管线升级（`CloudVision`、`QwenPipeline`）**：
  - 新增可选云端视觉模型接入（内置阿里云百炼预设及自定义 OpenAI 兼容服务，免装本地 Python/MLX，密钥可选保存至钥匙串）；常用局部修图指令改为本机分流提速。
- **内置大师摄影参考库与联网灵感参考图（`MasterLibrary`、`Inspiration`）**：
  - 内置经典摄影大师作品参考库，参考图对色面板新增联网开源灵感图检索。

适用于 Apple 芯片 Mac，macOS 15 或更高版本。推荐下载 DMG，ZIP 为备选。使用本地签名，未经 Apple 公证。[首次安装指南](https://zenodeng.com/help#install)

### English

| Benchmark | Before | After | Reduction |
| --- | ---: | ---: | ---: |
| Save grade & refresh 5,000-item library | 337.46 ms | 1.01 ms | 99.7% |
| Single Smart Culling index update | 29.50 ms | 0.92 ms | 96.9% |
| Auto-name 3,000 colliding exports | 441.84 ms | 35.92 ms | 91.9% |
| Serial JPEG export (2,200 px long edge) | 87.75 ms | 52.89 ms | 39.7% |
| Edit workspace initial display | 758.14 ms | 567.01 ms | 25.2% |
| 10-frame focus stack (pre-aligned frames) | 4,083.50 ms | 1,949.24 ms | 52.3% |

- **Core reliability & memory**: Isolated virtual copy previews and renames; snapshot-based merge for concurrent batch/rating and manual edits; background preparation and safe flush before quit for large edit records (never overwriting corrupt JSON); cancellable folder scanning; SQLite incremental Smart Culling index (read-only legacy JSON migration); LibRaw full-decode peak RSS reduced by 290–469 MiB across Sony α6700/α7 III, Nikon Z6 and Canon EOS R6 samples; safe frozen batch exports with collision protection and resume.
- **Motion & dynamic themes**: Added unified `WorkspaceMotion` primitives and semantic SF Symbol animations with 100% `reduceMotion` policy enforcement, plus 8 preset themes (Champagne, Amber Gold, Glacier Blue, Sage Teal, Iris Violet, Coral Rose, Titanium, System) and custom accent colors.
- **My Agent (Codex / WorkBuddy / MCP)**: Start or resume Codex shared threads inside Phos, or connect WorkBuddy and other local MCP clients with explicit per-capability permissions, batch undo and instant disconnect.
- **Cloud Vision API & Qwen routing**: Optional cloud vision endpoint support (built-in Alibaba Cloud Bailian preset or custom OpenAI-compatible HTTPS APIs with optional Keychain storage, no local Python/MLX required), plus local fast-path routing for common adjustments.
- **Master Library & Inspiration search**: Bundled classic photography masterworks reference library and online open-source inspiration lookup in Color Match.

Apple silicon, macOS 15 or later. Ad hoc signed and not notarized. [Installation guide](https://zenodeng.com/en/help#install)

## [5.0.6] — 2026-12-23


- **外置硬盘导出**。修复部分 exFAT 磁盘在保存最后一步报错的问题。单张、快速和批量导出新文件时仍会保护同名文件。
- **34 款精选胶片 LUT**。修复 CineStill 800T v2 等使用 Windows 换行符的 LUT 无法解析的问题。增加备用下载地址、重试和失败明细。已有 33 款的用户可以再次安装胶片包，补齐缺项。
- **人像精修**。首次未找到人脸关键点时，自动用更清晰、提亮的临时图重试。也可在「细节 → 人像」中点击「重新检测」。检测不会改变照片曝光。

适用于 Apple 芯片 Mac，macOS 15 或更高版本。推荐下载 DMG，ZIP 为备选。使用本地签名，未经 Apple 公证。[首次安装指南](https://zenodeng.com/help#install)

### English

- Export new files to exFAT drives that do not support exclusive renaming. Single, quick and batch exports still protect existing files.
- Load CRLF-formatted LUTs such as CineStill 800T v2. The film pack installer retries downloads and reports failures. Run it again to fetch missing items.
- Portrait retouching retries missed landmarks on a brighter, higher-resolution preview. Use Rescan under Detail → Portrait to try again. Photo exposure stays unchanged.

Apple silicon, macOS 15 or later. Ad hoc signed and not notarized. [Installation guide](https://zenodeng.com/en/help#install)

## [5.0.5] — 2026-12-20

### 核心修复与稳定性升级 / Highlights & Major Fixes

- **多选照片批量粘贴调整（`Workflow.swift`、`AppMain.swift`、`WorkspaceCommands.swift`、`WorkspaceHost.swift`、`BridgeWorkspaceViews.swift`、`WorkspaceBrowser.swift`）**：
  - 修复多选照片时 `⌘V` 与菜单粘贴仅作用于最后一张照片的问题；支持 Browse / Edit 态按当前可见勾选范围批量粘贴调整并写入恢复快照，筛选隐藏全部勾选时严格保护不误改隐藏照片；`copyAdjustments()` 先刷新未落盘按键微调。
- **旋转 / 翻转 / 消除 / 平移对齐核心几何修复（`AppMain.swift`、`Alignment.swift`、`RetouchEngine.swift`）**：
  - 修正 90° 旋转方向反转与裁剪框 180° 翻转（含与水平翻转组合时的二面体群关系），旋转和水平翻转同步变换消除/修复点与源采样坐标；
  - 修复多帧堆栈平移对齐矩阵缩放方向反转（大分辨率代理回映射精度回归 `score=0.998, mae=0.74`），补齐 `blendTile`/`denoiseTile` 取消检查与分块 `autoreleasepool`。
- **交付物安全与可靠性加固（`ProofingExport.swift`、`ContactSheetRenderer.swift`、`AppMain.swift`）**：
  - 客户选片网页严格校验 `gallery_id` 与目录前缀防止路径遍历，`safeJSON` 补齐 `<` / `>` / `&` / `\u2028` / `\u2029` 转义，JS/Swift CSV 均对公式字符进行中和；重写基于 `unicodeScalars` 的单遍 RFC-4180 CSV 解析器（兼容 CRLF、带引号换行与 Excel 裁尾空列），阻止非法/缺失映射的 `gallery_id` 退化为 `1..N` 位置误匹配；CSV 回导改为非 toggle 精确标绿并报告只读/失败计数，导出参数与批量导出一致；
  - 联系表 PDF/JPEG 改写为同目录唯一临时文件 + 原子替换，取消或失败绝不误删已有原文件；`drawPage` 逐图响应取消，支持 9–10 行自适应标注防越界与极端 EXIF 防溢出。
- **人像、消除与人物聚类稳定性（`RetouchEngine.swift`、`PortraitRetouchKernel.swift`、`PortraitPane.swift`、`FaceClusterEngine.swift`、`Engine.swift`）**：
  - 修复 Core ML LaMa 非正方形 ROI 下采样 Range 崩溃、长条手动源点 ROI 偏移与多格式 `CVPixelBuffer` 解包；为 `CoreMLInpaintingEngine` 增加 `resetEpoch` 与加锁状态访问；
  - 新增 `resetPortraitTransientState()` 与任务令牌防止人像「检测瑕疵」切图卡死在运行态；分离 `maskAnalysisImage` 避免黑白/极暗调色污染蒙版缓存；`hessianRatio` 增加 `sign` 参数消除逐候选整图拷贝；补全人脸检测触发与锁定态隐藏蒙版入口；
  - 人物聚类算法优化为 $O(N^2 \cdot D)$ 距离矩阵并支持取消，变更 `personClusters` 自动失效 `visibleCache`，跨目录重扫保留兄弟目录簇、更新代表图并裁剪计数。
- **AI 统色、自动初修、本地 AI 环境与细节修复（`ColorMatchEngine.swift`、`NeuralAestheticEngine.swift`、`LocalPhotoAI.swift`、`Tools/OptionalModel/install_model.py`、`Models.swift`、`Inspector.swift`、`ParameterShortcuts.swift`、`Views.swift`、`WorkspaceSheets.swift`）**：
  - AI 统色 Stage 3 改为与 `lossDeltaE` 一致的 OKLab 分布级回验，避免构图不同时误回退；尊重 `matchHSL` / `matchColorGrade` 开关并在多视图画布改用异步调用；
  - `NeuralAestheticEngine.mergePrediction` 清理规则切换残留（`AutoTone` 蒙版 ID 与增益/去雾/降噪），`applyStrength` 不误删已编辑或用户手动删除的蒙版；`batchAutoDevelop` 透传 `adaptiveMasks`；`suggestCrops` 拒绝失真比例；
  - 修复 `install_model.py` 在官方 Python 3.11.9 空 `capath` 下的 SSL 校验失败（检测 `x509_ca == 0` 回退 `/etc/ssl/cert.pem`）、大文件分片续传有进度时重置重试计数、已完整 `.part` 哈希命中直接落盘及 `.venv/.phos-ready` 标记；`LocalPhotoAI` 引入缓存异步 SHA-256、配置变更即时重启服务、管理员安装可取消及串行管线 EOF 关 FD；
  - 统一 `contrastPivot` 范围为 `-50...50`，修复 `toggleCropMode` 预设悬停后误复用旧帧与 `refreshSynchronizedRecord` 撤销复活旧 `AutoTone`，统一 `jobRunning` 双启动竞态守卫，限制文字水印光栅化最大边长 `4096 px`，缓存 `MergeSheet` 预测路径并加初始化守卫，补齐 `finishCrop` 缓存清理与 `pendingXMPWrites` 追踪。
- **双语词库与全量 12 套回归验证（`en.json`、`LocalizationCatalog.swift`、`Tools/*`）**：
  - 双语 UI 词库扩充至 **`2,830`** 条（`0` 缺失）；新增 `test_install_model.py`（4/4）与 5.0.5 专项断言，全部通过 `test_audit100`（63）、`test_parameter_shortcuts`（90）、`test_p012_upgrade`、`test_workspace_r4`（250 + 36）、`test_portrait_retouch`（13）、`test_deliverables`（11）、`test_face_cluster`（7）、`test_focus_stack`（6）、`test_merge_stack`（11）、`test_aesthetic_v2`（16）与 `test_hang_and_usability`（50）。

### Highlights & Major Fixes (English)

- **Multi-Select Paste Adjustments**: Fixes `⌘V` and menu paste updating only the last selected photo; supports scoped multi-select paste in Browse and Edit with recovery snapshots, strict hidden-selection protection and pending nudge flushing before copy.
- **Rotation, Flip, Retouch & Translation Alignment Geometry Fixes**: Aligns 90° rotation direction and crop mapping with `Engine.oriented` (including flipped combinations), transforms retouch spot and source coordinates during rotation and flip, and fixes inverted proxy-to-full scale order in translation alignment (`score=0.998, mae=0.74`).
- **Deliverables Security & Atomic Safety**: Validates proofing `gallery_id` and directory prefixes against traversal, escapes `<`, `>`, `&`, `\u2028`, `\u2029` in `safeJSON`, neutralizes CSV formula injection, rewrites `parseClientCSV` as a single-pass `unicodeScalars` RFC-4180 parser, prevents mismatched `gallery_id` rows from falling back to `1..N`, imports green labels without toggling, and matches batch export parameters. Contact sheet PDF/JPEG writes use temp files with atomic replacement, per-photo cancellation, adaptive 9–10 row captions and safe EXIF integer bounds.
- **Portrait, Retouch & Face Clustering Stability**: Fixes Core ML LaMa non-square downsampling crashes, long manual-source clone ROIs, multi-format `CVPixelBuffer` unpacking and `CoreMLInpaintingEngine` locking/epochs; resets transient portrait blemish tasks on switch, isolates mask analysis from monochrome/dark grading, removes `hessianRatio` full-image copies, upgrades face clustering to $O(N^2 \cdot D)$ with cancellation, `visibleCache` invalidation and sibling-folder preservation.
- **ColorMatch, AutoTone, Optional Model Installer & Hardening**: Uses distribution-based OKLab Stage 3 checks and honors `matchHSL`/`matchColorGrade`; fixes `install_model.py` SSL fallback on empty `capath`, resumable progress retries, completed `.part` reuse and `.phos-ready` markers; adds async cached SHA-256, immediate server restarts and EOF-serialized pipes in `LocalPhotoAI`; aligns `contrastPivot` to `-50...50`, fixes `toggleCropMode` hover reuse and `refreshSynchronizedRecord` Undo state, tightens `jobRunning` guards, caps watermark rasterization at `4096 px`, caches `MergeSheet` output lookup and clears crop/XMP state reliably.

- [完整说明 / Release notes](Releases/5.0.5/notes.md)

## [5.0.4] — 2026-12-20

### 核心新增与重大修复 / Highlights & Major Fixes

- **人像精修面板与无损修补引擎（`PortraitPane.swift`、`PortraitRetouchKernel.swift`、`RetouchEngine.swift`、`MetalShaders.swift`、`Models.swift`）**：
  - 新增独立「人像」精修面板，支持磨皮、去瑕疵、亮眼、白牙与肤色统一（含人像部位蒙版预览），0% 时逐像素无损还原；
  - 升级防误报去瑕疵（规避眼镜框、眉毛与纹理误判）与干净源区搜索 + 泊松无缝修补（消除眼镜边缘色溢），支持与预设、批量同步及 `EditGroup` 无缝衔接，24MP 核心算子耗时实测约 `195.9 ms`。
- **AestheticBase v2：Vision 规则构图与语义区局部蒙版（`NeuralAestheticEngine.swift`、`Inspector.swift`、`Workflow.swift`）**：
  - 新增「构图建议」弹窗：在本机代理图上一次运行人脸、人形、显著性与地平线检测，生成 3 个不重叠规则构图候选（含自动水平拉直与防黑角收缩、三分法参考线、手动裁切替换确认与一步撤销，预热后耗时约 `31.2 ms`）；
  - 新增 12 维语义区局部标量（天空 / 主体 / 肤色）自动转换为可编辑、可撤销的 AI 局部蒙版，兼容随包内置的 `7.3 MB` `AestheticBase.mlmodelc`（未含 `local_scalars` 输出时自动回退 OKLab 语义分区测光），强度拉回 `0%` 精确移除 AI 蒙版并完整保留手动蒙版。
- **客户交付物工作流：选片网页、联系表 PDF 与社媒预设（`ProofingExport.swift`、`ContactSheetRenderer.swift`、`DeliverablesSheets.swift`、`Workspace*.swift`）**：
  - 支持导出零外链、自包含的离线客户选片网页（默认剥离 GPS 与敏感 EXIF、支持匿名编号、标星/备注并回导 BOM CSV），严格沿用 `checked-vs-visible` 作用域；
  - 支持导出 A4 / A3 / Letter 联系表排版 PDF（可按星级筛选并含文件名/星级/EXIF 摘要）；内置导出预设扩充至 `8` 款，新增小红书 `3:4`（`1080×1440`）、朋友圈 `4:5`（`1080×1350`）、短视频竖屏 `9:16`（`1080×1920`）、方图 `1:1`（`1080×1080`）居中裁切规格。
- **多帧堆栈升级：星轨、中位与焦点堆叠（`Alignment.swift`、`Models.swift`、`Views.swift`）**：
  - 新增 16-bit 流式星轨/光绘最大值堆栈（`maxStack`）、16-bit 中位去鬼影堆栈（`medianStack`，上限 64 帧），以及带链式单应/平移配准与导向滤波融合的焦点堆叠（`focusStack`），均自动忽略对齐透明黑边并支持进度回调与即时取消。
- **本机人物聚类与选片头像筛选（`FaceClusterEngine.swift`、`BridgeWorkspaceViews.swift`）**：
  - 基于 Vision 人脸检测与 `128-D` 特征向量实现本机人物聚类，支持多核并行索引（上限 4 线程，100 张图实测 `2.08s`，1,000 人脸索引 `0.57 MB`）、文件身份变更失效重算、自定义重命名/合并/移除/忽略持久化，并与星级等筛选条件 `AND` 叠加。
- **裁剪秒开与 AI 统色防卡死修复（`AppMain.swift`、`ColorMatchEngine.swift`、`Workflow.swift`、`Engine.swift`、`MaskEngine.swift`、`NeuralAestheticEngine.swift`）**：
  - 进入未裁剪照片的裁剪界面时直接同步复用 `.edited` 预览帧（禁止后台触发重神经算子），未改动退出/取消裁剪时同步恢复缓存帧，消除进裁剪等待 5 秒以上问题；
  - AI 统色采样探测剥离降噪/超分/虚化/消除/蒙版/人像/锐化并归零几何变换（`ColorMatchEngine.solve` 实测 `0.107s`、`ΔE 33.7→9.2`），为 `batchAIMatch`、`batchExport`、`batchApplyStyleProfile`、`synchronize`、`batchAutoDevelop` 统一补齐启动即显示 `0/N` 进度、`defer` 清理与全链路 `shouldCancel` 取消；
  - 隔离 `photoCacheID == nil` 时的 Vision 蒙版缓存以杜绝跨图串图（`diff=0.251`），后台文字水印改写为线程安全的纯 `CoreText` + `CGContext` 渲染，`NeuralAestheticEngine` 增加预测锁并将计算单元改为 `.cpuAndGPU`。
- **可选模型安装器断点续传与容错重写（`Tools/OptionalModel/install_model.py`、`LocalPhotoAI.swift`）**：
  - 用清单驱动的 `.part` 断点续传下载器替代 `snapshot_download`，支持 HTTP `206` 续传、`416` 恢复、`MB/s` 实时刷新进度、镜像与直连故障转移、Python 3.9/3.11 HTTP `308` 重定向兼容及 macOS 根证书兜底，并在 `LocalPhotoAI` 中透传镜像配置与末行错误摘要。
- **双语词库与全量回归验证（`en.json`、`LocalizationCatalog.swift`、`Tools/*.swift`）**：
  - 双语 UI 词库扩充至 **`2,820`** 条（`0` 缺失）；修正 `UpgradeVerificationTest` 中 `AIModelSlot` 6 槽位断言（含内置 `aestheticBase`）；完整通过 `test_audit100`（`45` 项）、`test_workspace_r4`（`415` 项）、`test_hang_and_usability`（`50` 项，含全部 20 个弹窗）、`test_p012_upgrade`、`test_aesthetic_v2`（`16` 项）、`test_portrait_retouch`（`12` 项）、`test_deliverables`（`9` 项）、`test_face_cluster`（`6` 项）、`test_focus_stack`（`6` 项）与 `test_merge_stack`（`10` 项）。

## [5.0.3] — 2026-12-18

### 核心优化与新增 / Highlights & Major Improvements

- **内置离线 AI 审美初修引擎（`NeuralAestheticEngine.swift`、`Resources/Models/AestheticBase.mlmodelc`、`AIModelHub.swift`、`Inspector.swift`、`AppMain.swift`）**：
  - 随应用直接内置 Apple Silicon / ANE 离线初修模型 `AestheticBase`（`~7.3 MB`，零 Python、无需下载、中位推理约 `24 ms`），在编辑面板点击「自动」或按 `⌘U` 即可按构图与人脸光影自适应调整曝光、反差、高光与色彩；
  - 在 224 张跨数据集盲测（FiveK + PPR10K 人像）中，总体 OKLab ΔE 均值由规则/旧基线 `9.75 / 6.56` 降至 **`5.90`**（PPR10K 人像由 `5.77` 降至 **`4.93`**），SSIM 升至 **`0.967`**（人像 **`0.974`**），高光溢出率压低至 `0.24%`、暗部死黑压低至 `0.31%`，大幅改善暗发与深色衣物细节保留；
  - 支持人像风格切换与 `0%–150%` 连续强度滑杆（拉回 `0%` 精确恢复初修前参数），完整保留手动白平衡、曲线、颜色分级、局部蒙版与降噪；自定义模型导入前校验输入输出张量兼容性，损坏时自动回退随应用内置模型。
- **个人风格学习、风格叠加预设与可展开 AI 工作台（`PersonalStyleEngine.swift`、`PersonalStyleNeuralTrainer.swift`、`NativeAISheet.swift`、`Workflow.swift`、`BridgeWorkspaceViews.swift`）**：
  - 新增本机个人风格学习（`5 → 20 → 60+` 样本平滑演进：k-NN → Ridge → 331-D 融合神经残差模型）、参考图统色、`Style Overlay` 风格叠加模式（保留 AI 影调/降噪与蒙版仅叠胶片色彩）以及支持展开独立弹窗的 Qwen AI 工作台；
  - 批量修图、批量参考图统色与批量个人风格应用支持虚拟副本并在每张有改动照片上自动创建快照；严格分离「已勾选」与「全部可见」口径——当筛选条件隐藏全部已勾选照片时批处理范围明确显示为 `0 张` 并禁用执行按钮，绝不误扩范围，且完整保护分析期间并发的手工调整。
- **智能挑片 2.0 精准防误杀（`SmartCullingEngine.swift`、`MultiViewCanvas.swift`）**：
  - 升级旋转不变眼部纵横比（EAR）闭眼判定、高反差锐利纹理与高斯模糊/高 ISO 噪点分离、EXIF 亚秒级拍摄时间连拍聚类及带文件身份校验的持久化 `VNFeaturePrint` 缓存（`SmartIndexV5`）；
  - 分析后先展示疑似闭眼/模糊/最佳帧建议与计数再应用标记，每组连拍最多推荐一张，无可靠最佳帧或最佳帧已淘汰时整组保留，自动淘汰跳过已精选/已标星/带色标/机内保护锁照片，支持一键「撤销上次一键挑片」，原片永不删除。
- **存储卡导入大幅提速与换文件安全回滚（`CameraCardEngine.swift`、`CardImportSheet.swift`、`CardImportSelection.swift`、`BridgeAssetManager.swift`）**：
  - 选片区浏览相机卡时可将筛选/勾选子集直接带入导入确认页，与按日期扫描共用 `CardImportSelectionModel` 配对联动计算并严格区分「整组预览」与「本次待写入」；
  - 720 张大批量导入场景下目录重叠校验耗时由 `122.2 ms` 降至 **`3.3 ms`**（`-O`），联动开关切换主线程最长停顿由 `229.7 ms / 344.0 ms` 降至 **`49.9 ms / 34.7 ms`**（`720` 张与 `2` 张首次开窗耗时仅差 `24.8 ms`）；
  - 新增导入全链路文件身份快照校验（拦截中途替换为同字节新 inode 文件、目录或符号链接）、旁档符号链接拦截、目标目录替换实时回滚，以及跨分类归档时为共存的同名 JPG/RAW 保留共享 `.XMP` 记录。
- **多窗口整理安全与区分大小写卷加固（`PhotoTargetResolution.swift`、`OrganizeFilesEngine`、`BatchRenameEngine`、`XMPSidecar.swift`、`BridgeWorkspaceViews.swift`）**：
  - 跨窗口拖放、复制和移动前提供确认与状态锁定，取消后立即停写并解锁界面；全面通过 64MB 区分大小写 APFS 稀疏镜像测试，加固大写 `.XMP` / `.JPG` 共享与限定旁档、虚拟副本、同名冲突及未完成裁剪草稿的双向安全机制。
- **导出统一、卡死清零与内存/预览流水线重构（`MetalEngine.swift`、`Engine.swift`、`MetadataIO.swift`、`Models.swift`、`WorkspaceSheets.swift`、`Update.swift`）**：
  - 统一多选照片即走批量导出作用域；照片右键「使用预设快速导出」对超长名称采用首尾保留截断（留出大小上限与 GPS 摘要，悬停显示全名）、重名旧预设独立 UUID 映射并可直达键盘管理表；
  - 按主机内存分档限制高内存 / HDR / 16-bit 导出并发度并切换独立短生命周期导出 `CIContext`，全面支持导出途中取消立即中断，消除大图导出与取消卡死；浏览模式采用快速解码并在切编辑时按需升级，集中治理全 18 类弹窗路由与非阻塞透视/散景采样，修复应用内更新重启卡顿。
- **预设 XMP 批量导入、快照隔离与交互打磨（`WorkspacePresetImport.swift`、`WorkspaceInspector.swift`、`WorkflowViews.swift`、`MaskAdvancedControls.swift`、`ParameterShortcuts.swift`）**：
  - 新增 `.xmp` 预设文件/文件夹批量导入（支持同组同名「保留两份 / 跳过 / 替换」、失败明细重试与一键撤回导入）；磁盘写满或只读失败时完整保留现有预设库；独立每张照片的快照列表变更确认；
  - 渐变/径向蒙版支持从画布外起笔并修复宽幅画布下自动蒙版/笔刷圆度与坐标对齐；完善 `⌘A` / `⌘D`、两次按 `I` 开关照片信息（不误输入关键词框）、`R / A / ⌘C / ⌘V` 焦点保护及水印九宫格纯键盘焦点与 VoiceOver 读屏数值播报。
- **兼容 macOS 15.0+ 与双语词库/手册同步（`Info.plist`、`Package.swift`、`WorkspaceMaterials.swift`、`InteractiveManualView.swift`、`en.json`、`LocalizationCatalog.swift`）**：
  - 将最低支持系统放宽至 Apple Silicon + **macOS 15.0+**（macOS 26+ 自动启用原生液态玻璃，早期系统平滑降级标准材质）；双语 UI 词库扩充并审计通过 **`2,687`** 条（0 缺失），同步更新交互式使用手册、官网帮助页与 [完整发布说明](Releases/5.0.3/notes.md)。

### Highlights & Major Improvements (English)

- **Built-in Offline AI Aesthetic Auto Engine**: Bundles on-device Core ML model `AestheticBase` (`~7.3 MB`, Apple silicon / ANE, zero Python, ~24 ms median inference) via Auto / `⌘U`; cuts 224-photo benchmark mean OKLab ΔE to `5.90` (`4.93` on PPR10K portraits) and lifts SSIM to `0.967` (`0.974` portraits) with `0.24%` highlight clip and `0.31%` black crush. Supports portrait styles, `0%–150%` Amount with exact `0%` restore, preservation of manual WB/curves/grading/masks/NR, strict model I/O validation on import and automatic bundled fallback when a user override is damaged.
- **Personal Style Learning & Scoped AI Batch Workflows**: Adds on-device Personal Style training (`k-NN → Ridge → 331-D neural residual`), Reference Color Match, Style Overlay presets, expandable AI studio with Qwen tab, snapshot-backed virtual-copy batch processing and strict checked-vs-visible scoping (showing `0` targets when filters hide all checked items rather than widening silently).
- **Smart Culling 2.0**: Upgrades rotation-invariant EAR blink checks, blur/high-ISO separation, sub-second EXIF burst grouping and identity-verified persistent `VNFeaturePrint` caching (`SmartIndexV5`), showing counts before applying flags, picking at most one winner per burst, protecting rated/picked/labeled/locked shots and supporting full undo.
- **High-Speed Card Imports & Mid-Transfer Rollback**: Reuses browse selections in Card Import with unified paired-linkage calculation, reducing `3×720` overlap checks from `122.2 ms → 3.3 ms` and main-thread toggle stalls from `229.7 / 344.0 ms → 49.9 / 34.7 ms`, while validating source file identity/symlinks, destination stability and shared `.XMP` preservation across category moves.
- **Cross-Window Organization, Unified Exports, Hang Elimination & Accessibility**: Adds cross-window transfer confirmations and case-sensitive APFS hardening; unifies multi-select batch export, compact duplicate-safe quick export menus, memory-capped concurrent exports with dedicated `CIContext`, responsive cancellation across 18 sheet routers, batch XMP preset import/undo, out-of-frame gradient masks, keyboard/VoiceOver watermark controls, macOS 15.0+ deployment support and `2,687` audited bilingual strings.

- [完整说明 / Release notes](Releases/5.0.3/notes.md)

## [5.0.2] — 2026-12-12

- 先显示预览，再补齐降噪与修复效果。改善画布平移、笔刷擦除、HDR 修复与换图过渡，保护虚拟副本、旁档与同名导出，增加更新包校验和安装备份。
- Progressive previews, canvas and brush improvements, safer HDR retouching, virtual copy and sidecar protection, and verified updates with backups.
- [完整说明 / Release notes](Releases/5.0.2/notes.md)

## [5.0.1] — 2026-12-11

### 新增与优化 / Added & Improved
- **修复选片网格卡片横向重叠（`MultiViewCanvas.swift`、`PremiumUI.swift`）**：将网格卡片缩略图改为零撑宽容器 + `.overlay` 裁切，并为外层卡片限定列宽与圆角裁剪，彻底消除 3:2 等宽画幅照片在网格视图中横向溢出并遮挡右侧相邻卡片边框与内容的问题。
- **编辑界面默认固定照片列表位置并保留横竖构图自动切换开关（`WorkspaceSessionState.swift`、`WorkspaceBrowser.swift`、`WorkspaceHost.swift`、`WorkspaceCommands.swift`、`OnboardingGuide.swift`、`InteractiveManualView.swift`）**：编辑工作区默认固定在底部胶片条，连续翻片时不再因横竖构图频繁跳动；在顶部看片视图下拉菜单、浏览器停靠按钮与系统菜单（`⌥⌘L`）中提供「固定在底部胶片条 / 固定在左侧列表 / 横竖构图自动切换（竖左横底）」直达切换与开关（关闭自动切换时立即锁定在当前位置），并平滑迁移旧版 `filmstrip` / `immersive` 偏好。
- **选片左侧栏「文件」与「筛选」合并为上下连贯排布（`BridgeWorkspaceViews.swift`）**：取消顶部双 Tab 切换，在单一垂直滚动栏中按「文件（快捷操作 / 相机存储卡 / 当前目录 / 收藏夹 / 卷宗与位置 / 最近访问）→ 筛选（状态栏 / 搜索框 / 星级、标记、焦段、镜头、格式等全部筛选分面）」上下衔接排布，支持各分组折叠与激活条件高亮圆点提示。
- **双语词库与回归自检（`LocalizationCatalog.swift`、`en.json`、`WorkspaceR4Test.swift`）**：同步更新双语界面词库至 `1,947` 条词条（0 缺失）；完整通过 R1–R4 工作区全量回归（324 项，含 Shell 34 项 / R2 54 项 / R3 72 项 / R4 164 项）与版本比较回归（12 项）。

## [5.0.0] — 2026-12-09

### 新增与优化 / Added & Improved
- **选片 / 编辑双工作区合一、构图自适应自动停靠与液态玻璃形变动效（`WorkspaceHost.swift`、`WorkspaceDockTransition.swift`、`WorkspaceSessionState.swift`、`WorkspaceCommands.swift`、`WorkspaceGlassStyles.swift`、`BridgeWorkspaceViews.swift`、`AppMain.swift`）**：整合为统一「选片 / 编辑」双工作区（`⌃⌘1 / ⌃⌘2`），按横竖构图自动切换左/底胶片条并支持手动锁定（`⌥⌘L`）；引入 0.34 秒液态玻璃「虚化收圆 → 液态展开」动效（`Accelerate` `vImage` 模糊 + 动态圆角 + `减少动态效果` 即时回退）与统一液态玻璃胶囊/表面样式。
- **类 Adobe Bridge 全链路选片与索尼优先相机存储卡直读（`CameraCardEngine.swift`、`CardImportSheet.swift`、`BridgeAssetManager.swift`、`BridgeWorkspaceViews.swift`、`FastCullPreview.swift`、`MultiViewCanvas.swift`、`WorkspaceBrowser.swift`、`AppMain.swift`）**：支持自动识别存储卡 `DCIM`、按日期分组及直接读取索尼 `.ARW` 等机内星标/保护锁（含 RAW+JPG/HIF 联动）、精确多星筛选（无星 / 1★–5★）、按日期/星级/日期+星级子目录导入与本地副本自动去只读锁；选片工作区支持精确多星/焦段范围与具体毫米数/镜头/机身/格式筛选、拖拽照片进文件夹、按星级/焦段/镜头批量整理（存储卡强制仅复制防误删）、右键快捷预设批量导出（不污染编辑参数）与在访达中显示；新增 `FastCullPreviewEngine` 零全读提取 `.ARW`/TIFF RAW 与 `.RAF` 内嵌 JPEG（含 EXIF/IFD0 方向修正）、28 槽缓存、邻张预取（`+1..+4 / -1..-2`）与 180ms 延迟全清解码。
- **应用内一键下载、SHA-256 校验与原地原子更新（`Update.swift`、`WorkspaceWindow.swift`、`WorkspaceHost.swift`、`StudioUI.swift`）**：新增应用内更新弹窗，支持流式下载与实时进度/取消、SHA-256 与 `minOS` 校验、`.dmg`/`.zip` 解包及 `CFBundleIdentifier` + `codesign --verify --deep --strict` 校验、备份旧版至 `~/Library/Application Support/Phos/UpdateBackups` 后原地原子替换并自动重启，保留网页手动下载兜底。
- **几乎无损的启动与看图性能优化（`MetalEngine.swift`、`Alignment.swift`、`AppMain.swift`、`BridgeWorkspaceViews.swift`、`Engine.swift`）**：启动后台预热 Metal 管线消除首图编译卡顿；`Engine.hasDisparity` 快速跳过普通相机 RAW 并接入 256 槽缓存；`PhotoFacetSummary` 记忆化缓存、24ms 合批刷新缩略图、普通缩略图接入内嵌预览快路径、邻张预取 GPU 烘焙前取消检查及 macOS 内存压力监听按需释放可重建缓存；新增解码无效 `CIImage` 校验保护。
- **原生液态玻璃交互式使用手册、快捷操作、消除修补与 DPO-v4d 模型清单同步（`InteractiveManualView.swift`、`OnboardingGuide.swift`、`Inspector.swift`、`Views.swift`、`WorkspaceInspector.swift`、`RetouchEngine.swift`、`ParameterShortcuts.swift`、`Models.swift`、`Tools/OptionalModel/*`、`Scripts/build_dpo_pairs.py`）**：新增原生液态玻璃交互式使用手册（界面图解 / 功能速查 / 实战流程 / 快捷键与外设）；支持单键 `R / I / A` 与 `⌘C / ⌘V` 直接粘贴（带输入框焦点保护）、自定义裁剪比例弹窗、HSL 色块色板与预设空分组管理；修复长条多点 `.heal` 笔画寻源踩回自身掩膜缺陷；同步可选模型安装器指向 Stage-4d DPO-v4d 防偏紫微调权重。
- **双语词库与回归自检（`LocalizationCatalog.swift`、`en.json`、`WorkspaceShellTest.swift`、`WorkspaceR2Test.swift`、`WorkspaceR3Test.swift`、`WorkspaceR4Test.swift`、`ParameterShortcutsTest.swift`、`UpgradeVerificationTest.swift`）**：双语界面词库同步至 `1,947` 条词条（0 缺失）；完整通过 R1–R4 工作区全量回归（321 项，含 Shell 34 项 / R2 54 项 / R3 72 项 / R4 161 项）、P0–P3 升级自检（99 项）、TourBox 测试（120 项）、外设快捷键测试（85 项）与版本比较回归（12 项）。

## [4.9.9] — 2026-12-07

### 新增与优化 / Added & Improved
- **先消除后裁切/旋转坐标同步、前缀缓存提速与复制默认排除消除（`Models.swift`、`RetouchEngine.swift`、`Engine.swift`、`Workflow.swift`、`MultiViewCanvas.swift`、`Views.swift`、`RetouchPane.swift`、`AppMain.swift`）**：为 `RetouchSpot` 新增 `preGeometrySpace` 物理原图坐标系与 `RetouchSpaceTransform` 精确正逆映射（兼容旧工程 sidecar），先消除再旋转或裁切时修复点与源点不再偏移；`RetouchEngine` 新增 `prefixCache`（容量 12）配合 `Engine.hasCachedStage`，大幅消除消除后再调明暗滑块的卡顿；`EditGroup` 拆分独立 `.retouch` 组，复制调整参数默认不包含污点消除点位。
- **旋转后调明暗防抖动与切图帧缓存秒开（`AppMain.swift`、`MetalCanvasView.swift`、`Engine.swift`）**：旋转/拉直后在交互调色时稳定保持代理分辨率渲染尺幅并抑制 Metal 旋转边界露底，消除调明暗时的画面微抖动；新增 `previewFrameCache`（LRU 容量 12）并仅释放全像素原图缓存以保留代理源码，切回最近看过的照片可直接命中缓存秒开。
- **导出交互升级：新建文件夹、精确导出范围、限体积二分压缩与导出预设（`WorkspaceWindow.swift`、`WorkspaceSheets.swift`、`Inspector.swift`、`WorkspaceBrowser.swift`、`WorkspaceJobs.swift`、`MetadataIO.swift`、`Models.swift`）**：导出路径选择与存储面板启用「新建文件夹」按钮而源文件夹保持只读；批量导出支持按「已选 / 已筛选 / 旗标 / 全部」作用域导出，多选或筛选状态（如 5 星）不再误导出整夹；JPEG/HEIC（含 SDR 与 HDR Gain Map）支持「限制文件大小上限（MB）」二分质量压缩；内置 4 款常用导出预设并支持顶部单行预设条与自定义保存。
- **取消预设小预览窗改为主画布实时预览，XMP 自然排序与可折叠分组（`WorkspaceInspector.swift`、`AppMain.swift`、`Workflow.swift`、`WorkspaceHost.swift`）**：移除占用资源的预设小预览框，悬停/键盘聚焦预设时直接通过 `presetPreviewParams` 无损实时预览于主画布（不写入撤销历史）；自定义及导入 `.xmp` 预设统按本地化自然名称排序（并保持内置预设固定顺序以稳定快捷槽位与 TourBox `tall+c2`），新增自定义分组新建、重命名、移动、删除及分组折叠功能。
- **画布滚轮防误触缩放/平移、前后对比视口对齐与网格缩略图并发加载（`WorkspaceCanvasInput.swift`、`WorkspaceSessionState.swift`、`WorkspaceHost.swift`、`Views.swift`、`OnboardingGuide.swift`、`WorkspaceThumbnailScheduler.swift`、`MultiViewCanvas.swift`）**：无修饰键滚轮不再误触发缩放，放大后支持直接滚轮/触控板平移并抑制缩放惯性误平移，`⇧ / ⌥ / ⌘ + 滚轮` 与捏合围绕指针缩放并加入 3pt 防误拖阈值；未裁切/未旋转前后对比共享视口，切图恢复偏好非手动视图模式；网格看片改为分作用域可见集调度，在多卡片并发全显示的同时严格保证离屏缩略图不回挂。
- **双语词库与回归自检（`LocalizationCatalog.swift`、`en.json`、`UpgradeVerificationTest.swift`、`WorkspaceR4Test.swift`）**：双语界面词库同步至 `1,650` 条词条（0 缺失）；汇总后完整通过 R1–R4 工作区全量回归（268 项，含 R4 113 项）、P0–P3 升级自检、TourBox 120 项测试、快捷键 72 项测试与性能/渲染基准测试。

## [4.9.8] — 2026-12-06

### 新增与优化 / Added & Improved
- **TourBox 官方控制台 Max/MSP 协议 TCP 50500 桥接（`TourBoxAdapter.swift`、`TourBoxAdapterTest.swift`）**：按 TourBox 官方技术方案内置纯 POSIX 双栈回环（`127.0.0.1` & `[::1]`）TCP 50500 服务端（默认开机自动开启、免退 TourBox 控制台，全型号兼容 Neo / Lite / Elite / Elite Plus 及最新固件）；完整解码 14 按钮按下/抬起与 `Max/MSP` 旋钮编码（`196/132/201/137/207/143`）及 4 字节对齐/粘包帧，支持断线自动回到监听待机并无缝重连，全面复用双击、组合键、悬停大转盘、7 项蒙版及逐键功能树自定义。

## [4.9.7] — 2026-12-06

### 新增与优化 / Added & Improved
- **TourBox「转」大转盘默认智能悬停调参（`TourBoxAdapter.swift`、`ParameterShortcuts.swift`、`WorkspaceCommands.swift`）**：将「转」大转盘默认行为升级为「调整鼠标指向的滑块（无悬停时微调当前参数）」，鼠标滑过任意滑块直接转动即可实时调节；同步开放 `hoveredParam.inc/dec` 动作与 `⌘←`/`⌘→` 照片翻页快捷键兼容。
- **逐键分类功能树可视改键与 7 项高频蒙版动作（`TourBoxAdapter.swift`、`ParameterShortcuts.swift`）**：在「TourBox 原生直连」内为所有单击、双击、组合键和旋钮槽位接入分类菜单改键（基本与影调 / 曲线四区 / 质感色彩与 HSL / 蒙版与 AI 工具 / 细节效果几何 / 裁切视图预设），支持 `tourbox.json` 自定义持久化与一键恢复表格默认；新增主体选择、天空选择、线性渐变、径向渐变、画笔、反转选区与显隐叠加遮罩共 7 项蒙版直调动作。
- **TourBox Console 5.12 多进程防抢占与硬件诊断日志（`TourBoxAdapter.swift`）**：支持识别并安全退出全部 TourBox Console 相关进程再接管串口，避免并发抢读丢包；面板底部新增折叠式「硬件连接诊断日志（串口 VID/PID 与原始字节）」及一键复制诊断报告功能；双语词库同步至 `1,599` 条词条（0 缺失），通过 `99` 项 TourBox 专项自检。

## [4.9.6] — 2026-12-06

### 新增与优化 / Added & Improved
- **TourBox 原生 USB / 蓝牙 BLE 硬件直连驱动（`TourBoxAdapter.swift`、`Info.plist`、`AppIcon.swift`、`OnboardingGuide.swift`）**：免装 TourBox Console，直接通过 IOKit/POSIX USB CDC-ACM 串口与 CoreBluetooth BLE GATT 原生直连 TourBox Neo / Elite；支持全按键单/双键组合及滚轮/旋钮/转盘组合映射、马达触感强度与阻尼调节，在 `⌘/` 面板新增「TourBox 原生直连」页签与两套 1:1 预设（Lightroom 调色布局 / Capture One 调色布局），并增强微调步进（`activeParam.fineInc/Dec`）、HSL 快捷调节（`hsl.activeAdjustInc/Dec`）、撤销重做/复制与外设信号穿透焦点保护。
- **参数曲线四分区滑块与网格看片多选同步（`Inspector.swift`、`MultiViewCanvas.swift`、`WorkspaceBrowser.swift`）**：曲线面板新增「曲线高光 / 曲线亮色调 / 曲线暗色调 / 曲线阴影」四分区滑块并接入全参数快捷键系统；网格与胶片条缩略图新增独立多选勾选框及工具栏「同步」按钮。
- **HDR / ISO Gain Map 导出全链路与非 RAW HDR 导入修复（`MetadataIO.swift`、`Engine.swift`、`DCPProfileEngine.swift`、`CLUT.swift`、`WorkspaceSheets.swift`）**：重构 HDR 容器写出路径，以 `CIImage.settingProperties` + 纯净空 `CGImageMetadata` 仅合入 IPTC 的 `CGImageDestinationCopyImageSource` 保留 `kCGImageAuxiliaryDataTypeISOGainMap` / HEIF `tmap`、完整 EXIF/TIFF/IPTC/GPS（支持 `stripGPS`）与命名色彩空间；HEIC 升级为优先 10-bit Display P3 Adaptive HDR（ISO Gain Map，回退 8-bit Gain Map 与 10-bit Display P3 PQ），并与 JPEG 共用 OpenDRT 100-nit `sdrBaseImage`；加入 `extendedLinearSRGB` 规范化消除二次导出 `0.784×` 变暗；非 RAW 解码启用 `.expandToHDR: true`；为 `.dcp` 与 `.cube` / HALD LUT 开启 `CIColorCube` `inputExtrapolate = true` 保留 `> 1.0` 线性高光。
- **双语词库与自检补强（`LocalizationCatalog.swift`、`en.json`、`TourBoxAdapterTest.swift`、`UpgradeVerificationTest.swift`）**：双语界面词库同步至 `1,541` 条词条（0 缺失），新增 `Scripts/test_tourbox.sh` 与 HDR Gain Map / 二次往返 / LUT 外推回归用例。

## [4.9.5] — 2026-12-05

### 新增与修复 / Added & Fixed
- **外设开箱即用与防焦点拦截修复**：默认启用「外设直达映射（`⌃⌥` 全参数直调与焦点选择）」并自动平滑升级旧版极简默认配置，连接 TourBox / Loupedeck / 宏键盘后无需额外设置即可直接触发全参数调节；在快捷键设置面板（`⌘/`）新增「实时按键测试条」与 macOS 辅助功能权限直达入口；修复顶栏模式按钮与搜索框/文本框残留焦点导致方向键与 `⌃⌥` / `F13–F20` 外设组合键被吞的问题。
- **端侧 AI 色彩保护与包内运行时补齐**：新增非预期偏紫高光分级防护（`anti-purple guard`）与负色调保护，`PhotoAIImageStats` 改为默认关闭（按需通过环境变量开启），并在应用包内同步打包 `PhotoAIRuntime` 运行时文件。

## [4.9.4] — 2026-12-05

### 新增与优化 / Added & Improved
- **外设接入与全参数快捷键体系**：新增基于物理键码与修饰键的快捷键捕获与路由，原生适配 `F13–F20`、数字小键盘及 TourBox / Loupedeck 等外设宏键；支持 28 项核心调色参数直达与激活项步进，配备微调 / 标准 / 粗调三档步长（`Option` / `Shift`）、连续调节合批撤销与 Sidecar 写入、浮动 HUD 状态条、悬停滑块方向键调节、快捷键冲突检测、JSON 导入/导出，以及内置「LR 原生兼容」「外设直达映射」预设。
- **Lightroom `.xmp` 全链路对齐与 Adobe Look 解码**：新增 Adobe `LookTable` 与 `RGBTable`（Base85 + zlib）解码器，全面对齐 `Calibration`、`Saturation`、`OKLCH HSL`、`ColorGrade`、`ParametricTone` 与 `GrayMixer` 等管线映射；升级预设浏览器 UI 并在应用预设后自动退出对比前视图（`showBefore`）。
- **Sony A7M5 / A7M4 相机与 `.xmp` 支持**：完善 `Sony A7M5`（`ILCE-7M5`）与 `A7M4` 的 `.dcp` 配置文件、`As Shot` 白平衡、仅有 UUID 的 Stubbed `<crs:Look>` 兼容及内置扩展镜头配置映射。
- **Qwen3-VL 图像统计与本地化**：新增 `PhotoAIImageStats` 影像统计特征输入，并完成全部新界面词条的双语本地化审计（共 1464 条词条，0 缺失）。

## [4.9.3] — 2026-12-04

### 下载体验与零命令行应用内扩展中心
- **合并多镜像高速回退与全部 Core ML / LUT / LibRaw 应用内一键安装（`AIModelHub.swift`、`FilmLUTHub.swift`、`LibRawEngine.swift`、`NativeAISheet.swift`、`RAWProfilePane.swift`）**：支持 `hf-mirror.com` / `gh-proxy` / `jsDelivr` 等国内镜像回退与随包运行时脚本；扩展 5 槽位 Core ML 单个/全量一键下载编译、纯 Swift HTTP `Range` 分片提取 34 款精选 sRGB 胶片 LUT（实时烘焙 Cineon-to-sRGB 并保留用户「我的LUT」）、以及 GUI 补齐 `PATH` 的 LibRaw 一键安装与系统命令行工具弹窗引导，所有附加扩展按需下载，保持主包轻量（约 `9.4 MB` `.zip` / `.dmg`）。

### 32-bit 场景线性管线 + Jed Smith OpenDRT
- **全链路 32-bit 浮点精度升级与场景参考显示渲染变换（`MetalEngine.swift`、`MetalShaders.swift`、`Engine.swift`、`Models.swift`、`XMPSidecar.swift`、`MetadataIO.swift`、`AppMain.swift`）**：全部 3 处 `CIContext`、16 个 `CIImageProcessorKernel` 与物理胶片中间纹理升级为 `.RGBAf` / `.rgba32Float`；新增第 26 号计算内核 `opendrt_display_transform` 与 `ColorScienceMode.sceneOpenDRT` / `OpenDRTLook`（自然 / 电影柔调 / 鲜明通透 / 中性科学），支持 `extendedLinearITUR_2020` 场景线性 RAW 解码、XDR 实时 EDR 峰值适配、JPEG HDR Gain Map 双流底图导出及 `phos:` XMP 持久化。

### 零门槛新手入门体系与相机覆盖扩展
- **扩展 RAW 覆盖与内置新手演练（`DemoPhotoFactory.swift`、`OnboardingGuide.swift`、`WorkspaceCommands.swift`、`Inspector.swift`、`en.json`）**：`Engine.rawSet` 扩展至 30 种主流及富士/中画幅 RAW 扩展名并新增可搜索 Apple RAW / LibRaw 相机支持清单；内置程序化按需生成的 3 张 16-bit TIFF 练习样张、3 页欢迎向导、画布底部 4 步非模态导览条、快捷键速查（`⌘/`）与专业名词气泡，多语言词库扩充至 `1304` 条。

### 开源可审计基准与色彩/降噪修复
- **新增仓库根目录 `Benchmarks/` 三合一可复现基准与内核/算法修复（`Tools/ColorScienceBenchmark.swift`、`ColorMatchEngine.swift`、`NeuralDenoiseEngine.swift`）**：一键运行色彩科学 6 项指标、32 题 AI 合规自检与 12 图 OKLab ΔE/SSIM 报告；合入 `ColorMatchEngine` 色调符号/欠曝防偏紫/真实管线回验防负优化与 `NeuralDenoiseEngine` 线性蒙版色彩空间修复。

## [4.9.2] — 2026-11-30

### 36 层审美增强端侧 AI 适配器（SFT v2 + 4-bit QAT2）
- **发布独立审美增强适配器包（`Phos-AI-Adapter-Qwen3-VL-4B-v2-QAT2.zip`）**：基于全量 `MIT-Adobe FiveK` + `PPR10K` 审美反解与合规数据完成 Stage-2 全层 SFT v2 训练，并结合定向亮度曲线校准完成 4-bit MLX QAT2 量化感知校准，仍作为 GitHub Release `v4.9.2` 独立资产分发以保持主程序轻量化。
- **审美与人像画质实测提升**：在 12 张 100% 未见测试图（6 张 FiveK 全局 + 6 张 PPR10K 人像）盲测中，总体 OKLab ΔE 均值由 `11.63（v4.9.1 E1 QAT）` 降至 `10.53`，SSIM 由 `0.820` 升至 `0.841`，对比 `v4.9.1` 胜率达 **`8 / 12`**；其中 PPR10K 人像组 ΔE 均值从 `9.88` 大幅降至 `7.66`（中位数 `10.06 → 7.53`，SSIM `0.855 → 0.901`），高阶调色工具（曲线 / HSL / 颜色分级）主动触发率由 `0 / 12` 提升至 `5 / 12`（平均活跃维度 `7.67 → 12.17`）。
- **零妥协生产合规门禁**：在 32-case 生产验收（公平字段交集口径）上取得 **`32 / 32`** 全通过、**`32 / 32`** 首次直出无重试、**`0`** 受保护参数违规（精确意图 `28 / 28`，中位推理耗时 `8.94s`）。

### 一键更新器与训练/校准脚本修复
- **更新可选模型安装包清单与脚本（`Tools/OptionalModel/`）**：同步 `adapter-manifest.json` 与 `README.md` 指向 `v4.9.2` 独立权重包，升级 `install_model.py` 支持动态显示目标压缩包文件名及 `Phos-Model-Installer/4.9.2` 请求标识。
- **修复 Kaggle `2×T4` 训练性能缺陷并升级本机 QAT 工具（`Scripts/`）**：修正 `kaggle_train_phos_qwen3_vl.py` 在 Turing `sm_75`（T4）GPU 上因 PyTorch 默认开启模拟检测而误走模拟 `bf16` 的速度瓶颈，并新增 `--eval-batch-size` 与 `max_grad_norm`；升级 `mlx_qat_calibrate_adapter.py` 支持 `--adapter-name` 与 Dataset v2 均衡校准流。

## [4.9.1] — 2026-11-29

### 36 层 QAT 端侧 AI 适配器与用户目录热加载优先级
- **新增用户目录热加载优先级（`Sources/Phos/LocalPhotoAI.swift`）**：将 `adapterDirectory()` 查找顺序调整为 `PHOS_PHOTO_AI_ADAPTER` 环境变量 → `~/Library/Application Support/Phos/MLX/adapter/` → 应用内置 `PhotoAIAdapter`，允许不重装主程序直接热更新微调适配器。
- **发布 36 层全层 SFT E1 + 4-bit QAT 微调权重包（`Phos-AI-Adapter-Qwen3-VL-4B-E1-QAT.zip`）**：在 32-case 生产验收（公平字段交集口径）下实现 `32 / 32` 全通过与零受保护参数违规；为保持主应用与代码仓库轻量化，该独立适配器包仅作为 GitHub Release `v4.9.1` 资产分发，不直接打入 `Phos.app` 或 Git 历史。

### 一键 AI 权重更新器与训练/数据流水线脚本
- **升级可选模型安装包（`Tools/OptionalModel/`、`Scripts/make_model_installer.sh`）**：新增 `adapter-manifest.json`（完整归档与 3 文件 SHA-256 清单）及双击即用的 **`更新AI微调权重.command`**；`install_model.py` 新增 `--install-adapter`、`--adapter-zip` 与 `--adapter-url` 支持安全解压、SHA-256 校验、旧权重 `adapter-backup-*` 自动备份及原子替换，`--verify-only` 同步检查用户目录适配器清单。
- **扩充 `Scripts/` 训练与反解工具链**：新增 Kaggle `2×T4` DDP 训练与采样脚手架（`kaggle_train_phos_qwen3_vl.py`、`Phos_Qwen3_VL_4B_Kaggle_2xT4.ipynb`）、精准短板补强数据构建脚本（`augment_phos_targeted_sft.py`）、`build_dataset_v2.py`、本机 4-bit MLX QAT 校准脚本（`mlx_qat_calibrate_adapter.py`）以及 `MIT-Adobe FiveK` / `PPR10K` 多进程 `ColorMatch` 批量求解脚本（`run_fivek_colormatch.py`、`run_ppr10k_colormatch.py`）。

## [4.9.0] — 2026-11-28

### 多线索自动水平重做与符号 Bug 修复
- **修复 `VNDetectHorizonRequest` 倾角取反缺陷（`Engine.swift`）**：修正以往将 `obs.angle` 取反导致反向加倍倾斜的 Bug。
- **新增 `Engine.autoStraightenResult` 多线索融合引擎**：结合 3×3 Scharr 梯度、方向非极大值抑制（NMS）、Radon 直线投影峰值、2×2 加权正交 PCA 精拟、左右竖线对称透视过滤以及 Vision 地平线置信度融合，兼顾风光地平线与无海平面建筑/室内场景，同时免疫仰拍对称汇聚与斜坡误判。
- **几何裁切与防黑角支撑数学**：新增 `preStraightenSize`、`inscribedCrop(imageSize:angleDeg:aspectRatio:)`、`isAutoTrimCrop` 与 `constrainCropRect`。

### 精密水平刻度尺与画布裁剪交互重塑
- **检视器「变换与裁剪」重做（`Inspector.swift`、`CropAndStraightenViews.swift`）**：移除 `裁左 / 裁上 / 宽 / 高` 4 个归一化小数滑杆（底层 45 个 `ParameterDescriptor` 保持完全兼容），改为画幅比例快选网格（`自由 / 原图 / 1:1 / 4:3 / 3:2 / 16:9 / 5:4` + 横竖切换 + 比例锁定）与裁切实时像素读数。
- **新增 `LevelRulerControl` 滑动角度刻度尺**：支持 `-45°...+45°` 平滑拖动、`0°` 磁吸、`Option` 键 0.25× 微调、双击归零、点击输入数值及 `±0.2°` 微调，拖动时画布自动叠加 `PrecisionAlignmentGrid`（9×9 对齐参考网格）。
- **默认旋转防黑角与画布交互升级（`AppMain.swift`、`Views.swift`、`WorkspaceHost.swift`、`WorkspaceParameters.swift`、`XMPSidecar.swift`）**：旋转时自动贴合无黑角内接画面并支持归零回弹恢复全幅；新增画布「拉线找平」工具（`StraightenLineOverlay`，`Esc` 取消）；升级画布 `CropOverlay`（L 形高对比角标、四边短柄、锁定比例拖角/拖边、框外拖动画布转盘旋转倾角、`90°` 旋转与水平翻转同步变换裁剪框）与上下双浮层 `CropBar`。

### 物理胶片印片管线（FilmPrint）与 GPU/Metal 渲染性能升级
- **物理胶片显影引擎（`Models.swift`、`MetalShaders.swift`）**：新增 4 组 `FilmPrintPreset`（`日常人像负片`、`电影印片`、`反转正片`、`柔调日系`）与 5 个 Metal 物理显影/预处理内核（`film_print_expose_density`、`film_print_blur_h`、`film_print_blur_v`、`film_print_develop_print`、`pre_lut_shaper`）。
- **GPU 纹理池与 LUT/降噪渲染加速（`MetalEngine.swift`、`CLUT.swift`、`NeuralDenoiseEngine.swift`）**：`MetalEngine` 新增有界 GPU 私有纹理池（上限 16 张 / 48 MB，自动回收复用）与安全数学编译模式；`CLUTLibrary.apply` 改为单份 100% 64³ 缓存 + GPU 线性混合 + 高光保护；接入 `NeuralDenoiseEngine` 降噪缓存与交互草稿渲染（`isInteractiveDraft` + 140ms 静置回落全清），并在 `WorkspaceHost` 顶部工具栏新增独立「全像素预览」开关按钮（`fullResButton`）。

### 中英文词条与回归测试
- 补全 `Resources/Localization/en.json` 与 `LocalizationCatalog.swift`（共 `1,145` 条翻译全校验通过），扩充 `V48FeaturesTest.swift`、`WorkspaceR4Test.swift` 并新增 `Scripts/test_film_print.sh` / `Tools/FilmPrintLab.swift`。

## [4.8.0] — 2026-11-27

### 新增专业工作流与模型能力
- **Guided Upright 透视拉直（`GuidedUprightEngine.swift`）**：支持在画布拉出参考线进行垂直、水平或双轴透视矫正。
- **全景拼接（`PanoramaEngine.swift`）**：支持多张照片投影对齐与融合拼接导出。
- **LibRaw 解码与 DCP 相机配置（`LibRawEngine.swift`、`DCPProfileEngine.swift`、`RAWProfilePane.swift`）**：支持基于 LibRaw 的 RAW 解码与外部 `.dcp` 相机配置文件加载（随用安装 `Scripts/install_libraw.sh`）；镜头矫正维持用户按需自导入模式以控制安装包体积。
- **软打样（`SoftProofEngine.swift`）**：支持目标 ICC 色彩配置模拟、超色域警告与打样状态切换。
- **Qwen3-VL-4B Colab LoRA 训练工作流**：新增 `Scripts/Phos_Qwen3_VL_4B_Colab_1000CU.ipynb`、`build_phase1_colab_dataset.py`、`colab_train_phos_qwen3_vl.py`、`convert_peft_to_phos_mlx.py`、`build_colormatch_worker.sh` 与 `Tools/ColorMatchDataWorker.swift`。

### LUT 与 AI 套用预览修复
- **重做 LUT 选择器并补全 `.cube` 解析能力**：在 `Inspector.swift`（`ClutPicker`）与 `MaskAdvancedControls.swift` 改用共享原生 `NSMenu` 弹窗组件 `CLUTPopupButton`（支持目录分级子菜单、搜索与「导入…」），移除局部蒙版 `cluts.prefix(80)` 截断；`AppState.applyCLUT(_:)` 在当前强度 `<= 0.001` 时自动重置为 `1.0` 并退出前后对比或透视引导覆盖模式；`CLUT.swift` 新增 `importLUT(from:)`、UTF-8 BOM / 行内 `#` 注释过滤、`DOMAIN_MIN`/`DOMAIN_MAX` 色域归一化与 `resolvingSymlinksInPath()` 路径归一化。
- **修复 AI 修图套用后预览不同步与视差尺寸错配**：`AppMain.swift` 新增 `AppState.applyAICandidate(_:statusMessage:)` 统一完成参数落盘、关闭 `cropSession`/`cropMode`、退出冲突覆盖层、按裁剪或几何变动重置视口缩放平移并刷新 `previewQueue`；`NativeAISheet.swift` 与 `LocalPhotoAI.swift` 统一接入该收尾流程；同步在 `NativeAISheet.swift`、`NativePhotoPlanner.swift` 与 `Alignment.resolveBokehDepth` 对深度/视差图执行目标尺寸对齐缩放。
- **测试条件编译与中英文词条补全**：统一 `GuidedUprightEngine.swift`、`SoftProofEngine.swift` 与 `Views.swift` 的 `#if !PHOS_TESTING || PHOS_APP_TESTING` 编译门控，更新 `Resources/Localization/en.json` 与 `LocalizationCatalog.swift`。

## [4.7.2] — 2026-11-25

### 蒙版选区、Core ML 推理与模型安装修复
- 修复 macOS 蒙版选区预览满屏变红及旋转径向蒙版渲染镜像与手柄坐标互换问题，移除线性渐变/亮度范围无效羽化滑杆。
- 升级 Core ML 天空/降噪/超分引擎全面兼容 `MLMultiArray` 分块推理，并在模型中心补齐全部 5 个槽位的一键部署脚本（支持 `HF_ENDPOINT` 镜像）。

## [4.7.1] — 2026-11-24

### 界面与本地化热修复
- **修复蒙版布尔子蒙版按钮退化与左侧裁切**：在 `MaskAdvancedControls.swift` 新增原生 `NSMenu` 图标菜单按钮 `MaskPopupMenuButton`，替换「布尔子蒙版」添加组及子蒙版行运算符切换处的 SwiftUI `.menuStyle(.borderlessButton)` 纯图标菜单，根治 macOS 26/27 下将 SF Symbol 名称渲染为纯文本（`plus.square` / `minus.square` / `square.on.square`）并撑破检视器的问题。
- **加固右侧检视器左对齐宽度约束**：在 `Inspector.swift`（`GroupBox`、`InspectorPane` 滚动视口、`MaskPane` 蒙版卡片）与 `WorkflowViews.swift`（`MaskEditingControls`）锁定左对齐与单行/紧凑宽度，防止窄栏（`248pt`）下子行溢出裁切左侧标签与复选框。
- **清理双重下拉箭头**：移除 `Inspector.swift`（`AutoToneRow`）与 `MultiViewCanvas.swift`（参考视图菜单）在 `.menuStyle(.borderlessButton)` 内部冗余手写的 `chevron.down`。
- **补齐中英文词条**：在 `Resources/Localization/en.json` 新增 `"减去": "Subtract"` 与 `"交叉": "Intersect"`，重新生成 `LocalizationCatalog.swift`（共 `1,017` 条翻译全校验通过）。

## [4.7.0] — 2026-11-23

### 端侧 AI 与计算摄影跃升（P3）
- **参考图 → 全可编辑参数反解**：新增 `ColorMatchEngine` 与 `ColorMatchPane`，基于 OKLab/OKLCH 7 分位亮度、三段色彩分级、8 色域 HSL 及坐标下降将任意参考图一键匹配为完全可调的 Phos 全局参数，支持 `0%–150%` 匹配强度滑块与肤色保护。
- **任意 RAW 单目深度与物理光学散景**：新增 `DepthEngine` 与 `BokehPane`（内置 Vision 显著性 + 人物分割 + 透视梯度零模型估计 + 可选 `DepthAnythingV2.mlmodelc` 模型及 `Scripts/install_depth_model.sh` 安装脚本），支持画布点击采样焦平面深度、深度热力图叠加、圆形及 5–8 边形光圈叶片、`bokeh_optical_apply` 线性 HDR 高光光斑增益与猫眼旋焦。
- **非破坏性 RAW 域降噪与导出 2x 超分辨率**：新增 `NeuralDenoiseEngine`（YCoCg 线性保边降噪 `raw_denoise_apply` + Lanczos 2x / `super_res_enhance` 结构张量锐化 + 可选 512×512 Hann 窗分块 Core ML `Denoise.mlmodelc` / `SuperRes.mlmodelc`），超分仅在导出时生效以保持预览 `1:1` 像素契约。
- **端侧智能挑片、连拍聚类与双语语义搜图**：新增 `SmartCullingEngine`（Vision 人脸眼睑 EAR 闭眼检测、焦点锐度评估、连拍特征聚类 `isBurstBest`、OCR/分类磁盘缓存）与 `SemanticSearchEngine`（双语概念词组扩展与视觉相似图排序）。
- **纯 Swift 零 Python AI 编排与统一模型中心**：新增 `NativePhotoPlanner`（像素统计 + 意图解析 + 自动生成局部蒙版）、5 槽位 `AIModelHub`（`lama`、`sky`、`depth`、`denoise`、`superRes`）与三标签工作台 `NativeAISheet`。

### 稳定性修复与局部面板加固
- 修复 `PointColorPane` 在删除色样、清空色样、复位或撤销导致 `pointColors` 缩减时，因 `Toggle` / 滑块闭包捕获原始数组下标引发的 SwiftUI `ToggleStateCollectionLocation.update()` 越界崩溃（改为基于稳定 `UUID` 读写绑定）。
- 加固 `RetouchPane` 选中斑点时“重选源点”按钮的闭包引用（捕获稳定 `UUID` 而非下标）；同步修复 `SmartCullingEngine` 锐度计算 `UInt8` 四邻域求和溢出与 `SemanticSearchEngine` 中文虚词残片误过滤问题。

### 验证
- 本地化审查：`1015` 条中英 UI 翻译校验通过（`missingDirectLiteralKeys: {}`）。
- `test_p012_upgrade.sh` 全 14 节通过（含 `20` 个 Metal 计算管线、`ColorMatch` ΔE 15.12 → 4.00、单目深度物理散景、降噪/2x 超分、智能挑片与双语搜图及 `PointColorPane` 色样删除/清空无崩溃回归测试），`test_workspace_r4.sh`（R1–R4 全量工作区检查，含 R3 72 项与 R4 75 项）全绿通过。

## [4.6.0] — 2026-11-23

### 蒙版完备化与分割增强
- 新增人像细分子部位语义分割：`.bodySkin`（身体皮肤）、`.eyebrows`（眉毛）与 `.clothes`（衣服，扣除头脸与皮肤）。
- 升级零模型天空分割（结合 Vision 地平线倾角、多原型聚类与梯度阻断 BFS），新增线程安全 `CoreMLSkyEngine`（`.cpuAndGPU`）与 `SkySegmentation` 模型导入控制。
- 画笔新增 **Auto Mask 自动边缘吸附**与**数位板压感调制**，并修复 `Engine.colorSimilarityMask` 复用带透明通道权重图导致非匹配区域衰减泄漏的问题（改为 `alpha = 1` 直接参与 `CIMultiplyCompositing`）。
- 布尔子蒙版（加/减/交）支持点击选中、运算符切换、参数修改及在画布直接拖动编辑器；局部面板补全 `色调` / `白色` / `黑色`、可展开局部 `CurveEditor` 与局部 OKLCH 点颜色。

### 画布修补与交互完善
- 新增 `RetouchEngine.suggestSource` 自动干净源点推荐与避让重选；支持在画布点选、直接拖动修补中心及黄色采样源点手柄，并加入双环悬停画笔预览。
- 细节修补面板接入选中斑点实时属性绑定、`H` 键显隐标记与 `Delete` 删除选中斑点。

### 多视图选片、浏览器与安全区修复
- 网格视图（`G`）、双图对比（`C`）与参考视图（`⇧R`）对齐到 `shell.safeCanvas`，避免浮动工具栏/侧栏遮挡内容。
- 新增 `CompareSubMode`（双图选片 / `N` 多图同屏 2–4 张同看 / 修改前后），支持双指捏合与拖动同步、逐卡打分/精选/淘汰/设为基准与 8 帧有界缓存。
- 参考视图支持选取同目录或外部参考文件及左右/上下分屏切换；网格视图支持筛选栏、缩略图缩放、Cmd/Shift 多选、右键菜单与虚拟副本重命名。
- 图库浏览器新增递归子文件夹扫描开关、关键词添加与搜索、以及按相机 / 按镜头筛选。

### XMP 生态、预设与镜头数据库扩展
- 扩展完整双向 Adobe XMP 旁档（含 `xmp:Rating=-1` 淘汰、`xmpDM:good` 精选、`-100...100` 清晰度、8 色段 HSL、RGB 曲线、颜色分级、校准、颗粒、裁剪与角度及 XXE 防护），新增 `autoSyncXMP` 持久化自动同步。
- 支持直接导入 Lightroom `.xmp` 预设、悬停实时预览及 **0%–200%** `EditParams.scaled(by:)` 预设强度滑块。
- `Resources/LensProfiles/extended.xml` 新增 42 支现代镜头配置，与未改动的 `bundled.xml`（5 支）合计加载 **82 组镜头配置**。
- 补齐 909 条中英文 UI 翻译与 260pt/232pt 窄侧栏零溢出验证（仍不包含 Apple 公证）。

### 验证
- 本地化审查：`909` 条 UI 翻译全部校验通过（`missingDirectLiteralKeys: {}`）。
- `test_p012_upgrade.sh` 全部 40 项回归 PASS、`LensProfileTests` 45 项 PASS（`bundledSupportedLenses: 5`）、260pt/232pt 窄栏布局 10 项全过、`test_autotone.sh`（36 项）/ `test_clut.sh` / `test_mask_drag.sh`（7 项）/ `test_update.sh`（12 项）/ `test_performance.sh`（16 项渲染）/ `test_workspace_r4.sh`（shell 29 项 + R2 + R3 72 项 + R4 75 项）与 `test_appearance.sh` 全绿通过。

## [4.5.0] — 2026-11-22

### 底层管线与专业调色
- 全局切换至 16-bit 扩展线性浮点 Metal 计算管线（`extendedLinearSRGB` / `.RGBAh`，16 个 Metal Compute 内核）与 HDR / EDR 直通预览画布，新增高光/暗部溢出警示（`J`）。
- 新增 AgX 对比中心与高光滚降、Guided Filter 14-stop 保边影调、双向黑白场、OKLCH 空间 HSL 与独立 **点颜色（Point Color）**吸管色板，以及银盐颗粒粗糙度。
- 新增蒙版布尔组合、`MetalMaskRefineKernel`、AI 天空/前景/人像（人脸皮肤/眼睛/嘴唇/牙齿/头发）语义分割、局部曲线与点颜色模型字段。
- 新增 Heal（泊松融合）、Clone 与 Remove（4 层 PatchMatch + 可选离线 Core ML `LaMa.mlmodelc` 推理与 `Scripts/install_lama_model.sh` 安装脚本）。
- 新增 `MetadataIO`（保留 EXIF/IPTC/GPS，支持移除 GPS 与 Gain-Map HDR JPEG / 10-bit PQ HEIC / 16-bit Display P3 TIFF/PNG 导出）、XMP 基础旁档、虚拟副本、有界并发批量导出及深浅图标跟随修复。

## [4.4.0] — 2026-10-31

### 镜头校正

- 镜头校正区新增「**校正前后**」切换：预览临时移除镜头配置，保留曝光、色彩、裁剪等其余调整。
  画布上有状态提示；**不改历史、不改旁档、不改导出参数**。用点击切换，便于持续查看，也能键盘操作。
- 新增 **8 等分直线网格**，叠加在照片范围内，用来检查建筑线条是否水平。网格不拦截画布操作。
  切换照片或离开镜头面板时，会退出对比并关闭网格。
- 应用已保存的配置时，**自动匹配或手动选择来源**都会显示。旧编辑没有这个信息时显示
  「已保存配置 · 请核对」，**不补造来源**。
- 明确列出缺少的畸变、横向色差或暗角数据。**适马 16–300 显示「暂无暗角标定」**。
- JPEG / HEIF / HIF 会提示「可能已有机内校正」。这是类型提示，
  **不能自动证明原片是否已校正**；RAW 的重复校正风险继续在导入指引里说明。
- 打包 **5 款镜头配置**，含适马 16–300。配置来自 `Resources/LensProfiles/bundled.xml`，
  许可证与来源随包分发（`LICENSE.txt`、`SOURCE.txt`）。

### 色彩面板

- LUT 目录扫描改到**后台**执行，面板上显示扫描状态，界面不再同步等待目录遍历。
- 缓存锁只保护扫描状态，**不覆盖目录遍历和文件读取**，避免刷新被慢速 I/O 阻塞。
- 扫描进行中会禁用重复扫描；目录发生变化时**不复用旧目录缓存**。

### 更新检查换新域名

- 官网迁到 **zenodeng.com**，版本清单的首选地址改为 `https://zenodeng.com/update.json`。
- 旧域名 `zenophos.dpdns.org` 与 GitHub Pages 那份继续作为备用地址，按顺序依次尝试；
  三个地址的 `update.json` 内容一致，任一个可用都不会漏掉更新。
- 本次只改地址，更新检查的行为、请求内容与隐私边界没有任何变化：
  仍然只在启动时取一次版本号，不带用户标识、不做统计。

### 验证

- **整体回归 230 项通过**（R2 83 / R3 72 / R4 75），覆盖 78 种布局组合、15 个分组、45 个描述符。
  最差对比度 6.91（暗）/ 7.76（亮）。
- **镜头专项 45 项通过**，5 款镜头配置全部可加载。
- 实测覆盖：校正前后对比、8 等分网格、色彩面板刷新，**列出 265 个 LUT**。
- 适配器未变（`b3cac4aa…`），模型环境不用重装。
- 正式安装通过签名校验，二进制哈希与构建产物一致；恢复原先 braies.jpg 与明暗面板，
  原目录 3 个文件内容核对一致。旧版回退副本见 `install.json`。

### 仍未验收（不当作已通过）

- 目录不可达或读取很慢时，后台扫描仍可能等待。本轮只保证**窗口操作不再同步等待扫描**，
  **不声称网络磁盘读取已可强制中止**。
- VoiceOver 的实际朗读、整体性能实测、与 Pixelmator 的同图直接对比仍待验收。
- 不安排 macOS 26 实机或虚拟机测试；最低系统、SDK、链接与签名检查照常保留。

## [4.3.0] — 2026-10-22

### 中英文界面

- 新增「**跟随系统 / 简体中文 / English**」三档。入口有两处：更多菜单 → 语言，
  以及 Phos 菜单 → 界面语言。**即时生效，不需要重启**。
- 668 条翻译覆盖工作区、菜单、45 个参数、15 个分组，以及主要表单、提示和错误信息；
  原生浏览器、工具提示与无障碍标签都会跟着语言更新。
- 保留香槟金与 A/B 布局。英文下分类栏用 `Crop`、曲线通道用 `Luma`；
  完整提示与无障碍名称仍然保留。
- 修复 HSL 原生选择器在切换语言后残留中文的问题；内容布局按实际侧栏宽度约束。
- 切换语言**不会重建 AppState**，不改照片参数、撤销历史、模型标识，也不动已有预设与快照的名称。
- 用户文件名、用户输入、模型返回的内容保持原文；新建 AI 表单的默认建议会随语言提供。
- 系统文件对话框与系统无障碍角色名称可能仍跟随 macOS 系统语言，这是系统行为。

### 验证

- **215 项检查通过**（R2 83 / R3 72 / R4 60），覆盖 78 种布局组合。
- 正式版英文 248 宽侧栏复查通过；已正常重启并恢复「跟随系统中文 / B 选片 / 检查器 304 /
  浏览器 260」的空白工作区。
- 受保护目录 636 个文件内容均未变化；`AppMain`、`Models`、`Engine`、`PhotoAICapabilities`、
  `Workflow` 等核心源码与开始前的快照一致。
- 手动检查覆盖英文 A/B、表单校验、跟随系统切回中文、正式版英文窄侧栏；
  **不代表逐一打开过全部翻译对应的界面**。

### 仍未验收（不当作已通过）

- VoiceOver 的实际朗读、整体性能实测、与 Pixelmator 的同图直接对比仍待验收。
- 不安排 macOS 26 实机或虚拟机测试；最低系统、SDK、链接与签名检查照常保留。

## [4.2.0] — 2026-10-21

### 工作区：玻璃界面统一

- A / B 两种模式的侧栏、B 胶片条都换成原生玻璃；新增 `WorkspaceGlassStyles.swift`，
  统一 SwiftUI 原生玻璃装饰与 AppKit 面板载体。
- 减少透明度或禁用原生玻璃时自动回退实色，内容与输入编辑器照常工作。
- 分类选中玻璃背景使用弹簧过渡；分类栏保持五项等宽、高 52pt、图标 18pt、文字 13pt。
- 应用内导出、预设与辅助面板采用共享玻璃背景与按钮样式；
  数值读数、曲线画布、滑块与系统文件选择器保留适合精确操作的样式。
- 减少动态效果时停用位移、膨胀与按压动画；禁用按钮不播放交互反馈。

### A / B 布局选择器

- 支持方向键与 Home / End，焦点随选中项移动，仅选中项进入键盘遍历；
  布局控件处理方向键时不会意外切照片。
- 重复点击当前布局不再发送重复布局动作，外部布局变化会同步焦点与无障碍值。
- 增加独立键盘焦点描边与增强对比度边框，保留香槟金选中状态。
- 选中玻璃胶囊跨段移动时伸展再收回，动画约 0.42 秒；快速反向切换衔接当前位置，
  不累计动画，也不缩放照片和文字。

### 按钮与检查器细节

- 删除明暗、色彩、细节、变换、蒙版五项选中时的下划线，只保留玻璃选中背景。
- 删除「AI 修图」旁单独的「调整」标题，保留操作按钮。
- 预设按钮内容高固定 18pt，含内边距实际 30pt，与左右恢复、信息按钮一致。
- 右侧「自动水平」与「裁剪」统一 11pt 字号、14pt 内容高（实际 26pt），
  下方留 6pt 间距，避免与旋转按钮重叠。

### 裁剪：四条边整段可拖

- 原来主要靠八个直径 12pt 的圆点，边线大部分位置拖不动。
  现在四条边整段可拖：边线内外各 16pt、角点区域 22pt，内部仍可移动裁剪框。
- 单一手势在起点锁定「边 / 角 / 移动」角色，用覆盖层局部坐标排除画布偏移，
  按位移计算，抓取热区时边线不会跳到指针。
- 裁剪模式下停用父画布的拖动手势，解决拖动被抢先接收的问题。

### 自动水平

- 复用项目原有的 Vision 地平线检测，入口同时放在裁剪浮条和右侧「变换与裁剪」面板。
  系统本地视觉检测，**不依赖 Qwen 或可选模型组件**。
- 后台检测并显示「检测中…」，防止重复启动；检测输入尊重当前旋转、翻转与透视，
  先排除旧拉直与旧裁边的影响。
- 切换照片、取消或重建裁剪会话后不应用旧结果；检测期间参数变化时保留新操作并提示重新检测。
- 未检测到地平线、角度非有限或超过 ±15° 时不强制修改照片。
- 成功后设置拉直角度，并按最大内接矩形裁去旋转空边，沿用草稿取消与历史撤销流程。
- 修复 `Engine.inscribedCrop` 的分支条件与宽高公式：旧公式会把约 1.25° 的小倾斜
  裁成宽约 0.49，修复后同一张测试照片为宽约 0.97、高约 0.94。

### 验证

- 完整 R4 工作区套件 **195 项检查通过、78 个布局用例**（R2 83 / R3 72 / R4 40），
  相对之前新增 8 项热区命中与 6 项横竖图自动裁边边界检查。
- 原生真实拖动：四条边在远离圆点的位置均能改变裁剪参数，不只是命中算法单测。
- 相机 HIF 副本自动水平实测成功，角度约 1.25°；也有「检测不到地平线时保持原参数」的记录。
- 用户原目录 636 个文件逐文件 SHA-256 一致；编辑测试使用独立副本并已取消。
- SDK、macOS 26 部署目标、链接与严格签名检查通过。

### 仍未验收（不能当作已通过）

- **R5 性能预算未签收**：热切图 P95 在三轮分别 608.89 / 549.55 / 656.01 ms，
  isolated 对照 S0 442.06 ms 仍超出 +10% 评审线。玻璃动画与减少重复刷新不证明预算达标。
- **VoiceOver 真实朗读待验收**：AX 角色 / 名称 / 值通过不能替代实际朗读。
- **Pixelmator 同照片直接对照待验收**，此前受订阅入口限制。
- 本轮未测量玻璃动效实际帧率，也未重跑完整历史视觉矩阵。

## [4.1.0] — 2026-10-18

### 本地 AI：换上 P2 微调适配器

- 适配器从旧的 pilot 权重（`9311d57d…`）换成 P2（`b3cac4aa…`）：
  2563 条 Phos 编辑样本、单轮、rank 8，体积仍约 1.3 MB，随应用分发。
- **底模没有变**，仍是锁定版本的 Qwen3-VL-4B-Instruct MLX 4bit（约 3.1 GB，外置）。
  已经装过模型的人**不需要重新下载**。
- 同一批 301 条验证指令、60 张照片、29 个作者组，首次严格完成率：

  | 权重 | 首次严格完成 | JSON/schema 合规 |
  |---|---:|---:|
  | 原版底模 | 30.23%（91/301） | 301/301 |
  | 旧适配器 | 51.83%（156/301） | 301/301 |
  | **P2** | **94.02%（283/301）** | 301/301 |

- P2 的 18 条失败里，14 条经宿主规范化后参数状态已与目标一致；
  2 条主体/背景自相矛盾、2 条 20 EV 越界请求却改了别的参数 —— 这两类已加护栏并测试。

> ⚠️ 这组题是**受控参数操作**，不代表审美、主体定位精度或自由构图能力。
> 94.02% 是**开发验证集**的原始成绩，不是新增的独立测试；256 条独立测试本轮没有重跑。
> 因此仍标记为实验版，预览、用户确认、撤销与原有运行时保护全部保留。

### 协议与工程（P0/P1）

- 应用、Python 导出与评测共用同一份提示词与状态表达：曝光用 EV、色温用相对单位、
  裁切以左上为原点、蒙版用裁切后图像左下坐标；稀疏全局值按绝对目标处理，未列字段保留。
- 统一 `phos-json-compact-v1` 序列化，并逐条验证训练答案能通过真实受限解码文法，
  消除了「合法 JSON 但被文法禁止」的旧问题。
- 应用自带 MLX-VLM 启动器，启动时核对底模完整文件哈希、适配器与配置哈希、
  序列化版本与解码器指纹；不匹配直接报错，不静默加载。
- 裁切独立成一个阶段；编辑阶段的格式修复与渲染方向修复共用一次补救机会。
- 明确越界曝光（如 20 EV）在请求模型前就拒绝；单一主体/背景目标在反选前校正，
  混合、否定、有歧义的表达不强行选一个。
- 「从中性亮度曲线轻提中间调」增加端点与幅度检查，失败后给一次合法示例，
  消耗原有的一次修复额度；非中性曲线与褪黑意图不套用该示例。

### 验证

- 13 项 Python 契约/评测单测、53 项原生集成检查通过。
- 45 张未参与训练的图片做了自由场景描述，无空答、无截断；
  抽查发现两处误判（岩石海岸被说成河流、长影子却判断为高角度光），已记录。
- 28 个用户原图/旁档哈希全程未变。

### 已知边界

- 图片检查是粗粒度代理审阅，不是人工金标，也没做同组底模对照。
- 本轮未重跑 256 条独立测试集，不能据此声称泛化审美已达标。

## [4.0.1] — 2026-10-17

### 可选模型安装包：新增「国内网络安装.command」

Hugging Face 在部分网络下不可达（实测连试三次均无法建立连接），
原来只能开终端手敲环境变量才能装模型。安装包里现在多一个双击脚本，自动带上国内镜像。

- `国内网络安装.command`：设置 `HF_ENDPOINT=https://hf-mirror.com` 与
  `PIP_INDEX_URL=https://pypi.tuna.tsinghua.edu.cn/simple` 后，调用同一个 `install_model.py`。
- **镜像只换下载源，不改变校验**：模型文件仍按 `model-manifest.json` 逐个比对 SHA256，
  内容不对会直接报错停下，不会装进坏文件。
- 实测：用同一机制从 hf-mirror 拉 `config.json`，下载成功且哈希与清单完全一致
  （`07406d08…b47820`）。
- 找不到 Python 3.11 时，脚本会提示改用华为云镜像下载。

**主程序没有任何改动**，只是安装包内容变化。已经在用 4.0.0 的话不必特意更新。

### 顺带修正

`Tools/OptionalModel/README.md` 里写的「校验 17 个文件」与清单实际条目数（16）不符，已改正。

## [4.0.0] — 2026-10-17

### 新工作区界面 / Workspace Shell

主窗口由原来的 `StudioMainWindow` 换成 `WorkspaceWindow → WorkspaceHost`，
A 列表 / B 胶片两种布局共用同一份 `AppState`。

- 顶部工具容器 36pt、按钮命中框 28pt，与系统交通灯共用 y=30 中线；
  A 列表默认 212pt（196–260 可调），B 胶片容器 122pt，检查器默认 330pt（300–364 可调）。
- 每窗口独立的 UI session、Environment、选片控制器与 Sheet 路由；
  导出 / 批量 / 合成 / 同步 / 快照 / 错误 / 更新统一由窗口级 Router 串行呈现。
- 大面板保持 matte，小工具组用 `NSGlassEffectView.regular`；换材料不重挂内容，
  隐藏面板保留 firstResponder 与草稿。
- 原有高级功能全部保留，检查器的旧控件分批迁移。
- 新应用图标（浅色 / 深色两套），随系统外观切换。

### 本地 AI 修图：微调实验版

- 默认推理改为**原版 Qwen3-VL-4B-Instruct 社区 MLX 4bit 底模 + 100 步小型 LoRA 适配器**。
  适配器约 1.3 MB，随应用 `Contents/Resources/PhotoAIAdapter` 分发。
- 启动服务传 `--adapter-path`，每次图片请求再显式传 `adapter_path`，
  避免误用同端口上已有的原版模型会话；启动与请求都会校验适配器权重 SHA256
  与底模配置 SHA256，不匹配直接报错。
- **全局参数保护**：用户明确要求保留的滑杆会从 schema 允许写入的字段里移除，
  解码后再复核一次；同时支持「全局 + 局部」混合要求，不一概禁止全局调整。
- **精确百分比裁切**：「仅裁去左右各 5%、保留完整高度」这类无歧义要求由代码计算有效范围，
  不再交给模型估算。
- **自动裁切校验**：先验证范围、尺寸与保留面积，非法方案反馈给模型重试一次；
  两次都失败则不应用。
- 保留既有的蒙版选区与明暗方向纠正、真实渲染后的方向验证、预览确认与撤销。
- AI 面板标注「微调实验版」，自动裁切标为实验性。

> ⚠️ 这不代表一般自动构图、所有照片的局部调整、视觉细节理解已经可靠。
> 微调版的验证是「8 张照片 + 黑图 + 重复图共 10 次请求，主要场景正常，细节仍有误判」，
> 不是完整正确率评测，不能据此推断普遍提升。

### 可选模型组件 / Optional model installer

- 新增 `Phos-Optional-Model-Installer.zip`（约 8 KB），**只含安装脚本、依赖清单与哈希清单**，
  不含 3.1 GB 底模、Python venv、训练数据或任何照片。
- 从 PyPI 安装固定版本的 MLX 运行依赖，从 Hugging Face 拉固定 revision 的底模并逐个校验文件。
- 默认环境 `~/Library/Application Support/Phos/MLX`；也可在 AI 修图中另选文件夹。
- 底模 `mlx-community/Qwen3-VL-4B-Instruct-4bit` 的 **Apache-2.0 许可与来源归属**随适配器目录保留
  （`BASE-MODEL-LICENSE.txt` / `NOTICE.txt`）。Phos 的学术用途声明不能取代第三方授权。

### 构建与发布

- 最低系统与部署目标均为 **macOS 26**，需要 SDK ≥ 26.0（`Scripts/ui_build_policy.py` 硬性校验）。
- CI runner 从 `macos-15` 换成 **`macos-26`** —— 前者只有 SDK 15，必然构建失败。
- 新增 `Scripts/make_model_installer.sh`；可选安装包由 CI 产出并一并附在 Release 上。
- 主程序体积从约 2.4 MB 增到约 7.3 MB，主要是新的图标资源（`Assets.car` 3.4 MB）与适配器。

### 已知限制

- AI 属实验性：图片细节、局部调整与自动构图都可能误判，务必先看预览。
- 未安装模型也可正常使用全部常规编辑功能。
- 新电脑从零安装模型（全新 venv + 首次联网下载）**尚未完整验证**；
  需要 arm64 Python 3.11，首次安装要联网。
- 测试机为 16 GB 统一内存，8 GB 未验证。
- 仍是 ad-hoc 本地签名，**未做 Apple 公证**。

## [3.2.4] — 2026-10-09

### LUT：原生支持 .cube 3D LUT

以前只认 HALD CLUT 的 PNG/TIF，`.cube`（DaVinci Resolve / Adobe 通用格式）
得先用脚本转一道。现在把 `.cube` 直接放进 CLUT 目录就能用，和 HALD 一样在
检查器里选、调浓度。

- `CLUTLibrary.list()` 同时收录 `.cube`。只读文件头嗅探，1D LUT（`LUT_1D_SIZE`）
  会被跳过 —— Core Image 的 `CIColorCube` 吃不下 1D，列出来只会选了没反应。
- 解析按 Adobe / Resolve 标准：`LUT_3D_SIZE N` + N³ 行 `R G B`，R 变化最快，
  与 HALD 的 `idx = r + g*N + b*N*N` 同序，因此可以直接三线性插值重采样。
- 重采样到 64 级，`strength` 以恒等映射为基准烘进立方体 —— 与 HALD 路径同构，
  两条路出来的观感一致（实测最大偏差 0.0019，在 2/255 以内）。
- 编码先试 UTF-8，失败回退 Latin-1：不少中文 LUT 的注释行是 GBK，UTF-8 会让
  整个文件解不出来，而数值行全是 ASCII，Latin-1 一定读得下来。

#### 顺手修了一个真隐患

`relative()` 原来用字符串前缀替换算相对路径。当 CLUT 根目录经过符号链接
（macOS 的 `/var` → `/private/var`、iCloud 下的 `Documents`）时前缀对不上，
相对路径会退化成绝对路径，`clutName` 存进去就成了机器相关的绝对路径。
现在先对根目录做 `resolvingSymlinksInPath()` 再比对。

新增 `bash Scripts/test_clut.sh`：14 项自检（列表收录 / 恒等映射 / 红蓝互换 /
半强度混合 / 非平凡变换 / `.cube` 与 HALD 等价 / 端到端渲染），
另有 `list <目录>` 模式用来扫真实 CLUT 目录。

### 自动影调：大面积过曝时压亮区 / Highlight Rolloff Mask

过曝面积够大时，自动会额外加一张名为「自动压高光」的**亮度范围蒙版**，
只压亮区（天空、水面、雪面），不连累主体。

- 触发条件：过曝像素占比 > 3%，蒙版局部曝光 -0.25 ~ -0.70 EV（按面积缩放）。
- 蒙版用**固定 id**：再点一次自动是原地更新，不会攒出一堆蒙版；
  强度滑杆拖回 0 时会把这张蒙版撤掉，不留空壳。
- 蒙版阈值按**全局调整之后**的亮度实测决定（`analyze` 多渲一次 256px 小图）——
  蒙版在管线最后才应用，它看到的是调完的画面，拿原始统计直接套会选错区域。
- 蒙版会出现在检查器的蒙版列表里，可以单独关掉或删掉。

#### 高光到底能不能救：先量线性余量

- 新增统计 `linearOverShare` / `linearOverLevel`：把采样图渲到**扩展线性**空间，
  数白场之上还有多少像素、平均超出多少。
- 实测确认这条管线**保留超过白场的线性值**（合成图线性 1.727，曝光 -1 EV 后变 0.863，
  细节真的能拉回来）。
- 据此分成两条路：
  - **有真实余量（RAW）**：允许整体压暗换回细节。
  - **已经削平（JPEG / HEIF）**：不做大幅整体压暗 —— 压下去只是把白变灰，
    还要连累本来曝光正确的主体。实测一张 18% 像素爆白的 HEIF，压到 -3 EV
    天空依然是一片纯灰，没有任何细节回来。这种情况交给上面那张局部蒙版。

### 修复：范围蒙版的权重被放大了三倍 / Fix 3× Mask Weight

`Engine.cubeWeight` 里那个颜色矩阵三个通道都写成 `(1,1,1)`，
也就是 `R_out = G_out = B_out = R+G+B`。立方体输出的权重本来是 `w`，
这一加变成 `3w`，而 `CIBlendWithMask` 取的是蒙版亮度 —— 等于把蒙版强度整体放大三倍。

实测：一个 -0.7 EV 的亮度范围蒙版把白衬衫从 221 直接压到 3（反解出的等效权重 2.6），
而不是按 -0.7 EV 该有的 ×0.615。

- 改成三个通道原样透传，只把权重写进 alpha。
- 修复后实测线性比 0.501 = 精确的 -1.00 EV。
- ⚠️ **行为变化**：已存的 `colorRange` / `luminanceRange` 蒙版会变得约为原来的 1/3 强度。
  已确认本机 46 个侧车里**一张范围蒙版都没用过**，实际影响为零。
- 回归测试：`bash Scripts/test_autotone.sh` 里的「范围蒙版：-1 EV 只压一半，不该压成黑」。

### 自动影调：场景识别 / Scene-Aware Auto

自动影调现在会先认出题材，再按题材换策略。

- 新增 `Sources/Phos/SceneClassifier.swift`：用系统自带的 `VNClassifyImageRequest`
  分类。**随系统走，不增加安装包体积、不需要联网** —— 对免费分发还要过公证的项目，
  这是唯一现实的选择。
- 场景刻意分得**粗**（人像 / 风光 / 夜景 / 雪景 / 美食 / 文档截图 / 通用）。
  实测 Vision 会把一张山景同时打上 sky / blue_sky / cloud、把海岸打成 water / rocks /
  structure，再细分只会得到一堆看着具体、实际互相打架的标签。
- 每类策略：

  | 场景 | 调整 |
  |---|---|
  | 人像 | 对比归零（线性空间的对比会把脸压脏）、鲜艳度上限降到 8、去朦胧打 6 折、高光护得更狠 |
  | 风光 | 去朦胧 ×1.3、鲜艳度上限 18、高光护得更狠 |
  | 夜景 | 曝光 ×0.7、对比归零、去朦胧打 5 折、**补 35 的降噪** |
  | 雪景 | 曝光 ×0.4（雪景本来就该亮，按中灰压下去就废了）、高光护得更狠 |
  | 美食 | 暖调 +3%、鲜艳度上限 20 |
  | 文档截图 | 全部归零 —— 这类画面不需要「修图」 |
  | 通用 | 通用策略 |

- **按置信度回拉**：识别置信度低时偏置自动趋近通用策略（0.20 以下不采纳，0.50 以上完全采纳）。
  判错了也不会把照片改坏。
- **统计兜底**：Vision 经常认不出夜景（只会给 outdoor / land / grass），
  但「整体又暗又没什么亮部」这个特征本身可靠，用它补上夜景策略。
- **检查器新增「场景」一行**：显示识别结果与置信度，并可以从菜单里手动换一个题材重跑 ——
  不让「魔法」不可控。工具栏按钮的提示文案同步更新。
- 自检 24 项 → **29 项**，新增夜景更克制、极暗画面补夜景策略、人像更保守、
  文档截图不动、置信度为 0 退回通用。

#### 标定时踩的坑

- **别拿「累加得分」当置信度**。得分会随命中标签数量膨胀：一张只命中单个 39% 标签的
  夜景壁纸算出了 0.98 的假高置信度。改用**最强命中标签的原始置信度**。
- **必须有一道绝对下限**。没有它，纯噪声也能选出个「冠军」：一批抽象壁纸的最强命中标签
  只有 `document 1%` / `food 2%` / `moon 6%`，却照样被判成文档截图和美食 ——
  而文档策略是「什么都不动」，真照片被这么误判就等于自动失效。
  加了 0.15 的下限后，138 张壁纸里误判从 38 张降到 0。

### 自动影调：修白平衡偏色 / Fix White Balance Cast

用户反馈：一张人物照自动之后白衬衫发蓝、肤色不对。

**根因是灰度世界用错了场合。** 那张画面里大片绿植把整幅平均值拉绿，
灰度世界判定「整体偏绿」于是抬蓝 —— 可真正该当白参考的白衬衫和天空本来就偏冷。
结果白衬衫的 R/B 从 0.909 掉到 0.815（穿得越白越蓝）。

- **改成只信近中性像素**：先挑出绝对色度 < 0.10 的像素（这些「本来就不该有颜色」），
  用它们的均值反解增益。绿植、花朵、蓝天这类有色像素直接排除在白参考之外。
  同一张照片修复后白衬衫 R/B 回到 0.895。
- **没有白参考时（整幅被染色、纯色块）**才退回灰度世界，且权重压到 0.45 ——
  那种情况下任何估法都只是猜，改动必须小。
- 校正强度取 0.80：近中性像素本身也带一点固有颜色，全量校正会过冲。
- **鲜艳度上限 20 → 15、目标彩度 0.30 → 0.26**：大幅提亮鲜艳度会把肤色和
  有偏色的白区一起放大（实测该照片白衬衫被鲜艳度又拉低了约 2% 的 R/B）。
- **过曝照片的曝光保护**：「黑白场都到位 = 曝光没问题」这条加了一个前提 ——
  5% 以上像素爆成纯白时不算数。那张照片 18% 像素溢出，之前只压了 -0.27 EV，
  现在压到 -0.76 EV，天空能救回来一些。
- **连点两次「自动」不再叠加**：`apply` 是增量语义，再点一次会叠在上一次结果上越按越狠。
  现在再点会先把上一次自动加的量按 -100% 减回去，再套新的（只减自动自己加的部分，
  中途手动改过的滑块不受影响）。
- `Tools/AutoToneTest.swift` 自检从 21 项加到 **24 项**，新增：
  绿植场景白参考必须朝中性走、整幅彩色时改动要小、增量套用可逆。

### 自动影调 / Auto Tone

一键按画面直方图给出影调参数，配一根 0–100% 的强度滑杆。

- 新增 `Sources/Phos/AutoTone.swift`：`measure` 统计（几何裁框后降采样到长边 256，
  在 sRGB 感知域取亮度百分位、绝对色度均值、过曝占比、通道均值），`solve` 反解参数。
- 求解覆盖 **曝光 / 对比 / 高光 / 阴影 / 去朦胧 / 鲜艳度 / 白平衡增益**。
  刻意不碰 `blacks` / `whites`：这两个滑块在当前管线里是单向的
  （`blacks` 只能抬黑场、`whites` 只能压白场，另一端被 clamp 吃掉），自动去动容易帮倒忙。
- 工具栏新增「自动」按钮（`sparkles`）；检查器「基本」分组顶部新增
  「自动」按钮 + 强度滑杆，结果走 `commit` 进历史栈，随时可撤销。
- 强度滑杆按**增量**调（`AutoTone.apply(..., strength: delta)`），不是从快照重算 ——
  中途手动改过别的滑块不会被覆盖，拖回 0% 等于把自动加的部分减掉。
- 用户已经自己定过白平衡（色温/色调非零，或灰点取样留下的增益）时，自动不碰白平衡。
- 新增 `Tools/AutoToneTest.swift` + `Scripts/test_autotone.sh`：合成图自检（21 项）、
  真实图批量统计（`sweep`）、单参数引擎响应实测（`isolate`）。

#### 调参时踩到的坑（都写进代码注释了）

- **管线跑在线性空间**，`CIColorControls` 的对比绕**线性 0.5（≈ sRGB 0.735）**放大，
  所以比 sRGB 0.735 暗的像素统统被压下去。实测「对比 +30」把 p05 从 0.231 砸到 0.052；
  对中位 0.051 的夜景，`contrast +8` 就能把曝光 +0.8 EV 提上来的亮度全部吃回去。
  → 自动里对比只当配角（上限 `contrastCap = 8`，中位 < 0.25 一律给 0），
  拉层次主要交给去朦胧（走矩阵 + 偏置，温和得多）。
- **对比 / 去朦胧 / 鲜艳度都会顺带加彩度**（实测对比 +30 → 彩度 +0.076）。
  三件事各算各的叠起来必然过饱和 —— 一张冰叶菊海岸能被推成刺眼的猩红。
  → 鲜艳度改为按「还差多少彩度」**反解**，而不是按原始彩度乘系数。
- **彩度不能用 HSV 的 S**：它是相对量，对暗部虚高（(10,34,50) 的深蓝像素
  绝对色度只有 0.16，HSV 却算成 0.80）。改用 `(max-min)/255`。
- **提亮不能把最亮的 1% 推过白场**：按 `log2(toLinear(0.985) / toLinear(p99))`
  算高光余量来定曝光上限。之前用固定阈值，日落照片的天空会被推爆。
- 低调（夜景）画面提亮上限压到 1 EV：统计上分不出「欠曝的白天」和「本来就该暗的夜景」，
  宁可保守。实测 138 张系统壁纸里顶到曝光上限的比例从 39% 降到 20%。

## [3.2.3] — 2026-10-08

### 对比度手感调整 / Contrast Feel

两部分改动：滑块拖起来更细，同时同一个数值下的画面更柔。

- **「对比」滑块中段更精细**：`SliderRow` 新增可选参数 `response`（默认 1 = 线性）。
  大于 1 时双极滑块以零位为中心对称弯曲 —— 靠近零位每拖一像素走过的数值更小，
  不容易一拖就过；两端仍能到达 ±100。
  应用到「基本」分组与蒙版局部调整里两处「对比」滑块，指数统一为 `contrastResponse`（1.8）。
- **引擎力度收柔**：`Engine.contrastScale` 由 200 改为 **260**
  （`1 + 对比 / contrastScale`）。同一个数值下画面更柔：

  | 对比数值 | 原来 | 现在 |
  |---|---|---|
  | 20 | 1.100 | 1.077 |
  | 50 | 1.250 | 1.192 |
  | 100 | 1.500 | 1.385 |

- 手感对比（量程 ±100）：滑块 0.75 位置对应 **+28.7**（线性时是 +50），
  0.875 对应 **+59.6**（线性时是 +75）。
- ⚠️ **渲染行为有变**：已存旁档里非零的对比度观感会略柔，
  渲染回归的 `tone` 用例与旧基准不再逐字节一致（需重烤基准）。

## [3.2.2] — 2026-10-05

### 2026-10-05 画布蒙版叠加层修复 / Canvas Mask Overlay Fixes

- **修复 1:1 检查模式下看不到渐变蒙版参考线的问题**：1:1 像素视图分支只挂了蒙版预览
  （红色叠加），没有挂 `MaskOverlay`，因此线性 / 径向蒙版的参考线与控制点在 1:1 下完全不可见。
  现在与「适合窗口」分支共用同一个叠加层，按图像像素尺寸建立坐标系（蒙版本身是归一化参数，
  两个分支坐标语义一致）。Fixes gradient mask guides being invisible in 1:1 view.
- **修复极宽幅照片下线性渐变参考线画不到画面边缘的问题**：三条参考线沿法线延伸的长度
  原先取画面高度，宽幅照片（长边 2200、高度很小）时不够长。改为取画面对角线长度
  `hypot(width, height)`，任何画幅都覆盖得住。
- 两个分支原本各写了一遍「当前可编辑蒙版」的判定条件，合并为 `CanvasPane.editableMask`，
  避免以后改一处漏一处。

## [3.2.1] — 2026-10-05

修复 DMG 安装窗口里「首次打开必读.txt」挡住标题的问题。
Fixes the read-me file overlapping the title in the DMG install window.

### 2026-10-05 DMG 窗口布局修复 / DMG Window Layout Fix

- **`.DS_Store` 里图标位置的 y 是从窗口顶部往下算的**，此前按 CoreGraphics 的习惯
  （从底部往上）计算，把「首次打开必读.txt」放到了标题位置上，正好压住 Phos 标题与副标题。
- 窗口从 660×420 改为 **660×460**，必读文件移到两个图标下方的独立一行。
- 背景图版面重排：标题、副标题、拖拽提示统一上移，下方整块留给必读文件；
  箭头位置不变，仍与两个图标对齐。
- `Scripts/dmg/settings.py` 与 `Tools/DMGBackground.swift` 都补了坐标系注释。
- **应用本身没有任何改动**，只是安装包外观修正。

## [3.2.0] — 2026-10-05

新增启动时的更新提示；安装包从 zip 改为 DMG（zip 仍然一并发布）。
Adds a launch-time update check, and switches the download from zip to DMG (the zip is still published).

### 2026-10-05 安装包改为 DMG / DMG Distribution

- **发布物从 zip 改为 DMG**：带背景图、指向「应用程序」的箭头，以及一份说明 Gatekeeper
  步骤的 `首次打开必读.txt`。zip 仍然一并发布，留给习惯解压或要脚本化下载的人。
- 窗口布局用 [`dmgbuild`](https://github.com/dmgbuild/dmgbuild) 写 `.DS_Store`，
  **不用 Finder AppleScript** —— 后者需要图形会话与「自动化」权限，无头环境与 CI 上不可靠。
- 背景图是**多分辨率 TIFF**（660×420@72dpi + 1320×840@144dpi），由 `tiffutil -cathidpicheck`
  合成，Finder 在 Retina 上会自动挑 2x 那一档，不会发虚。
- 新增 `Scripts/make_dmg.sh`、`Scripts/dmg/`（布局配置、说明文件、背景图）、
  `Tools/DMGBackground.swift`（背景图生成器）。
- CI：新增 dmgbuild 安装步骤，同时产出 `.dmg` 与 `.zip`，SHA256 覆盖两者。
- **注意**：DMG 不会减轻 Gatekeeper 拦截。未公证的 DMG 能正常打开挂载，但拖出来的 app
  首次启动仍会被拦，那一步只有公证能消掉。

### 2026-10-05 更新提示 / Update Check

- **启动时检查新版本**：向官网取一次 `update.json`，只比较版本号。有新版时工具栏应用名旁边
  出现一个小徽标（图标 + 版本号），点击打开下载页；没有新版则完全不显示，不占位置。
- 工具栏「更多」菜单里新增手动「检查更新…」，无论有没有新版都会给出结果。
- 版本号按段做**数字**比较，保证 `3.10.0 > 3.9.0` —— 直接比字符串会得出相反结论，
  那样真实的新版本永远不会被提示。
- 清单地址按顺序尝试，主地址不通会自动降级到备用地址；网络不通时静默失败，不打扰用户。
- 这是 Phos 唯一的联网行为：不带任何用户标识，不发送照片或本机信息。
  想关掉：`defaults write com.zeno.phos updateCheckDisabled -bool true`。
- 新增 `Tools/UpdateTest.swift` 与 `Scripts/test_update.sh`（纯逻辑，不联网，12 项）。

## [3.1.1] — 2026-10-05

修复径向蒙版旋转柄方向反了的问题。

### 2026-10-04 径向蒙版旋转方向修复 / Radial Mask Rotation Direction Fix

- **修复径向蒙版旋转柄方向反了的问题**：鼠标手势使用画布坐标（Y 轴向下），而蒙版的 `radialAngle`
  使用图像坐标（Y 轴向上）；原先直接相减会把径向旋转方向翻转。现在径向旋转使用反向角度增量，
  线性蒙版保持原有行为不变。
- 回归测试新增径向旋转方向断言：从右侧控制点向左上拖 90° 时，内部角度为 `-90°`，
  与画布上看到的旋转方向一致。

> 说明：该修复的源码提交（2026-10-04）晚于 v3.1.0 的二进制构建（2026-10-03），
> 因此 v3.1.0 的发布包并不包含它，从 v3.1.1 起才真正随包发布。

## [3.1.0] — 2026-10-03

品牌改名后的首个发布版本：RawForge 正式以 **Phos** 之名发布，并修复蒙版控制点拖动时参考线漂移的问题。
First release under the new name: RawForge ships as **Phos**, plus a fix for mask guide drift while dragging handles.

### 2026-10-03 蒙版控制点拖动修复 / Mask Handle Drag Fix

- **修复拖动蒙版控制点时三条参考线「飘走」**：控制点原先上报 `position + v.translation`，
  但 `translation` 是**从按下那一刻算起的累计位移**，而 `position` 又会随蒙版更新每帧重算，
  于是同一个位移被反复叠加。实测拖 120px 时控制点跑出 240px，且鼠标事件越密偏得越多
  （细粒度下可达 30 倍），参考线因此整体漂移。
- 改为以「按下点 + 按下那一刻的蒙版」为基准（新增 `MaskDragSession`），每次移动都用绝对坐标
  重新计算，结果不再随鼠标事件密度变化。线性起/终点、中心移动、旋转柄、径向三手柄一并受益。
- 新增 `Tools/MaskDragTest.swift` 与 `Scripts/test_mask_drag.sh`：纯几何回归测试，不需要照片素材。

### 2026-10-03 蒙版交互完善 / Mask Interaction Refinements

- **蒙版参考线显示逻辑优化**：选中线性或径向渐变蒙版时自动切换到位置调整模式（`.position`），确保控制点、参考线和旋转柄立即可见。
  - 应用于选择已有蒙版、创建新蒙版、复制蒙版和完成渐变绘制四个交互入口。
  - 用户仍可手动切换到画笔或擦除工具，但重新选中蒙版时会自动回到位置模式。
- 清理蒙版叠加层的调试输出，发布版本不再向 stdout 打印诊断信息。

### 2026-10-03 构建修复 / Build Fix

- **修复 CI 构建失败**：蒙版参数一律是 `Double`，而 `CGPoint` / `CGSize` 是 `CGFloat`，
  两者混算时 `cos` / `sin` / `atan2` 会同时匹配 `CoreGraphics` 的 `CGFloat` 版与 `_math` 的
  `Double` 版，在完整 Xcode SDK 上报 `ambiguous use of 'cos'`
  （本机 CommandLineTools SDK 不报，所以只在 CI 暴露）。
- `MaskGeometry` 内部与 `MaskOverlay` 的手柄位置计算统一按 `Double` 计算，
  只在进出 `CG*` 的边界转回 `CGFloat`；`.pi` 一律写 `Double.pi`。几何语义不变，
  `Scripts/test_mask_drag.sh` 6 项结果与修改前逐位一致。

### 2026-10-01 品牌改名 / Rebrand

- RawForge 更名为 **Phos**，更新界面、应用元数据、默认水印、构建产物和发布文件名。
- Phos 使用新的 `com.zeno.phos` 应用标识；仍兼容读取旧 `com.zeno.rawforge` 设置、`.rawforge.json` 旁档和旧预设目录。
- 新建旁档的 `app` 字段为 `Phos`，旧旁档中的 `RawForge` 标记仅作为兼容数据保留。
- 历史标签与 v3.0.1 及更早的发布记录保持不变；从 **v3.1.0** 起使用 Phos 名称发布。

### 验证 / Verification

- `./build.sh` 0 error；`codesign --verify --deep --strict Phos.app` 通过。
- `bash Scripts/test_mask_drag.sh` 6 项全通过，关键判据「结果不随鼠标事件数漂移」（5 / 61 / 1200 次事件结果一致）。

### 已知限制 / Known limitations

- 1:1 像素视图（`s.oneToOne`）未挂载 `MaskOverlay`，该模式下看不到渐变参考线。
- 线性蒙版参考线沿法线只延伸画面高度，极宽幅照片下可能画不到边缘。
- 既有 `-D PHOS_TESTING` 全量测试脚本在本机会卡在 `Inspector.swift:845` 的类型检查，新回归脚本已绕开。

## [3.0.1] — 2026-09-30

v3.0.0 收尾版本：测试体系修复与实拍压力测试，渲染与应用行为无变化。
Wrap-up release for 3.0.0: test infrastructure fixes and real-photo stress testing. No rendering or behavioural changes.

### English

- **Fixed `Scripts/test_studio.sh`**: the fixture image was mistakenly passed as the render baseline directory; now takes an optional baseline-directory argument with path validation.
- **Fixed `Tools/RenderRegression.swift`**: strictly separates output vs baseline directories, validates the case set, and compares `.rgba` / `.cube` byte-exact.
- **Added `Tools/RealPhotoTest.swift` and `Scripts/test_real_photos.sh`**: real-photo decode / orientation / export / Vision-mask checks, original-file SHA256 integrity, plus a 1000-image proxy-library soak (120 s: 734 switch/edit/undo/redo cycles, ~172 MiB peak RSS).
- README documents the Studio regression and real-photo stress-test usage.

### 中文

- **修复 `Scripts/test_studio.sh`**：不再把 fixture 图片误传为渲染基准目录，新增可选基准目录参数与路径校验。
- **修复 `Tools/RenderRegression.swift`**：严格区分输出目录与基准目录，校验用例集合，`.rgba` / `.cube` 逐字节比较。
- **新增 `Tools/RealPhotoTest.swift` 与 `Scripts/test_real_photos.sh`**：真实照片解码 / 方向 / 导出 / Vision 蒙版检查、原片 SHA256 完整性校验，外加 1000 张代理图库 120 秒压测（734 次切图 / 编辑 / 撤销 / 重做，峰值常驻内存约 172 MiB）。
- README 补充 Studio 回归与实拍压测用法。

### 验证 / Verification

- Studio 布局、性能回归全部通过；14 组渲染用例与 v3.0.0 基准**逐字节一致**。
- 实拍验证：Sony HIF、同场景 JPEG；原片 SHA256 校验通过；1000 张代理图全部扫描加载。
- 已知限制：未穷举所有相机 RAW 格式；Vision 蒙版只验证了调用与输出有效性，待人物 / 主体照片做目视确认。

---

## [3.0.0] — 2026-09-29

全新 Studio 界面：参照内部界面设计稿重做主窗口外壳与检视器结构，界面语言全面升级（大版本号变更）。

### 新增 / Added

- **Studio 界面外壳 `StudioUI`**：应用入口切换为 `StudioMainWindow`。视觉语言采用中性面板 + 金色点缀
  （金色只用于选中与编辑态），面板 / 表面 / 画布三层明暗自适应（跟随浅色 / 深色外观）。
- **检视器改五分类**：明暗（sun.max）/ 色彩（slider）/ 细节（circle.lefthalf.filled）/ 变换（crop）/ 蒙版
  （circle.dashed），每类一个 SF Symbol 图标页；分组自动归类（如白平衡、基本归「明暗」，曲线、HSL、
  胶片 CLUT 归「色彩」）。
- 外观选择器（系统 / 浅色 / 深色）随应用持久化。
- 新增 `Tools/StudioLayoutTest.swift` 布局自测与 `Scripts/test_studio.sh` 测试脚本。

### 变更 / Changed

- **三栏布局**：素材浏览器（250–360px）+ 画布（440px 起，自适应）+ 检视器（330–440px），`HSplitView` 可拖动。
- **工具栏重排**：品牌 + 打开文件夹 / 裁剪 / 撤销重做 / 文件名（居中截断）/ 原图·调整对比 / 预设菜单 /
  命名快照 / 复制调整 / 同步调整 / 导出菜单（批量导出、多重曝光合成）。
- **检视器分组卡改平铺行**：统一 16px 内边距、38px 标题行、行间细分隔线，去掉厚重卡片外壳；
  「恢复所有默认参数」带确认弹窗。
- 最小窗口降至 1100×700（原 1280×820），小屏更友好。

### 修复 / Fixed

- **切图后状态残留**：切换照片时自动退出裁剪、1:1、前后对比与白平衡吸管，画布视图重置。
- **上一张 / 下一张尊重筛选**：导航只在筛选结果内移动（星级 ≥ N / 已标记），不再跳到被过滤的照片；
  状态栏显示筛选集内的位置。
- **批量导出防重入**：批量导出进行中不再触发新的导出；空选集给出提示而不是空跑。
- **撤销栈分支去重**：`History.push` 改为比较当前位置而非栈顶，撤销后再编辑不会产生冗余步骤。
- **数值输入尾零**：清除尾随 0 与孤立小数点（原来会误删 "0" 有效位）；非有限值不再入参。
- 滑块行加高到 28px、数值列加宽，值在悬停时改用主题色提示可编辑。

### 验证 / Verification

- `swiftc` 直接编译通过（arm64），无新增编译错误；布局自测脚本通过。
- 依据界面参考稿核对：中性面板、金色选中、五分类检视器、工具栏分组、三栏边界。

---

## [2.1.1] — 2026-09-28

2.1.0 界面外壳的工作台细化：三栏边界、顶部工具栏与素材浏览的第二轮打磨。

### 变更 / Changed

- **三栏边界定宽**：左素材栏固定约 320px、右调整栏固定约 360px，中央画布 `maxWidth: .infinity`
  吃掉剩余空间；窗口放大时画布优先获得空间，变窄时两侧不再无限挤压缩略图和参数控件。
- **顶部工具栏去品牌卡片**：改用轻量编辑工作栏——品牌与素材文件夹、打开 / 对比 / 裁剪、
  文件名与原图 / 调整预览状态、撤销 / 重做 / 预设、快照 / 复制调整 / 同步调整、导出主操作、
  编辑状态与全像素 / 1:1 开关；按钮统一小尺寸 SF Symbols、克制圆角、系统强调色。
- **素材浏览标题层级**：标题与数量分两行，独立四向留白，与缩略图区之间加细分隔线，筛选菜单居右。

### 修复 / Fixed

- **缩略图网格改自适应**：列宽 `adaptive(minimum: 116, maximum: 166)`、间距 12px、左右内边距 16px、
  上下 14px；图片区保持 1.35 宽高比不再变形——解决放大后贴边、小窗比例不稳定的问题。
- 缩略图单元结构固定为「图片 → 底部星级 → 右上角选择钮 → 下方文件名」，文件名不再压图、选择钮不漂移。

### 保留 / Unchanged

- 仅重做窗口外层：RAW 解码、全部调整、蒙版与画笔、前后对比、撤销重做、快照预设、
  复制同步、单张 / 批量导出、多重曝光等功能不受影响。

### 验证 / Verification

- `swiftc` 直接编译通过（arm64），无新增编译错误；仅项目原有的弃用 API 与未使用变量警告。
- 依据截图反馈核对：三栏边界、工具栏降噪、缩略图比例与贴边。

---

## [2.1.0] — 2026-09-28

以界面重构为主的版本：新增高级界面外壳、三栏改可伸缩布局，外加两处编辑交互修复和一处胶片渲染修复。

### 新增 / Added

- **高级界面外壳 `PremiumUI`**：应用入口由 `MainWindow` 切换为 `PremiumMainWindow`，
  统一品牌区与工作区信息；工具（打开 / 对比 / 裁剪）、历史与同步（撤销、重做、预设、快照、
  复制调整、同步调整、导出）分组排布；顶部显示当前照片文件名与原图 / 调整后状态，
  提供全像素与 1:1 预览开关；画布叠加实时预览状态浮层（预览质量、图像尺寸、直方图）；
  底部状态栏含文件格式、星级与标记操作。
- 画布新增自适应 `rfCanvas` 底色与 `rfDivider` 分隔线，浏览器 / 预览 / 检视器视觉分区更清晰，
  颜色随系统浅色 / 深色外观。

### 变更 / Changed

- **三栏主窗口改为 `HSplitView`**：左素材浏览器、中画布与直方图、右检视器，
  可拖动分隔线调整各栏宽度，窗口尺寸变化时内容不再互相挤压。
- 视觉风格统一：小连续圆角、更克制的材质背景、系统强调色、SF Symbols 图标、
  更清晰的标题 / 辅助 / 状态层级，减少厚重卡片与大面积装饰。

### 修复 / Fixed

- **缩略图重叠**：素材浏览器最小宽度提高到约 278px，缩略图定为 112×142、网格列宽 112、
  间距 12、左右安全内边距 16；文件名移到图片下方，选择圆钮固定右上角、星级固定图片底部。
- **“素材浏览”贴边**：标题区增加水平 18px、垂直 16px 内边距，不再贴窗口边缘。
- **数值输入重复提交**：`SliderRow` 的 `onSubmit` 与失焦 `onChange` 可能连续触发，
  同一次输入重复写入撤销记录；增加 `didCommitInput` 幂等锁，每个输入周期只提交一次。
- **撤销栈空步骤**：`History.push` 原先无条件追加参数，按撤销可能看不到变化；
  现与上一条历史相同则跳过，抑制无意义的历史膨胀。
- **胶片 CLUT 域不匹配（“灰片”问题）**：渲染管线为线性域，而胶片 LUT（HALD/.cube）是
  sRGB 感知域数据，step 8 直接套 `CIColorCube` 导致索引与输出两头错域——黑场被抬到约 18% 灰、
  整段灰阶压扁，观感如 log 素材。现进 LUT 前 `CILinearToSRGBToneCurve` 编码、
  出来 `CISRGBToneCurveToLinear` 解码（与 CurveCube 同一处理）；实测黑场显示值由 0.181 回到 0.027。

### 验证 / Verification

- `swiftc` 直接编译通过（arm64，独立 module cache），无新增编译错误。
- 界面改动依据截图反馈逐项核对：缩略图重叠、标题留白、三栏伸缩。
- 胶片 LUT 修复经灰阶数值推演验证：修复后灰阶与 `.cube` 感知域参考逐点一致。

---

## [2.0.0] — 2026-09-26

这是 1.1.0 之后的第一个正式发布版本，合并了此前只在本地流转的 1.2 / 1.3 未发布内容
（导出水印、固定导出目录、工作流增强与性能重做），因此跳过 1.2 / 1.3 版本号直接进 2.0.0。

### 新增 / Added

- 批量同步：缩略图勾选、Command/Shift 多选、按八类参数同步、复制调整；默认不复制裁剪与蒙版。
- 批量同步前为每张目标照片保存恢复快照，保留星级、标记与已有快照；损坏的副档跳过并报告。
- 白平衡灰点吸管：取样原始图像，支持旋转/裁剪后的坐标，过曝和极暗取样会拒绝；支持一键重置。
- 蒙版覆盖：显示实际计算的选区；支持在任意类型蒙版上添加或擦除选区，并保留软边、撤销和保存。
- 8/16 位 TIFF 导出，可选 sRGB、Display P3、Adobe RGB；位深与色域控件同时用于单张与批量导出。
- 命名快照：创建、重命名、删除、恢复；随照片副档保存，恢复操作可撤销/重做。
- **导出水印**：导出 / 批量导出可叠加水印——文字（可选白字 / 黑字，带柔和投影）或图片（PNG 透明 logo），
  九宫格定位、大小（占长边比例）、不透明度、旋转、边距均可调。只叠在导出文件上，不进预览与副档。
- **固定导出目录**：导出默认落到本机配置的文件夹，可在导出面板查看与更改；
  配置存在本机 `UserDefaults`（`defaults write com.zeno.phos exportDirectory <路径>`），首次改名时兼容读取旧 `com.zeno.rawforge` 设置。

### 性能 / Performance

- 预览改为单任务执行并合并待处理参数，连续拖动不再堆积并发渲染；切图、切换精度时丢弃过期结果。
- 蒙版滑块拖动中只更新预览，结束时保存一次并记录一次撤销，避免连续写盘和历史栈膨胀。
- 文件夹扫描、原图解码、前后对比和单张导出移至后台；缩略图优先使用 ImageIO 内嵌预览，并合并列表更新。
- 原图、曲线、胶片、HSL、范围蒙版和 AI/深度蒙版缓存增加容量上限及并发保护。
- 曲线 LUT 预先计算与单通道有关的重复运算；胶片强度调整复用已解码的 HALD，直方图复用已渲染的预览像素。
- 保留 2200px 默认预览、全像素/1:1 模式、64³ 曲线 LUT 和原有全分辨率导出管线。

### 修复 / Fixed

- **颜色分级色轮整体偏色 90°**：`AngularGradient` 的 0° 默认在 3 点钟方向且顺时针递增，而拖拽取值用的是
  「0° 朝上、顺时针」（同 LR / HSL 惯例），两者差 90°——看到的红色位置实际取到黄绿，因而几乎全部偏绿。
  现已把渐变起点设成 -90°，并用离屏渲染取样校准。
- **色轮中间色相最多偏 10°**：色标只有 13 个时相邻色标在 RGB 空间线性插值会把中间色相拉偏，
  现改为每 3° 一个色标（121 个），实测平均偏差由 2.0° 降到 0.3°。
- 全像素/1:1 开关立即触发渲染；前后对比快捷键及切图后刷新对应的原图。
- 异步切图、导出和合成缩略图更新按照片身份核对，避免更新到其他照片；空文件夹评分/标记不再越界。
- **长边缩放被缩两次**：`Engine.write` 先线性缩放又跑了一次 Lanczos（系数相同），实际输出长边是设定值的
  平方倍；现在只做一次 Lanczos 高质量缩放，长边严格等于设定值。
- **旋转 / 贴边水印撑大画布**：水印越出图边时合成会扩大输出幅面导致整图错位，现裁回原幅面（越界部分裁掉）。

### 兼容与修复 / Compatibility

- 新副档使用完整文件名（例如 `photo.HIF.rawforge.json`），隔离同名 RAW/JPEG；旧副档保留并兼容读取。
- 保存失败会提示，不静默覆盖损坏的编辑记录。
- 修正画布放大/平移后的画笔与取样坐标，以及 AI 蒙版重算时 ID 更新不到原蒙版的问题。

### 验证 / Verification

- 使用本机 Sony HIF、实拍 JPEG 和纸面照片副本进行测试；原照片校验未变。
- 检查白平衡中性色校正、蒙版擦除/重绘、快照恢复、批量同步保护、旧副档迁移、损坏副档保护。
- 三种色彩空间的 8/16 位 TIFF 位深与配置验证通过，16 位样本超过 256 级，透明通道保留。
- 色轮以离屏渲染 + 参考色标逐点比对校准（圆点所指方位与底色一致）。
- 原有性能回归通过；界面实测导出 4128×6192 的 16 位 TIFF。
- 未做所有相机 RAW 格式、所有 Vision 模型场景或长时间大型图库的穷举测试。

---

## [1.1.0] — 2026-09-25

### 新增 / Added

- **多重曝光对齐**：基于 Vision 配准的帧对齐，带质量门（重叠区 NCC 低于 0.7 的帧自动剔除）；
  对齐方式可选「平移」或「透视（homography）」（`Alignment.swift`）。
- **手持降噪模式**：逐像素平均，偏离参考帧超过 *kσ* 的像素按参考值取，压噪同时抑制移动物体鬼影。
- **合成输入扩展**：支持按 ⌘ 多选照片加入合成，并可添加文件夹外的文件。
- **新蒙版类型**：「主体抠图」（前景抠图）与「深度涂绘」（为焦外散景提供深度来源）。
- **焦外散景**：按深度图虚化，深度来源可选人像 disparity 辅助数据或深度涂绘蒙版。
- **导出面板**：格式（JPEG / PNG / TIFF / HEIC）、长边尺寸、质量；支持仅导出已标记照片。
- **透明背景抠图导出**：使用主体抠图蒙版输出带透明通道的图像。
- **预设**：保存与套用调整预设。
- **自适应主题**：界面调色板跟随系统浅色 / 深色外观（`Theme.swift`）。
- **快捷键补全**：⌘O 打开文件夹、⌘E 导出当前照片、⌘R 裁剪、⌘B 前后对比、⇧⌘M 多重曝光、
  ⌘Z / ⇧⌘Z 撤销与重做。

### 变更 / Changed

- 工具条改为图标化，状态与操作提示集中到工具条与状态栏。
- 多重曝光相关操作整合进统一入口，参数与撤销行为对齐其余调整。

### 修复 / Fixed

- 合成分支的边界情况：对齐质量门后有效帧不足时给出明确提示，不再静默失败。

---

## [1.0.0] — 2026-09-24

### 首个公开发布 / Initial public release

- 非破坏性编辑：参数写入 `<原图名>.rawforge.json` 旁档，原文件不改动；200 步撤销。
- 调整管线：白平衡、曝光、对比、高光 / 阴影、白色 / 黑色、纹理、清晰度、去朦胧、鲜艳度、
  饱和度、HDR 模式。
- 色调曲线：自由控制点曲线，合成 / 亮度 / R / G / B 五通道，单调三次插值，Refine Sat 保色。
- 色彩：8 分区 HSL 混色器、Lightroom 式颜色分级色轮、RGB 三原色校准。
- 细节：锐化四件套、亮度与颜色双通道降噪、胶片颗粒、Halation 光晕。
- 蒙版：线性 / 径向渐变、画笔、颜色范围、亮度范围、选择主体、选择人物（本地 Vision 模型）。
- 几何与镜头：交互裁剪与画幅预设、旋转 / 镜像、地平线自动校直、自动与手动透视校正、
  横向色差校正、紫边抑制。
- 多重曝光：平均与曝光融合，全分辨率 16 位 TIFF 输出。
- 输出：单张与批量导出，303 个 HALD 胶片模拟 LUT。

---

## English summary

- **2.0.0 (2026-09-26)** — Grouped batch synchronisation with recovery snapshots, white-balance grey-point
  picker, mask overlays with additive/erasing brushes, named snapshots, 8/16-bit TIFF export in three
  colour spaces, an export watermark, and a configurable default export folder, plus a performance
  rework (coalesced previews, bounded caches, background decoding/export). Also fixes the colour grading
  wheels: the wheel background was rotated 90° against the drag mapping (almost every pick looked green)
  and sparse gradient stops shifted mid-hues by up to 10°. Skips 1.2 / 1.3, which were never published.
  homography), hand-held denoise mode, multi-select compositing input, foreground cut-out and
  depth-painting masks, bokeh, a full export panel (format / long edge / quality), transparent cut-out
  export, presets, an adaptive light/dark theme, and a complete set of keyboard shortcuts.
- **1.0.0 (2026-09-24)** — Initial public release: non-destructive editing pipeline, free-form tone
  curves, HSL mixer, colour grading wheels, calibration, detail tools, seven mask types, interactive
  crop and geometry correction, multi-exposure compositing, and batch export.
