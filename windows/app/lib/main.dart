import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:path/path.dart' as p;
import 'data/services/phos_ffi.dart';
import 'data/services/windows_update.dart';
import 'domain/models/edit_params.dart';
import 'domain/models/parameter_schema.dart';
import 'ui/core/liquid_glass.dart';
import 'ui/core/workspace_tokens.dart';
import 'ui/features/workspace/view_models/workspace_view_model.dart';
import 'ui/features/workspace/views/glass_sheets.dart';
import 'ui/features/workspace/views/workspace_shell.dart';

final GlobalKey _rootCaptureKey = GlobalKey();
final GlobalKey<NavigatorState> _rootNavKey = GlobalKey<NavigatorState>();

Future<void> _saveRepaintShot(String path) async {
  await WidgetsBinding.instance.endOfFrame;
  await Future<void>.delayed(const Duration(milliseconds: 220));
  await WidgetsBinding.instance.endOfFrame;
  final ro = _rootCaptureKey.currentContext?.findRenderObject();
  if (ro is! RenderRepaintBoundary) return;
  final img = await ro.toImage(pixelRatio: 2.0);
  try {
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    if (bd != null) {
      await File(path).writeAsBytes(bd.buffer.asUint8List());
      stdout.writeln('QA_SHOT=$path (${img.width}x${img.height})');
    }
  } finally {
    img.dispose();
  }
}

Future<void> _runCaptureQa(WorkspaceViewModel vm, String outDir) async {
  await Directory(outDir).create(recursive: true);
  // Wait for first GPU texture frame + thumbnails to settle
  for (int i = 0; i < 40; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 120));
    if (vm.renderedWidth > 0 && !vm.isRendering) break;
  }
  await Future<void>.delayed(const Duration(milliseconds: 600));

  // Match official zenodeng.com showcase parameters on first photo
  vm.updateParams((ep) {
    ep.exposure = 0.12;
    ep.contrast = 10;
    ep.highlights = -16;
    ep.shadows = 18;
  }, commit: true);
  if (vm.currentPhoto != null) {
    vm.setRating(5);
    vm.togglePick();
  }
  await Future<void>.delayed(const Duration(milliseconds: 700));

  // 1. Edit workspace
  await _saveRepaintShot(p.join(outDir, '01_edit.png'));

  // 2. Browse workspace
  vm.setWorkspaceMode(WorkspaceMode.browse);
  await Future<void>.delayed(const Duration(milliseconds: 500));
  await _saveRepaintShot(p.join(outDir, '02_browse.png'));

  // 3. Edit workspace, Color tab
  vm.setWorkspaceMode(WorkspaceMode.edit);
  vm.setActiveCategory(InspectorCategory.color);
  await Future<void>.delayed(const Duration(milliseconds: 450));
  await _saveRepaintShot(p.join(outDir, '03_color_tab.png'));

  // 4. Mask tab with Linear Gradient Mask + red overlay
  vm.setActiveCategory(InspectorCategory.masks);
  vm.addMask(MaskKind.linear);
  vm.showMaskOverlay = true;
  vm.requestRender(interactive: false);
  await Future<void>.delayed(const Duration(milliseconds: 700));
  await _saveRepaintShot(p.join(outDir, '04_mask_linear.png'));

  // Switch back to Light tab (verifies mask UI completely disappears!)
  vm.setActiveCategory(InspectorCategory.light);
  await Future<void>.delayed(const Duration(milliseconds: 400));

  // 5. Export Liquid Glass Sheet
  final navCtx = _rootNavKey.currentContext;
  if (navCtx != null && navCtx.mounted) {
    showExportGlassSheet(navCtx, vm);
    await Future<void>.delayed(const Duration(milliseconds: 450));
    await _saveRepaintShot(p.join(outDir, '05_export_sheet.png'));
    _rootNavKey.currentState?.pop();
    await Future<void>.delayed(const Duration(milliseconds: 350));

    // 6. AI Workbench Liquid Glass Sheet
    showNativeAiGlassSheet(_rootNavKey.currentContext!, vm);
    await Future<void>.delayed(const Duration(milliseconds: 550));
    await _saveRepaintShot(p.join(outDir, '06_ai_workbench.png'));
    _rootNavKey.currentState?.pop();
    await Future<void>.delayed(const Duration(milliseconds: 350));
  }

  // 7. Light Mode Liquid Glass
  vm.setDarkMode(false);
  await Future<void>.delayed(const Duration(milliseconds: 500));
  await _saveRepaintShot(p.join(outDir, '07_light_mode.png'));

  await vm.bridge.stopRenders();
  vm.dispose();
  exit(0);
}

Future<void> main(List<String> args) async {
  // Fast headless hardware GPU self-test gate (`Phos.exe --self-test`)
  if (args.contains('--self-test')) {
    final ffi = PhosEngineFfi();
    final ok = ffi.initialize();
    stdout.writeln(ok ? ffi.selfTestReport : (ffi.initError ?? 'FAILED'));
    ffi.dispose();
    exit(ok ? 0 : 1);
  }

  WidgetsFlutterBinding.ensureInitialized();
  await LiquidGlassShaders.preload();

  final vm = WorkspaceViewModel();
  await vm.initialize(startupArgs: args);

  runApp(PhosApp(vm: vm));

  final qaArg = args.where((a) => a.startsWith('--capture-qa=')).firstOrNull;
  if (qaArg != null) {
    final outDir = qaArg.substring('--capture-qa='.length);
    Future<void>.delayed(const Duration(milliseconds: 600), () {
      _runCaptureQa(vm, outDir);
    });
    return;
  }

  // Automated smoke-UI verification gate (`Phos.exe --smoke-ui`)
  if (args.contains('--smoke-ui')) {
    Future<void>.delayed(const Duration(milliseconds: 1600), () async {
      final ready =
          vm.engine.isReady &&
          vm.mainTextureId >= 0 &&
          _rootCaptureKey.currentContext != null &&
          (windowsBuildVersion.isEmpty || WindowsUpdateService.installDirectory != null);
      await vm.bridge.stopRenders();
      vm.dispose();
      exit(ready ? 0 : 1);
    });
  }
}

class PhosApp extends StatelessWidget {
  final WorkspaceViewModel vm;
  const PhosApp({super.key, required this.vm});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: vm,
      builder: (context, _) {
        return RepaintBoundary(
          key: _rootCaptureKey,
          child: MaterialApp(
            navigatorKey: _rootNavKey,
            title: 'Phos',
            debugShowCheckedModeBanner: false,
            theme: PhosTheme.build(dark: false),
            darkTheme: PhosTheme.build(dark: true),
            themeMode: vm.darkMode ? ThemeMode.dark : ThemeMode.light,
            home: WorkspaceShell(vm: vm),
          ),
        );
      },
    );
  }
}
