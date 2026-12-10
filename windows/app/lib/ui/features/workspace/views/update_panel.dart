import 'dart:io';

import 'package:flutter/material.dart';

import '../../../../data/services/localization_service.dart';
import '../../../../data/services/windows_update.dart';
import '../../../core/workspace_tokens.dart';
import '../view_models/workspace_view_model.dart';
import 'utility_panel.dart';

void showWindowsUpdatePanel(BuildContext context, WorkspaceViewModel vm) {
  showUtilityPanel<void>(context, _UpdatePanel(vm: vm));
}

class _UpdatePanel extends StatefulWidget {
  final WorkspaceViewModel vm;
  const _UpdatePanel({required this.vm});

  @override
  State<_UpdatePanel> createState() => _UpdatePanelState();
}

class _UpdatePanelState extends State<_UpdatePanel> {
  WindowsUpdateService service = WindowsUpdateService();
  WindowsUpdate? available;
  File? archive;
  String? error;
  bool checking = false;
  bool downloading = false;
  bool applying = false;
  bool installerOwnsArchive = false;
  double progress = 0;

  @override
  void initState() {
    super.initState();
    if (WindowsUpdateService.installDirectory != null) check();
  }

  @override
  void dispose() {
    service.close();
    if (archive case final file? when !installerOwnsArchive) {
      file.parent.delete(recursive: true).ignore();
    }
    super.dispose();
  }

  Future<void> check() async {
    setState(() {
      checking = true;
      error = null;
    });
    try {
      final result = await service.check();
      if (mounted) setState(() => available = result);
    } catch (e) {
      if (mounted) setState(() => error = '${tr('无法检查更新')} · $e');
    } finally {
      if (mounted) setState(() => checking = false);
    }
  }

  Future<void> download() async {
    final release = available;
    if (release == null) return;
    final active = service;
    setState(() {
      downloading = true;
      progress = 0;
      error = null;
    });
    try {
      final file = await active.download(release, (value) {
        if (mounted && identical(active, service) && value - progress >= 0.01) {
          setState(() => progress = value);
        }
      });
      if (mounted && identical(active, service)) {
        setState(() => archive = file);
      } else {
        await file.parent.delete(recursive: true);
      }
    } catch (e) {
      if (mounted && identical(active, service))
        setState(() => error = '${tr('更新下载失败')} · $e');
    } finally {
      if (mounted && identical(active, service))
        setState(() => downloading = false);
    }
  }

  void cancelDownload() {
    service.close();
    setState(() {
      service = WindowsUpdateService();
      downloading = false;
      progress = 0;
    });
  }

  Future<void> apply() async {
    final file = archive;
    final release = available;
    if (file == null || release == null || widget.vm.busyJob) return;
    setState(() {
      applying = true;
      error = null;
    });
    try {
      await WindowsUpdateService.launchInstaller(file, release);
      installerOwnsArchive = true;
      await widget.vm.bridge.close();
    } catch (e) {
      if (mounted)
        setState(() {
          applying = false;
          error = '${tr('无法启动更新')} · $e';
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final install = WindowsUpdateService.installDirectory;
    final release = available;
    final text = switch ((
      install,
      checking,
      downloading,
      applying,
      archive,
      error,
      release,
    )) {
      (null, _, _, _, _, _, _) => tr('请从完整解压的便携版打开更新。'),
      (_, true, _, _, _, _, _) => tr('正在检查 Windows 版本…'),
      (_, _, _, true, _, _, _) => tr('正在启动更新程序…'),
      (_, _, true, _, _, _, _) =>
        '${tr('正在下载更新')} ${(progress * 100).floor()}%',
      (_, _, _, _, File(), _, _) => tr('更新包已通过 SHA‑256 校验。'),
      (_, _, _, _, _, String(), _) => error!,
      (_, _, _, _, _, _, WindowsUpdate(:final version, :final bytes)) =>
        '${tr('发现 Windows 版本')} $version · ${(bytes / 1000000).toStringAsFixed(1)} MB',
      _ => tr('当前已是最新 Windows 版本。'),
    };
    return UtilityPanel(
      title: tr('检查更新'),
      icon: Icons.system_update_alt,
      width: 505,
      height: 250,
      busy: checking || downloading || applying,
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '${tr('当前版本')} ${windowsBuildVersion.isEmpty ? '—' : windowsBuildVersion}',
              style: TextStyle(
                color: WorkspaceTokens.secondaryText(dark),
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              error ?? text,
              style: TextStyle(
                fontSize: 15,
                color: error == null ? null : WorkspaceTokens.error(dark),
              ),
            ),
            if (checking || downloading || applying) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: downloading ? progress : null),
            ],
            if (archive != null && !applying) ...[
              const SizedBox(height: 9),
              Text(tr('更新时将关闭 Phos，保留上一版文件以便回退。')),
            ],
          ],
        ),
      ),
      footer: install == null
          ? null
          : Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                if (downloading)
                  TextButton(
                    onPressed: cancelDownload,
                    child: Text(tr('取消下载')),
                  ),
                if (!checking && !downloading && !applying)
                  if (archive != null)
                    ListenableBuilder(
                      listenable: widget.vm,
                      builder: (_, _) => FilledButton(
                        onPressed: widget.vm.busyJob ? null : apply,
                        child: Text(tr('更新并重启')),
                      ),
                    )
                  else if (release != null)
                    FilledButton(onPressed: download, child: Text(tr('下载更新')))
                  else
                    OutlinedButton(onPressed: check, child: Text(tr('重新检查'))),
              ],
            ),
    );
  }
}
