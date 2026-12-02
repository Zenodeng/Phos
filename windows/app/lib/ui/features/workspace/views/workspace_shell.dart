import 'dart:math' as math;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../data/services/localization_service.dart';
import '../../../../domain/models/edit_params.dart';
import '../../../../domain/models/parameter_schema.dart';
import '../../../core/liquid_glass.dart';
import '../../../core/workspace_tokens.dart';
import '../view_models/workspace_view_model.dart';
import 'glass_sheets.dart';
import 'inspector_panel.dart';
import 'photo_browser.dart';
import 'photo_canvas.dart';

/// Main Frameless macOS Tahoe 26 Liquid Glass Workspace Shell:
/// Exact 1:1 recreation of `zenodeng.com/images/native-20261031/workspace-a.webp`
/// and `workspace-b.webp` (`WorkspaceLayout.resolve` geometry).
class WorkspaceShell extends StatefulWidget {
  final WorkspaceViewModel vm;

  const WorkspaceShell({super.key, required this.vm});

  @override
  State<WorkspaceShell> createState() => _WorkspaceShellState();
}

class _WorkspaceShellState extends State<WorkspaceShell> {
  final FocusNode _kbFocus = FocusNode();
  bool _trafficHovered = false;

  WorkspaceViewModel get vm => widget.vm;

