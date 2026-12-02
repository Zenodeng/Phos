import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import '../../domain/models/sidecar_models.dart';

final class _PhosImageInfoStruct extends ffi.Struct {
  @ffi.Int32()
  external int width;
  @ffi.Int32()
  external int height;
  @ffi.Int32()
  external int isRaw;
  @ffi.Int32()
  external int hasDisparity;
  @ffi.Float()
  external double iso;
  @ffi.Float()
  external double shutterSeconds;
  @ffi.Float()
  external double aperture;
  @ffi.Float()
  external double focalLengthMm;
  @ffi.Array(64)
  external ffi.Array<ffi.Uint8> cameraMake;
  @ffi.Array(96)
  external ffi.Array<ffi.Uint8> cameraModel;
  @ffi.Array(128)
  external ffi.Array<ffi.Uint8> lensModel;
}

typedef _EngineCreateNative = ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);
typedef _EngineCreateDart = ffi.Pointer<ffi.Void> Function(
    ffi.Pointer<Utf8>, ffi.Pointer<Utf8>);

typedef _EngineDestroyNative = ffi.Void Function(ffi.Pointer<ffi.Void>);
typedef _EngineDestroyDart = void Function(ffi.Pointer<ffi.Void>);

typedef _SelfTestNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<Utf8>, ffi.Int32);
typedef _SelfTestDart = int Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<Utf8>, int);

typedef _ImageOpenExNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Int32,
  ffi.Int32,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<_PhosImageInfoStruct>,
  ffi.Pointer<Utf8>,
  ffi.Int32,
);
typedef _ImageOpenExDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  int,
  int,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<_PhosImageInfoStruct>,
  ffi.Pointer<Utf8>,
  int,
);

typedef _ImageReleaseNative = ffi.Void Function(ffi.Pointer<ffi.Void>);
typedef _ImageReleaseDart = void Function(ffi.Pointer<ffi.Void>);

typedef _RenderThumbNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Int32,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<ffi.Uint8>,
  ffi.Int32,
  ffi.Pointer<Utf8>,
  ffi.Int32,
);
typedef _RenderThumbDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  int,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<Utf8>,
  int,
);

typedef _HistogramNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<ffi.Int32>,
);
typedef _HistogramDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<ffi.Int32>,
);

typedef _SampleColorNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Double,
  ffi.Double,
  ffi.Int32,
  ffi.Pointer<ffi.Double>,
  ffi.Pointer<ffi.Double>,
  ffi.Pointer<ffi.Double>,
);
typedef _SampleColorDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  double,
  double,
  int,
  ffi.Pointer<ffi.Double>,
  ffi.Pointer<ffi.Double>,
  ffi.Pointer<ffi.Double>,
);

typedef _SampleDepthNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Double,
  ffi.Double,
  ffi.Int32,
  ffi.Int32,
  ffi.Pointer<ffi.Double>,
);
typedef _SampleDepthDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  double,
  double,
  int,
  int,
  ffi.Pointer<ffi.Double>,
);

typedef _AutoStraightenJsonNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Int32,
);
typedef _AutoStraightenJsonDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  int,
);

typedef _AutoToneJsonNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Int32,
);
typedef _AutoToneJsonDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  int,
);

typedef _ListJsonNative = ffi.Int32 Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<Utf8>, ffi.Int32);
typedef _ListJsonDart = int Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<Utf8>, int);

typedef _ImportNamedNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Int32,
  ffi.Pointer<Utf8>,
  ffi.Int32,
);
typedef _ImportNamedDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  int,
  ffi.Pointer<Utf8>,
  int,
);

typedef _LensAutoMatchNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Double,
  ffi.Double,
  ffi.Pointer<Utf8>,
  ffi.Int32,
);
typedef _LensAutoMatchDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  double,
  double,
  ffi.Pointer<Utf8>,
  int,
);

