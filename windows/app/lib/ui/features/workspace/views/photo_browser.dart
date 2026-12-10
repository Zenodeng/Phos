import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import '../../../../data/services/localization_service.dart';
import '../../../../domain/models/edit_params.dart';
import '../../../../domain/models/sidecar_models.dart';
import '../../../core/workspace_tokens.dart';
import '../view_models/workspace_view_model.dart';

/// A shared photo list that can dock vertically or horizontally.
class PhotoBrowser extends StatefulWidget {
  final WorkspaceViewModel vm;
  final FilmstripDock dock;
  final VoidCallback onSyncPressed;

  const PhotoBrowser({
    super.key,
    required this.vm,
    required this.dock,
    required this.onSyncPressed,
  });

  @override
  State<PhotoBrowser> createState() => _PhotoBrowserState();
}

class _PhotoBrowserState extends State<PhotoBrowser> {
  late final TextEditingController _searchCtrl;

  WorkspaceViewModel get vm => widget.vm;

  @override
  void initState() {
    super.initState();
    _searchCtrl = TextEditingController(text: vm.searchText);
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final isFilm = widget.dock == FilmstripDock.bottom;
    return Container(
      decoration: BoxDecoration(
        color: WorkspaceTokens.chrome(dark),
        border: Border.all(color: WorkspaceTokens.hairline(dark)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: isFilm
          ? _buildFilmstrip(context, dark)
          : _buildVerticalList(context, dark),
    );
  }

  Widget _buildVerticalList(BuildContext context, bool dark) {
    final vis = vm.visibleIndices;
    final folderName = vm.currentFolder != null
        ? p.basename(vm.currentFolder!)
        : tr('尚未打开文件夹');
    final posText = vm.visiblePosition != null
        ? '${vm.visiblePosition} / ${vis.length}'
        : '${vis.length} ${tr('张照片')}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Header: 照片 + filter menu button
        Padding(
          padding: const EdgeInsets.fromLTRB(13, 12, 8, 2),
          child: Row(
            children: [
              Text(
                tr('照片'),
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: WorkspaceTokens.primaryText(dark),
                ),
              ),
              const Spacer(),
              _buildFilterMenu(dark),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(13, 0, 13, 8),
          child: Text(
            '$folderName · ${vis.length} ${tr('张照片')}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color: WorkspaceTokens.secondaryText(dark),
            ),
          ),
        ),
        // Recessed search field
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: _buildSearchField(dark, height: 26),
        ),
        const SizedBox(height: 8),
        // Scrollable photo rows
        Expanded(
          child: vis.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      vm.items.isEmpty ? tr('打开文件夹开始选片') : tr('无匹配照片'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: WorkspaceTokens.secondaryText(dark),
                      ),
                    ),
                  ),
                )
              : ListView.builder(
                  key: const PageStorageKey('vertical-photo-list'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  itemCount: vis.length,
                  itemBuilder: (context, i) =>
                      _buildVerticalRow(context, vis[i], dark),
                ),
        ),
        // Bottom ratings, flag, sync & position counter
        Container(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 9),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(color: WorkspaceTokens.hairline(dark), width: 0.5),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  ..._buildStars(dark, spacing: 3, iconSize: 13.5),
                  const Spacer(),
                  _buildFlagAndSync(dark),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                vm.selectedPhotoIds.isEmpty
                    ? posText
                    : '已选 ${vm.selectedPhotoIds.length} · $posText',
                style: TextStyle(
                  fontSize: 10.5,
                  fontFamily: 'Consolas',
                  color: WorkspaceTokens.secondaryText(dark),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFilmstrip(BuildContext context, bool dark) {
    final vis = vm.visibleIndices;
    final folderName = vm.currentFolder != null
        ? p.basename(vm.currentFolder!)
        : tr('照片');

    return Column(
      children: [
        SizedBox(
          height: 32,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxWidth < 520;
                return Row(
                  children: [
                    Flexible(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: compact ? 92 : 140),
                        child: Text(
                          folderName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: WorkspaceTokens.primaryText(dark),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: compact ? 130 : 196),
                        child: _buildSearchField(dark, height: 22),
                      ),
                    ),
                    const Spacer(),
                    _buildFilterMenu(dark),
                    const SizedBox(width: 6),
                    if (constraints.maxWidth >= 360) ...[
                      ..._buildStars(dark, spacing: 2, iconSize: 13),
                      const SizedBox(width: 8),
                    ],
                    _buildFlagAndSync(dark),
                  ],
                );
              },
            ),
          ),
        ),
        if (vm.displayMode != CanvasDisplayMode.grid)
          Expanded(
            child: vis.isEmpty
                ? Center(
                    child: Text(
                      vm.items.isEmpty ? tr('打开文件夹开始选片') : tr('无匹配照片'),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: WorkspaceTokens.secondaryText(dark),
                      ),
                    ),
                  )
                : ListView.builder(
                    key: const PageStorageKey('horizontal-photo-list'),
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
                    itemCount: vis.length,
                    itemBuilder: (context, i) =>
                        _buildFilmstripCard(context, vis[i], dark),
                  ),
          ),
      ],
    );
  }

  Widget _buildVerticalRow(BuildContext context, int itemIdx, bool dark) {
    final item = vm.items[itemIdx];
    final isCurrent = itemIdx == vm.currentIndex;
    final isMulti = vm.selectedPhotoIds.contains(item.id);
    final thumb = vm.thumbnailFor(item);

    final subtitleParts = <String>[
      item.extension,
      if (item.picked) tr('已标记'),
      if (item.rejected) tr('已淘汰'),
      if (item.isVirtualCopy) tr('虚拟副本'),
      if (item.cullBlurry == true) tr('模糊'),
    ];

    return GestureDetector(
      onSecondaryTapDown: (d) =>
          showPhotoContextMenu(context, d.globalPosition, vm, item),
      onTap: () => vm.selectPhoto(itemIdx),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          height: 48,
          margin: const EdgeInsets.symmetric(vertical: 2),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          decoration: BoxDecoration(
            color: isCurrent
                ? WorkspaceTokens.gold.withValues(alpha: dark ? 0.16 : 0.18)
                : isMulti
                    ? WorkspaceTokens.gold.withValues(alpha: 0.08)
                    : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isCurrent
                  ? WorkspaceTokens.gold.withValues(alpha: 0.62)
                  : Colors.transparent,
              width: 0.85,
            ),
          ),
          child: Row(
            children: [
              // Thumbnail 46x36 rounded
              Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4.5),
                    child: Container(
                      width: 46,
                      height: 36,
                      color: WorkspaceTokens.wellFill(dark),
                      child: thumb != null
                          ? Opacity(
                              opacity: item.rejected ? 0.42 : 1.0,
                              child: RawImage(image: thumb, fit: BoxFit.cover),
                            )
                          : Icon(Icons.photo_outlined,
                              size: 16,
                              color: WorkspaceTokens.tertiaryText(dark)),
                    ),
                  ),
                  if (item.colorLabel != ColorLabel.none)
                    Positioned(
                      right: 2,
                      top: 2,
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: _colorForLabel(item.colorLabel),
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.2,
                        fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w500,
                        color: WorkspaceTokens.primaryText(dark),
                      ),
                    ),
                    const SizedBox(height: 1.5),
                    Text(
                      subtitleParts.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 9.8,
                        color: WorkspaceTokens.secondaryText(dark),
                      ),
                    ),
                  ],
                ),
              ),
              if (isCurrent)
                const Padding(
                  padding: EdgeInsets.only(left: 4),
                  child: Icon(Icons.check_rounded,
                      size: 13, color: WorkspaceTokens.gold),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFilmstripCard(BuildContext context, int itemIdx, bool dark) {
    final item = vm.items[itemIdx];
    final isCurrent = itemIdx == vm.currentIndex;
    final thumb = vm.thumbnailFor(item);

    return GestureDetector(
      onSecondaryTapDown: (d) =>
          showPhotoContextMenu(context, d.globalPosition, vm, item),
      onTap: () => vm.selectPhoto(itemIdx),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          width: 86,
          margin: const EdgeInsets.only(right: 6),
          padding: const EdgeInsets.fromLTRB(5, 4, 5, 4),
          decoration: BoxDecoration(
            color: isCurrent
                ? WorkspaceTokens.gold.withValues(alpha: dark ? 0.16 : 0.18)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: isCurrent
                  ? WorkspaceTokens.gold.withValues(alpha: 0.65)
                  : Colors.transparent,
              width: 1.0,
            ),
          ),
          child: Column(
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(5),
                  child: Container(
                    width: double.infinity,
                    color: WorkspaceTokens.wellFill(dark),
                    child: thumb != null
                        ? Opacity(
                            opacity: item.rejected ? 0.42 : 1.0,
                            child: RawImage(image: thumb, fit: BoxFit.cover),
                          )
                        : Icon(Icons.photo_outlined,
                            size: 18, color: WorkspaceTokens.tertiaryText(dark)),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                item.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w400,
                  color: WorkspaceTokens.primaryText(dark),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSearchField(bool dark, {required double height}) {
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: dark ? const Color(0x88101013) : const Color(0x14000000),
        borderRadius: BorderRadius.circular(height / 2),
        border: Border.all(color: WorkspaceTokens.hairline(dark), width: 0.6),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 9),
      child: Row(
        children: [
          Icon(Icons.search_rounded,
              size: 13, color: WorkspaceTokens.secondaryText(dark)),
          const SizedBox(width: 5),
          Expanded(
            child: TextField(
              controller: _searchCtrl,
              style: TextStyle(
                  fontSize: 11, color: WorkspaceTokens.primaryText(dark)),
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: tr('搜索照片'),
                hintStyle: TextStyle(
                    fontSize: 11, color: WorkspaceTokens.tertiaryText(dark)),
              ),
              onChanged: (v) {
                vm.searchText = v;
                vm.refresh();
              },
            ),
          ),
          if (vm.searchText.isNotEmpty)
            GestureDetector(
              onTap: () {
                _searchCtrl.clear();
                vm.searchText = '';
                vm.refresh();
              },
              child: Icon(Icons.close_rounded,
                  size: 12, color: WorkspaceTokens.secondaryText(dark)),
            ),
        ],
      ),
    );
  }

  Widget _buildFilterMenu(bool dark) {
    final active =
        vm.filterRating > 0 ||
        vm.exactRatings.isNotEmpty ||
        vm.filterPicked ||
        vm.hideRejected;
    return PopupMenuButton<String>(
      tooltip: tr('筛选与选择操作'),
      color: dark ? const Color(0xF01C1C20) : const Color(0xF5FFFFFF),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: WorkspaceTokens.hairline(dark)),
      ),
      onSelected: (val) {
        if (val == 'all') {
          vm.filterRating = 0;
          vm.exactRatings = const {};
          vm.filterPicked = false;
          vm.hideRejected = false;
        } else if (val.startsWith('exact_')) {
          vm.toggleExactRating(int.parse(val.substring(6)));
          return;
        } else if (val.startsWith('star_')) {
          vm.filterRating = int.parse(val.substring(5));
          vm.exactRatings = const {};
        } else if (val == 'picked') {
          vm.filterPicked = !vm.filterPicked;
        } else if (val == 'hide_rej') {
          vm.hideRejected = !vm.hideRejected;
        } else if (val == 'sel_all') {
          vm.selectedPhotoIds
            ..clear()
            ..addAll(vm.visibleIndices.map((i) => vm.items[i].id));
        } else if (val == 'sel_clear') {
          vm.selectedPhotoIds.clear();
        }
        vm.refresh();
      },
      itemBuilder: (_) => [
        PopupMenuItem(value: 'all', child: Text(tr('全部照片'))),
        const PopupMenuDivider(),
        for (var n = 0; n <= 5; n++)
          CheckedPopupMenuItem(
            value: 'exact_$n',
            checked: vm.exactRatings.contains(n),
            child: Text(n == 0 ? tr('未评级') : '${tr('精确星级')} · $n★'),
          ),
        const PopupMenuDivider(),
        for (int n = 1; n <= 5; n++)
          CheckedPopupMenuItem(
            value: 'star_$n',
            checked: vm.filterRating == n,
            child: Text('${tr('至少')} $n★'),
          ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'picked',
          child: Text('${tr("仅已标记")}${vm.filterPicked ? " ✓" : ""}'),
        ),
        PopupMenuItem(
          value: 'hide_rej',
          child: Text('${tr("隐藏已淘汰")}${vm.hideRejected ? " ✓" : ""}'),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(value: 'sel_all', child: Text(tr('选择全部可见照片'))),
        PopupMenuItem(value: 'sel_clear', child: Text(tr('取消多选'))),
      ],
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Icon(
          Icons.filter_list_rounded,
          size: 15,
          color: active ? WorkspaceTokens.gold : WorkspaceTokens.secondaryText(dark),
        ),
      ),
    );
  }

  List<Widget> _buildStars(bool dark,
      {required double spacing, required double iconSize}) {
    final curRating = vm.currentPhoto?.rating ?? 0;
    return List.generate(5, (i) {
      final star = i + 1;
      final filled = curRating >= star;
      return Padding(
        padding: EdgeInsets.only(right: spacing),
        child: MouseRegion(
          cursor: vm.currentPhoto != null
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          child: GestureDetector(
            onTap: vm.currentPhoto != null ? () => vm.setRating(star) : null,
            child: Icon(
              filled ? Icons.star_rounded : Icons.star_outline_rounded,
              size: iconSize,
              color: filled
                  ? WorkspaceTokens.gold
                  : WorkspaceTokens.secondaryText(dark).withValues(alpha: 0.55),
            ),
          ),
        ),
      );
    });
  }

  Widget _buildFlagAndSync(bool dark) {
    final picked = vm.currentPhoto?.picked == true;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Tooltip(
          message: tr('标记当前照片'),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: vm.currentPhoto != null ? vm.togglePick : null,
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: Icon(
                  picked ? Icons.flag_rounded : Icons.outlined_flag_rounded,
                  size: 14,
                  color: picked
                      ? WorkspaceTokens.gold
                      : WorkspaceTokens.secondaryText(dark),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 4),
        Tooltip(
          message: tr('同步调整到所选照片'),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: vm.hasPhoto ? widget.onSyncPressed : null,
              child: Padding(
                padding: const EdgeInsets.all(3),
                child: Icon(
                  Icons.sync_rounded,
                  size: 14,
                  color: vm.hasPhoto
                      ? WorkspaceTokens.secondaryText(dark)
                      : WorkspaceTokens.tertiaryText(dark),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Color _colorForLabel(ColorLabel c) => switch (c) {
        ColorLabel.red => const Color(0xFFFF5F57),
        ColorLabel.yellow => const Color(0xFFFEBC2E),
        ColorLabel.green => const Color(0xFF28C840),
        ColorLabel.blue => const Color(0xFF3A8BFF),
        ColorLabel.purple => const Color(0xFFAF52DE),
        ColorLabel.none => Colors.transparent,
      };
}

void showPhotoContextMenu(
  BuildContext context,
  Offset globalPos,
  WorkspaceViewModel vm,
  PhotoItem item,
) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  showMenu<String>(
    context: context,
    position: RelativeRect.fromLTRB(
      globalPos.dx,
      globalPos.dy,
      globalPos.dx + 1,
      globalPos.dy + 1,
    ),
    color: dark ? const Color(0xF21C1C20) : const Color(0xF5FFFFFF),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(color: WorkspaceTokens.hairline(dark)),
    ),
    items: [
      PopupMenuItem(value: 'vc', enabled: !vm.isReadingCard, child: Text(tr('创建虚拟副本'))),
      if (item.isVirtualCopy)
        PopupMenuItem(value: 'del_vc', child: Text(tr('删除虚拟副本'))),
      const PopupMenuDivider(),
      PopupMenuItem(value: 'toggle_sel', child: Text(tr('加入/移出多选'))),
      PopupMenuItem(value: 'ref', child: Text(tr('设为参考图'))),
      PopupMenuItem(value: 'reveal', child: Text(tr('在资源管理器中显示'))),
      const PopupMenuDivider(),
      PopupMenuItem(value: 'label_red', child: Text('颜色标签：红')),
      PopupMenuItem(value: 'label_yellow', child: Text('颜色标签：黄')),
      PopupMenuItem(value: 'label_green', child: Text('颜色标签：绿')),
      PopupMenuItem(value: 'label_blue', child: Text('颜色标签：蓝')),
      PopupMenuItem(value: 'label_none', child: Text('清除颜色标签')),
      const PopupMenuDivider(),
      PopupMenuItem(value: 'xmp_out', enabled: !vm.isReadingCard, child: Text(tr('导出 Adobe XMP 旁档'))),
    ],
  ).then((v) {
    if (v == null || !vm.items.contains(item)) return;
    switch (v) {
      case 'vc':
        vm.createVirtualCopy(target: item);
      case 'del_vc':
        vm.deleteVirtualCopy(item);
      case 'toggle_sel':
        if (vm.selectedPhotoIds.contains(item.id)) {
          vm.selectedPhotoIds.remove(item.id);
        } else {
          vm.selectedPhotoIds.add(item.id);
        }
        vm.refresh();
      case 'ref':
        vm.referencePhotoPath = item.filePath;
        vm.statusMessage = '已设为参考图：${item.fileName}';
        vm.refresh();
      case 'reveal':
        vm.bridge.revealInExplorer(item.filePath);
      case 'label_red':
        vm.setColorLabel(ColorLabel.red, target: item);
      case 'label_yellow':
        vm.setColorLabel(ColorLabel.yellow, target: item);
      case 'label_green':
        vm.setColorLabel(ColorLabel.green, target: item);
      case 'label_blue':
        vm.setColorLabel(ColorLabel.blue, target: item);
      case 'label_none':
        vm.setColorLabel(ColorLabel.none, target: item);
      case 'xmp_out':
        vm.promptExportPhotoXmp(item);
    }
  });
}
