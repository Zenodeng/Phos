## Phos 5.2.4 · 多张成片学风格，手机选片回到 Mac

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

## Phos 5.2.4 · Learn from finished photos and collect client picks on a phone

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

Copyright (c) 2026–2027 Zeno

[Apache License 2.0](https://github.com/Zenodeng/Phos/blob/v5.2.4/LICENSE) · [NOTICE](https://github.com/Zenodeng/Phos/blob/v5.2.4/NOTICE)