typedef _LensResolveNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Double,
  ffi.Double,
  ffi.Double,
  ffi.Double,
  ffi.Pointer<Utf8>,
  ffi.Int32,
);
typedef _LensResolveDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  double,
  double,
  double,
  double,
  ffi.Pointer<Utf8>,
  int,
);

typedef _LensImportXmlNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<Utf8>,
  ffi.Int32,
);
typedef _LensImportXmlDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<Utf8>,
  int,
);

typedef _ExportImageNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Int32,
);
typedef _ExportImageDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  int,
);

typedef _ColorMatchNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Int32,
  ffi.Pointer<Utf8>,
  ffi.Int32,
);
typedef _ColorMatchDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  int,
  ffi.Pointer<Utf8>,
  int,
);

typedef _CullAnalyzeNative = ffi.Int32 Function(
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Int32,
  ffi.Pointer<Utf8>,
  ffi.Int32,
);
typedef _CullAnalyzeDart = int Function(
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  int,
  ffi.Pointer<Utf8>,
  int,
);

typedef _FuseFilesNative = ffi.Int32 Function(
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Int32,
  ffi.Int32,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<Utf8>,
  ffi.Int32,
);
typedef _FuseFilesDart = int Function(
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  int,
  int,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<Utf8>,
  int,
);

typedef _StitchPanoramaNative = ffi.Int32 Function(
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  ffi.Int32,
  ffi.Int32,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<Utf8>,
  ffi.Int32,
);
typedef _StitchPanoramaDart = int Function(
  ffi.Pointer<Utf8>,
  ffi.Pointer<Utf8>,
  int,
  int,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<ffi.Int32>,
  ffi.Pointer<Utf8>,
  int,
);

typedef _ClearCacheNative = ffi.Void Function(ffi.Pointer<ffi.Void>);
typedef _ClearCacheDart = void Function(ffi.Pointer<ffi.Void>);

typedef _InvalidateAiMaskNative = ffi.Void Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>);
typedef _InvalidateAiMaskDart = void Function(
    ffi.Pointer<ffi.Void>, ffi.Pointer<ffi.Void>);

String _readFixedCString(ffi.Array<ffi.Uint8> arr, int maxLen) {
  final bytes = <int>[];
  for (int i = 0; i < maxLen; i++) {
    final b = arr[i];
    if (b == 0) break;
    bytes.add(b);
  }
  return utf8.decode(bytes, allowMalformed: true);
}

class OpenedImage {
  final int handleAddress;
  final PhotoImageInfo info;
  const OpenedImage(this.handleAddress, this.info);
}

class HistogramData {
  final List<int> r;
  final List<int> g;
  final List<int> b;
  final List<int> l;
  const HistogramData(this.r, this.g, this.b, this.l);

  static final HistogramData empty = HistogramData(
    List.filled(256, 0),
    List.filled(256, 0),
    List.filled(256, 0),
    List.filled(256, 0),
  );
}

class RenderedThumb {
  final int width;
  final int height;
  final Uint8List rgba;
  const RenderedThumb(this.width, this.height, this.rgba);
}

class PhosEngineFfi {
  ffi.DynamicLibrary? _lib;
  ffi.Pointer<ffi.Void> _engine = ffi.nullptr;
  String? _initError;
  String _selfTestReport = '';

  late _EngineCreateDart _engineCreate;
  late _EngineDestroyDart _engineDestroy;
  late _SelfTestDart _selfTest;
  late _ImageOpenExDart _imageOpenEx;
  late _ImageReleaseDart _imageRelease;
  late _RenderThumbDart _renderThumbBgra8;
  late _HistogramDart _renderHistogram;
  late _SampleColorDart _sampleColor;
  late _SampleDepthDart _sampleDepth;
  late _AutoStraightenJsonDart _autoStraightenJson;
  late _AutoToneJsonDart _autoToneJson;
  late _ListJsonDart _clutListJson;
  late _ImportNamedDart _clutImport;
  late _ListJsonDart _dcpListJson;
  late _ImportNamedDart _dcpImport;
  late _ListJsonDart _iccListJson;
  late _ImportNamedDart _iccImport;
  late _ListJsonDart _lensListJson;
  late _LensAutoMatchDart _lensAutoMatchJson;
  late _LensResolveDart _lensResolveJson;
  late _LensImportXmlDart _lensImportXml;
  late _ExportImageDart _exportImage;
  late _ColorMatchDart _colorMatchJson;
  late _CullAnalyzeDart _cullAnalyzeFileJson;
  late _FuseFilesDart _fuseFiles;
  late _StitchPanoramaDart _stitchPanorama;
  late _ClearCacheDart _clearStageCache;
  late _InvalidateAiMaskDart _invalidateAiMaskCache;

