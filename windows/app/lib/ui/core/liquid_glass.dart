import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'workspace_tokens.dart';

/// Preloaded GPU fragment program for macOS Tahoe 26 Liquid Glass optical rendering.
class LiquidGlassShaders {
  static ui.FragmentProgram? _program;
  static bool _attempted = false;

  static ui.FragmentProgram? get program => _program;

  static Future<void> preload() async {
    if (_attempted) return;
    _attempted = true;
    try {
      _program = await ui.FragmentProgram.fromAsset('shaders/liquid_glass.frag');
    } catch (_) {
      _program = null;
    }
  }
}

/// Saturation + vibrancy boost matrix applied to the blurred backdrop behind Liquid Glass,
/// recreating Apple NSGlassEffectView's luminous backlit color glow rather than flat gray blur.
List<double> _vibrancyMatrix(double sat, double brightnessOffset) {
  final inv = 1.0 - sat;
  final r = 0.2126 * inv;
  final g = 0.7152 * inv;
  final b = 0.0722 * inv;
  return <double>[
    r + sat, g, b, 0, brightnessOffset,
    r, g + sat, b, 0, brightnessOffset,
    r, g, b + sat, 0, brightnessOffset,
    0, 0, 0, 1, 0,
  ];
}

enum LiquidGlassVariant {
  /// Large floating workspace panels (Browser, Inspector, Filmstrip, Modal Sheets)
  panel,

  /// Top toolbar floating capsules & vertical right tool rail
  capsule,

  /// Interactive small pill / button / active tab
  pill,

  /// Recessed dark glass well (Histogram, Search field, Curve backdrop)
  recessed,
}

/// True GPU Liquid Glass container:
/// Layer 1: BackdropFilter with vibrancy-boosted optical Gaussian blur of the live photo underneath.
/// Layer 2: Custom GLSL FragmentShader (`shaders/liquid_glass.frag`) rendering curved meniscus bevel,
///          directional Fresnel specular edge rim, subtle chromatic edge dispersion, micro-grain,
///          and live pointer-tracking liquid specular illumination.
class LiquidGlassSurface extends StatefulWidget {
  final Widget child;
  final double borderRadius;
  final LiquidGlassVariant variant;
  final bool selected;
  final bool interactive;
  final EdgeInsetsGeometry? padding;
  final double? width;
  final double? height;
  final double? customOpacity;
  final double? customBlur;

  const LiquidGlassSurface({
    super.key,
    required this.child,
    this.borderRadius = WorkspaceTokens.panelRadius,
    this.variant = LiquidGlassVariant.panel,
    this.selected = false,
    this.interactive = true,
    this.padding,
    this.width,
    this.height,
    this.customOpacity,
    this.customBlur,
  });

  @override
  State<LiquidGlassSurface> createState() => _LiquidGlassSurfaceState();
}

