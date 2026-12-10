import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'workspace_tokens.dart';

/// Exact macOS Phos inspector slider row (matching `workspace-a.png` & `Views.swift` SliderRow):
/// - Label + 3.5px champagne-gold modified indicator dot
/// - Optional unit ("EV", "°", "px") + recessed monospaced editable readout pill (62×22)
/// - Ultra-clean slim macOS slider with center zero tick, crisp bright 13px circular thumb,
///   non-linear response curve support (e.g., contrastResponse = 1.8), and double-click to reset!
class PhosSliderRow extends StatefulWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final double defaultValue;
  final String unit;
  final int? decimals;
  final double response;
  final bool enabled;
  final ValueChanged<double> onChanged;
  final VoidCallback? onChangeStart;
  final VoidCallback? onChangeEnd;

  const PhosSliderRow({
    super.key,
    required this.label,
    required this.value,
    this.min = -100,
    this.max = 100,
    this.defaultValue = 0,
    this.unit = '',
    this.decimals,
    this.response = 1.0,
    this.enabled = true,
    required this.onChanged,
    this.onChangeStart,
    this.onChangeEnd,
  });

  @override
  State<PhosSliderRow> createState() => _PhosSliderRowState();
}

class _PhosSliderRowState extends State<PhosSliderRow> {
  late final TextEditingController _textCtrl;
  late final FocusNode _focusNode;
  bool _editingText = false;
  bool _dragging = false;

  int get _precision =>
      widget.decimals ?? ((widget.max - widget.min) >= 50 ? 0 : 2);
  bool get _modified => (widget.value - widget.defaultValue).abs() > 1e-5;
  bool get _bipolar => widget.min < 0 && widget.max > 0;

  String _format(double v) => v.toStringAsFixed(_precision);

  double _toNorm(double v) {
    final span = widget.max - widget.min;
    if (span <= 0) return 0;
    if (widget.response == 1.0) {
      return ((v - widget.min) / span).clamp(0.0, 1.0);
    }
    if (_bipolar) {
      final peak = math.max(widget.min.abs(), widget.max.abs());
      final n = (v / peak).clamp(-1.0, 1.0);
      final sign = n < 0 ? -1.0 : 1.0;
      return ((sign * math.pow(n.abs(), 1.0 / widget.response) + 1.0) * 0.5)
          .clamp(0.0, 1.0);
    }
    return math
        .pow(((v - widget.min) / span).clamp(0.0, 1.0), 1.0 / widget.response)
        .toDouble();
  }

  double _fromNorm(double u) {
    final c = u.clamp(0.0, 1.0);
    final span = widget.max - widget.min;
    if (widget.response == 1.0) return widget.min + c * span;
    if (_bipolar) {
      final n = (c - 0.5) * 2.0;
      final sign = n < 0 ? -1.0 : 1.0;
      final peak = math.max(widget.min.abs(), widget.max.abs());
      return (sign * math.pow(n.abs(), widget.response) * peak)
          .clamp(widget.min, widget.max);
    }
    return (widget.min + math.pow(c, widget.response) * span)
        .clamp(widget.min, widget.max);
  }

  @override
  void initState() {
    super.initState();
    _textCtrl = TextEditingController(text: _format(widget.value));
    _focusNode = FocusNode()
      ..addListener(() {
        if (_focusNode.hasFocus) {
          _editingText = true;
          _textCtrl.text = _format(widget.value);
          _textCtrl.selection = TextSelection(
              baseOffset: 0, extentOffset: _textCtrl.text.length);
        } else if (_editingText) {
          _commitText();
        }
        setState(() {});
      });
  }