  bool get isReady => _engine != ffi.nullptr;
  int get engineAddress => _engine.address;
  String? get initError => _initError;
  String get selfTestReport => _selfTestReport;

  static (String dllPath, String shaderDir, String assetsDir) _resolvePaths() {
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final candidates = [
      (
        p.join(exeDir, 'PhosEngine.dll'),
        p.join(exeDir, 'shaders'),
        p.join(exeDir, 'assets'),
      ),
      (
        p.normalize(p.join(exeDir, '..', '..', '..', '..', '..', '..', 'engine', 'build', 'PhosEngine.dll')),
        p.normalize(p.join(exeDir, '..', '..', '..', '..', '..', '..', 'engine', 'build', 'shaders')),
        p.normalize(p.join(exeDir, '..', '..', '..', '..', '..', '..', 'assets')),
      ),
      (
        p.normalize(p.join(Directory.current.path, '..', 'engine', 'build', 'PhosEngine.dll')),
        p.normalize(p.join(Directory.current.path, '..', 'engine', 'build', 'shaders')),
        p.normalize(p.join(Directory.current.path, '..', 'assets')),
      ),
      (
        p.normalize(p.join(Directory.current.path, 'engine', 'build', 'PhosEngine.dll')),
        p.normalize(p.join(Directory.current.path, 'engine', 'build', 'shaders')),
        p.normalize(p.join(Directory.current.path, 'assets')),
      ),
    ];
    for (final c in candidates) {
      if (File(c.$1).existsSync()) return c;
    }
    return ('PhosEngine.dll', p.join(exeDir, 'shaders'), p.join(exeDir, 'assets'));
  }

