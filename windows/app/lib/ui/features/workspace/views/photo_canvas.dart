import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../../../../data/services/localization_service.dart';
import '../../../../domain/models/edit_params.dart';
import '../../../core/liquid_glass.dart';
import '../../../core/workspace_tokens.dart';
import '../view_models/workspace_view_model.dart';

/// Live GPU-textured Photo Canvas with:
/// - Edge-to-edge full-bleed immersion in Mode A (`A 沉浸`), safe viewport in Mode B (`B 选片`)
/// - Direct `Texture(textureId: vm.mainTextureId)` composited underneath all Liquid Glass panels!
/// - Smooth scroll-wheel zoom, drag pan, double-click 1:1 toggle
/// - Split comparison draggable divider
/// - Interactive Crop & Straighten overlay
/// - Interactive Guided Upright lines
/// - STRICT Mask-tab-only Linear 3-line / Radial / Brush overlays (matching `mask-linear.png`)
/// - Grid (G) / Compare (C) / Survey (N) multi-view modes
class PhotoCanvas extends StatefulWidget {
  final WorkspaceViewModel vm;
  final Rect safeRect;

  const PhotoCanvas({
    super.key,
    required this.vm,
    required this.safeRect,
  });

  @override
  State<PhotoCanvas> createState() => _PhotoCanvasState();
}

class _PhotoCanvasState extends State<PhotoCanvas> {
  String? _activeHandle; // 'linear_p0', 'linear_p1', 'linear_mid', 'radial_center', 'radial_rx', 'radial_ry', 'crop_*'
  Offset? _lastPointer;
  Offset? _brushCursor;
  BrushStroke? _activeStroke;
  UprightGuide? _draftGuide;

  WorkspaceViewModel get vm => widget.vm;

  Rect _computeImageRect(Size canvasSize) {
    final iw = (vm.renderedWidth > 0 ? vm.renderedWidth : vm.currentImageInfo.width)
        .toDouble();
    final ih = (vm.renderedHeight > 0 ? vm.renderedHeight : vm.currentImageInfo.height)
        .toDouble();
    if (iw <= 0 || ih <= 0) return widget.safeRect;

    final targetBox = (vm.usesFill && !vm.cropMode && vm.workspaceMode == WorkspaceMode.immersive)
        ? Offset.zero & canvasSize
        : widget.safeRect;

    double scale;
    if (vm.oneToOne) {
      scale = 1.0 / MediaQuery.of(context).devicePixelRatio;
    } else if (vm.usesFill && !vm.cropMode && vm.workspaceMode == WorkspaceMode.immersive) {
      scale = math.max(targetBox.width / iw, targetBox.height / ih) * vm.zoomFactor;
    } else {
      scale = math.min(targetBox.width / iw, targetBox.height / ih) * vm.zoomFactor;
    }

    final dw = iw * scale;
    final dh = ih * scale;
    final cx = targetBox.center.dx + vm.panOffset.dx;
    final cy = targetBox.center.dy + vm.panOffset.dy;
    return Rect.fromCenter(center: Offset(cx, cy), width: dw, height: dh);
  }

  Offset _toNorm(Offset local, Rect imgRect) {
    final nx = ((local.dx - imgRect.left) / math.max(imgRect.width, 1.0)).clamp(0.0, 1.0);
    final ny = ((local.dy - imgRect.top) / math.max(imgRect.height, 1.0)).clamp(0.0, 1.0);
    return Offset(nx, ny);
  }

