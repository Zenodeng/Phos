import 'dart:async';
import 'package:flutter/services.dart';

class FrameRenderEvent {
  final int slot;
  final int width;
  final int height;
  final int requestId;
  final String error;

  const FrameRenderEvent({
    required this.slot,
    required this.width,
    required this.height,
    required this.requestId,
    this.error = '',
  });
}

class NativeBridge {
  static final NativeBridge shared = NativeBridge._();
  static const MethodChannel _channel = MethodChannel('phos/native');

  final StreamController<FrameRenderEvent> _frameEvents =
      StreamController<FrameRenderEvent>.broadcast();

  Stream<FrameRenderEvent> get frameEvents => _frameEvents.stream;

  int mainTextureId = -1;
  int secondaryTextureId = -1;
  bool _initialized = false;

  NativeBridge._() {
    _channel.setMethodCallHandler(_onNativeCall);
  }

  Future<dynamic> _onNativeCall(MethodCall call) async {
    if (call.method == 'onFrameRendered' && call.arguments is Map) {
      final m = Map<String, dynamic>.from(call.arguments as Map);
      _frameEvents.add(FrameRenderEvent(
        slot: (m['slot'] as num?)?.toInt() ?? 0,
        width: (m['width'] as num?)?.toInt() ?? 0,
        height: (m['height'] as num?)?.toInt() ?? 0,
        requestId: (m['requestId'] as num?)?.toInt() ?? 0,
        error: m['error']?.toString() ?? '',
      ));
    }
  }

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>('getTextures');
      if (map != null) {
        mainTextureId = (map['mainTextureId'] as num?)?.toInt() ?? -1;
        secondaryTextureId = (map['secondaryTextureId'] as num?)?.toInt() ?? -1;
      }
    } catch (_) {}
  }

  Future<void> submitRenderFrame({
    int slot = 0,
    required int enginePtr,
    required int imagePtr,
    required String paramsJson,
    bool fullRes = false,
    bool interactiveDraft = false,
    bool cropMode = false,
    bool beforeOriginal = false,
    bool lensCompare = false,
    bool splitComparison = false,
    double splitPosition = 0.5,
    int clippingOverlay = 0,
    String softProofJson = '',
    String maskOverlayId = '',
    int requestId = 0,
  }) async {
    try {
      await _channel.invokeMethod('submitRenderFrame', {
        'slot': slot,
        'enginePtr': enginePtr,
        'imagePtr': imagePtr,
        'paramsJson': paramsJson,
        'fullRes': fullRes,
        'interactiveDraft': interactiveDraft,
        'cropMode': cropMode,
        'beforeOriginal': beforeOriginal,
        'lensCompare': lensCompare,
        'splitComparison': splitComparison,
        'splitPosition': splitPosition,
        'clippingOverlay': clippingOverlay,
        'softProofJson': softProofJson,
        'maskOverlayId': maskOverlayId,
        'requestId': requestId,
      });
    } catch (_) {}
  }

  Future<void> clearTexture({int slot = 0}) async {
    try {
      await _channel.invokeMethod('clearTexture', {'slot': slot});
    } catch (_) {}
  }

  Future<bool> retireRenderImage(int imageAddress) async {
    try {
      return await _channel.invokeMethod<bool>('retireRenderImage', {
            'imagePtr': imageAddress,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> stopRenders() async {
    try {
      await _channel.invokeMethod<void>('stopRenders');
    } catch (_) {}
  }

  Future<void> startDrag() async {
    try {
      await _channel.invokeMethod('startDrag');
    } catch (_) {}
  }

  Future<void> minimize() async {
    try {
      await _channel.invokeMethod('minimize');
    } catch (_) {}
  }

  Future<void> toggleMaximize() async {
    try {
      await _channel.invokeMethod('toggleMaximize');
    } catch (_) {}
  }

  Future<void> close() async {
    try {
      await _channel.invokeMethod('close');
    } catch (_) {}
  }

  Future<void> setTitle(String title) async {
    try {
      await _channel.invokeMethod('setTitle', {'title': title});
    } catch (_) {}
  }

  Future<void> setDarkMode(bool dark) async {
    try {
      await _channel.invokeMethod('setDarkMode', {'dark': dark});
    } catch (_) {}
  }

  Future<String?> pickFolder({String title = '选择照片文件夹'}) async {
    try {
      final path = await _channel.invokeMethod<String>('pickFolder', {'title': title});
      return (path != null && path.isNotEmpty) ? path : null;
    } catch (_) {
      return null;
    }
  }

  Future<List<String>> pickFiles({
    String title = '选择文件',
    bool multiple = true,
    List<Map<String, String>> filters = const [],
  }) async {
    try {
      final res = await _channel.invokeListMethod<String>('pickFiles', {
        'title': title,
        'multiple': multiple,
        'filters': filters,
      });
      return res ?? [];
    } catch (_) {
      return [];
    }
  }

  Future<String?> saveFile({
    String title = '导出照片',
    String defaultName = 'output.jpg',
    String defaultExt = 'jpg',
    List<Map<String, String>> filters = const [],
  }) async {
    try {
      final path = await _channel.invokeMethod<String>('saveFile', {
        'title': title,
        'defaultName': defaultName,
        'defaultExt': defaultExt,
        'filters': filters,
      });
      return (path != null && path.isNotEmpty) ? path : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> revealInExplorer(String path) async {
    try {
      await _channel.invokeMethod('revealInExplorer', {'path': path});
    } catch (_) {}
  }
}
