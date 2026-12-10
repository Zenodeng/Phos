import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../../../data/services/camera_card.dart';
import '../../../../data/services/localization_service.dart';
import '../../../core/workspace_tokens.dart';
import '../view_models/workspace_view_model.dart';
import 'utility_panel.dart';

void showCameraCardPanel(BuildContext context, WorkspaceViewModel vm) {
  showUtilityPanel<void>(context, _CameraCardPanel(vm: vm));
}

class _CameraCardPanel extends StatefulWidget {
  final WorkspaceViewModel vm;
  const _CameraCardPanel({required this.vm});

  @override
  State<_CameraCardPanel> createState() => _CameraCardPanelState();
}

class _CameraCardPanelState extends State<_CameraCardPanel> {
  List<String> volumes = const [];
  CameraCardScan? scan;
  CardFolderLayout layout = CardFolderLayout.date;
  final selected = <String>{};
  String? destination;
  CameraCardImportResult? result;
  Set<int> filter = {};
  bool lockedOnly = false;
  bool working = false;
  String? error;

  @override
  void initState() {
    super.initState();
    discover();
  }

  Future<void> discover() async {
    setState(() {
      working = true;
      error = null;
    });
    try {
      final found = await CameraCardService.detect();
      if (!mounted) return;
      setState(() {
        volumes = found;
        working = false;
      });
      final first = widget.vm.cameraCard?.source ?? found.firstOrNull;
      if (first != null) await read(first);
    } catch (e) {
      if (mounted)
        setState(() {
          error = '${tr('无法扫描存储卡')} · $e';
          working = false;
        });
    }
  }