class _LiquidGlassSurfaceState extends State<LiquidGlassSurface>
    with SingleTickerProviderStateMixin {
  Offset _pointer = const Offset(-200, -200);
  late final AnimationController _hoverAnim;

  @override
  void initState() {
    super.initState();
    _hoverAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
      reverseDuration: const Duration(milliseconds: 280),
    );
  }

  @override
  void dispose() {
    _hoverAnim.dispose();
    super.dispose();
  }

  double get _blurSigma {
    if (widget.customBlur != null) return widget.customBlur!;
    return switch (widget.variant) {
      LiquidGlassVariant.panel => 28.0,
      LiquidGlassVariant.capsule => 24.0,
      LiquidGlassVariant.pill => 16.0,
      LiquidGlassVariant.recessed => 10.0,
    };
  }

  double get _elevation {
    return switch (widget.variant) {
      LiquidGlassVariant.recessed => 0.0,
      LiquidGlassVariant.panel => 1.0,
      LiquidGlassVariant.pill => 1.4,
      LiquidGlassVariant.capsule => 2.0,
    };
  }

  double _bodyOpacity(bool dark) {
    if (widget.customOpacity != null) return widget.customOpacity!;
    return switch (widget.variant) {
      LiquidGlassVariant.panel => dark ? 0.58 : 0.68,
      LiquidGlassVariant.capsule => dark ? 0.48 : 0.58,
      LiquidGlassVariant.pill => dark ? 0.40 : 0.50,
      LiquidGlassVariant.recessed => dark ? 0.72 : 0.62,
    };
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final radius = BorderRadius.circular(widget.borderRadius);
    final blur = _blurSigma;
    final satBoost = dark ? 1.32 : 1.24;
    final brightShift = dark ? -6.0 : 8.0;

    final imageFilter = ui.ImageFilter.compose(
      outer: ColorFilter.matrix(_vibrancyMatrix(satBoost, brightShift)),
      inner: ui.ImageFilter.blur(
        sigmaX: blur,
        sigmaY: blur,
        tileMode: ui.TileMode.mirror,
      ),
    );

    final shadows = switch (widget.variant) {
      LiquidGlassVariant.panel => [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.46 : 0.16),
            blurRadius: 32,
            spreadRadius: -4,
            offset: const Offset(0, 14),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.24 : 0.08),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      LiquidGlassVariant.capsule => [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.42 : 0.15),
            blurRadius: 22,
            spreadRadius: -3,
            offset: const Offset(0, 8),
          ),
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.22 : 0.07),
            blurRadius: 5,
            offset: const Offset(0, 1),
          ),
        ],
      LiquidGlassVariant.pill => [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.28 : 0.10),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      LiquidGlassVariant.recessed => const <BoxShadow>[],
    };

    Widget body = Container(
      width: widget.width,
      height: widget.height,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: shadows,
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: BackdropFilter(
          filter: imageFilter,
          child: AnimatedBuilder(
            animation: _hoverAnim,
            builder: (context, child) {
              return CustomPaint(
                painter: _LiquidGlassPainter(
                  program: LiquidGlassShaders.program,
                  radius: widget.borderRadius,
                  dark: dark,
                  selected: widget.selected,
                  hover: widget.interactive ? _hoverAnim.value : 0.0,
                  pointer: _pointer,
                  elevation: _elevation,
                  opacity: _bodyOpacity(dark),
                ),
                child: child,
              );
            },
            child: widget.padding != null
                ? Padding(padding: widget.padding!, child: widget.child)
                : widget.child,
          ),
        ),
      ),
    );

    if (widget.interactive) {
      body = MouseRegion(
        onEnter: (e) {
          _pointer = e.localPosition;
          _hoverAnim.forward();
        },
        onHover: (e) {
          if ((e.localPosition - _pointer).distanceSquared > 9) {
            setState(() => _pointer = e.localPosition);
          }
        },
        onExit: (_) => _hoverAnim.reverse(),
        child: body,
      );
    }

    return body;
  }
}

class _LiquidGlassPainter extends CustomPainter {
  final ui.FragmentProgram? program;
  final double radius;
  final bool dark;
  final bool selected;
  final double hover;
  final Offset pointer;
  final double elevation;
  final double opacity;

  _LiquidGlassPainter({
    required this.program,
    required this.radius,
    required this.dark,
    required this.selected,
    required this.hover,
    required this.pointer,
    required this.elevation,
    required this.opacity,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    if (program != null) {
      final shader = program!.fragmentShader();
      shader.setFloat(0, size.width);
      shader.setFloat(1, size.height);
      shader.setFloat(2, radius);
      shader.setFloat(3, dark ? 1.0 : 0.0);
      shader.setFloat(4, selected ? 1.0 : 0.0);
      shader.setFloat(5, hover);
      shader.setFloat(6, pointer.dx);
      shader.setFloat(7, pointer.dy);
      shader.setFloat(8, elevation);
      shader.setFloat(9, opacity);
      canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
      return;
    }

    // Fallback painter (e.g. inside headless Flutter widget tests without GPU shaders)
    final rrect = RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius));
    final fillColor = selected
        ? Color.lerp(
            dark ? const Color(0xFF141417) : const Color(0xFFF6F6F9),
            WorkspaceTokens.gold,
            0.22,
          )!
            .withValues(alpha: opacity)
        : (dark ? const Color(0xFF121215) : const Color(0xFFF8F8FB))
            .withValues(alpha: opacity);