  bool initialize() {
    if (isReady) return true;
    final (dllPath, shaderDir, assetsDir) = _resolvePaths();
    try {
      _lib = ffi.DynamicLibrary.open(dllPath);
      final lib = _lib!;
      _engineCreate = lib.lookupFunction<_EngineCreateNative, _EngineCreateDart>('phos_engine_create');
      _engineDestroy = lib.lookupFunction<_EngineDestroyNative, _EngineDestroyDart>('phos_engine_destroy');
      _selfTest = lib.lookupFunction<_SelfTestNative, _SelfTestDart>('phos_engine_self_test');
      _imageOpenEx = lib.lookupFunction<_ImageOpenExNative, _ImageOpenExDart>('phos_image_open_ex');
      _imageRelease = lib.lookupFunction<_ImageReleaseNative, _ImageReleaseDart>('phos_image_release');
      _renderThumbBgra8 = lib.lookupFunction<_RenderThumbNative, _RenderThumbDart>('phos_render_thumbnail_bgra8');
      _renderHistogram = lib.lookupFunction<_HistogramNative, _HistogramDart>('phos_render_histogram');
      _sampleColor = lib.lookupFunction<_SampleColorNative, _SampleColorDart>('phos_sample_color');
      _sampleDepth = lib.lookupFunction<_SampleDepthNative, _SampleDepthDart>('phos_sample_depth');
      _autoStraightenJson = lib.lookupFunction<_AutoStraightenJsonNative, _AutoStraightenJsonDart>('phos_auto_straighten_json');
      _autoToneJson = lib.lookupFunction<_AutoToneJsonNative, _AutoToneJsonDart>('phos_auto_tone_json');
      _clutListJson = lib.lookupFunction<_ListJsonNative, _ListJsonDart>('phos_clut_list_json');
      _clutImport = lib.lookupFunction<_ImportNamedNative, _ImportNamedDart>('phos_clut_import');
      _dcpListJson = lib.lookupFunction<_ListJsonNative, _ListJsonDart>('phos_dcp_list_json');
      _dcpImport = lib.lookupFunction<_ImportNamedNative, _ImportNamedDart>('phos_dcp_import');
      _iccListJson = lib.lookupFunction<_ListJsonNative, _ListJsonDart>('phos_icc_list_json');
      _iccImport = lib.lookupFunction<_ImportNamedNative, _ImportNamedDart>('phos_icc_import');
      _lensListJson = lib.lookupFunction<_ListJsonNative, _ListJsonDart>('phos_lens_list_json');
      _lensAutoMatchJson = lib.lookupFunction<_LensAutoMatchNative, _LensAutoMatchDart>('phos_lens_auto_match_json');
      _lensResolveJson = lib.lookupFunction<_LensResolveNative, _LensResolveDart>('phos_lens_resolve_json');
      _lensImportXml = lib.lookupFunction<_LensImportXmlNative, _LensImportXmlDart>('phos_lens_import_xml');
      _exportImage = lib.lookupFunction<_ExportImageNative, _ExportImageDart>('phos_export_image');
      _colorMatchJson = lib.lookupFunction<_ColorMatchNative, _ColorMatchDart>('phos_color_match_json');
      _cullAnalyzeFileJson = lib.lookupFunction<_CullAnalyzeNative, _CullAnalyzeDart>('phos_cull_analyze_file_json');
      _fuseFiles = lib.lookupFunction<_FuseFilesNative, _FuseFilesDart>('phos_fuse_files');
      _stitchPanorama = lib.lookupFunction<_StitchPanoramaNative, _StitchPanoramaDart>('phos_stitch_panorama');
      _clearStageCache = lib.lookupFunction<_ClearCacheNative, _ClearCacheDart>('phos_clear_stage_cache');
      _invalidateAiMaskCache = lib.lookupFunction<_InvalidateAiMaskNative, _InvalidateAiMaskDart>('phos_invalidate_ai_mask_cache');

      final sPtr = shaderDir.toNativeUtf8();
      final aPtr = assetsDir.toNativeUtf8();
      try {
        _engine = _engineCreate(sPtr, aPtr);
      } finally {
        calloc.free(sPtr);
        calloc.free(aPtr);
      }
      if (_engine == ffi.nullptr) {
        _initError = 'phos_engine_create failed (shaders=$shaderDir, assets=$assetsDir)';
        return false;
      }
      _selfTestReport = runSelfTest();
      return true;
    } catch (e) {
      _initError = 'Failed loading PhosEngine.dll ($dllPath): $e';
      return false;
    }
  }

  String runSelfTest() {
    if (!isReady) return 'Engine unavailable';
    final buf = calloc<ffi.Uint8>(1024).cast<Utf8>();
    try {
      _selfTest(_engine, buf, 1024);
      return buf.toDartString();
    } finally {
      calloc.free(buf);
    }
  }