  Future<void> read(String source) async {
    setState(() {
      working = true;
      error = null;
      result = null;
      scan = null;
      selected.clear();
    });
    try {
      final next = await CameraCardService.scan(
        source,
        WorkspaceViewModel.supportedExtensions,
      );
      if (!mounted) return;
      setState(() {
        scan = next;
        selected.addAll(next.photos.map((photo) => photo.path));
      });
    } catch (e) {
      if (mounted) setState(() => error = '${tr('无法扫描存储卡')} · $e');
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> chooseSource() async {
    final path = await widget.vm.bridge.pickFolder(
      title: tr('选择存储卡或 DCIM 文件夹'),
    );
    if (mounted && path != null) await read(path);
  }

  Future<void> chooseDestination() async {
    final path = await widget.vm.bridge.pickFolder(title: tr('选择本地复制目标'));
    if (mounted && path != null) setState(() => destination = path);
  }

  List<CameraCardPhoto> get visible =>
      (scan?.photos ?? const <CameraCardPhoto>[])
          .where(
            (photo) =>
                (!lockedOnly || photo.protected) &&
                (filter.isEmpty || filter.contains(photo.rating.clamp(0, 5))),
          )
          .toList();

  Future<void> copySelected(List<CameraCardPhoto> photos) async {
    final source = scan;
    final target = destination;
    if (source == null || target == null || photos.isEmpty) return;
    setState(() {
      working = true;
      result = null;
      error = null;
    });
    try {
      final imported = await CameraCardService.import(
        source,
        photos,
        target,
        layout,
      );
      if (mounted) setState(() => result = imported);
    } catch (e) {
      if (mounted) setState(() => error = '${tr('无法复制照片')} · $e');
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  void browseCard(List<CameraCardPhoto> photos) {
    final source = scan;
    if (source == null || photos.isEmpty) return;
    Navigator.pop(context);
    widget.vm.openCameraCard(CameraCardScan(source.source, photos));
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final shown = visible;
    final checked = shown
        .where((photo) => selected.contains(photo.path))
        .toList();
    return UtilityPanel(
      title: tr('从存储卡导入'),
      icon: Icons.sd_card_outlined,
      width: 780,
      height: 555,
      busy: working,
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: working ? null : chooseSource,
                  icon: const Icon(Icons.folder_open, size: 17),
                  label: Text(tr('选择存储卡或 DCIM 文件夹')),
                ),
                IconButton(
                  tooltip: tr('重新检测存储卡'),
                  onPressed: working ? null : discover,
                  icon: const Icon(Icons.refresh, size: 18),
                ),
                for (final path in volumes)
                  ChoiceChip(
                    label: Text(path),
                    selected: scan?.source == path,
                    onSelected: working ? null : (_) => read(path),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (scan != null)
              Text(
                scan!.source,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: WorkspaceTokens.secondaryText(dark)),
              ),
            if (working) const LinearProgressIndicator(),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  error!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: WorkspaceTokens.error(dark)),
                ),
              ),
            const SizedBox(height: 8),
            if (scan != null)
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (var stars = 0; stars <= 5; stars++)
                    FilterChip(
                      label: Text(stars == 0 ? tr('未评级') : '$stars ★'),
                      selected: filter.contains(stars),
                      onSelected: working
                          ? null
                          : (active) {
                              setState(
                                () => active
                                    ? filter.add(stars)
                                    : filter.remove(stars),
                              );
                            },
                    ),
                  FilterChip(
                    label: Text(tr('仅保护锁')),
                    selected: lockedOnly,
                    onSelected: working
                        ? null
                        : (value) => setState(() => lockedOnly = value),
                  ),
                  TextButton(
                    onPressed: working || shown.isEmpty
                        ? null
                        : () => setState(() {
                            final paths = shown.map((photo) => photo.path);
                            if (checked.length == shown.length) {
                              selected.removeAll(paths);
                            } else {
                              selected.addAll(paths);
                            }
                          }),
                    child: Text(
                      tr(
                        checked.length == shown.length ? '取消选中可见照片' : '选中可见照片',
                      ),
                    ),
                  ),
                ],
              ),
            Expanded(
              child: shown.isEmpty
                  ? Center(
                      child: Text(
                        tr(scan == null ? '插入存储卡，或选择 DCIM 文件夹' : '无匹配照片'),
                      ),
                    )
                  : ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (context, i) {
                        final photo = shown[i];
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (i == 0 || shown[i - 1].day != photo.day)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(8, 10, 8, 2),
                                child: Text(
                                  photo.day,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: WorkspaceTokens.secondaryText(dark),
                                  ),
                                ),
                              ),
                            CheckboxListTile(
                              dense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              controlAffinity: ListTileControlAffinity.leading,
                              value: selected.contains(photo.path),
                              onChanged: working
                                  ? null
                                  : (value) => setState(
                                      () => value == true
                                          ? selected.add(photo.path)
                                          : selected.remove(photo.path),
                                    ),
                              title: Text(
                                p.basename(photo.path),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              secondary: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (photo.protected)
                                    Tooltip(
                                      message: tr('相机保护锁'),
                                      child: const Icon(
                                        Icons.lock_outline,
                                        size: 15,
                                      ),
                                    ),
                                  if (photo.rating != 0)
                                    Padding(
                                      padding: const EdgeInsets.only(left: 8),
                                      child: Text(
                                        photo.rating < 0
                                            ? tr('已淘汰')
                                            : '${photo.rating} ★',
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
            if (result case final imported?) ...[
              const SizedBox(height: 8),
              Text(
                '${tr('已复制照片')} ${imported.paths.length} · ${tr('问题')} ${imported.errors.length}',
              ),
              if (imported.errors.isNotEmpty)
                Tooltip(
                  message: imported.errors.join('\n'),
                  child: Text(
                    imported.errors.first,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: WorkspaceTokens.error(dark)),
                  ),
                ),
            ],
          ],
        ),
      ),
      footer: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          TextButton(
            onPressed: working || shown.isEmpty
                ? null
                : () => browseCard(shown),
            child: Text(tr('只读浏览存储卡')),
          ),
          OutlinedButton(
            onPressed: working ? null : chooseDestination,
            child: Text(
              destination == null ? tr('选择本地复制目标') : p.basename(destination!),
            ),
          ),
          DropdownButton<CardFolderLayout>(
            value: layout,
            onChanged: working
                ? null
                : (value) => setState(() => layout = value!),
            items: [
              for (final entry in const {
                CardFolderLayout.flat: '单一文件夹',
                CardFolderLayout.date: '按拍摄日期',
                CardFolderLayout.rating: '按星级',
                CardFolderLayout.dateAndRating: '按日期和星级',
              }.entries)
                DropdownMenuItem(
                  value: entry.key,
                  child: Text(tr(entry.value)),
                ),
            ],
          ),
          if (result case final imported? when imported.paths.isNotEmpty)
            FilledButton(
              onPressed: () {
                Navigator.pop(context);
                widget.vm.openFiles(imported.paths);
              },
              child: Text(tr('打开已复制照片')),
            )
          else
            FilledButton(
              onPressed: working || destination == null || checked.isEmpty
                  ? null
                  : () => copySelected(checked),
              child: Text('${tr('复制选中照片')} (${checked.length})'),
            ),
        ],
      ),
    );
  }
}
