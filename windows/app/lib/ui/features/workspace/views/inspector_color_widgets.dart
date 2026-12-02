import 'dart:math' as math;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../../../../data/services/clut_hierarchy.dart';
import '../../../../data/services/localization_service.dart';
import '../../../../domain/models/edit_params.dart';
import '../../../../domain/models/parameter_schema.dart';
import '../../../core/liquid_glass.dart';
import '../../../core/macos_controls.dart';
import '../../../core/workspace_tokens.dart';
import '../view_models/workspace_view_model.dart';

/// Physical Film Print + Hierarchical 303 CLUT picker matching macOS v4.9.2.
class FilmClutWidget extends StatelessWidget {
  final WorkspaceViewModel vm;
  const FilmClutWidget({super.key, required this.vm});

  Widget _slider(String id) {
    final d = ParameterDescriptor.named(id);
    return PhosSliderRow(
      label: tr(d.label),
      value: d.get(vm.params),
      min: d.min,
      max: d.max,
      defaultValue: d.defaultValue,
      decimals: d.decimals,
      onChangeStart: vm.beginInteractiveEdit,
      onChanged: (v) => vm.updateParams((p) => d.set(p, v)),
      onChangeEnd: vm.endInteractiveEdit,
    );
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final p = vm.params;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          tr('物理胶片显影'),
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w500,
            color: WorkspaceTokens.secondaryText(dark),
          ),
        ),
        const SizedBox(height: 5),
        Wrap(
          spacing: 5,
          runSpacing: 5,
          children: FilmPrintPreset.values.map((preset) {
            final sel = p.filmPrintPreset == preset;
            return LiquidGlassButton(
              selected: sel,
              radius: 6,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              onPressed: () => vm.updateParams(
                (ep) => ep.filmPrintPreset = preset,
                commit: true,
              ),
              child: Text(tr(preset.label), style: const TextStyle(fontSize: 10.5)),
            );
          }).toList(),
        ),
        if (p.filmPrintPreset != FilmPrintPreset.none) ...[
          const SizedBox(height: 6),
          _slider('filmPrintStrength'),
          _slider('filmPrintLatitude'),
          _slider('filmPrintDIR'),
          _slider('filmPrintPreFlash'),
          _slider('filmPrintWarmth'),
        ],
        Divider(height: 16, thickness: 0.6, color: WorkspaceTokens.hairline(dark)),
        Row(
          children: [
            Expanded(
              child: LiquidGlassButton(
                radius: 7,
                selected: p.clutName.isNotEmpty,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                onPressed: () => _showClutBrowserDialog(context, dark),
                child: Row(
                  children: [
                    const Icon(CupertinoIcons.film, size: 13),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        p.clutName.isEmpty
                            ? '${tr("选择胶片 CLUT")} (${vm.clutNames.length})'
                            : p.clutName.split('/').last,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.2),
                      ),
                    ),
                    const Icon(Icons.keyboard_arrow_down_rounded, size: 14),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
            LiquidGlassIconButton(
              icon: CupertinoIcons.add,
              tooltip: tr('导入 .cube / HALD LUT'),
              size: 27,
              iconSize: 14,
              onPressed: vm.importClutFile,
            ),
          ],
        ),
        if (p.clutName.isNotEmpty) ...[
          const SizedBox(height: 4),
          _slider('clutStrength'),
          PhosCheckbox(
            value: p.clutHighlightProtect,
            label: tr('高光宽容度保护'),
            onChanged: (v) =>
                vm.updateParams((ep) => ep.clutHighlightProtect = v, commit: true),
          ),
        ],
      ],
    );
  }

  void _showClutBrowserDialog(BuildContext context, bool dark) {
    final searchCtrl = TextEditingController();
    String selectedFolder = '';
    showDialog<void>(
      context: context,
      barrierColor: Colors.black45,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final query = searchCtrl.text.trim().toLowerCase();
          final topFolders = vm.clutTree.sortedSubfolders(topLevel: true);
          final filtered = query.isNotEmpty
              ? vm.clutNames
                  .where((n) => n.toLowerCase().contains(query))
                  .toList()
              : selectedFolder.isEmpty
                  ? vm.clutNames
                  : vm.clutNames
                      .where((n) => n.startsWith('$selectedFolder/'))
                      .toList();

          return Center(
            child: Material(
              color: Colors.transparent,
              child: LiquidGlassSurface(
                width: 480,
                height: 440,
                borderRadius: 18,
                variant: LiquidGlassVariant.panel,
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Text(
                          '${tr("胶片模拟 CLUT")} (${vm.clutNames.length})',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: WorkspaceTokens.primaryText(dark),
                          ),
                        ),
                        const Spacer(),
                        LiquidGlassButton(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          onPressed: () {
                            vm.updateParams((ep) => ep.clutName = '', commit: true);
                            Navigator.of(ctx).pop();
                          },
                          child: Text(tr('清除胶片'), style: const TextStyle(fontSize: 11)),
                        ),
                        const SizedBox(width: 6),
                        LiquidGlassButton(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          onPressed: () {
                            Navigator.of(ctx).pop();
                            vm.importClutFile();
                          },
                          child: Text(tr('导入 .cube…'), style: const TextStyle(fontSize: 11)),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Container(
                      height: 28,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        color: WorkspaceTokens.wellFill(dark),
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(color: WorkspaceTokens.hairline(dark)),
                      ),
                      child: TextField(
                        controller: searchCtrl,
                        style: TextStyle(
                            fontSize: 11.5, color: WorkspaceTokens.primaryText(dark)),
                        decoration: InputDecoration(
                          isCollapsed: true,
                          border: InputBorder.none,
                          hintText: tr('搜索富士 / 柯达 / 电影胶片…'),
                          hintStyle: TextStyle(
                              fontSize: 11.5, color: WorkspaceTokens.tertiaryText(dark)),
                        ),
                        onChanged: (_) => setModalState(() {}),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: Row(
                        children: [
                          if (topFolders.isNotEmpty) ...[
                            SizedBox(
                              width: 132,
                              child: ListView(
                                children: [
                                  _folderTile(
                                    '全部 (${vm.clutNames.length})',
                                    selectedFolder.isEmpty,
                                    dark,
                                    () => setModalState(() => selectedFolder = ''),
                                  ),
                                  for (final ClutFolderNode f in topFolders)
                                    _folderTile(
                                      f.name,
                                      selectedFolder == f.name,
                                      dark,
                                      () => setModalState(() => selectedFolder = f.name),
                                    ),
                                ],
                              ),
                            ),
                            VerticalDivider(
                                width: 12,
                                thickness: 0.6,
                                color: WorkspaceTokens.hairline(dark)),
                          ],
                          Expanded(
                            child: filtered.isEmpty
                                ? Center(
                                    child: Text(
                                      tr('暂无胶片配方，可点击右上角导入 .cube 或运行 fetch_luts.ps1'),
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: WorkspaceTokens.secondaryText(dark),
                                      ),
                                    ),
                                  )
                                : ListView.builder(
                                    itemCount: filtered.length,
                                    itemBuilder: (_, i) {
                                      final full = filtered[i];
                                      final sel = vm.params.clutName == full;
                                      return _folderTile(
                                        full.split('/').last,
                                        sel,
                                        dark,
                                        () {
                                          vm.updateParams((ep) {
                                            ep.clutName = full;
                                            if (ep.clutStrength <= 0.01) ep.clutStrength = 1.0;
                                          }, commit: true);
                                          Navigator.of(ctx).pop();
                                        },
                                      );
                                    },
                                  ),
                          ),
                        ],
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

  Widget _folderTile(String label, bool sel, bool dark, VoidCallback onTap) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          margin: const EdgeInsets.only(bottom: 2),
          decoration: BoxDecoration(
            color: sel ? WorkspaceTokens.gold.withValues(alpha: 0.18) : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            border: sel
                ? Border.all(color: WorkspaceTokens.gold.withValues(alpha: 0.5), width: 0.7)
                : null,
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: sel ? FontWeight.w600 : FontWeight.w400,
              color: WorkspaceTokens.primaryText(dark),
            ),
          ),
        ),
      ),
    );
  }
}