  (OpenedImage?, String?) openImage(
    String filePath, {
    bool rawEmbeddedLens = true,
    int libRawHighlightMode = 5,
  }) {
    if (!isReady) return (null, 'Engine not ready');
    final pathPtr = filePath.toNativeUtf8();
    final outImg = calloc<ffi.Pointer<ffi.Void>>();
    final info = calloc<_PhosImageInfoStruct>();
    final err = calloc<ffi.Uint8>(512).cast<Utf8>();
    try {
      final rc = _imageOpenEx(
        _engine,
        pathPtr,
        rawEmbeddedLens ? 1 : 0,
        libRawHighlightMode,
        outImg,
        info,
        err,
        512,
      );
      if (rc != 0 || outImg.value == ffi.nullptr) {
        return (null, err.toDartString());
      }
      final ref = info.ref;
      final parsedInfo = PhotoImageInfo(
        width: ref.width,
        height: ref.height,
        isRaw: ref.isRaw != 0,
        hasDisparity: ref.hasDisparity != 0,
        iso: ref.iso,
        shutterSeconds: ref.shutterSeconds,
        aperture: ref.aperture,
        focalLengthMm: ref.focalLengthMm,
        cameraMake: _readFixedCString(ref.cameraMake, 64),
        cameraModel: _readFixedCString(ref.cameraModel, 96),
        lensModel: _readFixedCString(ref.lensModel, 128),
      );
      return (OpenedImage(outImg.value.address, parsedInfo), null);
    } finally {
      calloc.free(pathPtr);
      calloc.free(outImg);
      calloc.free(info);
      calloc.free(err);
    }
  }

  void releaseImage(int handleAddress) {
    if (!isReady || handleAddress == 0) return;
    _imageRelease(ffi.Pointer<ffi.Void>.fromAddress(handleAddress));
  }

  RenderedThumb? renderThumbnailRgba(int imageAddress, String paramsJson,
      {int maxEdge = 220}) {
    if (!isReady || imageAddress == 0) return null;
    final imgPtr = ffi.Pointer<ffi.Void>.fromAddress(imageAddress);
    final pPtr = paramsJson.toNativeUtf8();
    final outW = calloc<ffi.Int32>();
    final outH = calloc<ffi.Int32>();
    final cap = maxEdge * maxEdge * 4;
    final buf = calloc<ffi.Uint8>(cap);
    final err = calloc<ffi.Uint8>(256).cast<Utf8>();
    try {
      final rc = _renderThumbBgra8(
          _engine, imgPtr, pPtr, maxEdge, outW, outH, buf, cap, err, 256);
      if (rc != 0 || outW.value <= 0 || outH.value <= 0) return null;
      final w = outW.value;
      final h = outH.value;
      final len = w * h * 4;
      final src = buf.asTypedList(len);
      // Convert BGRA8 -> RGBA8 for Flutter decodeImageFromPixels
      final rgba = Uint8List(len);
      for (int i = 0; i < len; i += 4) {
        rgba[i] = src[i + 2];
        rgba[i + 1] = src[i + 1];
        rgba[i + 2] = src[i];
        rgba[i + 3] = src[i + 3];
      }
      return RenderedThumb(w, h, rgba);
    } finally {
      calloc.free(pPtr);
      calloc.free(outW);
      calloc.free(outH);
      calloc.free(buf);
      calloc.free(err);
    }
  }

  HistogramData computeHistogram(int imageAddress, String paramsJson) {
    if (!isReady || imageAddress == 0) return HistogramData.empty;
    final imgPtr = ffi.Pointer<ffi.Void>.fromAddress(imageAddress);
    final pPtr = paramsJson.toNativeUtf8();
    final r = calloc<ffi.Int32>(256);
    final g = calloc<ffi.Int32>(256);
    final b = calloc<ffi.Int32>(256);
    final l = calloc<ffi.Int32>(256);
    try {
      final rc = _renderHistogram(_engine, imgPtr, pPtr, r, g, b, l);
      if (rc != 0) return HistogramData.empty;
      return HistogramData(
        List<int>.from(r.asTypedList(256)),
        List<int>.from(g.asTypedList(256)),
        List<int>.from(b.asTypedList(256)),
        List<int>.from(l.asTypedList(256)),
      );
    } finally {
      calloc.free(pPtr);
      calloc.free(r);
      calloc.free(g);
      calloc.free(b);
      calloc.free(l);
    }
  }

