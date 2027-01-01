## Phos 5.2.2 · 客户回执、成品尺寸与本地 AI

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

适用于 Apple 芯片 Mac，macOS 15 或更高版本。首选 DMG，ZIP 可备用。本版采用本地签名，未通过 Apple 公证。首次打开前请核对 SHA-256。[安装与校验](https://zenodeng.com/help#download-help)

## Phos 5.2.2 · Client receipts, export dimensions and local AI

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

For Apple silicon and macOS 15 or later. Download the DMG or use the ZIP fallback. This build is ad-hoc signed and has not been notarized by Apple. Check the SHA-256 digest before opening. [Installation and verification](https://zenodeng.com/en/help#download-help)

Copyright (c) 2026–2027 Zeno and Phos contributors

[Apache License 2.0](https://github.com/Zenodeng/Phos/blob/v5.2.2/LICENSE) · [NOTICE](https://github.com/Zenodeng/Phos/blob/v5.2.2/NOTICE)
