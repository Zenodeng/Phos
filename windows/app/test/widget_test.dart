import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phos_app/data/services/native_photo_planner.dart';
import 'package:phos_app/domain/models/edit_params.dart';
import 'package:phos_app/domain/models/parameter_schema.dart';
import 'package:phos_app/domain/models/sidecar_models.dart';
import 'package:phos_app/ui/core/workspace_tokens.dart';
import 'package:phos_app/ui/features/workspace/view_models/workspace_view_model.dart';
import 'package:phos_app/ui/features/workspace/views/glass_sheets.dart';
import 'package:phos_app/ui/features/workspace/views/workspace_shell.dart';

void main() {
  test('EditParams JSON round-trip preserves all v4.9.2 fields and masks', () {
    final p = EditParams(
      exposure: 0.45,
      contrast: 16,
      filmPrintPreset: FilmPrintPreset.cinePrint,
      filmPrintDIR: 24,
      clutName: 'Fuji/Classic Chrome',
      masks: [
        PhotoMask(
          name: '线性渐变',
          kind: MaskKind.linear,
          adjust: LocalAdjust(exposure: -0.35, temperature: -8),
        ),
      ],
    );
    final roundTrip = EditParams.fromJsonString(p.toJsonString());
    expect(roundTrip.exposure, closeTo(0.45, 1e-6));
    expect(roundTrip.contrast, closeTo(16, 1e-6));
    expect(roundTrip.filmPrintPreset, FilmPrintPreset.cinePrint);
    expect(roundTrip.filmPrintDIR, closeTo(24, 1e-6));
    expect(roundTrip.clutName, 'Fuji/Classic Chrome');
    expect(roundTrip.masks.length, 1);
    expect(roundTrip.masks.first.adjust.exposure, closeTo(-0.35, 1e-6));
    expect(ParameterGroupSchema.isModified('基本', roundTrip), isTrue);
    expect(ParameterGroupSchema.isModified('胶片 CLUT', roundTrip), isTrue);
    expect(ParameterGroupSchema.isModified('局部调整（蒙版）', roundTrip), isTrue);
  });

  test('ToneCurve evaluates smooth monotonic spline and identity check', () {
    final id = ToneCurve();
    expect(id.isIdentity, isTrue);
    expect(id.evaluate(0.5), closeTo(0.5, 1e-6));

    final lifted = ToneCurve([
      [0.0, 0.0],
      [0.5, 0.65],
      [1.0, 1.0],
    ]);
    expect(lifted.isIdentity, isFalse);
    expect(lifted.evaluate(0.5), closeTo(0.65, 1e-4));
    expect(lifted.evaluate(0.25), greaterThan(0.25));
  });

  test('Strict Mask UI invariant: inactive outside Mask category', () {
    final vm = WorkspaceViewModel();
    vm.activeCategory = InspectorCategory.light;
    expect(vm.isMaskMenuActive, isFalse);

    vm.activeCategory = InspectorCategory.masks;
    expect(vm.isMaskMenuActive, isTrue);

    vm.cropMode = true;
    expect(vm.isMaskMenuActive, isFalse);
  });

  test('HistoryStack undo/redo tracks discrete commits', () {
    final stack = HistoryStack();
    stack.reset(EditParams());
    expect(stack.canUndo, isFalse);

    stack.push(EditParams(exposure: 0.5));
    stack.push(EditParams(exposure: 1.0));
    expect(stack.canUndo, isTrue);
    expect(stack.undo()?.exposure, closeTo(0.5, 1e-6));
    expect(stack.redo()?.exposure, closeTo(1.0, 1e-6));
  });

  test('v4.9.2 NativePhotoPlanner portrait aesthetic & QAT2 adapter metadata', () {
    final plan = NativePhotoPlanner.suggest('人像通透肤色，柔和光影', EditParams());
    expect(plan.edits.hsl[1].lum, greaterThan(0));
    expect(plan.edits.curve.isIdentity, isFalse);
    expect(plan.edits.highlightRolloff, greaterThan(0));
    expect(AiAdapterStatusInfo.recommendedVersion, 'v4.9.2-v2-qat2');
    expect(AiAdapterStatusInfo.detect().version, isNotEmpty);
  });

  testWidgets('WorkspaceShell renders Liquid Glass Mode A and Mode B cleanly',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final vm = WorkspaceViewModel();
    await tester.pumpWidget(
      MaterialApp(
        theme: PhosTheme.build(dark: true),
        home: WorkspaceShell(vm: vm),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('A 沉浸'), findsOneWidget);
    expect(find.text('B 选片'), findsOneWidget);
    expect(find.text('明暗'), findsOneWidget);
    expect(find.text('色彩'), findsOneWidget);
    expect(find.text('蒙版'), findsOneWidget);

    // Switch to Mode B (Filmstrip) and back to Mode A
    await tester.tap(find.text('B 选片'));
    await tester.pumpAndSettle();
    expect(vm.workspaceMode, WorkspaceMode.filmstrip);

    await tester.tap(find.text('A 沉浸'));
    await tester.pumpAndSettle();
    expect(vm.workspaceMode, WorkspaceMode.immersive);

    // Cycle every Inspector tab to guarantee zero layout overflow across all tabs
    for (final label in ['色彩', '细节', '变换', '蒙版', '明暗']) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    // Switch back to Masks tab and verify Mask menu UI is visible
    await tester.tap(find.text('蒙版'));
    await tester.pumpAndSettle();
    expect(vm.activeCategory, InspectorCategory.masks);
    expect(find.text('新建蒙版'), findsOneWidget);
  });

  testWidgets('WorkspaceShell handles minimum window size 1120x700 and Glass Sheets',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1120, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    final vm = WorkspaceViewModel();
    late BuildContext capturedCtx;
    await tester.pumpWidget(
      MaterialApp(
        theme: PhosTheme.build(dark: true),
        home: Builder(
          builder: (ctx) {
            capturedCtx = ctx;
            return WorkspaceShell(vm: vm);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Switch to Mode B at minimum width 1120px
    await tester.tap(find.text('B 选片'));
    await tester.pumpAndSettle();
    expect(vm.workspaceMode, WorkspaceMode.filmstrip);

    // Open and close Export Glass Sheet
    showExportGlassSheet(capturedCtx, vm);
    await tester.pumpAndSettle();
    expect(find.text('导出当前照片'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    // Open and close AI Workbench Glass Sheet
    showNativeAiGlassSheet(capturedCtx, vm);
    await tester.pumpAndSettle();
    expect(find.text('端侧原生 AI 工作台'), findsOneWidget);
    Navigator.of(capturedCtx).pop();
    await tester.pumpAndSettle();

    // Open and close Presets Glass Sheet
    showPresetsGlassSheet(capturedCtx, vm);
    await tester.pumpAndSettle();
    expect(find.text('导入 LR .xmp…'), findsOneWidget);
    Navigator.of(capturedCtx).pop();
    await tester.pumpAndSettle();
  });
}
