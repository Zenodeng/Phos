import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:phos_app/data/services/sidecar_store.dart';
import 'package:phos_app/domain/models/edit_params.dart';
import 'package:phos_app/domain/models/sidecar_models.dart';
import 'package:phos_app/ui/features/workspace/view_models/workspace_view_model.dart';
import 'package:xml/xml.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('XMP save dialog exports the live edit and reports cancellation/failure', () async {
    final dir = Directory.systemTemp.createTempSync('phos-xmp-test-');
    final vm = WorkspaceViewModel();
    final channel = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const native = MethodChannel('phos/native');
    addTearDown(() {
      vm.dispose();
      channel.setMockMethodCallHandler(native, null);
      dir.deleteSync(recursive: true);
    });
    final original = File(p.join(dir.path, '原图.ARW'))..writeAsStringSync('original');
    final item = PhotoItem(filePath: original.path, rating: 4, keywords: ['A & B']);
    vm.items.add(item);
    vm.currentIndex = 0;
    vm.params = EditParams(exposure: 0.75);
    final sidecar = File(p.join(dir.path, '导出.xmp'))..writeAsStringSync('previous');
    String? chosen = sidecar.path;
    channel.setMockMethodCallHandler(native, (call) async {
      expect(call.method, 'saveFile');
      expect(call.arguments['defaultName'], '原图.xmp');
      return chosen;
    });
    await vm.promptExportPhotoXmp(item);
    expect(vm.statusMessage, contains('XMP 已保存'));
    final doc = XmlDocument.parse(sidecar.readAsStringSync());
    final settings = doc.descendants.whereType<XmlElement>().firstWhere((e) => e.localName == 'Description');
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
  });
}