    canvas.drawRRect(rrect, Paint()..color = fillColor);

    // Directional Fresnel top-left rim gradient fallback
    final borderPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = selected ? 1.1 : 0.85
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: selected
            ? [
                WorkspaceTokens.goldBright.withValues(alpha: 0.78),
                WorkspaceTokens.gold.withValues(alpha: 0.25),
                WorkspaceTokens.gold.withValues(alpha: 0.50),
              ]
            : [
                Colors.white.withValues(alpha: dark ? 0.34 : 0.75),
                Colors.white.withValues(alpha: dark ? 0.06 : 0.20),
                Colors.white.withValues(alpha: dark ? 0.16 : 0.45),
              ],
      ).createShader(Offset.zero & size);
    canvas.drawRRect(rrect.deflate(0.45), borderPaint);
  }

  @override
  bool shouldRepaint(covariant _LiquidGlassPainter old) =>
      old.program != program ||
      old.radius != radius ||
      old.dark != dark ||
      old.selected != selected ||
      old.hover != hover ||
      old.pointer != pointer ||
      old.elevation != elevation ||
      old.opacity != opacity;
}

/// Crisp macOS Tahoe icon button for top capsules and vertical right rail.
class LiquidGlassIconButton extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final bool selected;
  final bool enabled;
  final double size;
  final double iconSize;
  final VoidCallback? onPressed;

  const LiquidGlassIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    this.selected = false,
    this.enabled = true,
    this.size = 28,
    this.iconSize = 15,
    this.onPressed,
  });

  @override
  State<LiquidGlassIconButton> createState() => _LiquidGlassIconButtonState();
}

class _LiquidGlassIconButtonState extends State<LiquidGlassIconButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final active = widget.enabled && widget.onPressed != null;
    final scale = !active
        ? 1.0
        : _pressed
            ? 0.92
            : _hovered
                ? 1.06
                : 1.0;

    final fg = !active
        ? WorkspaceTokens.secondaryText(dark).withValues(alpha: 0.35)
        : widget.selected
            ? WorkspaceTokens.gold
            : WorkspaceTokens.primaryText(dark).withValues(alpha: 0.92);

    final bg = !active
        ? Colors.transparent
        : _pressed
            ? (widget.selected ? WorkspaceTokens.gold : Colors.white)
                .withValues(alpha: 0.20)
            : widget.selected
                ? WorkspaceTokens.gold.withValues(alpha: 0.16)
                : _hovered
                    ? (dark ? Colors.white : Colors.black).withValues(alpha: 0.09)
                    : Colors.transparent;

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: active ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: active ? (_) => setState(() => _pressed = true) : null,
          onTapUp: active
              ? (_) {
                  setState(() => _pressed = false);
                  widget.onPressed?.call();
                }
              : null,
          onTapCancel: () => setState(() => _pressed = false),
          child: AnimatedScale(
            scale: scale,
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOutCubic,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(8),
                border: widget.selected
                    ? Border.all(
                        color: WorkspaceTokens.gold.withValues(alpha: 0.42),
                        width: 0.7,
                      )
                    : null,
              ),
              alignment: Alignment.center,
              child: Icon(widget.icon, size: widget.iconSize, color: fg),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact Liquid Glass pill button (AI修图, 预设, 导出, etc.).
