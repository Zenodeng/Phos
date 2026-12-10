import 'dart:math' as math;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../../../../data/services/localization_service.dart';
import '../../../../domain/models/parameter_schema.dart';
import '../../../../data/services/phos_ffi.dart';
import '../../../core/liquid_glass.dart';
import '../../../core/macos_controls.dart';
import '../../../core/workspace_tokens.dart';
import '../view_models/workspace_view_model.dart';
import 'inspector_color_widgets.dart';
import 'inspector_detail_geo_mask.dart';

/// The photo histogram and adjustments for the Edit workspace.
class InspectorPanel extends StatelessWidget {
  final WorkspaceViewModel vm;
  final VoidCallback onOpenAiWorkbench;
  final VoidCallback onOpenPresets;
  final VoidCallback onOpenPhotoInfo;

  const InspectorPanel({
    super.key,
    required this.vm,
    required this.onOpenAiWorkbench,
    required this.onOpenPresets,
    required this.onOpenPhotoInfo,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: WorkspaceTokens.chrome(dark),
        border: Border.all(color: WorkspaceTokens.hairline(dark)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        children: [
          // 1. Live Glowing RGB Histogram Header
          _buildHistogramHeader(dark),
          // 2. Action Strip: ✦ AI 修图 | ↺ | ⊞ 预设 | ⓘ
          _buildActionStrip(context, dark),
          Divider(height: 1, thickness: 0.6, color: WorkspaceTokens.hairline(dark)),
          // 3. 5-Tab Sliding Liquid Glass Category Bar
          _buildCategoryTabBar(dark),
          Divider(height: 1, thickness: 0.6, color: WorkspaceTokens.hairline(dark)),
          // 4. Scrollable Parameter Sections for Active Category
          Expanded(
            child: Opacity(
              opacity: vm.hasPhoto ? 1.0 : 0.45,
              child: AbsorbPointer(
                absorbing: !vm.hasPhoto,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(bottom: 18),
                  child: _buildCategoryBody(context, dark),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHistogramHeader(bool dark) {
    final label = vm.showBefore
        ? tr('原图')
        : vm.cropMode
            ? tr('裁剪参考')
            : tr('调整后');
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 8),
      child: Column(
        children: [
          Row(
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                  color: WorkspaceTokens.secondaryText(dark),
                ),
              ),
              const Spacer(),
              if (vm.isRendering)
                const Padding(
                  padding: EdgeInsets.only(right: 6),
                  child: SizedBox(
                    width: 9,
                    height: 9,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.4,
                      color: WorkspaceTokens.gold,
                    ),
                  ),
                ),
              Text(
                'RGB',
                style: TextStyle(
                  fontSize: 10.5,
                  fontFamily: 'Consolas',
                  color: WorkspaceTokens.secondaryText(dark),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Container(
            height: 48,
            decoration: BoxDecoration(
              color: WorkspaceTokens.wellFill(dark),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: WorkspaceTokens.hairline(dark), width: 0.6),
            ),
            clipBehavior: Clip.antiAlias,
            child: CustomPaint(
              size: const Size(double.infinity, 48),
              painter: _RgbHistogramPainter(vm.histogram, dark: dark),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildActionStrip(BuildContext context, bool dark) {
    return SizedBox(
      height: 36,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            Flexible(
              child: LiquidGlassButton(
                enabled: vm.hasPhoto,
                tooltip: tr('打开端侧原生 AI 工作台'),
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                radius: 7,
                onPressed: onOpenAiWorkbench,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(CupertinoIcons.sparkles, size: 12.5),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        tr('AI 修图'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.2),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 4),
            LiquidGlassIconButton(
              icon: Icons.refresh_rounded,
              tooltip: tr('恢复所有默认参数'),
              enabled: vm.hasPhoto,
              size: 26,
              iconSize: 14,
              onPressed: () => _confirmResetAll(context),
            ),
            const SizedBox(width: 4),
            Flexible(
              child: LiquidGlassButton(
                tooltip: tr('浏览与管理预设'),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                radius: 7,
                onPressed: onOpenPresets,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(CupertinoIcons.square_grid_2x2, size: 12),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        tr('预设'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.2),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 4),
            LiquidGlassIconButton(
              icon: CupertinoIcons.info_circle,
              tooltip: tr('照片信息与 EXIF'),
              size: 26,
              iconSize: 14.5,
              onPressed: onOpenPhotoInfo,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCategoryTabBar(bool dark) {
    const tabs = [
      (InspectorCategory.light, CupertinoIcons.sun_max, '明暗'),
      (InspectorCategory.color, CupertinoIcons.slider_horizontal_3, '色彩'),
      (InspectorCategory.detail, CupertinoIcons.circle_lefthalf_fill, '细节'),
      (InspectorCategory.geometry, CupertinoIcons.crop, '变换'),
      (InspectorCategory.masks, CupertinoIcons.circle_grid_hex, '蒙版'),
    ];
    final activeIdx = tabs.indexWhere((t) => t.$1 == vm.activeCategory);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth / tabs.length;
          return SizedBox(
            height: 46,
            child: Stack(
              children: [
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 240),
                  curve: Curves.easeOutCubic,
                  left: activeIdx * w + 2,
                  top: 1,
                  width: w - 4,
                  height: 44,
                  child: Container(
                    decoration: BoxDecoration(
                      color: WorkspaceTokens.gold.withValues(alpha: dark ? 0.16 : 0.18),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: WorkspaceTokens.gold.withValues(alpha: 0.45),
                        width: 0.7,
                      ),
                    ),
                  ),
                ),
                Row(
                  children: tabs.map((t) {
                    final sel = t.$1 == vm.activeCategory;
                    final color = sel
                        ? WorkspaceTokens.primaryText(dark)
                        : WorkspaceTokens.secondaryText(dark);
                    return Expanded(
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => vm.setActiveCategory(t.$1),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(t.$2, size: 15, color: sel ? WorkspaceTokens.gold : color),
                              const SizedBox(height: 3),
                              Text(
                                tr(t.$3),
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: sel ? FontWeight.w600 : FontWeight.w400,
                                  color: color,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildCategoryBody(BuildContext context, bool dark) {
    return switch (vm.activeCategory) {
      InspectorCategory.light => _buildLightTab(dark),
      InspectorCategory.color => _buildColorTab(dark),
      InspectorCategory.detail => _buildDetailTab(dark),
      InspectorCategory.geometry => _buildGeometryTab(dark),
      InspectorCategory.masks => _buildMasksTab(context, dark),
    };
  }

  Widget _paramSlider(String id) {
    final desc = ParameterDescriptor.named(id);
    return PhosSliderRow(
      label: tr(desc.label),
      value: desc.get(vm.params),
      min: desc.min,
      max: desc.max,
      defaultValue: desc.defaultValue,
      unit: desc.unit,
      decimals: desc.decimals,
      response: desc.response,
      onChangeStart: vm.beginInteractiveEdit,
      onChanged: (v) => vm.updateParams((p) => desc.set(p, v)),
      onChangeEnd: vm.endInteractiveEdit,
    );
  }

  Widget _group(String title, Widget content, {Widget? trailing}) {
    return PhosGroupBox(
      title: tr(title),
      expanded: vm.expandedGroups[title] ?? true,
      modified: ParameterGroupSchema.isModified(title, vm.params),
      onToggle: () => vm.toggleGroupExpanded(title),
      onReset: () => vm.resetGroup(title),
      trailingAction: trailing,
      child: content,
    );
  }

  Widget _buildLightTab(bool dark) {
    return Column(
      children: [
        _group(
          '白平衡',
          Column(
            children: [
              _paramSlider('temperature'),
              _paramSlider('tint'),
            ],
          ),
          trailing: LiquidGlassIconButton(
            icon: CupertinoIcons.eyedropper,
            tooltip: tr('白平衡灰点取样'),
            selected: vm.whiteBalancePicker,
            size: 24,
            iconSize: 13,
            onPressed: () {
              vm.showBefore = false;
              vm.whiteBalancePicker = !vm.whiteBalancePicker;
              vm.refresh();
            },
          ),
        ),
        _group(
          '基本',
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _paramSlider('exposure'),
              _paramSlider('contrast'),
              _paramSlider('contrastPivot'),
              _paramSlider('highlightRolloff'),
              _paramSlider('highlights'),
              _paramSlider('shadows'),
              _paramSlider('whites'),
              _paramSlider('blacks'),
            ],
          ),
          trailing: LiquidGlassButton(
            tooltip: tr('智能自动影调'),
            radius: 6,
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
            onPressed: vm.runAutoTone,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(CupertinoIcons.sparkles,
                    size: 10.5, color: WorkspaceTokens.gold),
                const SizedBox(width: 3),
                Text(tr('自动'), style: const TextStyle(fontSize: 10.2)),
              ],
            ),
          ),
        ),
        _group(
          '质感与饱和度',
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _paramSlider('texture'),
              _paramSlider('clarity'),
              _paramSlider('dehaze'),
              _paramSlider('vibrance'),
              _paramSlider('saturation'),
              const SizedBox(height: 4),
              PhosCheckbox(
                value: vm.params.hdrMode,
                label: tr('HDR（压高光、拉暗部）'),
                onChanged: (v) => vm.updateParams((p) => p.hdrMode = v, commit: true),
              ),
              if (vm.params.hdrMode) _paramSlider('hdrLimit'),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildColorTab(bool dark) {
    return Column(
      children: [
        _group('胶片 CLUT', FilmClutWidget(vm: vm)),
        _group('曲线', ToneCurveWidget(vm: vm)),
        _group('颜色分级', ColorGradeWidget(vm: vm)),
        _group('HSL · 混色', HslAndPointColorWidget(vm: vm)),
        _group(
          '黑白',
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PhosCheckbox(
                value: vm.params.mono,
                label: tr('转为黑白'),
                onChanged: (v) => vm.updateParams((p) => p.mono = v, commit: true),
              ),
              if (vm.params.mono) ...[
                _paramSlider('monoRed'),
                _paramSlider('monoGreen'),
                _paramSlider('monoBlue'),
              ],
            ],
          ),
        ),
        _group('校准', CalibrationAndProfileWidget(vm: vm)),
      ],
    );
  }

  Widget _buildDetailTab(bool dark) {
    return Column(
      children: [
        _group(
          '细节',
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _paramSlider('sharpen'),
              _paramSlider('sharpenRadius'),
              _paramSlider('sharpenDetail'),
              _paramSlider('sharpenMask'),
              _paramSlider('denoise'),
              _paramSlider('denoiseColor'),
              _paramSlider('aiDenoise'),
              if (vm.params.aiDenoise > 0) _paramSlider('aiDenoiseDetail'),
              PhosCheckbox(
                value: vm.params.superResolution,
                label: tr('导出端 2× 超分辨率'),
                onChanged: (v) =>
                    vm.updateParams((p) => p.superResolution = v, commit: true),
              ),
              _paramSlider('grain'),
              if (vm.params.grain > 0) ...[
                _paramSlider('grainSize'),
                _paramSlider('grainRoughness'),
              ],
            ],
          ),
        ),
        _group(
          '效果',
          Column(
            children: [
              _paramSlider('vignette'),
              _paramSlider('vignetteStart'),
              _paramSlider('halation'),
              if (vm.params.halation > 0) ...[
                _paramSlider('halationThreshold'),
                _paramSlider('halationRadius'),
              ],
            ],
          ),
        ),
        _group('焦外散景', BokehInspectorWidget(vm: vm)),
        _group('镜头校正', LensCorrectionWidget(vm: vm)),
      ],
    );
  }

  Widget _buildGeometryTab(bool dark) {
    return Column(
      children: [
        _group('变换与裁剪', TransformAndCropWidget(vm: vm)),
      ],
    );
  }

  Widget _buildMasksTab(BuildContext context, bool dark) {
    return Column(
      children: [
        _group('局部调整（蒙版）', LocalMaskPane(vm: vm)),
      ],
    );
  }

  void _confirmResetAll(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    showDialog<void>(
      context: context,
      barrierColor: Colors.black54,
      builder: (ctx) => Center(
        child: Material(
          color: Colors.transparent,
          child: LiquidGlassSurface(
            width: 340,
            borderRadius: 18,
            variant: LiquidGlassVariant.panel,
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('恢复所有默认参数？'),
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: WorkspaceTokens.primaryText(dark),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  tr('此操作可撤销，原始照片不会改变。'),
                  style: TextStyle(
                    fontSize: 12,
                    color: WorkspaceTokens.secondaryText(dark),
                  ),
                ),
                const SizedBox(height: 18),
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
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        vm.resetAllParams();
                      },
                      child: Text(tr('恢复默认')),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RgbHistogramPainter extends CustomPainter {
  final HistogramData data;
  final bool dark;

  _RgbHistogramPainter(this.data, {required this.dark});

  @override
  void paint(Canvas canvas, Size size) {
    int peak = 1;
    for (int i = 2; i < 254; i++) {
      peak = math.max(peak, data.r[i]);
      peak = math.max(peak, data.g[i]);
      peak = math.max(peak, data.b[i]);
    }

    // Subtle quarter grid lines
    final gridPaint = Paint()
      ..color = (dark ? Colors.white : Colors.black).withValues(alpha: 0.06)
      ..strokeWidth = 0.5;
    for (int q = 1; q <= 3; q++) {
      final x = size.width * q / 4;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }

    void drawChannel(List<int> bins, Color fill, Color stroke) {
      final path = Path()..moveTo(0, size.height);
      final line = Path();
      for (int i = 0; i < 256; i++) {
        final x = (i / 255.0) * size.width;
        final h = (bins[i] / peak).clamp(0.0, 1.0) * (size.height - 3);
        final y = size.height - h;
        path.lineTo(x, y);
        if (i == 0) {
          line.moveTo(x, y);
        } else {
          line.lineTo(x, y);
        }
      }
      path.lineTo(size.width, size.height);
      path.close();
      canvas.drawPath(
        path,
        Paint()
          ..color = fill
          ..blendMode = dark ? BlendMode.screen : BlendMode.srcOver,
      );
      canvas.drawPath(
        line,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.85
          ..color = stroke,
      );
    }

    drawChannel(
        data.r, const Color(0x66FF4D4D), const Color(0xCCFF6B6B));
    drawChannel(
        data.g, const Color(0x6645DC6F), const Color(0xCC69EB8C));
    drawChannel(
        data.b, const Color(0x664A88FF), const Color(0xCC74A8FF));
  }

  @override
  bool shouldRepaint(covariant _RgbHistogramPainter old) =>
      old.data != data || old.dark != dark;
}