  @override
  void dispose() {
    _kbFocus.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    // Let active text fields handle their own keys
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (primaryFocus?.context?.widget is EditableText) {
      return KeyEventResult.ignored;
    }

    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final key = event.logicalKey;

    if (ctrl && !shift && key == LogicalKeyboardKey.keyO) {
      vm.pickAndOpenFolder();
      return KeyEventResult.handled;
    }
    if (ctrl && shift && key == LogicalKeyboardKey.keyO) {
      vm.pickAndOpenFiles();
      return KeyEventResult.handled;
    }
    if (ctrl && !shift && key == LogicalKeyboardKey.keyZ) {
      vm.undo();
      return KeyEventResult.handled;
    }
    if (ctrl && shift && key == LogicalKeyboardKey.keyZ) {
      vm.redo();
      return KeyEventResult.handled;
    }
    if (ctrl && !shift && key == LogicalKeyboardKey.keyE && vm.hasPhoto) {
      showExportGlassSheet(context, vm);
      return KeyEventResult.handled;
    }
    if (ctrl && !shift && key == LogicalKeyboardKey.keyC && vm.hasPhoto) {
      vm.copyAdjustments();
      return KeyEventResult.handled;
    }
    if (ctrl && !shift && key == LogicalKeyboardKey.keyV && vm.hasPhoto) {
      vm.pasteAdjustments();
      return KeyEventResult.handled;
    }

    if (ctrl) return KeyEventResult.ignored;

    if (key == LogicalKeyboardKey.escape) {
      vm.cropMode = false;
      vm.whiteBalancePicker = false;
      vm.pointColorPicker = false;
      vm.bokehFocusPicker = false;
      vm.guidedUprightActive = false;
      vm.maskTool = MaskTool.position;
      vm.requestRender(interactive: false);
      vm.refresh();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowUp) {
      vm.navigatePhoto(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.arrowDown) {
      vm.navigatePhoto(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.backslash && vm.hasPhoto) {
      vm.showBefore = !vm.showBefore;
      vm.requestRender(interactive: false);
      vm.refresh();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyJ && vm.hasPhoto) {
      vm.showClippingWarning = !vm.showClippingWarning;
      vm.requestRender(interactive: false);
      vm.refresh();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyG && vm.items.isNotEmpty) {
      vm.displayMode = vm.displayMode == CanvasDisplayMode.grid
          ? CanvasDisplayMode.single
          : CanvasDisplayMode.grid;
      vm.refresh();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyP && vm.hasPhoto) {
      vm.togglePick();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyX && vm.hasPhoto) {
      vm.toggleReject();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyR && !shift && vm.hasPhoto) {
      vm.cropMode = !vm.cropMode;
      if (vm.cropMode) vm.activeCategory = InspectorCategory.geometry;
      vm.requestRender(interactive: false);
      vm.refresh();
      return KeyEventResult.handled;
    }
    if (shift && key == LogicalKeyboardKey.keyS && vm.hasPhoto) {
      vm.softProof.enabled = !vm.softProof.enabled;
      vm.requestRender(interactive: false);
      vm.refresh();
      return KeyEventResult.handled;
    }

    // Number keys 0..5 for rating
    final digits = {
      LogicalKeyboardKey.digit0: 0,
      LogicalKeyboardKey.digit1: 1,
      LogicalKeyboardKey.digit2: 2,
      LogicalKeyboardKey.digit3: 3,
      LogicalKeyboardKey.digit4: 4,
      LogicalKeyboardKey.digit5: 5,
    };
    if (digits.containsKey(key) && vm.hasPhoto) {
      vm.setRating(digits[key]!);
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Focus(
      focusNode: _kbFocus,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: Scaffold(
        backgroundColor: WorkspaceTokens.canvasBg(dark),
        body: ListenableBuilder(
          listenable: Listenable.merge([vm, LocalizationService.shared]),
          builder: (context, _) {
            return LayoutBuilder(
              builder: (context, constraints) {
                final w = constraints.maxWidth;
                final h = constraints.maxHeight;
                const topY = 10.0;
                const bodyY = 56.0;
                final bottomY = h - 34.0;
                final isImmersive = vm.workspaceMode == WorkspaceMode.immersive;

                final iw = vm.inspectorWidth.clamp(248.0, 304.0);
                final bw = vm.browserWidth.clamp(196.0, 260.0);

                final inspectorRect = Rect.fromLTWH(
                  w - iw - 56.0,
                  bodyY,
                  iw,
                  math.max(180.0, bottomY - bodyY),
                );
                final browserRect = isImmersive
                    ? Rect.fromLTWH(
                        12.0, bodyY, bw, math.max(180.0, bottomY - bodyY))
                    : Rect.fromLTWH(
                        12.0,
                        bottomY - 122.0,
                        math.max(
                          280.0,
                          (vm.inspectorVisible
                                  ? inspectorRect.left - 12.0
                                  : w - 56.0) -
                              12.0,
                        ),
                        122.0,
                      );

                final safeLeft =
                    (isImmersive && vm.browserVisible) ? browserRect.right + 12.0 : 20.0;
                final safeRight =
                    vm.inspectorVisible ? inspectorRect.left - 12.0 : w - 56.0;
                final safeBottom =
                    (!isImmersive && vm.browserVisible) ? browserRect.top - 12.0 : bottomY;
                final safeRect = Rect.fromLTRB(
                  safeLeft,
                  bodyY,
                  math.max(safeLeft + 100.0, safeRight),
                  math.max(bodyY + 100.0, safeBottom),
                );

                return Stack(
                  fit: StackFit.expand,
                  children: [
                    // 1. Edge-to-Edge Live GPU Photo Canvas (flows behind ALL Liquid Glass!)
                    PhotoCanvas(vm: vm, safeRect: safeRect),

                    // 2. Invisible Top Draggable Window Titlebar Region
                    Positioned(
                      left: 0,
                      top: 0,
                      right: 0,
                      height: 52,
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onPanStart: (_) => vm.bridge.startDrag(),
                        onDoubleTap: vm.bridge.toggleMaximize,
                      ),
                    ),

                    // 3. Top-Left macOS-style Window Traffic Light Controls (functional Win32 Close/Min/Max!)
                    Positioned(
                      left: 16,
                      top: topY + 11,
                      child: _buildTrafficLights(),
                    ),

                    // 4. Top-Left Floating Liquid Glass Capsule 1: [Sidebar | Undo | Redo]
                    Positioned(
                      left: 84,
                      top: topY,
                      child: _buildNavigationCapsule(),
                    ),

                    // 5. Top-Left Floating Liquid Glass Capsule 2: [ < | > | 铺满 ⌄ | FullRes ]
                    Positioned(
                      left: 194,
                      top: topY,
                      child: _buildViewingCapsule(dark),
                    ),

                    // 6. Floating Liquid Glass A/B Mode Switcher ("A 沉浸" | "B 选片")
                    Positioned(
                      left: 382,
                      top: topY + 2,
                      child: LiquidGlassModeSwitch(
                        selectedIndex:
                            vm.workspaceMode == WorkspaceMode.immersive ? 0 : 1,
                        labels: [tr('A 沉浸'), tr('B 选片')],
                        tooltips: [
                          tr('A 沉浸编辑：照片铺满全屏，液态玻璃面板悬浮'),
                          tr('B 连续选片：完整安全画布与底部胶片条'),
                        ],
                        onChanged: (idx) => vm.setWorkspaceMode(
                          idx == 0
                              ? WorkspaceMode.immersive
                              : WorkspaceMode.filmstrip,
                        ),
                      ),
                    ),

                    // 7. Center Floating Document Filename (draggable!)
                    Positioned(
                      left: 546,
                      right: 274,
                      top: topY + 9,
                      height: 20,
                      child: IgnorePointer(
                        child: Text(
                          vm.currentPhoto?.displayName ?? 'Phos',
                          textAlign: TextAlign.center,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: WorkspaceTokens.primaryText(dark)
                                .withValues(alpha: dark ? 0.94 : 0.92),
                            shadows: dark
                                ? const [
                                    Shadow(
                                      color: Color(0xCC000000),
                                      blurRadius: 12,
                                      offset: Offset(0, 1),
                                    ),
                                    Shadow(
                                      color: Color(0x99000000),
                                      blurRadius: 4,
                                      offset: Offset(0, 0.5),
                                    ),
                                  ]
                                : const [
                                    Shadow(
                                      color: Color(0xBBFFFFFF),
                                      blurRadius: 10,
                                      offset: Offset(0, 1),
                                    ),
                                  ],
                          ),
                        ),
                      ),
                    ),

                    // 8. Top-Right Floating Liquid Glass Capsule: [Compare | Folder | Export | Inspector | 简中 ⌄ | •••]
                    Positioned(
                      right: 12,
                      top: topY,
                      child: _buildActionsCapsule(context, dark),
                    ),

                    // 9. Floating Left Photo Browser (Mode A) or Bottom Filmstrip (Mode B)
                    if (vm.browserVisible)
                      Positioned.fromRect(
                        rect: browserRect,
                        child: TweenAnimationBuilder<double>(
                          key: ValueKey(vm.workspaceMode),
                          tween: Tween(begin: 0.0, end: 1.0),
                          duration: const Duration(milliseconds: 180),
                          curve: Curves.easeOutCubic,
                          builder: (context, opacity, child) =>
                              Opacity(opacity: opacity, child: child),
                          child: PhotoBrowser(
                            vm: vm,
                            onSyncPressed: () => _handleSyncAction(context),
                          ),
                        ),
                      ),

                    // 10. Floating Right Liquid Glass Inspector Panel
                    if (vm.inspectorVisible)
                      Positioned.fromRect(
                        rect: inspectorRect,
                        child: InspectorPanel(
                          vm: vm,
                          onOpenAiWorkbench: () =>
                              showNativeAiGlassSheet(context, vm),
                          onOpenPresets: () => showPresetsGlassSheet(context, vm),
                          onOpenPhotoInfo: () =>
                              showPhotoInfoGlassSheet(context, vm),
                        ),
                      ),

                    // 11. Floating Far-Right Vertical Liquid Glass Tool Rail
                    Positioned(
                      right: 12,
                      top: bodyY,
                      child: _buildVerticalToolRail(),
                    ),

                    // 12. Bottom Sleek Translucent Status Bar
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: WorkspaceTokens.statusHeight,
                      child: _buildStatusBar(dark),
                    ),

                    // 13. Busy Background Job Liquid Glass Pill
                    if (vm.busyJob)
                      Positioned(
                        bottom: 38,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: LiquidGlassSurface(
                            borderRadius: 16,
                            variant: LiquidGlassVariant.capsule,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 8),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const SizedBox(
                                  width: 13,
                                  height: 13,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 1.8,
                                    color: WorkspaceTokens.gold,
                                  ),
                                ),
                                const SizedBox(width: 9),
                                Text(
                                  vm.busyLabel,
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }

  Widget _buildTrafficLights() {
    Widget dot(Color color, IconData glyph, String tip, VoidCallback onTap) {
      return Tooltip(
        message: tip,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            width: 12.5,
            height: 12.5,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.32),
                  blurRadius: 3,
                  offset: const Offset(0, 1),
                ),
              ],
            ),
            alignment: Alignment.center,
            child: _trafficHovered
                ? Icon(glyph, size: 8.5, color: const Color(0xCC220804))
                : null,
          ),
        ),
      );
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _trafficHovered = true),
      onExit: (_) => setState(() => _trafficHovered = false),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          dot(const Color(0xFFFF5F57), Icons.close_rounded, tr('关闭'),
              vm.bridge.close),
          const SizedBox(width: 8),
          dot(const Color(0xFFFEBC2E), Icons.remove_rounded, tr('最小化'),
              vm.bridge.minimize),
          const SizedBox(width: 8),
          dot(const Color(0xFF28C840), Icons.open_in_full_rounded, tr('最大化 / 还原'),
              vm.bridge.toggleMaximize),
        ],
      ),
    );
  }