class LiquidGlassButton extends StatefulWidget {
  final Widget child;
  final VoidCallback? onPressed;
  final bool selected;
  final bool prominent;
  final bool enabled;
  final String? tooltip;
  final EdgeInsetsGeometry padding;
  final double radius;
  final double? height;

  const LiquidGlassButton({
    super.key,
    required this.child,
    this.onPressed,
    this.selected = false,
    this.prominent = false,
    this.enabled = true,
    this.tooltip,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    this.radius = 8,
    this.height,
  });

  @override
  State<LiquidGlassButton> createState() => _LiquidGlassButtonState();
}

class _LiquidGlassButtonState extends State<LiquidGlassButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final active = widget.enabled && widget.onPressed != null;
    final scale = !active
        ? 1.0
        : _pressed
            ? 0.96
            : _hovered
                ? 1.025
                : 1.0;

    final Color bg;
    final Color border;
    if (widget.prominent) {
      bg = WorkspaceTokens.gold.withValues(alpha: active ? (_hovered ? 0.94 : 0.85) : 0.35);
      border = WorkspaceTokens.goldBright.withValues(alpha: 0.7);
    } else if (widget.selected) {
      bg = WorkspaceTokens.gold.withValues(alpha: dark ? 0.22 : 0.20);
      border = WorkspaceTokens.gold.withValues(alpha: 0.58);
    } else {
      bg = (dark ? Colors.white : Colors.black)
          .withValues(alpha: _hovered && active ? 0.13 : 0.07);
      border = (dark ? Colors.white : Colors.black)
          .withValues(alpha: _hovered && active ? 0.22 : 0.11);
    }

    Widget btn = MouseRegion(
      cursor: active ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: active ? (_) => setState(() => _pressed = true) : null,
        onTapUp: active
            ? (_) {
                setState(() => _pressed = false);
                widget.onPressed?.call();
              }
            : null,
        onTapCancel: () => setState(() => _pressed = false),
        child: AnimatedScale(
          scale: scale,
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
          child: AnimatedOpacity(
            opacity: active ? 1.0 : 0.40,
            duration: const Duration(milliseconds: 120),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              height: widget.height,
              padding: widget.padding,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(widget.radius),
                border: Border.all(color: border, width: 0.75),
              ),
              child: DefaultTextStyle.merge(
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w500,
                  color: widget.prominent
                      ? const Color(0xFF141416)
                      : WorkspaceTokens.primaryText(dark),
                ),
                child: IconTheme.merge(
                  data: IconThemeData(
                    size: 13,
                    color: widget.prominent
                        ? const Color(0xFF141416)
                        : widget.selected
                            ? WorkspaceTokens.gold
                            : WorkspaceTokens.primaryText(dark),
                  ),
                  child: widget.child,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      btn = Tooltip(message: widget.tooltip!, child: btn);
    }
    return btn;
  }
}

/// Exact macOS `WorkspaceModeSwitch` ("A 沉浸" | "B 选片"):
/// Translucent glass pill track with spring-animated Liquid Glass active capsule
/// featuring gelatinous liquid swell (scaleX 1.12, scaleY 1.08) during transition.
class LiquidGlassModeSwitch extends StatefulWidget {
  final int selectedIndex;
  final List<String> labels;
  final List<String> tooltips;
  final ValueChanged<int> onChanged;

  const LiquidGlassModeSwitch({
    super.key,
    required this.selectedIndex,
    required this.labels,
    this.tooltips = const [],
    required this.onChanged,
  });

  @override
  State<LiquidGlassModeSwitch> createState() => _LiquidGlassModeSwitchState();
}