  List<double>? sampleColor(
      int imageAddress, String paramsJson, double nx, double ny,
      {bool beforeAdjustments = false}) {
    if (!isReady || imageAddress == 0) return null;
    final imgPtr = ffi.Pointer<ffi.Void>.fromAddress(imageAddress);
    final pPtr = paramsJson.toNativeUtf8();
    final outR = calloc<ffi.Double>();
    final outG = calloc<ffi.Double>();
    final outB = calloc<ffi.Double>();
    try {
      final rc = _sampleColor(_engine, imgPtr, pPtr, nx, ny,
          beforeAdjustments ? 1 : 0, outR, outG, outB);
      if (rc != 0) return null;
      return [outR.value, outG.value, outB.value];
    } finally {
      calloc.free(pPtr);
      calloc.free(outR);
      calloc.free(outG);
      calloc.free(outB);
    }
  }

  double? sampleDepth(int imageAddress, String paramsJson, double nx, double ny) {
    if (!isReady || imageAddress == 0) return null;
    final imgPtr = ffi.Pointer<ffi.Void>.fromAddress(imageAddress);
    final pPtr = paramsJson.toNativeUtf8();
    final outD = calloc<ffi.Double>();
    try {
      final rc = _sampleDepth(_engine, imgPtr, pPtr, nx, ny, 0, 0, outD);
      return rc == 0 ? outD.value : null;
    } finally {
      calloc.free(pPtr);
      calloc.free(outD);
    }
  }

  Map<String, dynamic>? autoTone(int imageAddress, {String forcedScene = ''}) {
    if (!isReady || imageAddress == 0) return null;
    final imgPtr = ffi.Pointer<ffi.Void>.fromAddress(imageAddress);
    final sPtr = forcedScene.toNativeUtf8();
    final out = calloc<ffi.Uint8>(8192).cast<Utf8>();
    try {
      final rc = _autoToneJson(_engine, imgPtr, sPtr, out, 8192);
      if (rc <= 0) return null;
      final parsed = jsonDecode(out.toDartString());
      return parsed is Map<String, dynamic> ? parsed : null;
    } catch (_) {
      return null;
    } finally {
      calloc.free(sPtr);
      calloc.free(out);
    }
  }

  Map<String, dynamic>? autoStraighten(int imageAddress) {
    if (!isReady || imageAddress == 0) return null;
    final imgPtr = ffi.Pointer<ffi.Void>.fromAddress(imageAddress);
    final out = calloc<ffi.Uint8>(1024).cast<Utf8>();
    try {
      final rc = _autoStraightenJson(_engine, imgPtr, out, 1024);
      if (rc <= 0) return null;
      final parsed = jsonDecode(out.toDartString());
      return parsed is Map<String, dynamic> ? parsed : null;
    } catch (_) {
      return null;
    } finally {
      calloc.free(out);
    }
  }

  List<String> listCluts() => _readJsonStringList(_clutListJson, 65536);
  List<String> listDcpProfiles() => _readJsonStringList(_dcpListJson, 32768);
  List<String> listIccProfiles() => _readJsonStringList(_iccListJson, 32768);

  List<Map<String, dynamic>> listLensProfiles() {
    if (!isReady) return [];
    final out = calloc<ffi.Uint8>(262144).cast<Utf8>();
    try {
      final rc = _lensListJson(_engine, out, 262144);
      if (rc <= 0) return [];
      final decoded = jsonDecode(out.toDartString());
      if (decoded is List) {
        return decoded.whereType<Map<String, dynamic>>().toList();
      }
      return [];
    } catch (_) {
      return [];
    } finally {
      calloc.free(out);
    }
  }

  Map<String, dynamic>? autoMatchLens(
      String camera, String lens, double focal, double aperture) {
    if (!isReady) return null;
    final cPtr = camera.toNativeUtf8();
    final lPtr = lens.toNativeUtf8();
    final out = calloc<ffi.Uint8>(16384).cast<Utf8>();
    try {
      final rc = _lensAutoMatchJson(_engine, cPtr, lPtr, focal, aperture, out, 16384);
      if (rc <= 0) return null;
      final d = jsonDecode(out.toDartString());
      return d is Map<String, dynamic> ? d : null;
    } catch (_) {
      return null;
    } finally {
      calloc.free(cPtr);
      calloc.free(lPtr);
      calloc.free(out);
    }
  }

