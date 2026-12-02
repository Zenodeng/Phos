import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../../../../data/services/localization_service.dart';
import '../../../../domain/models/edit_params.dart';
import '../../../core/liquid_glass.dart';
import '../../../core/macos_controls.dart';
import '../../../core/workspace_tokens.dart';
import '../view_models/workspace_view_model.dart';

/// Optical Bokeh & Depth Map inspector controls.
class BokehInspectorWidget extends StatelessWidget {
  final WorkspaceViewModel vm;
  const BokehInspectorWidget({super.key, required this.vm});

  @override
  Widget build(BuildContext context) {
    final p = vm.params;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PhosSliderRow(
          label: tr('强度'),
          value: p.bokehAmount,
          min: 0,
          max: 100,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((ep) => ep.bokehAmount = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
        if (p.bokehAmount > 0) ...[
          Row(
            children: [
              Expanded(
                child: LiquidGlassButton(
                  selected: vm.bokehFocusPicker,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                  onPressed: () {
                    vm.bokehFocusPicker = !vm.bokehFocusPicker;
                    vm.refresh();
                  },
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(CupertinoIcons.scope, size: 12),
                      const SizedBox(width: 4),
                      Text(tr('点选对焦点'), style: const TextStyle(fontSize: 10.8)),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              LiquidGlassButton(
                selected: vm.showDepthOverlay,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                onPressed: () {
                  vm.showDepthOverlay = !vm.showDepthOverlay;
                  vm.requestRender(interactive: false);
                  vm.refresh();
                },
                child: Text(tr('深度图'), style: const TextStyle(fontSize: 10.8)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          PhosSliderRow(
            label: tr('对焦深度'),
            value: p.bokehFocusDepth,
            min: 0,
            max: 1,
            defaultValue: 0.12,
            decimals: 2,
            onChangeStart: vm.beginInteractiveEdit,
            onChanged: (v) => vm.updateParams((ep) => ep.bokehFocusDepth = v),
            onChangeEnd: vm.endInteractiveEdit,
          ),
          PhosSliderRow(
            label: tr('景深范围'),
            value: p.bokehFocusRange,
            min: 0.02,
            max: 0.6,
            defaultValue: 0.20,
            decimals: 2,
            onChangeStart: vm.beginInteractiveEdit,
            onChanged: (v) => vm.updateParams((ep) => ep.bokehFocusRange = v),
            onChangeEnd: vm.endInteractiveEdit,
          ),
          PhosSliderRow(
            label: tr('散景光斑'),
            value: p.bokehHighlightBoost,
            min: 0,
            max: 100,
            defaultValue: 35,
            onChangeStart: vm.beginInteractiveEdit,
            onChanged: (v) => vm.updateParams((ep) => ep.bokehHighlightBoost = v),
            onChangeEnd: vm.endInteractiveEdit,
          ),
          PhosSliderRow(
            label: tr('猫眼口径蚀'),
            value: p.bokehCatEye,
            min: 0,
            max: 100,
            defaultValue: 20,
            onChangeStart: vm.beginInteractiveEdit,
            onChanged: (v) => vm.updateParams((ep) => ep.bokehCatEye = v),
            onChangeEnd: vm.endInteractiveEdit,
          ),
        ],
      ],
    );
  }
}

/// 82-Profile Lensfun Lens Correction Pane.
class LensCorrectionWidget extends StatelessWidget {
  final WorkspaceViewModel vm;
  const LensCorrectionWidget({super.key, required this.vm});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final lc = vm.params.lensCorrection;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: PopupMenuButton<String>(
                color: dark ? const Color(0xF21C1C20) : const Color(0xF5FFFFFF),
                onSelected: (pid) {
                  if (pid.isEmpty) {
                    vm.updateParams((ep) => ep.lensCorrection = null, commit: true);
                    return;
                  }
                  final resolved = vm.engine.resolveLens(
                    pid,
                    vm.currentImageInfo.focalLengthMm > 0
                        ? vm.currentImageInfo.focalLengthMm
                        : 35.0,
                    vm.currentImageInfo.aperture > 0
                        ? vm.currentImageInfo.aperture
                        : 2.8,
                    5.0,
                    1.0,
                  );
                  if (resolved != null) {
                    vm.updateParams(
                      (ep) => ep.lensCorrection = LensCorrection.fromJson(resolved),
                      commit: true,
                    );
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(value: '', child: Text(tr('不启用镜头档案'))),
                  for (final lp in vm.lensProfiles.take(60))
                    PopupMenuItem(
                      value: lp['id']?.toString() ?? '',
                      child: Text(
                        lp['name']?.toString() ?? lp['id']?.toString() ?? '',
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: WorkspaceTokens.readoutFill(dark),
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(color: WorkspaceTokens.hairline(dark)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          lc?.name.isNotEmpty == true
                              ? lc!.name
                              : '${tr("选择镜头档案")} (${vm.lensProfiles.length})',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11),
                        ),
                      ),
                      const Icon(Icons.unfold_more_rounded, size: 13),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 6),
            LiquidGlassIconButton(
              icon: CupertinoIcons.add,
              tooltip: tr('导入外部 Lensfun XML'),
              size: 26,
              iconSize: 13,
              onPressed: vm.importLensXmlFile,
            ),
          ],
        ),
        if (lc != null) ...[
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: PhosCheckbox(
                  value: lc.correctDistortion,
                  label: tr('畸变校正'),
                  onChanged: (v) =>
                      vm.updateParams((_) => lc.correctDistortion = v, commit: true),
                ),
              ),
              Expanded(
                child: PhosCheckbox(
                  value: lc.correctTCA,
                  label: tr('色散 TCA'),
                  onChanged: (v) =>
                      vm.updateParams((_) => lc.correctTCA = v, commit: true),
                ),
              ),
            ],
          ),
          Row(
            children: [
              Expanded(
                child: PhosCheckbox(
                  value: lc.correctVignetting,
                  label: tr('暗角补偿'),
                  onChanged: (v) =>
                      vm.updateParams((_) => lc.correctVignetting = v, commit: true),
                ),
              ),
              LiquidGlassButton(
                selected: vm.lensCompare,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                onPressed: () {
                  vm.lensCompare = !vm.lensCompare;
                  vm.requestRender(interactive: false);
                  vm.refresh();
                },
                child: Text(tr('前后对比'), style: const TextStyle(fontSize: 10.5)),
              ),
            ],
          ),
        ],
        PhosSliderRow(
          label: tr('色差'),
          value: vm.params.caAmount,
          min: -100,
          max: 100,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((ep) => ep.caAmount = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
        PhosSliderRow(
          label: tr('紫边'),
          value: vm.params.purpleFringe,
          min: 0,
          max: 100,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((ep) => ep.purpleFringe = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
      ],
    );
  }
}

/// Transform, Crop, Aspect Ratio Grid, Precision Level Ruler & Guided Upright.
class TransformAndCropWidget extends StatelessWidget {
  final WorkspaceViewModel vm;
  const TransformAndCropWidget({super.key, required this.vm});

  static const _aspectPresets = [
    ('自由', 0.0),
    ('原图', -1.0),
    ('1:1', 1.0),
    ('4:3', 4 / 3),
    ('3:2', 3 / 2),
    ('16:9', 16 / 9),
    ('4:5', 4 / 5),
    ('5:7', 5 / 7),
  ];

  void _applyAspect(double ratio) {
    if (ratio == 0.0) return;
    final imgW = (vm.currentImageInfo.width > 0 ? vm.currentImageInfo.width : 1600).toDouble();
    final imgH = (vm.currentImageInfo.height > 0 ? vm.currentImageInfo.height : 1067).toDouble();
    final targetRatio = ratio < 0 ? (imgW / imgH) : ratio;
    final curRatio = imgW / imgH;
    double nw = 1.0;
    double nh = 1.0;
    if (targetRatio > curRatio) {
      nh = (curRatio / targetRatio).clamp(0.15, 1.0);
    } else {
      nw = (targetRatio / curRatio).clamp(0.15, 1.0);
    }
    vm.cropMode = true;
    vm.updateParams((p) {
      p.cropW = nw;
      p.cropH = nh;
      p.cropX = (1.0 - nw) * 0.5;
      p.cropY = (1.0 - nh) * 0.5;
    }, commit: true);
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final p = vm.params;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 1. Crop & 90° Rotate / Flip
        Row(
          children: [
            Expanded(
              child: LiquidGlassButton(
                prominent: vm.cropMode,
                radius: 7,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                onPressed: () {
                  vm.cropMode = !vm.cropMode;
                  vm.requestRender(interactive: false);
                  vm.refresh();
                },
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(CupertinoIcons.crop, size: 13),
                    const SizedBox(width: 5),
                    Text(vm.cropMode ? tr('完成裁剪') : tr('裁剪画面'),
                        style: const TextStyle(fontSize: 11.2)),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 4),
            LiquidGlassIconButton(
              icon: Icons.rotate_left_rounded,
              tooltip: tr('逆时针 90°'),
              size: 26,
              iconSize: 14,
              onPressed: () => vm.updateParams(
                (ep) => ep.rotation = (ep.rotation + 270) % 360,
                commit: true,
              ),
            ),
            LiquidGlassIconButton(
              icon: Icons.rotate_right_rounded,
              tooltip: tr('顺时针 90°'),
              size: 26,
              iconSize: 14,
              onPressed: () => vm.updateParams(
                (ep) => ep.rotation = (ep.rotation + 90) % 360,
                commit: true,
              ),
            ),
            LiquidGlassIconButton(
              icon: Icons.flip_rounded,
              tooltip: tr('水平翻转'),
              selected: p.flipped,
              size: 26,
              iconSize: 14,
              onPressed: () =>
                  vm.updateParams((ep) => ep.flipped = !ep.flipped, commit: true),
            ),
          ],
        ),
        const SizedBox(height: 10),
        // 2. Aspect Ratio Preset Grid
        Wrap(
          spacing: 5,
          runSpacing: 5,
          children: _aspectPresets.map((ap) {
            return LiquidGlassButton(
              radius: 6,
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              onPressed: () => _applyAspect(ap.$2),
              child: Text(ap.$1, style: const TextStyle(fontSize: 10.5)),
            );
          }).toList(),
        ),
        const SizedBox(height: 10),
        // 3. Precision Level Ruler + Auto-Straighten
        Row(
          children: [
            Text(
              '${tr("水平校正")}  ${p.straighten.toStringAsFixed(1)}°',
              style: TextStyle(
                fontSize: 11,
                fontFamily: 'Consolas',
                color: p.straighten.abs() > 0.01
                    ? WorkspaceTokens.gold
                    : WorkspaceTokens.secondaryText(dark),
              ),
            ),
            const Spacer(),
            LiquidGlassButton(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              onPressed: vm.runAutoStraighten,
              child: Text(tr('自动水平'), style: const TextStyle(fontSize: 10.5)),
            ),
          ],
        ),
        const SizedBox(height: 6),
        _LevelRulerControl(
          angle: p.straighten,
          dark: dark,
          onStart: vm.beginInteractiveEdit,
          onChanged: (a) => vm.updateParams((ep) => ep.straighten = a),
          onEnd: vm.endInteractiveEdit,
        ),
        const SizedBox(height: 10),
        // 4. Guided Upright & Perspective
        Row(
          children: [
            Expanded(
              child: LiquidGlassButton(
                prominent: vm.guidedUprightActive,
                radius: 7,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                onPressed: () {
                  vm.guidedUprightActive = !vm.guidedUprightActive;
                  vm.refresh();
                },
                child: Text(
                  vm.guidedUprightActive
                      ? tr('完成参考线 (${p.uprightGuides.length}/4)')
                      : tr('参考线透视校正'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 11),
                ),
              ),
            ),
            if (p.uprightGuides.isNotEmpty) ...[
              const SizedBox(width: 6),
              LiquidGlassButton(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                onPressed: () =>
                    vm.updateParams((ep) => ep.uprightGuides.clear(), commit: true),
                child: Text(tr('清除'), style: const TextStyle(fontSize: 10.5)),
              ),
            ],
          ],
        ),
        const SizedBox(height: 4),
        PhosSliderRow(
          label: tr('垂直透视'),
          value: p.perspectiveV,
          min: -100,
          max: 100,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((ep) => ep.perspectiveV = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
        PhosSliderRow(
          label: tr('水平透视'),
          value: p.perspectiveH,
          min: -100,
          max: 100,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((ep) => ep.perspectiveH = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
      ],
    );
  }
}

class _LevelRulerControl extends StatelessWidget {
  final double angle;
  final bool dark;
  final VoidCallback onStart;
  final ValueChanged<double> onChanged;
  final VoidCallback onEnd;

  const _LevelRulerControl({
    required this.angle,
    required this.dark,
    required this.onStart,
    required this.onChanged,
    required this.onEnd,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onDoubleTap: () {
        onStart();
        onChanged(0.0);
        onEnd();
      },
      onHorizontalDragStart: (_) => onStart(),
      onHorizontalDragUpdate: (d) {
        final next = (angle - d.delta.dx * 0.14).clamp(-45.0, 45.0);
        onChanged(next);
      },
      onHorizontalDragEnd: (_) => onEnd(),
      child: Container(
        height: 30,
        decoration: BoxDecoration(
          color: WorkspaceTokens.wellFill(dark),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: WorkspaceTokens.hairline(dark), width: 0.6),
        ),
        clipBehavior: Clip.antiAlias,
        child: CustomPaint(
          size: const Size(double.infinity, 30),
          painter: _RulerPainter(angle: angle, dark: dark),
        ),
      ),
    );
  }
}

class _RulerPainter extends CustomPainter {
  final double angle;
  final bool dark;
  _RulerPainter({required this.angle, required this.dark});

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width * 0.5;
    const pxPerDeg = 5.5;
    final minorPaint = Paint()
      ..color = (dark ? Colors.white : Colors.black).withValues(alpha: 0.25)
      ..strokeWidth = 0.8;
    final majorPaint = Paint()
      ..color = (dark ? Colors.white : Colors.black).withValues(alpha: 0.55)
      ..strokeWidth = 1.1;

    for (int deg = -45; deg <= 45; deg++) {
      final x = cx + (deg - angle) * pxPerDeg;
      if (x < 0 || x > size.width) continue;
      final isMajor = deg % 5 == 0;
      final h = isMajor ? 12.0 : 6.0;
      canvas.drawLine(
        Offset(x, size.height - 4 - h),
        Offset(x, size.height - 4),
        isMajor ? majorPaint : minorPaint,
      );
    }

    // Center champagne-gold indicator needle
    canvas.drawLine(
      Offset(cx, 3),
      Offset(cx, size.height - 3),
      Paint()
        ..color = WorkspaceTokens.goldBright
        ..strokeWidth = 1.8,
    );
  }

  @override
  bool shouldRepaint(covariant _RulerPainter old) =>
      old.angle != angle || old.dark != dark;
}

/// Complete Composite Boolean Local Mask Pane — 1:1 recreation of `mask-linear.png`!
class LocalMaskPane extends StatelessWidget {
  final WorkspaceViewModel vm;
  const LocalMaskPane({super.key, required this.vm});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final masks = vm.params.masks;
    final sel = vm.selectedMask;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Top row: "+ 新建蒙版 ⌄" menu + layer icon
        Row(
          children: [
            PopupMenuButton<MaskKind>(
              color: dark ? const Color(0xF41C1C20) : const Color(0xF6FFFFFF),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: WorkspaceTokens.hairline(dark)),
              ),
              onSelected: vm.addMask,
              itemBuilder: (_) => _buildMaskKindMenuItems(),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.add_rounded, size: 15, color: WorkspaceTokens.gold),
                    const SizedBox(width: 4),
                    Text(
                      tr('新建蒙版'),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: WorkspaceTokens.gold,
                      ),
                    ),
                    const SizedBox(width: 2),
                    const Icon(Icons.keyboard_arrow_down_rounded,
                        size: 14, color: WorkspaceTokens.gold),
                  ],
                ),
              ),
            ),
            const Spacer(),
            Icon(CupertinoIcons.layers,
                size: 14, color: WorkspaceTokens.secondaryText(dark)),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          tr('从「新建蒙版」选择线性渐变、画笔或 AI 区域；仅在蒙版菜单中显示选区叠加与控制点。'),
          style: TextStyle(
            fontSize: 10,
            height: 1.4,
            color: WorkspaceTokens.secondaryText(dark),
          ),
        ),
        const SizedBox(height: 8),

        // Mask list selector pills (if multiple masks exist)
        if (masks.length > 1) ...[
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: masks.map((m) {
              final active = m.id == vm.selectedMaskId;
              return LiquidGlassButton(
                selected: active,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                onPressed: () {
                  vm.selectedMaskId = m.id;
                  vm.requestRender(interactive: false);
                  vm.refresh();
                },
                child: Text(m.name, style: const TextStyle(fontSize: 10.5)),
              );
            }).toList(),
          ),
          const SizedBox(height: 8),
        ],

        // Active mask detail card matching `mask-linear.png`
        if (sel != null) _buildMaskCard(context, sel, dark),
      ],
    );
  }

  List<PopupMenuEntry<MaskKind>> _buildMaskKindMenuItems() => const [
        PopupMenuItem(value: MaskKind.linear, child: Text('↗ 线性渐变')),
        PopupMenuItem(value: MaskKind.radial, child: Text('◎ 径向渐变')),
        PopupMenuItem(value: MaskKind.brush, child: Text('✎ 画笔 / 自动边缘')),
        PopupMenuItem(value: MaskKind.colorRange, child: Text('◉ 颜色范围')),
        PopupMenuItem(value: MaskKind.luminanceRange, child: Text('◐ 亮度范围')),
        PopupMenuDivider(),
        PopupMenuItem(value: MaskKind.subject, child: Text('✦ AI 选择主体')),
        PopupMenuItem(value: MaskKind.person, child: Text('✦ AI 选择人物')),
        PopupMenuItem(value: MaskKind.sky, child: Text('✦ AI 选择天空')),
        PopupMenuItem(value: MaskKind.background, child: Text('✦ AI 选择背景')),
        PopupMenuItem(value: MaskKind.foreground, child: Text('✦ AI 抠出前景（导出可透明）')),
        PopupMenuDivider(),
        PopupMenuItem(value: MaskKind.faceSkin, child: Text('人像 · 面部皮肤')),
        PopupMenuItem(value: MaskKind.bodySkin, child: Text('人像 · 身体皮肤')),
        PopupMenuItem(value: MaskKind.eyes, child: Text('人像 · 眼睛')),
        PopupMenuItem(value: MaskKind.eyebrows, child: Text('人像 · 眉毛')),
        PopupMenuItem(value: MaskKind.lips, child: Text('人像 · 嘴唇')),
        PopupMenuItem(value: MaskKind.teeth, child: Text('人像 · 牙齿')),
        PopupMenuItem(value: MaskKind.hair, child: Text('人像 · 头发')),
        PopupMenuItem(value: MaskKind.clothes, child: Text('人像 · 服装')),
      ];

  Widget _buildMaskCard(BuildContext context, PhotoMask mask, bool dark) {
    final adj = mask.adjust;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: WorkspaceTokens.cardFill(dark),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: WorkspaceTokens.gold.withValues(alpha: 0.48),
          width: 0.85,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Card header: dot + icon + name | enable | invert | duplicate | delete
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: const BoxDecoration(
                  color: WorkspaceTokens.gold,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  mask.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: WorkspaceTokens.primaryText(dark),
                  ),
                ),
              ),
              LiquidGlassIconButton(
                icon: mask.enabled
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                tooltip: tr('启用或禁用该蒙版'),
                selected: mask.enabled,
                size: 22,
                iconSize: 13.5,
                onPressed: () =>
                    vm.updateParams((_) => mask.enabled = !mask.enabled, commit: true),
              ),
              LiquidGlassIconButton(
                icon: CupertinoIcons.circle_lefthalf_fill,
                tooltip: tr('反转蒙版'),
                selected: mask.inverted,
                size: 22,
                iconSize: 13,
                onPressed: () => vm.updateParams(
                    (_) => mask.inverted = !mask.inverted,
                    commit: true),
              ),
              LiquidGlassIconButton(
                icon: Icons.close_rounded,
                tooltip: tr('删除蒙版'),
                size: 22,
                iconSize: 13.5,
                onPressed: () => vm.removeMask(mask.id),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // Secondary actions: 重命名 / 复位调整
          Row(
            children: [
              GestureDetector(
                onTap: () => _renameMaskDialog(context, mask, dark),
                child: Text(
                  tr('重命名…'),
                  style: TextStyle(
                    fontSize: 10.8,
                    color: WorkspaceTokens.secondaryText(dark),
                  ),
                ),
              ),
              const Spacer(),
              GestureDetector(
                onTap: () => vm.updateParams((_) => mask.adjust = LocalAdjust(), commit: true),
                child: Text(
                  tr('复位调整'),
                  style: TextStyle(
                    fontSize: 10.8,
                    color: WorkspaceTokens.secondaryText(dark),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // Show Overlay checkbox + Position / Paint / Erase tool selector
          Row(
            children: [
              PhosCheckbox(
                value: vm.showMaskOverlay,
                label: tr('显示选区'),
                onChanged: (v) {
                  vm.showMaskOverlay = v;
                  vm.requestRender(interactive: false);
                  vm.refresh();
                },
              ),
              const Spacer(),
              LiquidGlassIconButton(
                icon: CupertinoIcons.move,
                tooltip: tr('定位渐变/选区'),
                selected: vm.maskTool == MaskTool.position,
                size: 24,
                iconSize: 13,
                onPressed: () {
                  vm.maskTool = MaskTool.position;
                  vm.refresh();
                },
              ),
              LiquidGlassIconButton(
                icon: CupertinoIcons.paintbrush,
                tooltip: tr('画笔添加选区'),
                selected: vm.maskTool == MaskTool.paint,
                size: 24,
                iconSize: 13,
                onPressed: () {
                  vm.maskTool = MaskTool.paint;
                  vm.refresh();
                },
              ),
              LiquidGlassIconButton(
                icon: Icons.cleaning_services_outlined,
                tooltip: tr('橡皮擦除选区'),
                selected: vm.maskTool == MaskTool.erase,
                size: 24,
                iconSize: 13,
                onPressed: () {
                  vm.maskTool = MaskTool.erase;
                  vm.refresh();
                },
              ),
            ],
          ),
          PhosCheckbox(
            value: mask.refineEdges,
            label: tr('引导滤波边缘优化'),
            onChanged: (v) =>
                vm.updateParams((_) => mask.refineEdges = v, commit: true),
          ),

          // Boolean Sub-Masks Row: 布尔子蒙版 [+ ⌄ | - ⌄ | ∩ ⌄]
          const SizedBox(height: 4),
          Row(
            children: [
              Text(
                tr('布尔子蒙版'),
                style: TextStyle(
                  fontSize: 10.8,
                  color: WorkspaceTokens.secondaryText(dark),
                ),
              ),
              const Spacer(),
              _boolOpMenu(mask, MaskBoolOp.add, Icons.add_box_outlined, dark),
              _boolOpMenu(mask, MaskBoolOp.subtract, Icons.indeterminate_check_box_outlined, dark),
              _boolOpMenu(mask, MaskBoolOp.intersect, Icons.layers_outlined, dark),
            ],
          ),
          if (mask.components.isNotEmpty) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: mask.components.map((c) {
                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: WorkspaceTokens.readoutFill(dark),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('${c.op.label}·${c.kind.label}',
                          style: const TextStyle(fontSize: 10)),
                      const SizedBox(width: 4),
                      GestureDetector(
                        onTap: () => vm.updateParams(
                          (_) => mask.components.removeWhere((e) => e.id == c.id),
                          commit: true,
                        ),
                        child: const Icon(Icons.close_rounded, size: 11),
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
          ],

          // Brush controls when painting/erasing
          if (vm.maskTool != MaskTool.position) ...[
            Divider(height: 12, thickness: 0.5, color: WorkspaceTokens.hairline(dark)),
            PhosSliderRow(
              label: tr('画笔大小'),
              value: vm.brushRadius * 100,
              min: 1,
              max: 30,
              defaultValue: 5,
              onChanged: (v) {
                vm.brushRadius = v / 100.0;
                vm.refresh();
              },
            ),
            PhosSliderRow(
              label: tr('羽化'),
              value: vm.brushFeather * 100,
              min: 0,
              max: 100,
              defaultValue: 50,
              onChanged: (v) {
                vm.brushFeather = v / 100.0;
                vm.refresh();
              },
            ),
            PhosCheckbox(
              value: vm.brushAutoMask,
              label: tr('自动边缘吸附 (Auto-Mask)'),
              onChanged: (v) {
                vm.brushAutoMask = v;
                vm.refresh();
              },
            ),
          ],

          // Local adjustment sliders (matching `mask-linear.png`)
          Divider(height: 14, thickness: 0.6, color: WorkspaceTokens.hairline(dark)),
          PhosSliderRow(
            label: tr('曝光'),
            value: adj.exposure,
            min: -4,
            max: 4,
            defaultValue: 0,
            decimals: 2,
            onChangeStart: vm.beginInteractiveEdit,
            onChanged: (v) => vm.updateParams((_) => adj.exposure = v),
            onChangeEnd: vm.endInteractiveEdit,
          ),
          PhosSliderRow(
            label: tr('对比'),
            value: adj.contrast,
            min: -100,
            max: 100,
            defaultValue: 0,
            onChangeStart: vm.beginInteractiveEdit,
            onChanged: (v) => vm.updateParams((_) => adj.contrast = v),
            onChangeEnd: vm.endInteractiveEdit,
          ),
          PhosSliderRow(
            label: tr('饱和'),
            value: adj.saturation,
            min: -100,
            max: 100,
            defaultValue: 0,
            onChangeStart: vm.beginInteractiveEdit,
            onChanged: (v) => vm.updateParams((_) => adj.saturation = v),
            onChangeEnd: vm.endInteractiveEdit,
          ),
          PhosSliderRow(
            label: tr('色温'),
            value: adj.temperature,
            min: -100,
            max: 100,
            defaultValue: 0,
            onChangeStart: vm.beginInteractiveEdit,
            onChanged: (v) => vm.updateParams((_) => adj.temperature = v),
            onChangeEnd: vm.endInteractiveEdit,
          ),
          PhosSliderRow(
            label: tr('色调'),
            value: adj.tint,
            min: -100,
            max: 100,
            defaultValue: 0,
            onChangeStart: vm.beginInteractiveEdit,
            onChanged: (v) => vm.updateParams((_) => adj.tint = v),
            onChangeEnd: vm.endInteractiveEdit,
          ),
          PhosSliderRow(
            label: tr('清晰'),
            value: adj.clarity,
            min: 0,
            max: 100,
            defaultValue: 0,
            onChangeStart: vm.beginInteractiveEdit,
            onChanged: (v) => vm.updateParams((_) => adj.clarity = v),
            onChangeEnd: vm.endInteractiveEdit,
          ),
          PhosSliderRow(
            label: tr('锐化'),
            value: adj.sharpen,
            min: 0,
            max: 100,
            defaultValue: 0,
            onChangeStart: vm.beginInteractiveEdit,
            onChanged: (v) => vm.updateParams((_) => adj.sharpen = v),
            onChangeEnd: vm.endInteractiveEdit,
          ),
          PhosSliderRow(
            label: tr('高光'),
            value: adj.highlights,
            min: -100,
            max: 100,
            defaultValue: 0,
            onChangeStart: vm.beginInteractiveEdit,
            onChanged: (v) => vm.updateParams((_) => adj.highlights = v),
            onChangeEnd: vm.endInteractiveEdit,
          ),
          PhosSliderRow(
            label: tr('阴影'),
            value: adj.shadows,
            min: -100,
            max: 100,
            defaultValue: 0,
            onChangeStart: vm.beginInteractiveEdit,
            onChanged: (v) => vm.updateParams((_) => adj.shadows = v),
            onChangeEnd: vm.endInteractiveEdit,
          ),
          PhosSliderRow(
            label: tr('去朦胧'),
            value: adj.dehaze,
            min: -100,
            max: 100,
            defaultValue: 0,
            onChangeStart: vm.beginInteractiveEdit,
            onChanged: (v) => vm.updateParams((_) => adj.dehaze = v),
            onChangeEnd: vm.endInteractiveEdit,
          ),
        ],
      ),
    );
  }

  Widget _boolOpMenu(PhotoMask mask, MaskBoolOp op, IconData icon, bool dark) {
    return PopupMenuButton<MaskKind>(
      tooltip: '${op.label}子蒙版',
      color: dark ? const Color(0xF21C1C20) : const Color(0xF5FFFFFF),
      onSelected: (k) => vm.addBooleanSubMask(mask, op, k),
      itemBuilder: (_) => _buildMaskKindMenuItems(),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Icon(icon, size: 14, color: WorkspaceTokens.secondaryText(dark)),
      ),
    );
  }

  void _renameMaskDialog(BuildContext context, PhotoMask mask, bool dark) {
    final ctrl = TextEditingController(text: mask.name);
    showDialog<void>(
      context: context,
      barrierColor: Colors.black45,
      builder: (ctx) => Center(
        child: Material(
          color: Colors.transparent,
          child: LiquidGlassSurface(
            width: 300,
            borderRadius: 16,
            variant: LiquidGlassVariant.panel,
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(tr('重命名蒙版'),
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: WorkspaceTokens.wellFill(dark),
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(color: WorkspaceTokens.hairline(dark)),
                  ),
                  child: TextField(
                    controller: ctrl,
                    autofocus: true,
                    style: TextStyle(
                        fontSize: 12, color: WorkspaceTokens.primaryText(dark)),
                    decoration: const InputDecoration(
                        isCollapsed: true, border: InputBorder.none),
                  ),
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
                      onPressed: () {
                        final name = ctrl.text.trim();
                        if (name.isNotEmpty) {
                          vm.updateParams((_) => mask.name = name, commit: true);
                        }
                        Navigator.of(ctx).pop();
                      },
                      child: Text(tr('确定')),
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
