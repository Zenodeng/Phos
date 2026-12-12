import 'dart:io';
import 'dart:typed_data' show Endian;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phos_app/data/services/camera_card.dart';
import 'package:phos_app/data/services/sidecar_store.dart';
import 'package:phos_app/data/services/windows_update.dart';
import 'package:phos_app/domain/models/edit_params.dart';
import 'package:phos_app/domain/models/sidecar_models.dart';
import 'package:phos_app/ui/features/workspace/view_models/workspace_view_model.dart';
import 'package:phos_app/ui/features/workspace/views/workspace_shell.dart';
import 'package:xml/xml.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'XMP save dialog exports the live edit and reports cancellation/failure',
    () async {
      final dir = Directory.systemTemp.createTempSync('phos-xmp-test-');
      final vm = WorkspaceViewModel();
      final channel =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const native = MethodChannel('phos/native');
      addTearDown(() {
        vm.dispose();
        channel.setMockMethodCallHandler(native, null);
        dir.deleteSync(recursive: true);
      });
      final original = File(p.join(dir.path, '原图.ARW'))
        ..writeAsStringSync('original');
      final item = PhotoItem(
        filePath: original.path,
        rating: 4,
        keywords: ['A & B'],
      );
      vm.items.add(item);
      vm.currentIndex = 0;
      vm.params = EditParams(exposure: 0.75);
      final sidecar = File(p.join(dir.path, '导出.xmp'))
        ..writeAsStringSync('previous');
      String? chosen = sidecar.path;
      channel.setMockMethodCallHandler(native, (call) async {
        expect(call.method, 'saveFile');
        expect(call.arguments['defaultName'], '原图.xmp');
        return chosen;
      });
      await vm.promptExportPhotoXmp(item);
      expect(vm.statusMessage, contains('XMP 已保存'));
      final doc = XmlDocument.parse(sidecar.readAsStringSync());
      final settings = doc.descendants.whereType<XmlElement>().firstWhere(
        (e) => e.localName == 'Description',
      );
      expect(settings.getAttribute('crs:Exposure2012'), '0.750');
      expect(settings.getAttribute('xmp:Rating'), '4');
      expect(doc.innerText, contains('A & B'));
      expect(original.readAsStringSync(), 'original');
      chosen = original.path;
      await vm.promptExportPhotoXmp(item);
      expect(vm.statusMessage, contains('无法保存 XMP'));
      expect(original.readAsStringSync(), 'original');
      chosen = null;
      vm.statusMessage = '';
      await vm.promptExportPhotoXmp(item);
      expect(vm.statusMessage, isEmpty);
      expect(SidecarStore.parseXmpPreset(sidecar.path)?.params.exposure, 0.75);
    },
  );

  test(
    'camera card scan and import preserve original files and camera ratings',
    () async {
      final root = Directory.systemTemp.createTempSync('phos-card-test-');
      final card = Directory(p.join(root.path, 'card'));
      final source = Directory(p.join(card.path, 'DCIM', '100SONY'))
        ..createSync(recursive: true);
      final dest = Directory(p.join(root.path, 'local'))..createSync();
      final raw = File(p.join(source.path, 'DSC001.ARW'));
      final jpeg = File(p.join(source.path, 'DSC001.JPG'))
        ..writeAsBytesSync([255, 216, 255, 217]);
      addTearDown(() => root.deleteSync(recursive: true));

      // Little-endian TIFF with Rating = 4 and DateTimeOriginal = 2026:12:09 10:30:00.
      final tiff = ByteData(58)
        ..setUint16(0, 0x4949)
        ..setUint16(2, 42, Endian.little)
        ..setUint32(4, 8, Endian.little)
        ..setUint16(8, 2, Endian.little)
        ..setUint16(10, 0x4746, Endian.little)
        ..setUint16(12, 3, Endian.little)
        ..setUint32(14, 1, Endian.little)
        ..setUint16(18, 4, Endian.little)
        ..setUint16(22, 0x9003, Endian.little)
        ..setUint16(24, 2, Endian.little)
        ..setUint32(26, 20, Endian.little)
        ..setUint32(30, 38, Endian.little);
      final bytes = tiff.buffer.asUint8List();
      bytes.setRange(38, 57, '2026:12:09 10:30:00'.codeUnits);
      raw.writeAsBytesSync(bytes);
      if (Platform.isWindows) {
        final attribute = Process.runSync('attrib.exe', ['+R', raw.path]);
        expect(attribute.exitCode, 0);
      }
      addTearDown(() {
        if (Platform.isWindows) Process.runSync('attrib.exe', ['-R', raw.path]);
      });
      if (Platform.isWindows) {
        expect(await CameraCardService.detect(), isA<List<String>>());
      }
      final scan = await CameraCardService.scan(card.path, {'.arw', '.jpg'});
      expect(scan.photos, hasLength(2));
      expect(scan.photos.map((photo) => photo.rating), everyElement(4));
      if (Platform.isWindows) {
        expect(scan.photos.map((photo) => photo.protected), everyElement(true));
      }
      final rawPhoto = scan.photos.singleWhere(
        (photo) => p.extension(photo.path) == '.ARW',
      );
      expect(rawPhoto.day, '2026-12-09');
      await expectLater(
        CameraCardService.import(
          scan,
          scan.photos,
          card.path,
          CardFolderLayout.flat,
        ),
        throwsA(isA<FileSystemException>()),
      );

      final collision =
          File(p.join(dest.path, '2026-12-09', '4-stars', 'DSC001.ARW'))
            ..createSync(recursive: true)
            ..writeAsStringSync('existing');
      final imported = await CameraCardService.import(
        scan,
        [rawPhoto],
        dest.path,
        CardFolderLayout.dateAndRating,
      );
      expect(imported.errors, isEmpty);
      expect(p.basename(imported.paths.single), 'DSC001 (2).ARW');
      expect(File(imported.paths.single).readAsBytesSync(), bytes);
      expect(SidecarStore.load(imported.paths.single).sidecar.rating, 4);
      expect(collision.readAsStringSync(), 'existing');
      expect(raw.readAsBytesSync(), bytes);
      expect(jpeg.readAsBytesSync(), [255, 216, 255, 217]);
      expect(source.listSync(), hasLength(2));
    },
  );

  test('Windows update selects only newer official x64 packages with a SHA-256 digest', () async {
    Map<String, Object> release(
      String version, {
      String? tag,
      String? host,
      bool draft = false,
    }) {
      final name = 'Phos-$version-Windows-x64.zip';
      final actualTag = tag ?? 'windows-$version';
      return {
        'tag_name': actualTag,
        'draft': draft,
        'assets': [
          {
            'name': name,
            'state': 'uploaded',
            'size': 123,
            'digest': 'sha256:${'a' * 64}',
            'browser_download_url':
                'https://${host ?? 'github.com'}/Zenodeng/Phos/releases/download/$actualTag/$name',
          },
        ],
      };
    }

    final valid = release('5.0.10');
    final choices = [
      release('9.0.0', tag: 'v9.0.0'),
      release('7.0.0', host: 'example.com'),
      release('6.0.0', draft: true),
      valid,
      release('5.0.2'),
      release('5.0.0'),
    ];
    final update = WindowsUpdateService.selectRelease(choices, '5.0.1');
    expect(update?.version, '5.0.10');
    expect(update?.sha256Hex, 'a' * 64);
    expect(WindowsUpdateService.selectRelease(choices, '5.0.10'), isNull);
    final hosts = <String>[];
    final fallback = await WindowsUpdateService.checkSources('5.0.1', (
      uri,
    ) async {
      hosts.add(uri.host);
      if (hosts.length == 1) throw const HttpException('HTTP 403');
      if (hosts.length == 2) return [];
      return choices;
    });
    expect(hosts, ['api.github.com', 'zenodeng.com', 'zenodeng.github.io']);
    expect(fallback?.version, '5.0.10');
    expect(
      await WindowsUpdateService.checkSources('5.0.10', (uri) async => choices),
      isNull,
    );
    await expectLater(
      WindowsUpdateService.checkSources(
        '5.0.1',
        (uri) async => [release('9.0.1', host: 'example.com')],
      ),
      throwsFormatException,
    );
    ((valid['assets'] as List).single as Map).remove('digest');
    expect(
      WindowsUpdateService.selectRelease(choices, '5.0.1')?.version,
      '5.0.2',
    );
  });

  testWidgets(
    'F1 opens the manual and its update chapter opens the update panel',
    (tester) async {
      tester.view.physicalSize = const Size(1120, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final vm = WorkspaceViewModel();
      addTearDown(vm.dispose);
      for (final dark in [true, false]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? ThemeData.dark() : ThemeData.light(),
            home: WorkspaceShell(vm: vm),
          ),
        );
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.f1);
        await tester.pumpAndSettle();
        expect(find.text('交互式手册'), findsOneWidget);
        await tester.tap(find.text('实战流程'));
        await tester.pumpAndSettle();
        final step = find.byType(CheckboxListTile).first;
        await tester.tap(step);
        await tester.pumpAndSettle();
        expect(tester.widget<CheckboxListTile>(step).value, isTrue);

        await tester.tap(find.text('功能速查'));
        await tester.pumpAndSettle();
        final search = find.widgetWithText(TextField, '搜索功能或快捷键');
        await tester.enterText(search, 'XMP');
        await tester.pumpAndSettle();
        expect(find.widgetWithText(ListTile, '导出与旁档'), findsOneWidget);
        expect(find.widgetWithText(ListTile, '应用更新'), findsNothing);
        await tester.enterText(search, '应用更新');
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ListTile, '应用更新'));
        await tester.pumpAndSettle();
        expect(find.textContaining('可更新并重启'), findsOneWidget);
        await tester.tap(find.text('打开工具'));
        await tester.pumpAndSettle();
        expect(find.text('检查更新'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('检查更新'), findsNothing);
        expect(tester.takeException(), isNull);
      }
    },
  );
}