  Map<String, dynamic>? resolveLens(
      String profileId, double focal, double aperture, double distance, double crop) {
    if (!isReady) return null;
    final pPtr = profileId.toNativeUtf8();
    final out = calloc<ffi.Uint8>(16384).cast<Utf8>();
    try {
      final rc = _lensResolveJson(_engine, pPtr, focal, aperture, distance, crop, out, 16384);
      if (rc <= 0) return null;
      final d = jsonDecode(out.toDartString());
      return d is Map<String, dynamic> ? d : null;
    } catch (_) {
      return null;
    } finally {
      calloc.free(pPtr);
      calloc.free(out);
    }
  }

  (int count, String? error) importLensXml(String xmlPath) {
    if (!isReady) return (0, 'Engine not ready');
    final pPtr = xmlPath.toNativeUtf8();
    final cnt = calloc<ffi.Int32>();
    final err = calloc<ffi.Uint8>(512).cast<Utf8>();
    try {
      final rc = _lensImportXml(_engine, pPtr, cnt, err, 512);
      return rc == 0 ? (cnt.value, null) : (0, err.toDartString());
    } finally {
      calloc.free(pPtr);
      calloc.free(cnt);
      calloc.free(err);
    }
  }

  (String? name, String? error) importClut(String path) =>
      _importNamed(_clutImport, path);
  (String? name, String? error) importDcp(String path) =>
      _importNamed(_dcpImport, path);
  (String? name, String? error) importIcc(String path) =>
      _importNamed(_iccImport, path);

  (String? name, String? error) _importNamed(_ImportNamedDart fn, String path) {
    if (!isReady) return (null, 'Engine not ready');
    final pPtr = path.toNativeUtf8();
    final outName = calloc<ffi.Uint8>(512).cast<Utf8>();
    final err = calloc<ffi.Uint8>(512).cast<Utf8>();
    try {
      final rc = fn(_engine, pPtr, outName, 512, err, 512);
      return rc == 0 ? (outName.toDartString(), null) : (null, err.toDartString());
    } finally {
      calloc.free(pPtr);
      calloc.free(outName);
      calloc.free(err);
    }
  }

  String? exportImage(
    int imageAddress,
    String paramsJson,
    String exportSettingsJson,
    String sourcePath,
    String destPath,
  ) {
    if (!isReady || imageAddress == 0) return 'Engine not ready';
    final imgPtr = ffi.Pointer<ffi.Void>.fromAddress(imageAddress);
    final pPtr = paramsJson.toNativeUtf8();
    final ePtr = exportSettingsJson.toNativeUtf8();
    final sPtr = sourcePath.toNativeUtf8();
    final dPtr = destPath.toNativeUtf8();
    final err = calloc<ffi.Uint8>(512).cast<Utf8>();
    try {
      final rc = _exportImage(_engine, imgPtr, pPtr, ePtr, sPtr, dPtr, err, 512);
      return rc == 0 ? null : (err.toDartString().isEmpty ? 'Export failed ($rc)' : err.toDartString());
    } finally {
      calloc.free(pPtr);
      calloc.free(ePtr);
      calloc.free(sPtr);
      calloc.free(dPtr);
      calloc.free(err);
    }
  }

  (Map<String, dynamic>?, String?) colorMatch(
    int srcImageAddr,
    String srcParamsJson,
    int refImageAddr,
    String refParamsJson,
    String optionsJson,
  ) {
    if (!isReady || srcImageAddr == 0 || refImageAddr == 0) {
      return (null, 'Missing source or reference image');
    }
    final sp = srcParamsJson.toNativeUtf8();
    final rp = refParamsJson.toNativeUtf8();
    final op = optionsJson.toNativeUtf8();
    final out = calloc<ffi.Uint8>(32768).cast<Utf8>();
    final err = calloc<ffi.Uint8>(512).cast<Utf8>();
    try {
      final rc = _colorMatchJson(
        _engine,
        ffi.Pointer<ffi.Void>.fromAddress(srcImageAddr),
        sp,
        ffi.Pointer<ffi.Void>.fromAddress(refImageAddr),
        rp,
        op,
        out,
        32768,
        err,
        512,
      );
      if (rc != 0) return (null, err.toDartString());
      final parsed = jsonDecode(out.toDartString());
      return parsed is Map<String, dynamic> ? (parsed, null) : (null, 'Invalid color match JSON');
    } catch (e) {
      return (null, e.toString());
    } finally {
      calloc.free(sp);
      calloc.free(rp);
      calloc.free(op);
      calloc.free(out);
      calloc.free(err);
    }
  }

