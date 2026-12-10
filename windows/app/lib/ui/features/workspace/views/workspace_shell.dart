import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../data/services/localization_service.dart';
import '../../../../domain/models/edit_params.dart';
import '../../../../domain/models/parameter_schema.dart';
import '../../../core/liquid_glass.dart';
import '../../../core/workspace_tokens.dart';
import '../view_models/workspace_view_model.dart';
import 'camera_card_panel.dart';
import 'glass_sheets.dart';
import 'manual_panel.dart';
import 'update_panel.dart';
import 'inspector_panel.dart';
import 'photo_browser.dart';
import 'photo_canvas.dart';

/// Windows desktop workspace shared by photo selection and editing.
class WorkspaceShell extends StatefulWidget {
  final WorkspaceViewModel vm;

  const WorkspaceShell({super.key, required this.vm});

  @override
  State<WorkspaceShell> createState() => _WorkspaceShellState();
}

class _WorkspaceShellState extends State<WorkspaceShell> {
  final FocusNode _kbFocus = FocusNode();

  WorkspaceViewModel get vm => widget.vm;

  @override
  void dispose() {
    _kbFocus.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    // Let active text fields handle their own keys
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext?.widget is EditableText ||
        focusContext?.findAncestorWidgetOfExactType<EditableText>() != null) {
      return KeyEventResult.ignored;
    }

    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.f1) {
      showWindowsManual(context, vm);
      return KeyEventResult.handled;
    }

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

    if (ctrl && !shift && key == LogicalKeyboardKey.digit1) {
      vm.setWorkspaceMode(WorkspaceMode.browse);
      return KeyEventResult.handled;
    }
    if (ctrl && !shift && key == LogicalKeyboardKey.digit2) {
      vm.setWorkspaceMode(WorkspaceMode.edit);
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
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowUp) {
      vm.navigatePhoto(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowDown) {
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
      vm.toggleGridView();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter &&
        vm.workspaceMode == WorkspaceMode.browse &&
        vm.visiblePosition != null) {
      vm.openPhotoInEdit(vm.currentIndex);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyP && vm.currentPhoto != null) {
      vm.togglePick();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyX && vm.currentPhoto != null) {
      vm.toggleReject();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyR &&
        !shift &&
        vm.hasPhoto &&
        vm.workspaceMode == WorkspaceMode.edit) {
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
    if (digits.containsKey(key) && vm.currentPhoto != null) {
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
          builder: (context, _) => Column(
            children: [
              _buildTitleBar(dark),
              _buildToolbar(context, dark),
              Expanded(child: _buildWorkspace(context)),
              SizedBox(
                height: WorkspaceTokens.statusHeight,
                child: _buildStatusBar(dark),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTitleBar(bool dark) {
    return ColoredBox(
      color: WorkspaceTokens.chrome(dark),
      child: SizedBox(
        height: 38,
        child: Row(
          children: [
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) => vm.bridge.startDrag(),
                onDoubleTap: vm.bridge.toggleMaximize,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(
                    children: [
                      Image.asset(
                        'assets/phos_icon.png',
                        width: 19,
                        height: 19,
                      ),
                      const SizedBox(width: 8),
                      const Text(
                        'Phos',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      if (vm.currentPhoto case final photo?) ...[
                        const SizedBox(width: 12),
                        Flexible(
                          child: Text(
                            photo.displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: WorkspaceTokens.secondaryText(dark),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            _windowButton(Icons.remove, tr('最小化'), vm.bridge.minimize),
            _windowButton(
              Icons.crop_square,
              tr('最大化 / 还原'),
              vm.bridge.toggleMaximize,
            ),
            _windowButton(Icons.close, tr('关闭'), vm.bridge.close, close: true),
          ],
        ),
      ),
    );
  }

  Widget _windowButton(
    IconData icon,
    String label,
    VoidCallback action, {
    bool close = false,
  }) {
    return SizedBox(
      width: 44,
      height: 38,
      child: IconButton(
        tooltip: label,
        onPressed: action,
        style: IconButton.styleFrom(
          padding: EdgeInsets.zero,
          shape: const RoundedRectangleBorder(),
          hoverColor: close
              ? const Color(0xFFFF4D4F).withValues(alpha: 0.22)
              : null,
        ),
        icon: Icon(icon, size: 15),
      ),
    );
  }

  Widget _buildToolbar(BuildContext context, bool dark) {
    final browse = vm.workspaceMode == WorkspaceMode.browse;
    return Container(
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: WorkspaceTokens.chrome(dark),
        border: Border(
          bottom: BorderSide(color: WorkspaceTokens.hairline(dark)),
        ),
      ),
      child: Row(
        children: [
          _workspaceTab(
            tr('选片'),
            Icons.grid_view_outlined,
            WorkspaceMode.browse,
          ),
          _workspaceTab(tr('编辑'), Icons.tune_rounded, WorkspaceMode.edit),
          const SizedBox(width: 12),
          _buildHistoryControls(),
          _buildViewingControls(dark),
          if (browse)
            LiquidGlassIconButton(
              icon: Icons.grid_view_rounded,
              tooltip: tr('网格看片视图 (G)'),
              selected: vm.displayMode == CanvasDisplayMode.grid,
              onPressed: vm.toggleGridView,
            ),
          const Spacer(),
          _buildActions(context, dark),
        ],
      ),
    );
  }

  Widget _workspaceTab(String name, IconData icon, WorkspaceMode mode) {
    final selected = vm.workspaceMode == mode;
    final key = mode == WorkspaceMode.browse ? 'Ctrl+1' : 'Ctrl+2';
    return Semantics(
      selected: selected,
      child: Tooltip(
        message: '$name ($key)',
        child: TextButton.icon(
          onPressed: vm.isReadingCard && mode == WorkspaceMode.edit ? null : () => vm.setWorkspaceMode(mode),
          style: TextButton.styleFrom(
            foregroundColor: selected
                ? Theme.of(context).colorScheme.onSurface
                : Theme.of(context).colorScheme.onSurfaceVariant,
            backgroundColor: selected
                ? Theme.of(context).colorScheme.surfaceContainerHighest
                : null,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(6),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12),
          ),
          icon: Icon(icon, size: 16),
          label: Text(name),
        ),
      ),
    );
  }

  Widget _buildWorkspace(BuildContext context) {
    final editing = vm.workspaceMode == WorkspaceMode.edit;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        const gap = 10.0;
        final grid = vm.displayMode == CanvasDisplayMode.grid;
        final dock = grid ? FilmstripDock.bottom : vm.resolvedFilmstripDock(w);
        final leftDock = dock == FilmstripDock.left;
        final showInspector = editing && vm.inspectorVisible;
        final inspectorWidth = vm.inspectorWidth.clamp(248.0, 304.0);
        final browserWidth = vm.browserWidth.clamp(196.0, 260.0);
        final toolWidth = editing ? 44.0 : 0.0;
        final inspectorLeft = w - gap - toolWidth - inspectorWidth;
        final contentRight = showInspector
            ? inspectorLeft - gap
            : w - gap - toolWidth;
        final browserRect = switch ((grid, leftDock)) {
          (true, _) => Rect.fromLTRB(gap, gap, contentRight, gap + 36),
          (_, true) => Rect.fromLTWH(gap, gap, browserWidth, h - 2 * gap),
          _ => Rect.fromLTRB(gap, h - 132, contentRight, h - gap),
        };
        final safeRect = Rect.fromLTRB(
          vm.browserVisible && leftDock ? browserRect.right + gap : gap,
          vm.browserVisible && grid ? browserRect.bottom + gap : gap,
          contentRight,
          vm.browserVisible && !leftDock && !grid
              ? browserRect.top - gap
              : h - gap,
        );

        return Stack(
          fit: StackFit.expand,
          children: [
            PhotoCanvas(vm: vm, safeRect: safeRect),
            if (vm.browserVisible)
              Positioned.fromRect(
                rect: browserRect,
                child: PhotoBrowser(
                  vm: vm,
                  dock: dock,
                  onSyncPressed: _handleSyncAction,
                ),
              ),
            if (showInspector)
              Positioned(
                left: inspectorLeft,
                top: gap,
                bottom: gap,
                width: inspectorWidth,
                child: InspectorPanel(
                  vm: vm,
                  onOpenAiWorkbench: () => showNativeAiGlassSheet(context, vm),
                  onOpenPresets: () => showPresetsGlassSheet(context, vm),
                  onOpenPhotoInfo: () => showPhotoInfoGlassSheet(context, vm),
                ),
              ),
            if (editing)
              Positioned(right: gap, top: gap, child: _buildVerticalToolRail()),
            if (vm.busyJob)
              Positioned(
                left: safeRect.left,
                right: w - safeRect.right,
                bottom: h - safeRect.bottom + gap,
                child: Center(
                  child: LiquidGlassSurface(
                    borderRadius: 8,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox.square(
                          dimension: 13,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        const SizedBox(width: 8),
                        Flexible(child: Text(vm.busyLabel)),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildHistoryControls() {
    return Row(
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
    );
  }

  Widget _buildViewingControls(bool dark) {
    return Row(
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
        if (vm.displayMode != CanvasDisplayMode.grid) ...[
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
                child: Text('${tr("1:1 检查")}${vm.oneToOne ? " ✓" : ""}'),
              ),
              PopupMenuItem(
                value: 'fullres',
                child: Text('${tr("全像素预览")}${vm.fullResPreview ? " ✓" : ""}'),
              ),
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
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 14,
                    color: WorkspaceTokens.secondaryText(dark),
                  ),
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
      ],
    );
  }

  Widget _buildActions(BuildContext context, bool dark) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        LiquidGlassIconButton(
          icon: CupertinoIcons.rectangle_split_3x1,
          tooltip: tr('原图与调整后对比 (\\)'),
          selected: vm.showBefore,
          enabled: vm.hasPhoto && vm.displayMode != CanvasDisplayMode.grid,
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
          selected:
              vm.workspaceMode == WorkspaceMode.edit && vm.inspectorVisible,
          enabled: vm.workspaceMode == WorkspaceMode.edit,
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
                '简体中文${!LocalizationService.shared.isEnglish ? " ✓" : ""}',
              ),
            ),
            PopupMenuItem(
              value: 'en',
              child: Text(
                'English${LocalizationService.shared.isEnglish ? " ✓" : ""}',
              ),
            ),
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
                Icon(
                  Icons.keyboard_arrow_down_rounded,
                  size: 13,
                  color: WorkspaceTokens.secondaryText(dark),
                ),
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
            PopupMenuItem(value: 'camera_card', child: Text(tr('从存储卡导入'))),
            PopupMenuItem(value: 'manual', child: Text('${tr('交互式手册')} (F1)')),
            PopupMenuItem(value: 'update', child: Text(tr('检查更新'))),
            const PopupMenuDivider(),
            PopupMenuItem(
              value: 'split',
              child: Text('${tr("同几何分割对比")}${vm.splitComparison ? " ✓" : ""}'),
            ),
            PopupMenuItem(
              value: 'clipping',
              child: Text(
                '${tr("高光/暗部溢出警示 (J)")}${vm.showClippingWarning ? " ✓" : ""}',
              ),
            ),
            PopupMenuItem(
              value: 'softproof',
              child: Text(
                '${tr("软打样 (Shift+S)")}${vm.softProof.enabled ? " ✓" : ""}',
              ),
            ),
            PopupMenuItem(
              value: 'grid',
              child: Text(
                '${tr("网格看片视图 (G)")}${vm.displayMode == CanvasDisplayMode.grid ? " ✓" : ""}',
              ),
            ),
            const PopupMenuDivider(),
            for (final (key, dock, label) in [
              ('dock_auto', FilmstripDock.automatic, '胶片条自动停靠'),
              ('dock_left', FilmstripDock.left, '胶片条停靠左侧'),
              ('dock_bottom', FilmstripDock.bottom, '胶片条停靠底部'),
            ])
              CheckedPopupMenuItem(
                value: key,
                checked: vm.filmstripDock == dock,
                child: Text(tr(label)),
              ),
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
          Expanded(
            child: Text(
              vm.statusMessage.isNotEmpty
                  ? vm.statusMessage
                  : '${vm.isReadingCard ? '${tr('存储卡只读')} · ' : ''}${vm.visibleIndices.length} / ${vm.items.length} ${tr('张照片')}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: WorkspaceTokens.secondaryText(dark),
              ),
            ),
          ),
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
                    i <= rating
                        ? Icons.star_rounded
                        : Icons.star_outline_rounded,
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
      case 'camera_card':
        showCameraCardPanel(context, vm);
      case 'manual':
        showWindowsManual(context, vm);
      case 'update':
        showWindowsUpdatePanel(context, vm);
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
        vm.toggleGridView();
      case 'dock_auto':
        vm.setFilmstripDock(FilmstripDock.automatic);
      case 'dock_left':
        vm.setFilmstripDock(FilmstripDock.left);
      case 'dock_bottom':
        vm.setFilmstripDock(FilmstripDock.bottom);
      case 'snapshots':
        if (vm.hasPhoto) showSnapshotsGlassSheet(context, vm);
      case 'copy':
        vm.copyAdjustments();
      case 'paste':
        vm.pasteAdjustments();
      case 'sync':
        _handleSyncAction();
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

  void _handleSyncAction() {
    if (vm.selectedPhotoIds.isEmpty) {
      vm.statusMessage = tr('请先右键照片「加入多选」或点击筛选菜单「选择全部可见照片」');
      vm.refresh();
      return;
    }
    vm.syncAdjustmentsToSelected();
  }
}