  Widget _buildNavigationCapsule() {
    return LiquidGlassSurface(
      height: WorkspaceTokens.toolHeight,
      borderRadius: WorkspaceTokens.capsuleRadius,
      variant: LiquidGlassVariant.capsule,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          LiquidGlassIconButton(
            icon: CupertinoIcons.sidebar_left,
            tooltip: tr('显示或隐藏照片浏览器'),
            selected: vm.browserVisible,
            onPressed: vm.toggleBrowserVisible,
          ),
          const SizedBox(width: 2),
          LiquidGlassIconButton(
            icon: CupertinoIcons.arrow_uturn_left,
            tooltip: tr('撤销 (Ctrl+Z)'),
            enabled: vm.hasPhoto && vm.history.canUndo,
            onPressed: vm.undo,
          ),
          const SizedBox(width: 2),
          LiquidGlassIconButton(
            icon: CupertinoIcons.arrow_uturn_right,
            tooltip: tr('重做 (Ctrl+Shift+Z)'),
            enabled: vm.hasPhoto && vm.history.canRedo,
            onPressed: vm.redo,
          ),
        ],
      ),
    );
  }

  Widget _buildViewingCapsule(bool dark) {
    return LiquidGlassSurface(
      height: WorkspaceTokens.toolHeight,
      borderRadius: WorkspaceTokens.capsuleRadius,
      variant: LiquidGlassVariant.capsule,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          LiquidGlassIconButton(
            icon: CupertinoIcons.chevron_left,
            tooltip: tr('上一张照片'),
            enabled: vm.previousVisibleIndex != null,
            onPressed: () => vm.navigatePhoto(-1),
          ),
          LiquidGlassIconButton(
            icon: CupertinoIcons.chevron_right,
            tooltip: tr('下一张照片'),
            enabled: vm.nextVisibleIndex != null,
            onPressed: () => vm.navigatePhoto(1),
          ),
          PopupMenuButton<String>(
            tooltip: tr('画布缩放方式'),
            enabled: vm.hasPhoto,
            color: dark ? const Color(0xF21C1C20) : const Color(0xF5FFFFFF),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: WorkspaceTokens.hairline(dark)),
            ),
            onSelected: (v) {
              switch (v) {
                case 'fit':
                  vm.oneToOne = false;
                  vm.zoomFactor = 1.0;
                  vm.panOffset = Offset.zero;
                  vm.canvasViewMode = CanvasViewMode.fit;
                case 'fill':
                  vm.oneToOne = false;
                  vm.zoomFactor = 1.0;
                  vm.panOffset = Offset.zero;
                  vm.canvasViewMode = CanvasViewMode.fill;
                case 'auto':
                  vm.oneToOne = false;
                  vm.zoomFactor = 1.0;
                  vm.panOffset = Offset.zero;
                  vm.canvasViewMode = CanvasViewMode.automatic;
                case '100':
                  vm.oneToOne = !vm.oneToOne;
                  if (vm.oneToOne) vm.fullResPreview = true;
                case 'fullres':
                  vm.fullResPreview = !vm.fullResPreview;
              }
              vm.requestRender(interactive: false);
              vm.refresh();
            },
            itemBuilder: (_) => [
              PopupMenuItem(value: 'fit', child: Text(tr('适合窗口'))),
              PopupMenuItem(value: 'fill', child: Text(tr('铺满窗口'))),
              PopupMenuItem(value: 'auto', child: Text(tr('跟随布局'))),
              const PopupMenuDivider(),
              PopupMenuItem(
                  value: '100',
                  child: Text('${tr("1:1 检查")}${vm.oneToOne ? " ✓" : ""}')),
              PopupMenuItem(
                  value: 'fullres',
                  child: Text(
                      '${tr("全像素预览")}${vm.fullResPreview ? " ✓" : ""}')),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    vm.viewingTitle,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: WorkspaceTokens.primaryText(dark),
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(Icons.keyboard_arrow_down_rounded,
                      size: 14, color: WorkspaceTokens.secondaryText(dark)),
                ],
              ),
            ),
          ),
          LiquidGlassIconButton(
            icon: CupertinoIcons.viewfinder,
            tooltip: tr('全像素预览'),
            selected: vm.fullResPreview,
            enabled: vm.hasPhoto,
            onPressed: () {
              vm.fullResPreview = !vm.fullResPreview;
              vm.requestRender(interactive: false);
              vm.refresh();
            },
          ),
        ],
      ),
    );
  }

  Widget _buildActionsCapsule(BuildContext context, bool dark) {
    return LiquidGlassSurface(
      height: WorkspaceTokens.toolHeight,
      borderRadius: WorkspaceTokens.capsuleRadius,
      variant: LiquidGlassVariant.capsule,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          LiquidGlassIconButton(
            icon: CupertinoIcons.rectangle_split_3x1,
            tooltip: tr('原图与调整后对比 (\\)'),
            selected: vm.showBefore,
            enabled: vm.hasPhoto,
            onPressed: () {
              vm.showBefore = !vm.showBefore;
              vm.requestRender(interactive: false);
              vm.refresh();
            },
          ),
          const SizedBox(width: 2),
          LiquidGlassIconButton(
            icon: CupertinoIcons.folder,
            tooltip: tr('打开文件夹 (Ctrl+O)'),
            onPressed: vm.pickAndOpenFolder,
          ),
          const SizedBox(width: 2),
          LiquidGlassIconButton(
            icon: CupertinoIcons.share,
            tooltip: tr('导出当前照片 (Ctrl+E)'),
            enabled: vm.hasPhoto,
            onPressed: () => showExportGlassSheet(context, vm),
          ),
          const SizedBox(width: 2),
          LiquidGlassIconButton(
            icon: CupertinoIcons.sidebar_right,
            tooltip: tr('显示或隐藏右侧调整面板'),
            selected: vm.inspectorVisible,
            onPressed: vm.toggleInspectorVisible,
          ),
          const SizedBox(width: 2),
          // Language Picker: 简中 ⌄
          PopupMenuButton<String>(
            tooltip: tr('切换界面语言'),
            color: dark ? const Color(0xF21C1C20) : const Color(0xF5FFFFFF),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: WorkspaceTokens.hairline(dark)),
            ),
            onSelected: LocalizationService.shared.select,
            itemBuilder: (_) => [
              PopupMenuItem(
                  value: 'zh-Hans',
                  child: Text(
                      '简体中文${!LocalizationService.shared.isEnglish ? " ✓" : ""}')),
              PopupMenuItem(
                  value: 'en',
                  child: Text(
                      'English${LocalizationService.shared.isEnglish ? " ✓" : ""}')),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    LocalizationService.shared.shortCode,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: WorkspaceTokens.primaryText(dark),
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(Icons.keyboard_arrow_down_rounded,
                      size: 13, color: WorkspaceTokens.secondaryText(dark)),
                ],
              ),
            ),
          ),
          // More Menu (•••)
          PopupMenuButton<String>(
            tooltip: tr('更多操作与外观'),
            color: dark ? const Color(0xF41C1C20) : const Color(0xF6FFFFFF),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: WorkspaceTokens.hairline(dark)),
            ),
            onSelected: (cmd) => _handleMoreCommand(context, cmd),
            itemBuilder: (_) => [
              PopupMenuItem(value: 'open_files', child: Text(tr('打开单张/多张照片…'))),
              const PopupMenuDivider(),
              PopupMenuItem(
                  value: 'split',
                  child: Text(
                      '${tr("同几何分割对比")}${vm.splitComparison ? " ✓" : ""}')),
              PopupMenuItem(
                  value: 'clipping',
                  child: Text(
                      '${tr("高光/暗部溢出警示 (J)")}${vm.showClippingWarning ? " ✓" : ""}')),
              PopupMenuItem(
                  value: 'softproof',
                  child: Text(
                      '${tr("软打样 (Shift+S)")}${vm.softProof.enabled ? " ✓" : ""}')),
              PopupMenuItem(
                  value: 'grid',
                  child: Text(
                      '${tr("网格看片视图 (G)")}${vm.displayMode == CanvasDisplayMode.grid ? " ✓" : ""}')),
              const PopupMenuDivider(),
              PopupMenuItem(value: 'snapshots', child: Text(tr('命名快照…'))),
              PopupMenuItem(value: 'copy', child: Text(tr('复制调整 (Ctrl+C)'))),
              PopupMenuItem(value: 'paste', child: Text(tr('粘贴调整 (Ctrl+V)'))),
              PopupMenuItem(value: 'sync', child: Text(tr('同步调整到所选照片'))),
              PopupMenuItem(value: 'batch', child: Text(tr('批量导出所选/全部…'))),
              PopupMenuItem(value: 'vc', child: Text(tr('创建虚拟副本'))),
              const PopupMenuDivider(),
              PopupMenuItem(value: 'ai', child: Text(tr('端侧原生 AI 工作台…'))),
              PopupMenuItem(value: 'cull', child: Text(tr('智能挑片分析（模糊/闭眼）'))),
              PopupMenuItem(value: 'icc', child: Text(tr('导入软打样 ICC 配置文件…'))),
              const PopupMenuDivider(),
              PopupMenuItem(
                value: 'theme_dark',
                child: Text('${tr("外观：深色暗房")}${vm.darkMode ? " ✓" : ""}'),
              ),
              PopupMenuItem(
                value: 'theme_light',
                child: Text('${tr("外观：浅色液态玻璃")}${!vm.darkMode ? " ✓" : ""}'),
              ),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
              child: Icon(
                CupertinoIcons.ellipsis,
                size: 16,
                color: WorkspaceTokens.primaryText(dark),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVerticalToolRail() {
    return LiquidGlassSurface(
      width: 36,
      borderRadius: WorkspaceTokens.railRadius,
      variant: LiquidGlassVariant.capsule,
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          LiquidGlassIconButton(
            icon: CupertinoIcons.crop,
            tooltip: tr('裁剪与透视 (R)'),
            selected: vm.cropMode,
            enabled: vm.hasPhoto,
            onPressed: () {
              vm.cropMode = !vm.cropMode;
              if (vm.cropMode) vm.setActiveCategory(InspectorCategory.geometry);
              vm.requestRender(interactive: false);
              vm.refresh();
            },
          ),
          const SizedBox(height: 4),
          LiquidGlassIconButton(
            icon: CupertinoIcons.eyedropper,
            tooltip: tr('白平衡灰点取样'),
            selected: vm.whiteBalancePicker,
            enabled: vm.hasPhoto,
            onPressed: () {
              vm.showBefore = false;
              vm.whiteBalancePicker = !vm.whiteBalancePicker;
              vm.refresh();
            },
          ),
          const SizedBox(height: 4),
          LiquidGlassIconButton(
            icon: CupertinoIcons.sparkles,
            tooltip: tr('自动影调'),
            enabled: vm.hasPhoto,
            onPressed: vm.runAutoTone,
          ),
          const SizedBox(height: 4),
          LiquidGlassIconButton(
            icon: CupertinoIcons.layers,
            tooltip: tr('局部蒙版'),
            selected: vm.isMaskMenuActive,
            enabled: vm.hasPhoto,
            onPressed: () => vm.setActiveCategory(InspectorCategory.masks),
          ),
          const SizedBox(height: 4),
          LiquidGlassIconButton(
            icon: CupertinoIcons.zoom_in,
            tooltip: tr('1:1 像素检查'),
            selected: vm.oneToOne,
            enabled: vm.hasPhoto && !vm.cropMode,
            onPressed: () {
              vm.oneToOne = !vm.oneToOne;
              if (vm.oneToOne) vm.fullResPreview = true;
              vm.requestRender(interactive: false);
              vm.refresh();
            },
          ),
          const SizedBox(height: 4),
          LiquidGlassIconButton(
            icon: CupertinoIcons.paintbrush,
            tooltip: tr('局部画笔'),
            selected: vm.isMaskMenuActive && vm.maskTool != MaskTool.position,
            enabled: vm.hasPhoto,
            onPressed: () {
              vm.setActiveCategory(InspectorCategory.masks);
              if (vm.params.masks.isEmpty) {
                vm.addMask(MaskKind.brush);
              } else {
                vm.maskTool = vm.maskTool == MaskTool.paint
                    ? MaskTool.position
                    : MaskTool.paint;
                vm.refresh();
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBar(bool dark) {
    final cur = vm.currentPhoto;
    final rating = cur?.rating ?? 0;
    final picked = cur?.picked == true;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: WorkspaceTokens.statusBarBg(dark),
        border: Border(
          top: BorderSide(color: WorkspaceTokens.hairline(dark), width: 0.5),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: vm.engine.isReady
                  ? WorkspaceTokens.success(dark)
                  : WorkspaceTokens.error(dark),
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 7),
          Text(
            vm.statusMessage.isNotEmpty
                ? vm.statusMessage
                : '共 ${vm.items.length} 张${vm.engine.isReady ? "" : " · 引擎未就绪"}',
            style: TextStyle(
              fontSize: 10.5,
              color: WorkspaceTokens.secondaryText(dark),
            ),
          ),
          const Spacer(),
          if (cur != null) ...[
            Text(
              cur.extension,
              style: TextStyle(
                fontSize: 10.5,
                fontFamily: 'Consolas',
                color: WorkspaceTokens.secondaryText(dark),
              ),
            ),
            const SizedBox(width: 8),
            for (int i = 1; i <= 5; i++)
              GestureDetector(
                onTap: () => vm.setRating(i),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1),
                  child: Icon(
                    i <= rating ? Icons.star_rounded : Icons.star_outline_rounded,
                    size: 12,
                    color: i <= rating
                        ? const Color(0xFFF5C842)
                        : WorkspaceTokens.tertiaryText(dark),
                  ),
                ),
              ),
            const SizedBox(width: 6),
            GestureDetector(
              onTap: vm.togglePick,
              child: Icon(
                picked ? Icons.flag_rounded : Icons.outlined_flag_rounded,
                size: 12,
                color: picked
                    ? WorkspaceTokens.gold
                    : WorkspaceTokens.tertiaryText(dark),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _handleMoreCommand(BuildContext context, String cmd) async {
    switch (cmd) {
      case 'open_files':
        await vm.pickAndOpenFiles();
      case 'split':
        vm.splitComparison = !vm.splitComparison;
        vm.requestRender(interactive: false);
        vm.refresh();
      case 'clipping':
        vm.showClippingWarning = !vm.showClippingWarning;
        vm.requestRender(interactive: false);
        vm.refresh();
      case 'softproof':
        vm.softProof.enabled = !vm.softProof.enabled;
        vm.requestRender(interactive: false);
        vm.refresh();
      case 'grid':
        vm.displayMode = vm.displayMode == CanvasDisplayMode.grid
            ? CanvasDisplayMode.single
            : CanvasDisplayMode.grid;
        vm.refresh();
      case 'snapshots':
        if (vm.hasPhoto) showSnapshotsGlassSheet(context, vm);
      case 'copy':
        vm.copyAdjustments();
      case 'paste':
        vm.pasteAdjustments();
      case 'sync':
        _handleSyncAction(context);
      case 'batch':
        final dir = await vm.bridge.pickFolder(title: tr('选择批量导出目标文件夹'));
        if (dir != null && dir.isNotEmpty) {
          await vm.batchExportSelected(dir);
        }
      case 'vc':
        vm.createVirtualCopy();
      case 'ai':
        showNativeAiGlassSheet(context, vm);
      case 'cull':
        await vm.runSmartCulling();
      case 'icc':
        await vm.importIccFile();
      case 'theme_dark':
        vm.setDarkMode(true);
      case 'theme_light':
        vm.setDarkMode(false);
    }
  }

  void _handleSyncAction(BuildContext context) {
    if (vm.selectedPhotoIds.isEmpty) {
      vm.statusMessage = tr('请先右键照片「加入多选」或点击筛选菜单「选择全部可见照片」');
      vm.refresh();
      return;
    }
    vm.syncAdjustmentsToSelected();
  }
}