  @override
  void didUpdateWidget(covariant PhosSliderRow old) {
    super.didUpdateWidget(old);
    if (!_focusNode.hasFocus && old.value != widget.value) {
      _textCtrl.text = _format(widget.value);
    }
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _commitText() {
    _editingText = false;
    final raw = _textCtrl.text.trim().replaceAll(',', '.');
    final parsed = double.tryParse(raw);
    if (parsed != null && parsed.isFinite) {
      final clamped = parsed.clamp(widget.min, widget.max);
      if ((clamped - widget.value).abs() > 1e-6) {
        widget.onChangeStart?.call();
        widget.onChanged(clamped);
        widget.onChangeEnd?.call();
      }
      _textCtrl.text = _format(clamped);
    } else {
      _textCtrl.text = _format(widget.value);
    }
  }

  void _resetValue() {
    if (!widget.enabled || !_modified) return;
    widget.onChangeStart?.call();
    widget.onChanged(widget.defaultValue);
    widget.onChangeEnd?.call();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final norm = _toNorm(widget.value);
    final defNorm = _toNorm(widget.defaultValue);

    return Opacity(
      opacity: widget.enabled ? 1.0 : 0.42,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2.4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 22,
              child: Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      onDoubleTap: _resetValue,
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              widget.label,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: WorkspaceTokens.textParam,
                                fontWeight: FontWeight.w400,
                                color: WorkspaceTokens.primaryText(dark),
                              ),
                            ),
                          ),
                          if (_modified) ...[
                            const SizedBox(width: 5),
                            Container(
                              width: 3.5,
                              height: 3.5,
                              decoration: const BoxDecoration(
                                color: WorkspaceTokens.gold,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (widget.unit.isNotEmpty) ...[
                    Text(
                      widget.unit,
                      style: TextStyle(
                        fontSize: 10,
                        color: WorkspaceTokens.secondaryText(dark),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  // Recessed macOS monospaced readout box
                  Container(
                    width: 60,
                    height: 21,
                    decoration: BoxDecoration(
                      color: WorkspaceTokens.readoutFill(dark),
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(
                        color: _focusNode.hasFocus
                            ? WorkspaceTokens.gold
                            : WorkspaceTokens.hairline(dark),
                        width: _focusNode.hasFocus ? 1.2 : 0.65,
                      ),
                    ),
                    alignment: Alignment.centerRight,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Focus(
                      onKeyEvent: (_, event) {
                        if (event is KeyDownEvent &&
                            event.logicalKey == LogicalKeyboardKey.escape) {
                          _editingText = false;
                          _textCtrl.text = _format(widget.value);
                          _focusNode.unfocus();
                          return KeyEventResult.handled;
                        }
                        return KeyEventResult.ignored;
                      },
                      child: TextField(
                        controller: _textCtrl,
                        focusNode: _focusNode,
                        enabled: widget.enabled,
                        textAlign: TextAlign.right,
                        style: TextStyle(
                          fontSize: 11,
                          fontFamily: 'Consolas',
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: _modified
                              ? WorkspaceTokens.primaryText(dark)
                              : WorkspaceTokens.secondaryText(dark),
                        ),
                        decoration: const InputDecoration(
                          isCollapsed: true,
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.zero,
                        ),
                        onSubmitted: (_) {
                          _commitText();
                          _focusNode.unfocus();
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 2),
            // Custom ultra-responsive macOS slider
            LayoutBuilder(
              builder: (context, constraints) {
                final trackW = math.max(constraints.maxWidth, 24.0);
                const thumbR = 8.5;
                final usableW = math.max(trackW - thumbR * 2, 1.0);

                void updateAt(double dx) {
                  if (!widget.enabled) return;
                  final u = ((dx - thumbR) / usableW).clamp(0.0, 1.0);
                  double next = _fromNorm(u);
                  // Gentle magnetic snap near default value (zero)
                  if ((u - defNorm).abs() < 0.012 && _bipolar) {
                    next = widget.defaultValue;
                  }
                  if ((next - widget.value).abs() > 1e-6) {
                    widget.onChanged(next);
                  }
                }

                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onDoubleTap: _resetValue,
                  onHorizontalDragStart: widget.enabled
                      ? (d) {
                          setState(() => _dragging = true);
                          widget.onChangeStart?.call();
                          updateAt(d.localPosition.dx);
                        }
                      : null,
                  onHorizontalDragUpdate: widget.enabled
                      ? (d) => updateAt(d.localPosition.dx)
                      : null,
                  onHorizontalDragEnd: widget.enabled
                      ? (_) {
                          setState(() => _dragging = false);
                          widget.onChangeEnd?.call();
                        }
                      : null,
                  onTapDown: widget.enabled
                      ? (d) {
                          widget.onChangeStart?.call();
                          updateAt(d.localPosition.dx);
                          widget.onChangeEnd?.call();
                        }
                      : null,
                  child: SizedBox(
                    height: 20,
                    width: trackW,
                    child: CustomPaint(
                      painter: _MacSliderPainter(
                        norm: norm,
                        defNorm: defNorm,
                        bipolar: _bipolar,
                        dark: dark,
                        dragging: _dragging,
                        modified: _modified,
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _MacSliderPainter extends CustomPainter {
  final double norm;
  final double defNorm;
  final bool bipolar;
  final bool dark;
  final bool dragging;
  final bool modified;

  _MacSliderPainter({
    required this.norm,
    required this.defNorm,
    required this.bipolar,
    required this.dark,
    required this.dragging,
    required this.modified,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const thumbR = 8.5;
    final cy = size.height * 0.5;
    final left = thumbR;
    final right = size.width - thumbR;
    final usable = math.max(right - left, 1.0);
    final thumbX = left + norm * usable;
    final zeroX = left + defNorm * usable;

    // Track background
    final trackRect = RRect.fromRectAndRadius(
      Rect.fromLTRB(left, cy - 1.5, right, cy + 1.5),
      const Radius.circular(1.5),
    );
    canvas.drawRRect(
      trackRect,
      Paint()..color = WorkspaceTokens.sliderTrack(dark),
    );

    // Subtle champagne-gold active fill segment (from zero or left)
    if (modified) {
      final xA = bipolar ? math.min(zeroX, thumbX) : left;
      final xB = bipolar ? math.max(zeroX, thumbX) : thumbX;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(xA, cy - 1.5, xB, cy + 1.5),
          const Radius.circular(1.5),
        ),
        Paint()..color = WorkspaceTokens.gold.withValues(alpha: 0.78),
      );
    }

    // Center default tick mark
    if (bipolar) {
      canvas.drawRect(
        Rect.fromCenter(center: Offset(zeroX, cy), width: 1.0, height: 6.0),
        Paint()
          ..color = (dark ? Colors.white : Colors.black).withValues(alpha: 0.30),
      );
    }

    // Authentic macOS Tahoe 26 Liquid Glass horizontal capsule thumb
    final pillW = dragging ? 19.0 : 16.5;
    final pillH = dragging ? 11.4 : 10.2;
    final pillRect = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset(thumbX, cy), width: pillW, height: pillH),
      Radius.circular(pillH * 0.5),
    );
    // Soft contact shadow
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
            center: Offset(thumbX, cy + 1.4),
            width: pillW + 1.0,
            height: pillH + 1.0),
        Radius.circular((pillH + 1.0) * 0.5),
      ),
      Paint()
        ..color = Colors.black.withValues(alpha: dark ? 0.50 : 0.28)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.8),
    );
    // Crisp glass pill body with vertical specular gradient
    canvas.drawRRect(
      pillRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: dragging
              ? [
                  Colors.white.withValues(alpha: 0.96),
                  const Color(0xFFE6E6EC).withValues(alpha: 0.88),
                ]
              : [
                  const Color(0xFFFAFAFC),
                  const Color(0xFFE4E4EA),
                ],
        ).createShader(pillRect.outerRect),
    );
    // Delicate specular rim highlight (gold when actively dragging)
    canvas.drawRRect(
      pillRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = dragging ? 1.25 : 0.75
        ..color = dragging
            ? WorkspaceTokens.gold
            : Colors.white.withValues(alpha: dark ? 0.85 : 0.95),
    );
  }

  @override
  bool shouldRepaint(covariant _MacSliderPainter old) =>
      old.norm != norm ||
      old.defNorm != defNorm ||
      old.dark != dark ||
      old.dragging != dragging ||
      old.modified != modified;
}

/// Collapsible Inspector section header matching `workspace-a.png`.
class PhosGroupBox extends StatelessWidget {
  final String title;
  final bool expanded;
  final bool modified;
  final VoidCallback onToggle;
  final VoidCallback onReset;
  final Widget? trailingAction;
  final Widget child;

  const PhosGroupBox({
    super.key,
    required this.title,
    required this.expanded,
    required this.modified,
    required this.onToggle,
    required this.onReset,
    this.trailingAction,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: WorkspaceTokens.hairline(dark), width: 0.6),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 34,
            child: Row(
              children: [
                Expanded(
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onToggle,
                      child: Row(
                        children: [
                          Icon(
                            expanded
                                ? Icons.keyboard_arrow_down_rounded
                                : Icons.keyboard_arrow_right_rounded,
                            size: 14,
                            color: WorkspaceTokens.secondaryText(dark),
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: WorkspaceTokens.textGroup,
                                fontWeight: FontWeight.w600,
                                color: WorkspaceTokens.primaryText(dark),
                              ),
                            ),
                          ),
                          if (modified) ...[
                            const SizedBox(width: 5),
                            Container(
                              width: 4,
                              height: 4,
                              decoration: const BoxDecoration(
                                color: WorkspaceTokens.gold,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                ?trailingAction,
                Tooltip(
                  message: '复位 $title',
                  child: MouseRegion(
                    cursor: modified
                        ? SystemMouseCursors.click
                        : SystemMouseCursors.basic,
                    child: GestureDetector(
                      onTap: modified ? onReset : null,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          Icons.refresh_rounded,
                          size: 13.5,
                          color: WorkspaceTokens.secondaryText(dark)
                              .withValues(alpha: modified ? 0.9 : 0.30),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (expanded) ...[
            child,
            const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }
}

/// Sleek macOS darkroom segmented control (matching `export.png` & `ai-preview.png`).
class PhosSegmentedControl extends StatelessWidget {
  final List<String> labels;
  final int selectedIndex;
  final ValueChanged<int> onChanged;
  final double height;

  const PhosSegmentedControl({
    super.key,
    required this.labels,
    required this.selectedIndex,
    required this.onChanged,
    this.height = 26,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      height: height,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: dark ? const Color(0x99202024) : const Color(0x20000000),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: WorkspaceTokens.hairline(dark), width: 0.6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: List.generate(labels.length, (i) {
          final sel = i == selectedIndex;
          return Expanded(
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => onChanged(i),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 140),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  decoration: BoxDecoration(
                    color: sel
                        ? (dark ? const Color(0xFF44444A) : Colors.white)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(5),
                    boxShadow: sel
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.25),
                              blurRadius: 4,
                              offset: const Offset(0, 1),
                            ),
                          ]
                        : null,
                  ),
                  child: Text(
                    labels[i],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: sel ? FontWeight.w600 : FontWeight.w400,
                      color: sel
                          ? WorkspaceTokens.primaryText(dark)
                          : WorkspaceTokens.secondaryText(dark),
                    ),
                  ),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }
}

/// Crisp macOS darkroom checkbox matching `export.png` & `mask-linear.png`.
class PhosCheckbox extends StatelessWidget {
  final bool value;
  final String label;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  const PhosCheckbox({
    super.key,
    required this.value,
    required this.label,
    this.enabled = true,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Opacity(
      opacity: enabled ? 1.0 : 0.42,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: enabled ? () => onChanged(!value) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  width: 15,
                  height: 15,
                  decoration: BoxDecoration(
                    color: value
                        ? (dark ? const Color(0xFF4A4A52) : WorkspaceTokens.gold)
                        : (dark ? const Color(0x66222226) : const Color(0x18000000)),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: value
                          ? (dark
                              ? Colors.white.withValues(alpha: 0.35)
                              : WorkspaceTokens.gold)
                          : WorkspaceTokens.hairline(dark),
                      width: 0.8,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: value
                      ? const Icon(Icons.check_rounded, size: 11, color: Colors.white)
                      : null,
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: WorkspaceTokens.primaryText(dark),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