  Offset _fromNorm(double nx, double ny, Rect imgRect) {
    return Offset(imgRect.left + nx * imgRect.width, imgRect.top + ny * imgRect.height);
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;

    if (vm.displayMode == CanvasDisplayMode.grid && vm.items.isNotEmpty) {
      return _buildGridView(dark);
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        if (!vm.hasPhoto) {
          return _buildEmptyState(dark, size);
        }

        final imgRect = _computeImageRect(size);
        final showMasks = vm.isMaskMenuActive && vm.selectedMask != null;

        return Listener(
          onPointerSignal: (signal) {
            if (signal is PointerScrollEvent) {
              final factor = signal.scrollDelta.dy < 0 ? 1.12 : (1.0 / 1.12);
              vm.oneToOne = false;
              vm.canvasViewMode = CanvasViewMode.manual;
              vm.zoomFactor = (vm.zoomFactor * factor).clamp(0.35, 8.0);
              vm.refresh();
            }
          },
          onPointerHover: (e) {
            if (showMasks && vm.maskTool != MaskTool.position) {
              setState(() => _brushCursor = e.localPosition);
            } else if (_brushCursor != null) {
              setState(() => _brushCursor = null);
            }
          },
          child: MouseRegion(
            cursor: _resolveCursor(showMasks),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onDoubleTap: () {
                if (vm.cropMode) return;
                vm.oneToOne = !vm.oneToOne;
                if (!vm.oneToOne) {
                  vm.zoomFactor = 1.0;
                  vm.panOffset = Offset.zero;
                  vm.canvasViewMode = CanvasViewMode.automatic;
                }
                vm.requestRender(interactive: false);
                vm.refresh();
              },
              onTapUp: (details) {
                if (vm.whiteBalancePicker ||
                    vm.pointColorPicker ||
                    vm.bokehFocusPicker) {
                  final n = _toNorm(details.localPosition, imgRect);
                  vm.handleCanvasColorPick(n.dx, n.dy);
                }
              },
              onPanStart: (d) => _onPanStart(d.localPosition, imgRect, showMasks),
              onPanUpdate: (d) => _onPanUpdate(d.localPosition, d.delta, imgRect, showMasks),
              onPanEnd: (_) => _onPanEnd(showMasks),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Container(color: WorkspaceTokens.canvasBg(dark)),

                  // Live GPU Photo Texture rendered by PhosEngine.dll!
                  if (vm.mainTextureId >= 0 && vm.renderedWidth > 0)
                    Positioned.fromRect(
                      rect: imgRect,
                      child: Texture(
                        textureId: vm.mainTextureId,
                        filterQuality: vm.oneToOne
                            ? FilterQuality.none
                            : FilterQuality.medium,
                      ),
                    ),

                  // Split comparison divider line & handle
                  if (vm.splitComparison)
                    _buildSplitDivider(imgRect),

                  // Crop & Rule-of-Thirds overlay
                  if (vm.cropMode)
                    CustomPaint(
                      painter: _CropOverlayPainter(
                        imgRect: imgRect,
                        cropX: vm.params.cropX,
                        cropY: vm.params.cropY,
                        cropW: vm.params.cropW,
                        cropH: vm.params.cropH,
                      ),
                    ),

                  // Guided Upright overlay
                  if (vm.guidedUprightActive)
                    CustomPaint(
                      painter: _UprightOverlayPainter(
                        imgRect: imgRect,
                        guides: vm.params.uprightGuides,
                        draft: _draftGuide,
                      ),
                    ),

                  // STRICT Mask-tab-only interactive overlays (linear 3-line / radial / brush cursor)
                  if (showMasks)
                    CustomPaint(
                      painter: _MaskOverlayPainter(
                        imgRect: imgRect,
                        mask: vm.selectedMask!,
                        brushCursor: vm.maskTool != MaskTool.position ? _brushCursor : null,
                        brushRadiusNorm: vm.brushRadius,
                        erasing: vm.maskTool == MaskTool.erase,
                      ),
                    ),

                  // Subtle active tool indicator pill (bottom-center above status bar)
                  if (vm.whiteBalancePicker ||
                      vm.pointColorPicker ||
                      vm.bokehFocusPicker ||
                      vm.guidedUprightActive)
                    Positioned(
                      bottom: vm.workspaceMode == WorkspaceMode.filmstrip ? 172 : 42,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: LiquidGlassSurface(
                          borderRadius: 16,
                          variant: LiquidGlassVariant.capsule,
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                          child: Text(
                            vm.whiteBalancePicker
                                ? tr('点击画面中性灰区域以取样白平衡 · Esc 退出')
                                : vm.pointColorPicker
                                    ? tr('点击画面任意颜色以建立点颜色取样 · Esc 退出')
                                    : vm.bokehFocusPicker
                                        ? tr('点击主体区域设定散景对焦深度 · Esc 退出')
                                        : tr('沿建筑垂直/水平线拖动绘制 2–4 条透视参考线'),
                            style: TextStyle(
                              fontSize: 11.5,
                              color: WorkspaceTokens.primaryText(dark),
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  MouseCursor _resolveCursor(bool showMasks) {
    if (vm.whiteBalancePicker || vm.pointColorPicker || vm.bokehFocusPicker) {
      return SystemMouseCursors.precise;
    }
    if (showMasks && vm.maskTool != MaskTool.position) {
      return SystemMouseCursors.precise;
    }
    if (vm.guidedUprightActive) return SystemMouseCursors.precise;
    if (vm.oneToOne || vm.zoomFactor > 1.05) return SystemMouseCursors.grab;
    return SystemMouseCursors.basic;
  }

  void _onPanStart(Offset pos, Rect imgRect, bool showMasks) {
    _lastPointer = pos;
    _activeHandle = null;

    if (vm.splitComparison) {
      final splitX = imgRect.left + vm.splitPosition * imgRect.width;
      if ((pos.dx - splitX).abs() < 18) {
        _activeHandle = 'split';
        return;
      }
    }

    if (vm.guidedUprightActive && vm.params.uprightGuides.length < 4) {
      final n = _toNorm(pos, imgRect);
      _draftGuide = UprightGuide(x0: n.dx, y0: 1.0 - n.dy, x1: n.dx, y1: 1.0 - n.dy);
      _activeHandle = 'upright';
      setState(() {});
      return;
    }

    if (vm.cropMode) {
      final cx0 = imgRect.left + vm.params.cropX * imgRect.width;
      final cy0 = imgRect.top + vm.params.cropY * imgRect.height;
      final cx1 = cx0 + vm.params.cropW * imgRect.width;
      final cy1 = cy0 + vm.params.cropH * imgRect.height;
      if ((pos - Offset(cx0, cy0)).distance < 20) {
        _activeHandle = 'crop_tl';
      } else if ((pos - Offset(cx1, cy0)).distance < 20) {
        _activeHandle = 'crop_tr';
      } else if ((pos - Offset(cx0, cy1)).distance < 20) {
        _activeHandle = 'crop_bl';
      } else if ((pos - Offset(cx1, cy1)).distance < 20) {
        _activeHandle = 'crop_br';
      } else if (Rect.fromLTRB(cx0, cy0, cx1, cy1).contains(pos)) {
        _activeHandle = 'crop_move';
      }
      if (_activeHandle != null) {
        vm.beginInteractiveEdit();
        return;
      }
    }

    if (showMasks) {
      final mask = vm.selectedMask!;
      if (vm.maskTool != MaskTool.position) {
        final n = _toNorm(pos, imgRect);
        final stroke = BrushStroke(
          pts: [
            [n.dx, n.dy],
          ],
          pressures: [1.0],
          radius: vm.brushRadius,
          feather: vm.brushFeather,
          erasing: vm.maskTool == MaskTool.erase,
          autoMask: vm.brushAutoMask,
        );
        if (vm.brushAutoMask && vm.maskTool == MaskTool.paint) {
          stroke.sampleRGB = vm.sampleCurrentColor(n.dx, n.dy);
        }
        _activeStroke = stroke;
        if (mask.kind == MaskKind.brush || mask.kind == MaskKind.depth) {
          mask.strokes.add(stroke);
        } else {
          mask.refinements.add(stroke);
        }
        _activeHandle = 'brush';
        vm.beginInteractiveEdit();
        vm.requestRender(interactive: true);
        return;
      }

      if (mask.kind == MaskKind.linear) {
        final p0 = _fromNorm(mask.x0, mask.y0, imgRect);
        final p1 = _fromNorm(mask.x1, mask.y1, imgRect);
        final mid = Offset((p0.dx + p1.dx) * 0.5, (p0.dy + p1.dy) * 0.5);
        if ((pos - p0).distance < 18) {
          _activeHandle = 'linear_p0';
        } else if ((pos - p1).distance < 18) {
          _activeHandle = 'linear_p1';
        } else if ((pos - mid).distance < 24) {
          _activeHandle = 'linear_mid';
        }
        if (_activeHandle != null) {
          vm.beginInteractiveEdit();
          return;
        }
      } else if (mask.kind == MaskKind.radial) {
        final center = _fromNorm(mask.x0, mask.y0, imgRect);
        final rx = (mask.radiusX ?? mask.radius) * imgRect.width;
        final ry = (mask.radiusY ?? mask.radius) * imgRect.height;
        final rightH = Offset(center.dx + rx, center.dy);
        final bottomH = Offset(center.dx, center.dy + ry);
        if ((pos - rightH).distance < 18) {
          _activeHandle = 'radial_rx';
        } else if ((pos - bottomH).distance < 18) {
          _activeHandle = 'radial_ry';
        } else if ((pos - center).distance < 24) {
          _activeHandle = 'radial_center';
        }
        if (_activeHandle != null) {
          vm.beginInteractiveEdit();
          return;
        }
      }
    }

    _activeHandle = 'pan';
  }

  void _onPanUpdate(Offset pos, Offset delta, Rect imgRect, bool showMasks) {
    final handle = _activeHandle;
    if (handle == null) return;

    if (handle == 'split') {
      vm.splitPosition =
          ((pos.dx - imgRect.left) / math.max(imgRect.width, 1.0)).clamp(0.05, 0.95);
      vm.requestRender(interactive: true);
      vm.refresh();
      return;
    }

    if (handle == 'upright' && _draftGuide != null) {
      final n = _toNorm(pos, imgRect);
      _draftGuide!.x1 = n.dx;
      _draftGuide!.y1 = 1.0 - n.dy;
      setState(() {});
      return;
    }

    if (handle.startsWith('crop_')) {
      final dx = delta.dx / math.max(imgRect.width, 1.0);
      final dy = delta.dy / math.max(imgRect.height, 1.0);
      vm.updateParams((p) {
        if (handle == 'crop_move') {
          p.cropX = (p.cropX + dx).clamp(0.0, 1.0 - p.cropW);
          p.cropY = (p.cropY + dy).clamp(0.0, 1.0 - p.cropH);
        } else if (handle == 'crop_tl') {
          final nx = (p.cropX + dx).clamp(0.0, p.cropX + p.cropW - 0.1);
          final ny = (p.cropY + dy).clamp(0.0, p.cropY + p.cropH - 0.1);
          p.cropW += p.cropX - nx;
          p.cropH += p.cropY - ny;
          p.cropX = nx;
          p.cropY = ny;
        } else if (handle == 'crop_tr') {
          p.cropW = (p.cropW + dx).clamp(0.1, 1.0 - p.cropX);
          final ny = (p.cropY + dy).clamp(0.0, p.cropY + p.cropH - 0.1);
          p.cropH += p.cropY - ny;
          p.cropY = ny;
        } else if (handle == 'crop_bl') {
          final nx = (p.cropX + dx).clamp(0.0, p.cropX + p.cropW - 0.1);
          p.cropW += p.cropX - nx;
          p.cropX = nx;
          p.cropH = (p.cropH + dy).clamp(0.1, 1.0 - p.cropY);
        } else if (handle == 'crop_br') {
          p.cropW = (p.cropW + dx).clamp(0.1, 1.0 - p.cropX);
          p.cropH = (p.cropH + dy).clamp(0.1, 1.0 - p.cropY);
        }
      });
      return;
    }

    if (handle == 'brush' && _activeStroke != null) {
      final n = _toNorm(pos, imgRect);
      setState(() => _brushCursor = pos);
      final pts = _activeStroke!.pts;
      if (pts.isEmpty ||
          (pts.last[0] - n.dx).abs() + (pts.last[1] - n.dy).abs() > 0.004) {
        pts.add([n.dx, n.dy]);
        _activeStroke!.pressures.add(1.0);
        vm.requestRender(interactive: true);
      }
      return;
    }

    if (showMasks && vm.selectedMask != null) {
      final mask = vm.selectedMask!;
      final n = _toNorm(pos, imgRect);
      if (handle == 'linear_p0') {
        vm.updateParams((_) {
          mask.x0 = n.dx;
          mask.y0 = n.dy;
        });
        return;
      }
      if (handle == 'linear_p1') {
        vm.updateParams((_) {
          mask.x1 = n.dx;
          mask.y1 = n.dy;
        });
        return;
      }
      if (handle == 'linear_mid') {
        final dx = delta.dx / math.max(imgRect.width, 1.0);
        final dy = delta.dy / math.max(imgRect.height, 1.0);
        vm.updateParams((_) {
          mask.x0 = (mask.x0 + dx).clamp(0.0, 1.0);
          mask.y0 = (mask.y0 + dy).clamp(0.0, 1.0);
          mask.x1 = (mask.x1 + dx).clamp(0.0, 1.0);
          mask.y1 = (mask.y1 + dy).clamp(0.0, 1.0);
        });
        return;
      }
      if (handle == 'radial_center') {
        vm.updateParams((_) {
          mask.x0 = n.dx;
          mask.y0 = n.dy;
        });
        return;
      }
      if (handle == 'radial_rx') {
        vm.updateParams((_) {
          mask.radiusX = (n.dx - mask.x0).abs().clamp(0.04, 0.95);
          mask.radius = math.max(mask.radiusX!, mask.radiusY ?? mask.radius);
        });
        return;
      }
      if (handle == 'radial_ry') {
        vm.updateParams((_) {
          mask.radiusY = (n.dy - mask.y0).abs().clamp(0.04, 0.95);
          mask.radius = math.max(mask.radiusX ?? mask.radius, mask.radiusY!);
        });
        return;
      }
    }

    if (handle == 'pan' && _lastPointer != null) {
      vm.panOffset += delta;
      _lastPointer = pos;
      vm.refresh();
    }
  }

  void _onPanEnd(bool showMasks) {
    final handle = _activeHandle;
    _activeHandle = null;
    _activeStroke = null;
    if (handle == 'upright' && _draftGuide != null) {
      final g = _draftGuide!;
      _draftGuide = null;
      if ((g.x1 - g.x0).abs() + (g.y1 - g.y0).abs() > 0.04) {
        vm.updateParams((p) => p.uprightGuides.add(g), commit: true);
      } else {
        setState(() {});
      }
      return;
    }
    if (handle == 'split') {
      vm.requestRender(interactive: false);
      return;
    }
    if (handle != null && handle != 'pan') {
      vm.endInteractiveEdit();
    }
  }

  Widget _buildSplitDivider(Rect imgRect) {
    final splitX = imgRect.left + vm.splitPosition * imgRect.width;
    return Positioned(
      left: splitX - 18,
      top: imgRect.top,
      width: 36,
      height: imgRect.height,
      child: IgnorePointer(
        child: Stack(
          alignment: Alignment.center,
          children: [
            Container(
              width: 1.5,
              color: Colors.white.withValues(alpha: 0.85),
            ),
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: const Color(0xCC161619),
                shape: BoxShape.circle,
                border: Border.all(color: WorkspaceTokens.gold, width: 1.2),
                boxShadow: const [
                  BoxShadow(color: Color(0x66000000), blurRadius: 8),
                ],
              ),
              child: const Icon(Icons.compare_arrows_rounded,
                  size: 16, color: Colors.white),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(bool dark, Size size) {
    return Container(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(-0.08, -0.15),
          radius: 1.05,
          colors: dark
              ? const [Color(0xFF1A191B), Color(0xFF0E0E10), Color(0xFF09090B)]
              : const [Color(0xFFEBEBEE), Color(0xFFDDDDE2)],
        ),
      ),
      alignment: Alignment.center,
      child: LiquidGlassSurface(
        width: 368,
        borderRadius: 22,
        variant: LiquidGlassVariant.panel,
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                boxShadow: [
                  BoxShadow(
                    color: WorkspaceTokens.gold.withValues(alpha: 0.22),
                    blurRadius: 20,
                    spreadRadius: 1,
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Image.asset(
                  'assets/phos_icon.png',
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => Container(
                    color: WorkspaceTokens.gold.withValues(alpha: 0.2),
                    child: const Icon(Icons.camera_rounded,
                        color: WorkspaceTokens.gold, size: 30),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Phos',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.6,
                color: WorkspaceTokens.primaryText(dark),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              tr('16-bit 线性浮点 D3D11 暗房 · 液态玻璃工作区'),
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12,
                color: WorkspaceTokens.secondaryText(dark),
              ),
            ),
            const SizedBox(height: 22),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                LiquidGlassButton(
                  prominent: true,
                  radius: 10,
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
                  onPressed: vm.pickAndOpenFolder,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.folder_open_rounded, size: 15),
                      const SizedBox(width: 7),
                      Text(tr('打开文件夹'),
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                LiquidGlassButton(
                  radius: 10,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
                  onPressed: vm.pickAndOpenFiles,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.photo_library_outlined, size: 15),
                      const SizedBox(width: 7),
                      Text(tr('打开照片')),
                    ],
                  ),
                ),
              ],
            ),
            if (vm.engineError != null) ...[
              const SizedBox(height: 14),
              Text(
                vm.engineError!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: WorkspaceTokens.error(dark)),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildGridView(bool dark) {
    final vis = vm.visibleIndices;
    return Container(
      color: WorkspaceTokens.canvasBg(dark),
      padding: EdgeInsets.fromLTRB(
        widget.safeRect.left,
        widget.safeRect.top,
        MediaQuery.of(context).size.width - widget.safeRect.right,
        MediaQuery.of(context).size.height - widget.safeRect.bottom,
      ),
      child: GridView.builder(
        padding: const EdgeInsets.all(14),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 210,
          crossAxisSpacing: 14,
          mainAxisSpacing: 14,
          childAspectRatio: 1.08,
        ),
        itemCount: vis.length,
        itemBuilder: (context, i) {
          final idx = vis[i];
          final item = vm.items[idx];
          final isCur = idx == vm.currentIndex;
          final thumb = vm.thumbnailFor(item);
          return MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: () => vm.selectPhoto(idx),
              onDoubleTap: () {
                vm.selectPhoto(idx);
                vm.displayMode = CanvasDisplayMode.single;
                vm.refresh();
              },
              child: LiquidGlassSurface(
                borderRadius: 12,
                variant: LiquidGlassVariant.panel,
                selected: isCur,
                padding: const EdgeInsets.all(8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(7),
                        child: thumb != null
                            ? RawImage(image: thumb, fit: BoxFit.cover)
                            : Container(
                                color: WorkspaceTokens.wellFill(dark),
                                child: const Icon(Icons.photo_outlined, size: 28),
                              ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      item.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: isCur ? FontWeight.w600 : FontWeight.w400,
                        color: WorkspaceTokens.primaryText(dark),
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
}

/// Renders exact macOS `mask-linear.png` 3-line gradient handle overlay, radial ellipse handles,
/// and live brush cursor ring — ONLY when active inspector category is Masks!
class _MaskOverlayPainter extends CustomPainter {
  final Rect imgRect;
  final PhotoMask mask;
  final Offset? brushCursor;
  final double brushRadiusNorm;
  final bool erasing;

  _MaskOverlayPainter({
    required this.imgRect,
    required this.mask,
    this.brushCursor,
    required this.brushRadiusNorm,
    required this.erasing,
  });

  Offset _pt(double nx, double ny) =>
      Offset(imgRect.left + nx * imgRect.width, imgRect.top + ny * imgRect.height);

  void _drawDashedLine(Canvas canvas, Offset a, Offset b, Paint paint) {
    final total = (b - a).distance;
    if (total < 1) return;
    final dir = (b - a) / total;
    const dash = 6.0;
    const gap = 5.0;
    double d = 0;
    while (d < total) {
      final p1 = a + dir * d;
      final p2 = a + dir * math.min(d + dash, total);
      canvas.drawLine(p1, p2, paint);
      d += dash + gap;
    }
  }

  void _drawHandleDot(Canvas canvas, Offset center, Color fill) {
    canvas.drawCircle(
      center,
      7.0,
      Paint()
        ..color = Colors.black.withValues(alpha: 0.45)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );
    canvas.drawCircle(center, 6.2, Paint()..color = Colors.white);
    canvas.drawCircle(center, 4.6, Paint()..color = fill);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (mask.kind == MaskKind.linear) {
      final p0 = _pt(mask.x0, mask.y0);
      final p1 = _pt(mask.x1, mask.y1);
      final mid = Offset((p0.dx + p1.dx) * 0.5, (p0.dy + p1.dy) * 0.5);
      final v = p1 - p0;
      final len = math.max(v.distance, 1.0);
      final perp = Offset(-v.dy / len, v.dx / len);
      final span = math.max(imgRect.width, imgRect.height) * 1.2;

      final linePaint = Paint()
        ..color = Colors.white.withValues(alpha: 0.78)
        ..strokeWidth = 1.0;

      canvas.save();
      canvas.clipRect(imgRect);
      _drawDashedLine(canvas, p0 - perp * span, p0 + perp * span, linePaint);
      _drawDashedLine(canvas, mid - perp * span, mid + perp * span, linePaint);
      _drawDashedLine(canvas, p1 - perp * span, p1 + perp * span, linePaint);
      canvas.restore();

      // Exact macOS `mask-linear.png` cyan outer pins + orange/white center pins!
      _drawHandleDot(canvas, p0, const Color(0xFF2CC5F6));
      _drawHandleDot(canvas, p1, const Color(0xFF2CC5F6));
      _drawHandleDot(canvas, mid - perp * 14, const Color(0xFFF39C38));
      _drawHandleDot(canvas, mid + perp * 14, Colors.white);
    } else if (mask.kind == MaskKind.radial) {
      final center = _pt(mask.x0, mask.y0);
      final rx = (mask.radiusX ?? mask.radius) * imgRect.width;
      final ry = (mask.radiusY ?? mask.radius) * imgRect.height;
      final outer = Rect.fromCenter(center: center, width: rx * 2, height: ry * 2);
      final innerScale = (1.0 - mask.feather).clamp(0.05, 0.98);
      final inner = Rect.fromCenter(
          center: center, width: rx * 2 * innerScale, height: ry * 2 * innerScale);

      canvas.drawOval(
        outer,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = Colors.white.withValues(alpha: 0.85),
      );
      canvas.drawOval(
        inner,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.9
          ..color = const Color(0xAA2CC5F6),
      );
      _drawHandleDot(canvas, center, const Color(0xFFF39C38));
      _drawHandleDot(canvas, Offset(center.dx + rx, center.dy), const Color(0xFF2CC5F6));
      _drawHandleDot(canvas, Offset(center.dx, center.dy + ry), const Color(0xFF2CC5F6));
    }

    if (brushCursor != null) {
      final rPx = brushRadiusNorm * math.min(imgRect.width, imgRect.height);
      canvas.drawCircle(
        brushCursor!,
        rPx,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3
          ..color = erasing ? const Color(0xFFFF6B6B) : WorkspaceTokens.goldBright,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MaskOverlayPainter old) => true;
}

class _CropOverlayPainter extends CustomPainter {
  final Rect imgRect;
  final double cropX, cropY, cropW, cropH;

  _CropOverlayPainter({
    required this.imgRect,
    required this.cropX,
    required this.cropY,
    required this.cropW,
    required this.cropH,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final crop = Rect.fromLTWH(
      imgRect.left + cropX * imgRect.width,
      imgRect.top + cropY * imgRect.height,
      cropW * imgRect.width,
      cropH * imgRect.height,
    );

    // Dim area outside crop box
    final path = Path()
      ..addRect(imgRect)
      ..addRect(crop)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(path, Paint()..color = Colors.black.withValues(alpha: 0.56));

    // Rule-of-thirds grid
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.35)
      ..strokeWidth = 0.7;
    for (int i = 1; i <= 2; i++) {
      final x = crop.left + crop.width * i / 3;
      final y = crop.top + crop.height * i / 3;
      canvas.drawLine(Offset(x, crop.top), Offset(x, crop.bottom), gridPaint);
      canvas.drawLine(Offset(crop.left, y), Offset(crop.right, y), gridPaint);
    }

    // Crisp gold-accented border & L-corners
    canvas.drawRect(
      crop,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3
        ..color = Colors.white.withValues(alpha: 0.9),
    );
    final cornerPaint = Paint()
      ..color = WorkspaceTokens.goldBright
      ..strokeWidth = 3.0
      ..strokeCap = StrokeCap.round;
    const arm = 16.0;
    for (final c in [
      (crop.topLeft, 1.0, 1.0),
      (crop.topRight, -1.0, 1.0),
      (crop.bottomLeft, 1.0, -1.0),
      (crop.bottomRight, -1.0, -1.0),
    ]) {
      canvas.drawLine(c.$1, c.$1 + Offset(arm * c.$2, 0), cornerPaint);
      canvas.drawLine(c.$1, c.$1 + Offset(0, arm * c.$3), cornerPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _CropOverlayPainter old) => true;
}

class _UprightOverlayPainter extends CustomPainter {
  final Rect imgRect;
  final List<UprightGuide> guides;
  final UprightGuide? draft;

  _UprightOverlayPainter({
    required this.imgRect,
    required this.guides,
    this.draft,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final all = [...guides, ?draft];
    final pLine = Paint()
      ..color = WorkspaceTokens.goldBright
      ..strokeWidth = 2.0;
    for (final g in all) {
      final a = Offset(
          imgRect.left + g.x0 * imgRect.width, imgRect.top + (1 - g.y0) * imgRect.height);
      final b = Offset(
          imgRect.left + g.x1 * imgRect.width, imgRect.top + (1 - g.y1) * imgRect.height);
      canvas.drawLine(a, b, pLine);
      canvas.drawCircle(a, 5, Paint()..color = Colors.white);
      canvas.drawCircle(b, 5, Paint()..color = Colors.white);
    }
  }

  @override
  bool shouldRepaint(covariant _UprightOverlayPainter old) => true;
}