  Map<String, dynamic>? cullAnalyzeFile(String filePath) {
    if (!isReady) return null;
    final pPtr = filePath.toNativeUtf8();
    final out = calloc<ffi.Uint8>(4096).cast<Utf8>();
    final err = calloc<ffi.Uint8>(512).cast<Utf8>();
    try {
      final rc = _cullAnalyzeFileJson(pPtr, out, 4096, err, 512);
      if (rc != 0) return null;
      final parsed = jsonDecode(out.toDartString());
      return parsed is Map<String, dynamic> ? parsed : null;
    } catch (_) {
      return null;
    } finally {
      calloc.free(pPtr);
      calloc.free(out);
      calloc.free(err);
    }
  }

  (int framesUsed, String? error) fuseFiles(
      List<String> paths, String destPath, int mode, int alignment) {
    if (!isReady) return (0, 'Engine not ready');
    final sPtr = jsonEncode(paths).toNativeUtf8();
    final dPtr = destPath.toNativeUtf8();
    final used = calloc<ffi.Int32>();
    final err = calloc<ffi.Uint8>(512).cast<Utf8>();
    try {
      final rc = _fuseFiles(sPtr, dPtr, mode, alignment, used, err, 512);
      return rc == 0 ? (used.value, null) : (0, err.toDartString());
    } finally {
      calloc.free(sPtr);
      calloc.free(dPtr);
      calloc.free(used);
      calloc.free(err);
    }
  }

  (int used, String? error) stitchPanorama(
      List<String> paths, String destPath, int projection, bool autoCrop) {
    if (!isReady) return (0, 'Engine not ready');
    final sPtr = jsonEncode(paths).toNativeUtf8();
    final dPtr = destPath.toNativeUtf8();
    final used = calloc<ffi.Int32>();
    final dropped = calloc<ffi.Int32>();
    final err = calloc<ffi.Uint8>(512).cast<Utf8>();
    try {
      final rc = _stitchPanorama(
          sPtr, dPtr, projection, autoCrop ? 1 : 0, used, dropped, err, 512);
      return rc == 0 ? (used.value, null) : (0, err.toDartString());
    } finally {
      calloc.free(sPtr);
      calloc.free(dPtr);
      calloc.free(used);
      calloc.free(dropped);
      calloc.free(err);
    }
  }

  void clearStageCache() {
    if (isReady) _clearStageCache(_engine);
  }

  void invalidateAiMaskCache(int imageAddress) {
    if (isReady && imageAddress != 0) {
      _invalidateAiMaskCache(
          _engine, ffi.Pointer<ffi.Void>.fromAddress(imageAddress));
    }
  }

  List<String> _readJsonStringList(_ListJsonDart fn, int cap) {
    if (!isReady) return [];
    final out = calloc<ffi.Uint8>(cap).cast<Utf8>();
    try {
      final rc = fn(_engine, out, cap);
      if (rc <= 0) return [];
      final decoded = jsonDecode(out.toDartString());
      if (decoded is List) return decoded.map((e) => e.toString()).toList();
      return [];
    } catch (_) {
      return [];
    } finally {
      calloc.free(out);
    }
  }

  void dispose() {
    if (_engine != ffi.nullptr) {
      _engineDestroy(_engine);
      _engine = ffi.nullptr;
    }
  }
}
