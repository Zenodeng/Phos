import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import '../../../../data/services/localization_service.dart';
import '../../../../data/services/native_photo_planner.dart';
import '../../../../domain/models/sidecar_models.dart';
import '../../../core/liquid_glass.dart';
import '../../../core/macos_controls.dart';
import '../../../core/workspace_tokens.dart';
import '../view_models/workspace_view_model.dart';

/// 1:1 Floating Liquid Glass Export Sheet matching `zenodeng.com/images/native-20261031/export.webp`
void showExportGlassSheet(BuildContext context, WorkspaceViewModel vm) {
  final settings = vm.exportSettings;
  final maxEdgeCtrl = TextEditingController(text: '${settings.maxEdge}');
  final copyrightCtrl = TextEditingController(text: settings.copyrightText);
  String? exportFolder = vm.lastExportDir ??
      (vm.currentFolder != null ? p.join(vm.currentFolder!, 'Phos Exports') : null);

  showDialog<void>(
    context: context,
    barrierColor: Colors.black54,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setModalState) {
        final dark = Theme.of(ctx).brightness == Brightness.dark;
        final supportsAlpha =
            settings.format == ExportFormat.png || settings.format == ExportFormat.tiff;

        Widget sectionCard(String heading, Widget child) {
          return Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: WorkspaceTokens.cardFill(dark),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: WorkspaceTokens.hairline(dark), width: 0.7),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  heading,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: WorkspaceTokens.primaryText(dark),
                  ),
                ),
                const SizedBox(height: 10),
                child,
              ],
            ),
          );
        }

        return Center(
          child: Material(
            color: Colors.transparent,
            child: LiquidGlassSurface(
              width: 470,
              borderRadius: 20,
              variant: LiquidGlassVariant.panel,
              padding: const EdgeInsets.all(22),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Icon(CupertinoIcons.share,
                            size: 18, color: WorkspaceTokens.gold),
                        const SizedBox(width: 8),
                        Text(
                          tr('导出当前照片'),
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                            color: WorkspaceTokens.primaryText(dark),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      vm.currentPhoto?.displayName ?? '—',
                      style: TextStyle(
                        fontSize: 12,
                        color: WorkspaceTokens.secondaryText(dark),
                      ),
                    ),
                    const SizedBox(height: 14),

                    // Section 1: File & Format
                    sectionCard(
                      tr('文件与格式'),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Icon(CupertinoIcons.folder,
                                  size: 14, color: WorkspaceTokens.secondaryText(dark)),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  exportFolder ?? tr('导出时选择保存位置'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: WorkspaceTokens.primaryText(dark),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              LiquidGlassButton(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 4),
                                onPressed: () async {
                                  final picked = await vm.bridge
                                      .pickFolder(title: tr('选择导出目录'));
                                  if (picked != null && picked.isNotEmpty) {
                                    setModalState(() => exportFolder = picked);
                                  }
                                },
                                child: Text(tr('更改…'),
                                    style: const TextStyle(fontSize: 11)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              SizedBox(
                                width: 64,
                                child: Text(tr('格式'),
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        color: WorkspaceTokens.secondaryText(dark))),
                              ),
                              Expanded(
                                child: PhosSegmentedControl(
                                  labels: ExportFormat.values
                                      .map((f) => f.label)
                                      .toList(),
                                  selectedIndex:
                                      ExportFormat.values.indexOf(settings.format),
                                  onChanged: (i) => setModalState(
                                      () => settings.format = ExportFormat.values[i]),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              SizedBox(
                                width: 64,
                                child: Text(tr('色彩空间'),
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        color: WorkspaceTokens.secondaryText(dark))),
                              ),
                              Expanded(
                                child: PhosSegmentedControl(
                                  labels: ExportColorSpace.values
                                      .map((c) => c.label)
                                      .toList(),
                                  selectedIndex: ExportColorSpace.values
                                      .indexOf(settings.colorSpace),
                                  onChanged: (i) => setModalState(() =>
                                      settings.colorSpace =
                                          ExportColorSpace.values[i]),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Section 2: Size & Quality
                    sectionCard(
                      tr('尺寸与质量'),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Text(tr('长边'),
                                  style: TextStyle(
                                      fontSize: 11.5,
                                      color: WorkspaceTokens.primaryText(dark))),
                              const Spacer(),
                              Container(
                                width: 96,
                                height: 24,
                                padding: const EdgeInsets.symmetric(horizontal: 8),
                                decoration: BoxDecoration(
                                  color: WorkspaceTokens.wellFill(dark),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                      color: WorkspaceTokens.hairline(dark)),
                                ),
                                alignment: Alignment.centerRight,
                                child: TextField(
                                  controller: maxEdgeCtrl,
                                  textAlign: TextAlign.right,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontFamily: 'Consolas',
                                    color: WorkspaceTokens.primaryText(dark),
                                  ),
                                  decoration: const InputDecoration(
                                      isCollapsed: true, border: InputBorder.none),
                                  onChanged: (v) {
                                    settings.maxEdge =
                                        (int.tryParse(v.trim()) ?? 0).clamp(0, 16384);
                                  },
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text('px',
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: WorkspaceTokens.secondaryText(dark))),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            tr('0 保留原尺寸'),
                            style: TextStyle(
                                fontSize: 10.5,
                                color: WorkspaceTokens.secondaryText(dark)),
                          ),
                          const SizedBox(height: 6),
                          PhosSliderRow(
                            label: tr('质量'),
                            value: settings.quality,
                            min: 0.5,
                            max: 1.0,
                            defaultValue: 0.95,
                            decimals: 2,
                            onChanged: (v) => setModalState(() => settings.quality = v),
                          ),
                          PhosCheckbox(
                            value: settings.sharpenForOutput,
                            label: tr('输出锐化'),
                            onChanged: (v) =>
                                setModalState(() => settings.sharpenForOutput = v),
                          ),
                          PhosCheckbox(
                            value: settings.transparentBackground && supportsAlpha,
                            enabled: supportsAlpha,
                            label: tr('透明背景抠图'),
                            onChanged: (v) => setModalState(() {
                              settings.transparentBackground = v;
                              settings.foregroundCutout = v;
                            }),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Section 3: Metadata & HDR
                    sectionCard(
                      tr('元数据与 HDR'),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          PhosCheckbox(
                            value: settings.preserveMetadata,
                            label: tr('保留 EXIF / IPTC / 相机元数据'),
                            onChanged: (v) =>
                                setModalState(() => settings.preserveMetadata = v),
                          ),
                          PhosCheckbox(
                            value: settings.stripGPS,
                            label: tr('移除 GPS 位置隐私信息'),
                            onChanged: (v) =>
                                setModalState(() => settings.stripGPS = v),
                          ),
                          PhosCheckbox(
                            value: settings.exportHDR,
                            label: tr('导出 HDR (Gain-Map JPEG / 10-bit PQ)'),
                            onChanged: (v) =>
                                setModalState(() => settings.exportHDR = v),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Text(tr('版权署名'),
                                  style: TextStyle(
                                      fontSize: 11.5,
                                      color: WorkspaceTokens.secondaryText(dark))),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Container(
                                  height: 26,
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 10),
                                  decoration: BoxDecoration(
                                    color: WorkspaceTokens.wellFill(dark),
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(
                                        color: WorkspaceTokens.hairline(dark)),
                                  ),
                                  alignment: Alignment.centerLeft,
                                  child: TextField(
                                    controller: copyrightCtrl,
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        color: WorkspaceTokens.primaryText(dark)),
                                    decoration: InputDecoration(
                                      isCollapsed: true,
                                      border: InputBorder.none,
                                      hintText: '© 2026 Phos Studio',
                                      hintStyle: TextStyle(
                                        fontSize: 11.5,
                                        color: WorkspaceTokens.tertiaryText(dark),
                                      ),
                                    ),
                                    onChanged: (v) => settings.copyrightText = v,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        LiquidGlassButton(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 7),
                          onPressed: () => Navigator.of(ctx).pop(),
                          child: Text(tr('取消')),
                        ),
                        const Spacer(),
                        LiquidGlassButton(
                          prominent: true,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 18, vertical: 7),
                          onPressed: () async {
                            Navigator.of(ctx).pop();
                            await vm.exportCurrentPhoto();
                          },
                          child: Text(tr('导出…'),
                              style: const TextStyle(fontWeight: FontWeight.w600)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

/// 1:1 Floating Liquid Glass Native AI Workbench matching `zenodeng.com/images/ai-preview.webp`
void showNativeAiGlassSheet(BuildContext context, WorkspaceViewModel vm) {
  int tab = 0;
  final promptCtrl = TextEditingController(text: '自然通透，提亮暗部，温暖电影感');
  AiPlanResult? lastPlan;
  String? refPath = vm.referencePhotoPath;
  double colorMatchStrength = 0.85;
  String? matchNote;

  // Trigger initial live AI preview if photo is open
  if (vm.hasPhoto) {
    lastPlan = NativePhotoPlanner.suggest(promptCtrl.text, vm.params);
    vm.renderSecondaryPreview(lastPlan.edits);
  }

  showDialog<void>(
    context: context,
    barrierColor: Colors.black54,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setModalState) {
        final dark = Theme.of(ctx).brightness == Brightness.dark;
        return Center(
          child: Material(
            color: Colors.transparent,
            child: LiquidGlassSurface(
              width: 780,
              height: 590,
              borderRadius: 20,
              variant: LiquidGlassVariant.panel,
              padding: const EdgeInsets.all(22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Header matching `ai-preview.png`
                  Row(
                    children: [
                      const Icon(CupertinoIcons.sparkles,
                          size: 18, color: WorkspaceTokens.gold),
                      const SizedBox(width: 8),
                      Text(
                        tr('端侧原生 AI 工作台'),
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                          color: WorkspaceTokens.primaryText(dark),
                        ),
                      ),
                      const Spacer(),
                      SizedBox(
                        width: 310,
                        child: PhosSegmentedControl(
                          labels: [tr('原生智能修图'), tr('参考图对色'), tr('端侧模型中心')],
                          selectedIndex: tab,
                          onChanged: (i) => setModalState(() => tab = i),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    tr('完全离线运行，照片绝不离机：结合像素直方图、OKLab 色偏与端侧视觉引擎生成可微调参数与蒙版。'),
                    style: TextStyle(
                      fontSize: 11,
                      color: WorkspaceTokens.secondaryText(dark),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Expanded(
                    child: tab == 0
                        ? _buildAiEditTab(
                            dark, vm, promptCtrl, lastPlan, (next) {
                            setModalState(() => lastPlan = next);
                            vm.renderSecondaryPreview(next.edits);
                          })
                        : tab == 1
                            ? _buildColorMatchTab(
                                dark,
                                vm,
                                refPath,
                                colorMatchStrength,
                                matchNote,
                                (p) => setModalState(() => refPath = p),
                                (s) => setModalState(() => colorMatchStrength = s),
                                (n) => setModalState(() => matchNote = n),
                              )
                            : _buildModelHubTab(dark),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      if (tab == 0 && lastPlan != null)
                        Expanded(
                          child: Text(
                            lastPlan!.summary,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: WorkspaceTokens.primaryText(dark),
                            ),
                          ),
                        )
                      else
                        const Spacer(),
                      if (tab == 0) ...[
                        const SizedBox(width: 12),
                        LiquidGlassButton(
                          enabled: vm.hasPhoto,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 7),
                          onPressed: () {
                            final plan = NativePhotoPlanner.suggest(
                                promptCtrl.text, vm.params);
                            setModalState(() => lastPlan = plan);
                            vm.renderSecondaryPreview(plan.edits);
                          },
                          child: Text(tr('生成预览')),
                        ),
                        const SizedBox(width: 8),
                        LiquidGlassButton(
                          prominent: true,
                          enabled: vm.hasPhoto && lastPlan != null,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 14, vertical: 7),
                          onPressed: () {
                            if (lastPlan != null) {
                              vm.commitParams(lastPlan!.edits);
                            }
                            Navigator.of(ctx).pop();
                          },
                          child: Text(tr('应用参数'),
                              style: const TextStyle(fontWeight: FontWeight.w600)),
                        ),
                        const SizedBox(width: 8),
                      ],
                      LiquidGlassButton(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 7),
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: Text(tr('关闭')),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

Widget _buildAiEditTab(
  bool dark,
  WorkspaceViewModel vm,
  TextEditingController promptCtrl,
  AiPlanResult? lastPlan,
  ValueChanged<AiPlanResult> onPlan,
) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: WorkspaceTokens.wellFill(dark),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: WorkspaceTokens.hairline(dark)),
        ),
        child: TextField(
          controller: promptCtrl,
          style: TextStyle(fontSize: 13, color: WorkspaceTokens.primaryText(dark)),
          decoration: InputDecoration(
            isCollapsed: true,
            border: InputBorder.none,
            hintText: tr('描述你想要的影调、氛围或局部调整…'),
            hintStyle: TextStyle(color: WorkspaceTokens.tertiaryText(dark)),
          ),
          onSubmitted: (txt) => onPlan(NativePhotoPlanner.suggest(txt, vm.params)),
        ),
      ),
      const SizedBox(height: 10),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: NativePhotoPlanner.quickPrompts.map((chip) {
            return Padding(
              padding: const EdgeInsets.only(right: 6),
              child: LiquidGlassButton(
                radius: 14,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                onPressed: () {
                  promptCtrl.text = chip;
                  onPlan(NativePhotoPlanner.suggest(chip, vm.params));
                },
                child: Text(chip, style: const TextStyle(fontSize: 10.5)),
              ),
            );
          }).toList(),
        ),
      ),
      const SizedBox(height: 14),
      Expanded(
        child: ListenableBuilder(
          listenable: vm,
          builder: (context, _) {
            return Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(tr('当前效果'),
                          style: TextStyle(
                              fontSize: 11,
                              color: WorkspaceTokens.secondaryText(dark))),
                      const SizedBox(height: 6),
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            color: WorkspaceTokens.wellFill(dark),
                            alignment: Alignment.center,
                            child: vm.hasPhoto &&
                                    vm.mainTextureId >= 0 &&
                                    vm.renderedWidth > 0
                                ? AspectRatio(
                                    aspectRatio:
                                        vm.renderedWidth / vm.renderedHeight,
                                    child: Texture(textureId: vm.mainTextureId),
                                  )
                                : Text(tr('请先打开照片'),
                                    style: TextStyle(
                                        color: WorkspaceTokens.secondaryText(dark))),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(tr('原生 AI 预览'),
                          style: TextStyle(
                              fontSize: 11,
                              color: WorkspaceTokens.gold,
                              fontWeight: FontWeight.w500)),
                      const SizedBox(height: 6),
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: Container(
                            color: WorkspaceTokens.wellFill(dark),
                            alignment: Alignment.center,
                            child: vm.hasPhoto &&
                                    vm.secondaryTextureId >= 0 &&
                                    vm.secondaryWidth > 0
                                ? AspectRatio(
                                    aspectRatio:
                                        vm.secondaryWidth / vm.secondaryHeight,
                                    child:
                                        Texture(textureId: vm.secondaryTextureId),
                                  )
                                : Text(tr('点击「生成预览」查看 AI 实时渲染'),
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        color: WorkspaceTokens.secondaryText(dark))),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ],
  );
}

Widget _buildColorMatchTab(
  bool dark,
  WorkspaceViewModel vm,
  String? refPath,
  double strength,
  String? note,
  ValueChanged<String> onPickRef,
  ValueChanged<double> onStrength,
  ValueChanged<String?> onNote,
) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: WorkspaceTokens.cardFill(dark),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: WorkspaceTokens.hairline(dark)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr('参考图智能对色'),
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(
              tr('选择任意摄影作品作为色彩参考，在 OKLab 空间反解曝光、色温、影调曲线与三段颜色分级并写入可编辑滑杆。'),
              style: TextStyle(
                  fontSize: 11.5, color: WorkspaceTokens.secondaryText(dark)),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Text(
                    refPath != null ? p.basename(refPath) : tr('尚未选择参考图'),
                    style: TextStyle(
                        fontSize: 12, color: WorkspaceTokens.primaryText(dark)),
                  ),
                ),
                LiquidGlassButton(
                  onPressed: () async {
                    final files = await vm.bridge.pickFiles(
                      title: tr('选择参考图'),
                      multiple: false,
                      filters: const [
                        {'label': '图像文件', 'spec': '*.jpg;*.jpeg;*.png;*.tif;*.tiff;*.webp'},
                      ],
                    );
                    if (files.isNotEmpty) onPickRef(files.first);
                  },
                  child: Text(tr('选择参考图…')),
                ),
              ],
            ),
            const SizedBox(height: 10),
            PhosSliderRow(
              label: tr('对色强度'),
              value: strength * 100,
              min: 0,
              max: 100,
              defaultValue: 85,
              onChanged: (v) => onStrength(v / 100.0),
            ),
            const SizedBox(height: 10),
            LiquidGlassButton(
              prominent: true,
              enabled: vm.hasPhoto && refPath != null,
              onPressed: () async {
                final err = await vm.runColorMatchWithReference(refPath!,
                    strength: strength);
                onNote(err ?? tr('已完成参考图对色并应用到当前照片！'));
              },
              child: Text(tr('一键反解并应用对色'),
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            if (note != null) ...[
              const SizedBox(height: 8),
              Text(note,
                  style: const TextStyle(
                      fontSize: 11.5, color: WorkspaceTokens.gold)),
            ],
          ],
        ),
      ),
    ],
  );
}

Widget _buildModelHubTab(bool dark) {
  final adapter = AiAdapterStatusInfo.detect();
  final totalCount = OptionalOnnxModelInfo.allSlots.length + 1;
  return ListView.separated(
    itemCount: totalCount,
    separatorBuilder: (_, _) => const SizedBox(height: 8),
    itemBuilder: (_, i) {
      if (i == 0) {
        final ready = adapter.installed;
        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: WorkspaceTokens.cardFill(dark),
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: WorkspaceTokens.gold.withValues(alpha: ready ? 0.65 : 0.35),
            ),
          ),
          child: Row(
            children: [
              Icon(
                ready ? Icons.verified_rounded : CupertinoIcons.sparkles,
                size: 18,
                color: ready ? WorkspaceTokens.success(dark) : WorkspaceTokens.gold,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${adapter.displayName}  (${adapter.version})',
                        style: const TextStyle(
                            fontSize: 12.5, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 2),
                    Text(
                      ready
                          ? '${adapter.sourceLabel} · ${adapter.path}'
                          : 'FiveK + PPR10K 审美增强 Stage-2 SFT v2 + 4-bit QAT2（132 MB）；运行 update_ai_adapter.ps1 一键热更新',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11,
                          color: WorkspaceTokens.secondaryText(dark)),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: (ready ? WorkspaceTokens.success(dark) : WorkspaceTokens.gold)
                      .withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  ready ? tr('已热加载') : tr('可选升级'),
                  style: TextStyle(
                    fontSize: 10.5,
                    color: ready
                        ? WorkspaceTokens.success(dark)
                        : WorkspaceTokens.gold,
                  ),
                ),
              ),
            ],
          ),
        );
      }
      final m = OptionalOnnxModelInfo.allSlots[i - 1];
      final ready = m.installed;
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: WorkspaceTokens.cardFill(dark),
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: ready
                ? WorkspaceTokens.gold.withValues(alpha: 0.5)
                : WorkspaceTokens.hairline(dark),
          ),
        ),
        child: Row(
          children: [
            Icon(
              ready ? Icons.check_circle_rounded : CupertinoIcons.cube_box,
              size: 18,
              color: ready
                  ? WorkspaceTokens.success(dark)
                  : WorkspaceTokens.secondaryText(dark),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${m.name}  (${m.expectedMB} MB)',
                      style: const TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 2),
                  Text(m.description,
                      style: TextStyle(
                          fontSize: 11,
                          color: WorkspaceTokens.secondaryText(dark))),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: (ready ? WorkspaceTokens.success(dark) : WorkspaceTokens.gold)
                    .withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                ready ? tr('已就绪') : tr('内置回退'),
                style: TextStyle(
                  fontSize: 10.5,
                  color: ready
                      ? WorkspaceTokens.success(dark)
                      : WorkspaceTokens.gold,
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// Floating Liquid Glass Presets Browser matching `WorkspacePresetBrowser`.
void showPresetsGlassSheet(BuildContext context, WorkspaceViewModel vm) {
  int filterTab = 0; // 0=all, 1=builtin, 2=personal
  double amount = 1.0;
  String? selectedId;
  final searchCtrl = TextEditingController();
  final newNameCtrl = TextEditingController();

  showDialog<void>(
    context: context,
    barrierColor: Colors.black45,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setModalState) {
        final dark = Theme.of(ctx).brightness == Brightness.dark;
        final q = searchCtrl.text.trim().toLowerCase();
        final shown = vm.presets.where((pr) {
          if (filterTab == 1 && !pr.builtin) return false;
          if (filterTab == 2 && pr.builtin) return false;
          if (q.isNotEmpty && !pr.name.toLowerCase().contains(q)) return false;
          return true;
        }).toList();
        final selected = shown.where((p) => p.id == selectedId).firstOrNull;

        return Center(
          child: Material(
            color: Colors.transparent,
            child: LiquidGlassSurface(
              width: 440,
              borderRadius: 18,
              variant: LiquidGlassVariant.panel,
              padding: const EdgeInsets.all(18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text(tr('预设'),
                          style: const TextStyle(
                              fontSize: 15.5, fontWeight: FontWeight.w600)),
                      const Spacer(),
                      LiquidGlassButton(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                        onPressed: () async {
                          final added = await vm.importLrXmpPresets();
                          if (added > 0) setModalState(() {});
                        },
                        child: Text(tr('导入 LR .xmp…'),
                            style: const TextStyle(fontSize: 11)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  PhosSegmentedControl(
                    labels: [tr('全部'), tr('内置'), tr('我的预设')],
                    selectedIndex: filterTab,
                    onChanged: (i) => setModalState(() => filterTab = i),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    height: 28,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: WorkspaceTokens.wellFill(dark),
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(color: WorkspaceTokens.hairline(dark)),
                    ),
                    alignment: Alignment.centerLeft,
                    child: TextField(
                      controller: searchCtrl,
                      style: TextStyle(
                          fontSize: 11.5, color: WorkspaceTokens.primaryText(dark)),
                      decoration: InputDecoration(
                        isCollapsed: true,
                        border: InputBorder.none,
                        hintText: tr('搜索预设…'),
                        hintStyle: TextStyle(
                            fontSize: 11.5,
                            color: WorkspaceTokens.tertiaryText(dark)),
                      ),
                      onChanged: (_) => setModalState(() {}),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 200,
                    child: ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (_, i) {
                        final pr = shown[i];
                        final sel = pr.id == selectedId;
                        return MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () => setModalState(() => selectedId = pr.id),
                            onDoubleTap: () {
                              vm.commitParams(pr.params.scaled(amount));
                              Navigator.of(ctx).pop();
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 7),
                              margin: const EdgeInsets.only(bottom: 3),
                              decoration: BoxDecoration(
                                color: sel
                                    ? WorkspaceTokens.gold.withValues(alpha: 0.18)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(7),
                                border: sel
                                    ? Border.all(
                                        color:
                                            WorkspaceTokens.gold.withValues(alpha: 0.5))
                                    : null,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    pr.builtin
                                        ? CupertinoIcons.sparkles
                                        : CupertinoIcons.person_crop_square,
                                    size: 13,
                                    color: sel
                                        ? WorkspaceTokens.gold
                                        : WorkspaceTokens.secondaryText(dark),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                      child: Text(pr.name,
                                          style: const TextStyle(fontSize: 12))),
                                  if (sel)
                                    const Icon(Icons.check_rounded,
                                        size: 14, color: WorkspaceTokens.gold),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 6),
                  PhosSliderRow(
                    label: tr('预设强度'),
                    value: amount * 100,
                    min: 0,
                    max: 200,
                    defaultValue: 100,
                    unit: '%',
                    onChanged: (v) => setModalState(() => amount = v / 100.0),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Container(
                          height: 28,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                            color: WorkspaceTokens.wellFill(dark),
                            borderRadius: BorderRadius.circular(7),
                            border: Border.all(color: WorkspaceTokens.hairline(dark)),
                          ),
                          alignment: Alignment.centerLeft,
                          child: TextField(
                            controller: newNameCtrl,
                            style: TextStyle(
                                fontSize: 11.5,
                                color: WorkspaceTokens.primaryText(dark)),
                            decoration: InputDecoration(
                              isCollapsed: true,
                              border: InputBorder.none,
                              hintText: tr('保存当前调整为新预设…'),
                              hintStyle: TextStyle(
                                  fontSize: 11.5,
                                  color: WorkspaceTokens.tertiaryText(dark)),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      LiquidGlassButton(
                        enabled: vm.hasPhoto,
                        onPressed: () {
                          if (newNameCtrl.text.trim().isNotEmpty) {
                            vm.saveNewPreset(newNameCtrl.text);
                            newNameCtrl.clear();
                            setModalState(() {});
                          }
                        },
                        child: Text(tr('保存')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      LiquidGlassButton(
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: Text(tr('取消')),
                      ),
                      const SizedBox(width: 8),
                      LiquidGlassButton(
                        prominent: true,
                        enabled: selected != null && vm.hasPhoto,
                        onPressed: () {
                          if (selected != null) {
                            vm.commitParams(selected.params.scaled(amount));
                          }
                          Navigator.of(ctx).pop();
                        },
                        child: Text(tr('应用预设'),
                            style: const TextStyle(fontWeight: FontWeight.w600)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

/// Floating Liquid Glass Photo Information Sheet matching `WorkspacePhotoInformation`.
void showPhotoInfoGlassSheet(BuildContext context, WorkspaceViewModel vm) {
  final kwCtrl = TextEditingController();
  showDialog<void>(
    context: context,
    barrierColor: Colors.black45,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setModalState) {
        final dark = Theme.of(ctx).brightness == Brightness.dark;
        final item = vm.currentPhoto;
        final info = vm.currentImageInfo;

        Widget row(String k, String v) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                children: [
                  Text(k,
                      style: TextStyle(
                          fontSize: 11.5,
                          color: WorkspaceTokens.secondaryText(dark))),
                  const Spacer(),
                  Flexible(
                    child: Text(v,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 11.5,
                            fontFamily: 'Consolas',
                            color: WorkspaceTokens.primaryText(dark))),
                  ),
                ],
              ),
            );

        final shutter = info.shutterSeconds > 0
            ? (info.shutterSeconds < 1
                ? '1/${(1 / info.shutterSeconds).round()} s'
                : '${info.shutterSeconds.toStringAsFixed(2)} s')
            : '—';

        return Center(
          child: Material(
            color: Colors.transparent,
            child: LiquidGlassSurface(
              width: 350,
              borderRadius: 18,
              variant: LiquidGlassVariant.panel,
              padding: const EdgeInsets.all(18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text(tr('照片信息'),
                          style: const TextStyle(
                              fontSize: 15, fontWeight: FontWeight.w600)),
                      const Spacer(),
                      LiquidGlassButton(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        onPressed: () => Navigator.of(ctx).pop(),
                        child: Text(tr('完成'), style: const TextStyle(fontSize: 11)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    item?.displayName ?? tr('未选择照片'),
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(height: 8),
                  row(tr('原图尺寸'),
                      info.width > 0 ? '${info.width} × ${info.height}' : '—'),
                  row(tr('格式'), info.isRaw ? 'RAW (16-bit Linear)' : (item?.extension ?? '—')),
                  row(tr('相机'),
                      info.cameraModel.isNotEmpty ? info.cameraModel : '—'),
                  row(tr('镜头'), info.lensModel.isNotEmpty ? info.lensModel : '—'),
                  row('ISO', info.iso > 0 ? info.iso.round().toString() : '—'),
                  row(tr('光圈'),
                      info.aperture > 0 ? 'ƒ/${info.aperture.toStringAsFixed(1)}' : '—'),
                  row(tr('快门'), shutter),
                  row(
                      tr('焦距'),
                      info.focalLengthMm > 0
                          ? '${info.focalLengthMm.toStringAsFixed(0)} mm'
                          : '—'),
                  Divider(height: 16, color: WorkspaceTokens.hairline(dark)),
                  Text(tr('关键词'),
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: WorkspaceTokens.secondaryText(dark))),
                  const SizedBox(height: 6),
                  if (item != null && item.keywords.isNotEmpty)
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: item.keywords.map((kw) {
                        return Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: WorkspaceTokens.gold.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(kw, style: const TextStyle(fontSize: 10.5)),
                              const SizedBox(width: 4),
                              GestureDetector(
                                onTap: () {
                                  vm.removeKeyword(kw);
                                  setModalState(() {});
                                },
                                child: const Icon(Icons.close_rounded, size: 10),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        child: Container(
                          height: 26,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          decoration: BoxDecoration(
                            color: WorkspaceTokens.wellFill(dark),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: WorkspaceTokens.hairline(dark)),
                          ),
                          alignment: Alignment.centerLeft,
                          child: TextField(
                            controller: kwCtrl,
                            enabled: item != null,
                            style: TextStyle(
                                fontSize: 11,
                                color: WorkspaceTokens.primaryText(dark)),
                            decoration: InputDecoration(
                              isCollapsed: true,
                              border: InputBorder.none,
                              hintText: tr('添加关键词…'),
                              hintStyle: TextStyle(
                                  fontSize: 11,
                                  color: WorkspaceTokens.tertiaryText(dark)),
                            ),
                            onSubmitted: (v) {
                              vm.addKeyword(v);
                              kwCtrl.clear();
                              setModalState(() {});
                            },
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      LiquidGlassButton(
                        enabled: item != null,
                        padding:
                            const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        onPressed: () {
                          vm.addKeyword(kwCtrl.text);
                          kwCtrl.clear();
                          setModalState(() {});
                        },
                        child: Text(tr('添加'), style: const TextStyle(fontSize: 11)),
                      ),
                    ],
                  ),
                  if (item != null) ...[
                    const SizedBox(height: 12),
                    LiquidGlassButton(
                      onPressed: () => vm.bridge.revealInExplorer(item.filePath),
                      child: Center(child: Text(tr('在资源管理器中显示'))),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

/// Floating Liquid Glass Named Snapshots Sheet.
void showSnapshotsGlassSheet(BuildContext context, WorkspaceViewModel vm) {
  final ctrl = TextEditingController();
  showDialog<void>(
    context: context,
    barrierColor: Colors.black45,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setModalState) {
        final dark = Theme.of(ctx).brightness == Brightness.dark;
        final snaps = vm.currentPhoto?.snapshots ?? const <EditSnapshot>[];
        return Center(
          child: Material(
            color: Colors.transparent,
            child: LiquidGlassSurface(
              width: 360,
              borderRadius: 18,
              variant: LiquidGlassVariant.panel,
              padding: const EdgeInsets.all(18),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(tr('命名快照'),
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: Container(
                          height: 28,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                            color: WorkspaceTokens.wellFill(dark),
                            borderRadius: BorderRadius.circular(7),
                            border: Border.all(color: WorkspaceTokens.hairline(dark)),
                          ),
                          alignment: Alignment.centerLeft,
                          child: TextField(
                            controller: ctrl,
                            style: TextStyle(
                                fontSize: 11.5,
                                color: WorkspaceTokens.primaryText(dark)),
                            decoration: InputDecoration(
                              isCollapsed: true,
                              border: InputBorder.none,
                              hintText: tr('输入快照名称…'),
                              hintStyle: TextStyle(
                                  fontSize: 11.5,
                                  color: WorkspaceTokens.tertiaryText(dark)),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      LiquidGlassButton(
                        prominent: true,
                        onPressed: () {
                          vm.saveSnapshot(ctrl.text);
                          ctrl.clear();
                          setModalState(() {});
                        },
                        child: Text(tr('新建')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 180,
                    child: snaps.isEmpty
                        ? Center(
                            child: Text(tr('暂无快照'),
                                style: TextStyle(
                                    color: WorkspaceTokens.secondaryText(dark))),
                          )
                        : ListView.builder(
                            itemCount: snaps.length,
                            itemBuilder: (_, i) {
                              final s = snaps[i];
                              return ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                title: Text(s.name,
                                    style: const TextStyle(fontSize: 12)),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    LiquidGlassButton(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 8, vertical: 3),
                                      onPressed: () {
                                        vm.restoreSnapshot(s);
                                        Navigator.of(ctx).pop();
                                      },
                                      child: Text(tr('恢复'),
                                          style: const TextStyle(fontSize: 10.5)),
                                    ),
                                    const SizedBox(width: 4),
                                    IconButton(
                                      icon: const Icon(Icons.delete_outline_rounded,
                                          size: 15),
                                      onPressed: () {
                                        vm.deleteSnapshot(s.id);
                                        setModalState(() {});
                                      },
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: LiquidGlassButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: Text(tr('关闭')),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}