class _LiquidGlassModeSwitchState extends State<LiquidGlassModeSwitch>
    with TickerProviderStateMixin {
  late final AnimationController _travel;
  late final AnimationController _swell;
  int? _hoveredIndex;

  @override
  void initState() {
    super.initState();
    _travel = AnimationController.unbounded(
      vsync: this,
      value: widget.selectedIndex.toDouble(),
    );
    _swell = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    );
  }

  @override
  void didUpdateWidget(covariant LiquidGlassModeSwitch old) {
    super.didUpdateWidget(old);
    if (old.selectedIndex != widget.selectedIndex) {
      const spring = SpringDescription(mass: 1.0, stiffness: 420.0, damping: 32.0);
      final sim = SpringSimulation(
          spring, _travel.value, widget.selectedIndex.toDouble(), 0.0);
      _travel.animateWith(sim);
      _swell.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _travel.dispose();
    _swell.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    const totalWidth = 152.0;
    const totalHeight = 32.0;
    final segWidth = totalWidth / widget.labels.length;

    return LiquidGlassSurface(
      width: totalWidth,
      height: totalHeight,
      borderRadius: totalHeight / 2,
      variant: LiquidGlassVariant.capsule,
      customOpacity: dark ? 0.36 : 0.42,
      child: Stack(
        children: [
          // Gelatinous spring-animated Liquid Glass active pill
          AnimatedBuilder(
            animation: Listenable.merge([_travel, _swell]),
            builder: (context, child) {
              final t = _swell.value;
              // Peak swell around t = 0.35, relax smoothly to 1.0
              final pulse = t < 0.35
                  ? (t / 0.35)
                  : (1.0 - ((t - 0.35) / 0.65)).clamp(0.0, 1.0);
              final sx = 1.0 + 0.11 * pulse;
              final sy = 1.0 + 0.07 * pulse;
              final pos = _travel.value.clamp(0.0, (widget.labels.length - 1).toDouble());
              return Positioned(
                left: pos * segWidth + 2,
                top: 2,
                width: segWidth - 4,
                height: totalHeight - 4,
                child: Transform.scale(
                  scaleX: sx,
                  scaleY: sy,
                  child: child,
                ),
              );
            },
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular((totalHeight - 4) / 2),
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color.lerp(
                      dark ? const Color(0xFF28282C) : const Color(0xFFFFFFFF),
                      WorkspaceTokens.gold,
                      0.14,
                    )!
                        .withValues(alpha: dark ? 0.88 : 0.92),
                    Color.lerp(
                      dark ? const Color(0xFF1A1A1E) : const Color(0xFFF0EFEA),
                      WorkspaceTokens.gold,
                      0.09,
                    )!
                        .withValues(alpha: dark ? 0.85 : 0.88),
                  ],
                ),
                border: Border.all(
                  color: WorkspaceTokens.gold.withValues(alpha: 0.56),
                  width: 0.75,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: dark ? 0.32 : 0.12),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ],
              ),
            ),
          ),
          // Segment buttons
          Row(
            children: List.generate(widget.labels.length, (i) {
              final active = i == widget.selectedIndex;
              final hovered = _hoveredIndex == i && !active;
              Widget btn = MouseRegion(
                cursor: SystemMouseCursors.click,
                onEnter: (_) => setState(() => _hoveredIndex = i),
                onExit: (_) => setState(() => _hoveredIndex = null),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => widget.onChanged(i),
                  child: Container(
                    width: segWidth,
                    height: totalHeight,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(totalHeight / 2),
                      color: hovered
                          ? (dark ? Colors.white : Colors.black)
                              .withValues(alpha: 0.07)
                          : Colors.transparent,
                    ),
                    child: Text(
                      widget.labels[i],
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                        color: active
                            ? WorkspaceTokens.primaryText(dark)
                            : WorkspaceTokens.primaryText(dark)
                                .withValues(alpha: 0.78),
                        shadows: dark
                            ? const [
                                Shadow(
                                  color: Color(0x66000000),
                                  blurRadius: 4,
                                )
                              ]
                            : null,
                      ),
                    ),
                  ),
                ),
              );
              if (i < widget.tooltips.length) {
                btn = Tooltip(message: widget.tooltips[i], child: btn);
              }
              return btn;
            }),
          ),
        ],
      ),
    );
  }
}