/// Interactive Cubic-Hermite Tone Curve Editor (RGB / Luma / R / G / B + Refine Sat).
class ToneCurveWidget extends StatefulWidget {
  final WorkspaceViewModel vm;
  const ToneCurveWidget({super.key, required this.vm});

  @override
  State<ToneCurveWidget> createState() => _ToneCurveWidgetState();
}

class _ToneCurveWidgetState extends State<ToneCurveWidget> {
  int? _dragIdx;

  WorkspaceViewModel get vm => widget.vm;

  ToneCurve _currentCurve() => switch (vm.curveChannel) {
        1 => vm.params.lumaCurve,
        2 => vm.params.curveR,
        3 => vm.params.curveG,
        4 => vm.params.curveB,
        _ => vm.params.curve,
      };

  void _setCurve(ToneCurve next, {bool commit = false}) {
    vm.updateParams((p) {
      switch (vm.curveChannel) {
        case 1:
          p.lumaCurve = next;
        case 2:
          p.curveR = next;
        case 3:
          p.curveG = next;
        case 4:
          p.curveB = next;
        default:
          p.curve = next;
      }
    }, commit: commit);
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final colors = [
      WorkspaceTokens.gold,
      WorkspaceTokens.primaryText(dark),
      const Color(0xFFF25252),
      const Color(0xFF5AD966),
      const Color(0xFF668CFF),
    ];
    final curve = _currentCurve();
    final activeColor = colors[vm.curveChannel.clamp(0, 4)];
    final refineDesc = ParameterDescriptor.named('refineSat');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PhosSegmentedControl(
          labels: const ['色调', '亮度', 'R', 'G', 'B'],
          selectedIndex: vm.curveChannel,
          onChanged: (i) {
            vm.curveChannel = i;
            vm.refresh();
          },
        ),
        const SizedBox(height: 8),
        Center(
          child: SizedBox(
            width: 210,
            height: 210,
            child: LayoutBuilder(
              builder: (context, c) {
                const inset = 8.0;
                final side = math.min(c.maxWidth, c.maxHeight);
                final plot = math.max(side - inset * 2, 10.0);

                List<double> toNorm(Offset loc) => [
                      ((loc.dx - inset) / plot).clamp(0.0, 1.0),
                      (1.0 - (loc.dy - inset) / plot).clamp(0.0, 1.0),
                    ];

                int? hitTest(List<double> p) {
                  final tol = 14.0 / plot;
                  int? best;
                  double bestD = tol;
                  for (int i = 0; i < curve.points.length; i++) {
                    final dx = curve.points[i][0] - p[0];
                    final dy = curve.points[i][1] - p[1];
                    final d = math.sqrt(dx * dx + dy * dy);
                    if (d < bestD) {
                      bestD = d;
                      best = i;
                    }
                  }
                  return best;
                }

                return GestureDetector(
                  onDoubleTapDown: (d) {
                    final hit = hitTest(toNorm(d.localPosition));
                    if (hit != null && hit > 0 && hit < curve.points.length - 1) {
                      final pts = curve.points.map((e) => [e[0], e[1]]).toList()
                        ..removeAt(hit);
                      _setCurve(ToneCurve(pts), commit: true);
                    }
                  },
                  onTapUp: (d) {
                    final np = toNorm(d.localPosition);
                    if (hitTest(np) != null) return;
                    final pts = curve.points.map((e) => [e[0], e[1]]).toList()
                      ..add(np);
                    _setCurve(ToneCurve(pts), commit: true);
                  },
                  onPanStart: (d) {
                    final hit = hitTest(toNorm(d.localPosition));
                    if (hit != null) {
                      setState(() => _dragIdx = hit);
                      vm.beginInteractiveEdit();
                    }
                  },
                  onPanUpdate: (d) {
                    final idx = _dragIdx;
                    if (idx == null || idx >= curve.points.length) return;
                    final np = toNorm(d.localPosition);
                    final pts = curve.points.map((e) => [e[0], e[1]]).toList();
                    double x = np[0];
                    final y = np[1];
                    if (idx == 0) {
                      x = 0.0;
                    } else if (idx == pts.length - 1) {
                      x = 1.0;
                    } else {
                      x = x.clamp(pts[idx - 1][0] + 0.01, pts[idx + 1][0] - 0.01);
                    }
                    pts[idx] = [x, y];
                    _setCurve(ToneCurve(pts));
                  },
                  onPanEnd: (_) {
                    if (_dragIdx != null) {
                      setState(() => _dragIdx = null);
                      vm.endInteractiveEdit();
                    }
                  },
                  child: Container(
                    decoration: BoxDecoration(
                      color: WorkspaceTokens.wellFill(dark),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                          color: WorkspaceTokens.hairline(dark), width: 0.7),
                    ),
                    child: CustomPaint(
                      painter: _ToneCurvePainter(
                        curve: curve,
                        color: activeColor,
                        dragIdx: _dragIdx,
                        dark: dark,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            LiquidGlassButton(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              onPressed: () => _setCurve(ToneCurve(), commit: true),
              child: Text(tr('复位曲线'), style: const TextStyle(fontSize: 10.5)),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                tr('单击加点 · 拖动编辑 · 双击删除'),
                style: TextStyle(
                    fontSize: 9.5, color: WorkspaceTokens.secondaryText(dark)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        PhosSliderRow(
          label: tr(refineDesc.label),
          value: vm.params.refineSat,
          min: 0,
          max: 100,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((p) => p.refineSat = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
      ],
    );
  }
}

class _ToneCurvePainter extends CustomPainter {
  final ToneCurve curve;
  final Color color;
  final int? dragIdx;
  final bool dark;

  _ToneCurvePainter({
    required this.curve,
    required this.color,
    required this.dragIdx,
    required this.dark,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const inset = 8.0;
    final plot = math.max(math.min(size.width, size.height) - inset * 2, 10.0);
    final gridPaint = Paint()
      ..color = (dark ? Colors.white : Colors.black).withValues(alpha: 0.12)
      ..strokeWidth = 0.6;
    for (int i = 1; i < 4; i++) {
      final v = inset + plot * i / 4;
      canvas.drawLine(Offset(v, inset), Offset(v, inset + plot), gridPaint);
      canvas.drawLine(Offset(inset, v), Offset(inset + plot, v), gridPaint);
    }
    canvas.drawLine(
      Offset(inset, inset + plot),
      Offset(inset + plot, inset),
      gridPaint,
    );

    final path = Path();
    const steps = 120;
    for (int i = 0; i <= steps; i++) {
      final x = i / steps;
      final y = curve.evaluate(x);
      final pt = Offset(inset + x * plot, inset + (1.0 - y) * plot);
      if (i == 0) {
        path.moveTo(pt.dx, pt.dy);
      } else {
        path.lineTo(pt.dx, pt.dy);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8
        ..color = color,
    );

    for (int i = 0; i < curve.points.length; i++) {
      final pt = Offset(
        inset + curve.points[i][0] * plot,
        inset + (1.0 - curve.points[i][1]) * plot,
      );
      final active = dragIdx == i;
      canvas.drawCircle(
        pt,
        active ? 6.0 : 4.6,
        Paint()..color = active ? color : WorkspaceTokens.readoutFill(dark),
      );
      canvas.drawCircle(
        pt,
        active ? 6.0 : 4.6,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4
          ..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _ToneCurvePainter old) => true;
}

/// Lightroom-style 3-band Color Grading Wheel.
class ColorGradeWidget extends StatelessWidget {
  final WorkspaceViewModel vm;
  const ColorGradeWidget({super.key, required this.vm});

  ColorGrade _grade(int band) => switch (band) {
        0 => vm.params.gradeShadow,
        2 => vm.params.gradeHigh,
        _ => vm.params.gradeMid,
      };

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final band = vm.gradeBand.clamp(0, 2);
    final g = _grade(band);

    return Column(
      children: [
        PhosSegmentedControl(
          labels: [tr('阴影'), tr('中间调'), tr('高光')],
          selectedIndex: band,
          onChanged: (i) {
            vm.gradeBand = i;
            vm.refresh();
          },
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: 158,
          height: 158,
          child: LayoutBuilder(
            builder: (context, c) {
              final r = math.min(c.maxWidth, c.maxHeight) * 0.5;
              final center = Offset(r, r);
              void updateFrom(Offset local) {
                final dx = local.dx - center.dx;
                final dy = local.dy - center.dy;
                final dist = math.sqrt(dx * dx + dy * dy);
                final sat = ((dist / r) * 100.0).clamp(0.0, 100.0);
                var deg = math.atan2(dx, -dy) * 180.0 / math.pi;
                if (deg < 0) deg += 360.0;
                vm.updateParams((_) {
                  g.hue = deg;
                  g.sat = sat;
                });
              }

              return GestureDetector(
                onDoubleTap: () => vm.updateParams((_) {
                  g.hue = 0;
                  g.sat = 0;
                  g.lum = 0;
                }, commit: true),
                onPanStart: (d) {
                  vm.beginInteractiveEdit();
                  updateFrom(d.localPosition);
                },
                onPanUpdate: (d) => updateFrom(d.localPosition),
                onPanEnd: (_) => vm.endInteractiveEdit(),
                child: CustomPaint(
                  painter: _ColorWheelPainter(hue: g.hue, sat: g.sat, dark: dark),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 6),
        PhosSliderRow(
          label: tr('色相'),
          value: g.hue,
          min: 0,
          max: 360,
          defaultValue: 0,
          unit: '°',
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((_) => g.hue = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
        PhosSliderRow(
          label: tr('饱和度'),
          value: g.sat,
          min: 0,
          max: 100,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((_) => g.sat = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
        PhosSliderRow(
          label: tr('明亮'),
          value: g.lum,
          min: -100,
          max: 100,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((_) => g.lum = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
        PhosSliderRow(
          label: tr('混合'),
          value: vm.params.gradeBlend,
          min: 0,
          max: 100,
          defaultValue: 50,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((p) => p.gradeBlend = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
        PhosSliderRow(
          label: tr('平衡'),
          value: vm.params.gradeBalance,
          min: -100,
          max: 100,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((p) => p.gradeBalance = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
      ],
    );
  }
}

class _ColorWheelPainter extends CustomPainter {
  final double hue;
  final double sat;
  final bool dark;

  _ColorWheelPainter({required this.hue, required this.sat, required this.dark});

  @override
  void paint(Canvas canvas, Size size) {
    final r = math.min(size.width, size.height) * 0.5;
    final center = Offset(r, r);
    final rect = Rect.fromCircle(center: center, radius: r - 2);

    // Hue sweep gradient (0° at top, clockwise)
    final colors = List.generate(
      37,
      (i) => HSVColor.fromAHSV(1.0, (i * 10.0) % 360.0, 0.85, 0.92).toColor(),
    );
    canvas.drawCircle(
      center,
      r - 2,
      Paint()
        ..shader = SweepGradient(
          colors: colors,
          transform: const GradientRotation(-math.pi / 2),
        ).createShader(rect),
    );
    // White-neutral radial center desaturation
    canvas.drawCircle(
      center,
      r - 2,
      Paint()
        ..shader = RadialGradient(
          colors: [
            dark ? const Color(0xFF28282C) : const Color(0xFFF2F2F5),
            Colors.transparent,
          ],
        ).createShader(rect),
    );
    // Subtle outer hairline & crosshair
    final guide = Paint()
      ..color = Colors.white.withValues(alpha: 0.25)
      ..strokeWidth = 0.7;
    canvas.drawCircle(
        center,
        r - 2,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0
          ..color = Colors.white.withValues(alpha: 0.22));
    canvas.drawLine(center - const Offset(6, 0), center + const Offset(6, 0), guide);
    canvas.drawLine(center - const Offset(0, 6), center + const Offset(0, 6), guide);

    // Active handle dot
    final rad = hue * math.pi / 180.0;
    final dist = (sat / 100.0) * (r - 6);
    final dot = Offset(center.dx + math.sin(rad) * dist, center.dy - math.cos(rad) * dist);
    canvas.drawLine(center, dot, Paint()..color = Colors.white.withValues(alpha: 0.55)..strokeWidth = 1.0);
    canvas.drawCircle(dot, 6.0, Paint()..color = Colors.white);
    canvas.drawCircle(
      dot,
      4.4,
      Paint()
        ..color = sat <= 0.5
            ? WorkspaceTokens.gold
            : HSVColor.fromAHSV(1, hue % 360, (sat / 100).clamp(0.15, 1), 0.95)
                .toColor(),
    );
  }

  @override
  bool shouldRepaint(covariant _ColorWheelPainter old) =>
      old.hue != hue || old.sat != sat || old.dark != dark;
}

/// 8-Band OKLCH HSL + Point Color Swatch Editor.
class HslAndPointColorWidget extends StatelessWidget {
  final WorkspaceViewModel vm;
  const HslAndPointColorWidget({super.key, required this.vm});

  static const _swatches = [
    Color(0xFFE84C4C),
    Color(0xFFF0913A),
    Color(0xFFE7CA46),
    Color(0xFF56C967),
    Color(0xFF47C5C8),
    Color(0xFF4C8AF2),
    Color(0xFF9B68E8),
    Color(0xFFDF5CA7),
  ];

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final band = vm.params.hsl[vm.hslBandIndex];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: List.generate(8, (i) {
            final sel = i == vm.hslBandIndex;
            final mod = !vm.params.hsl[i].isNeutral;
            return Tooltip(
              message: HslMix.names[i],
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () {
                    vm.hslBandIndex = i;
                    vm.refresh();
                  },
                  child: Column(
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 120),
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          color: _swatches[i],
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: sel ? Colors.white : Colors.transparent,
                            width: 2,
                          ),
                          boxShadow: sel
                              ? [
                                  BoxShadow(
                                    color: _swatches[i].withValues(alpha: 0.65),
                                    blurRadius: 7,
                                  ),
                                ]
                              : null,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Container(
                        width: 3.5,
                        height: 3.5,
                        decoration: BoxDecoration(
                          color: mod ? WorkspaceTokens.gold : Colors.transparent,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }),
        ),
        const SizedBox(height: 4),
        PhosSliderRow(
          label: '${HslMix.names[vm.hslBandIndex]} · ${tr("色相")}',
          value: band.hue,
          min: -60,
          max: 60,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((_) => band.hue = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
        PhosSliderRow(
          label: '${HslMix.names[vm.hslBandIndex]} · ${tr("饱和度")}',
          value: band.sat,
          min: -100,
          max: 100,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((_) => band.sat = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
        PhosSliderRow(
          label: '${HslMix.names[vm.hslBandIndex]} · ${tr("明度")}',
          value: band.lum,
          min: -100,
          max: 100,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((_) => band.lum = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
        Divider(height: 14, thickness: 0.6, color: WorkspaceTokens.hairline(dark)),
        Row(
          children: [
            Expanded(
              child: Text(
                tr('点颜色 (Point Color)'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: WorkspaceTokens.secondaryText(dark),
                ),
              ),
            ),
            const SizedBox(width: 6),
            LiquidGlassButton(
              selected: vm.pointColorPicker,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              onPressed: () {
                vm.pointColorPicker = !vm.pointColorPicker;
                vm.refresh();
              },
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(CupertinoIcons.eyedropper, size: 11.5),
                  const SizedBox(width: 4),
                  Text(tr('吸管取样'), style: const TextStyle(fontSize: 10.5)),
                ],
              ),
            ),
          ],
        ),
        for (final sw in vm.params.pointColors) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: WorkspaceTokens.cardFill(dark),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: WorkspaceTokens.hairline(dark)),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: Color.fromRGBO(
                          (sw.sampleRGB[0].clamp(0, 1) * 255).round(),
                          (sw.sampleRGB[1].clamp(0, 1) * 255).round(),
                          (sw.sampleRGB[2].clamp(0, 1) * 255).round(),
                          1,
                        ),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white54),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(sw.name, style: const TextStyle(fontSize: 11)),
                    const Spacer(),
                    GestureDetector(
                      onTap: () => vm.updateParams(
                        (p) => p.pointColors.removeWhere((e) => e.id == sw.id),
                        commit: true,
                      ),
                      child: Icon(Icons.close_rounded,
                          size: 13, color: WorkspaceTokens.secondaryText(dark)),
                    ),
                  ],
                ),
                PhosSliderRow(
                  label: tr('色相偏移'),
                  value: sw.hueShift,
                  min: -180,
                  max: 180,
                  defaultValue: 0,
                  onChangeStart: vm.beginInteractiveEdit,
                  onChanged: (v) => vm.updateParams((_) => sw.hueShift = v),
                  onChangeEnd: vm.endInteractiveEdit,
                ),
                PhosSliderRow(
                  label: tr('彩度偏移'),
                  value: sw.chromaShift,
                  min: -100,
                  max: 100,
                  defaultValue: 0,
                  onChangeStart: vm.beginInteractiveEdit,
                  onChanged: (v) => vm.updateParams((_) => sw.chromaShift = v),
                  onChangeEnd: vm.endInteractiveEdit,
                ),
                PhosSliderRow(
                  label: tr('明度偏移'),
                  value: sw.lumaShift,
                  min: -100,
                  max: 100,
                  defaultValue: 0,
                  onChangeStart: vm.beginInteractiveEdit,
                  onChanged: (v) => vm.updateParams((_) => sw.lumaShift = v),
                  onChangeEnd: vm.endInteractiveEdit,
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// Camera Calibration + Adobe DCP Profile Selector.
class CalibrationAndProfileWidget extends StatelessWidget {
  final WorkspaceViewModel vm;
  const CalibrationAndProfileWidget({super.key, required this.vm});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final p = vm.params;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: PopupMenuButton<String>(
                color: dark ? const Color(0xF21C1C20) : const Color(0xF5FFFFFF),
                onSelected: (v) =>
                    vm.updateParams((ep) => ep.cameraProfileName = v, commit: true),
                itemBuilder: (_) => [
                  PopupMenuItem(value: '', child: Text(tr('默认相机配置文件'))),
                  for (final prof in vm.dcpProfiles)
                    PopupMenuItem(value: prof, child: Text(prof)),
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
                          p.cameraProfileName.isEmpty
                              ? tr('相机配置文件：默认')
                              : p.cameraProfileName,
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
              tooltip: tr('导入 Adobe DCP 文件'),
              size: 26,
              iconSize: 13,
              onPressed: vm.importDcpFile,
            ),
          ],
        ),
        if (p.cameraProfileName.isNotEmpty)
          PhosSliderRow(
            label: tr('配置强度'),
            value: p.cameraProfileAmount,
            min: 0,
            max: 2,
            defaultValue: 1,
            decimals: 2,
            onChangeStart: vm.beginInteractiveEdit,
            onChanged: (v) => vm.updateParams((ep) => ep.cameraProfileAmount = v),
            onChangeEnd: vm.endInteractiveEdit,
          ),
        PhosSliderRow(
          label: tr('阴影色'),
          value: p.calibShadowTint,
          min: -100,
          max: 100,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((ep) => ep.calibShadowTint = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
        PhosSliderRow(
          label: tr('红原色色相'),
          value: p.primRed.hue,
          min: -60,
          max: 60,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((ep) => ep.primRed.hue = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
        PhosSliderRow(
          label: tr('红原色饱和度'),
          value: p.primRed.sat,
          min: -100,
          max: 100,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((ep) => ep.primRed.sat = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
        PhosSliderRow(
          label: tr('绿原色色相'),
          value: p.primGreen.hue,
          min: -60,
          max: 60,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((ep) => ep.primGreen.hue = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
        PhosSliderRow(
          label: tr('蓝原色色相'),
          value: p.primBlue.hue,
          min: -60,
          max: 60,
          defaultValue: 0,
          onChangeStart: vm.beginInteractiveEdit,
          onChanged: (v) => vm.updateParams((ep) => ep.primBlue.hue = v),
          onChangeEnd: vm.endInteractiveEdit,
        ),
      ],
    );
  }
}
