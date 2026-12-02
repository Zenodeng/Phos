import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'edit_params.dart';

final _appleEpoch = DateTime.utc(2001, 1, 1);

double nowAppleTimestamp() =>
    DateTime.now().toUtc().difference(_appleEpoch).inMilliseconds / 1000.0;

class Preset {
  final String id;
  final String name;
  final EditParams params;
  final bool builtin;

  Preset({
    String? id,
    required this.name,
    required this.params,
    this.builtin = false,
  }) : id = id ?? generateId();

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'params': params.toJson(),
        'builtin': builtin,
      };

  factory Preset.fromJson(dynamic json) {
    if (json is! Map) return Preset(name: 'Preset', params: EditParams());
    return Preset(
      id: json['id']?.toString() ?? generateId(),
      name: json['name']?.toString() ?? 'Preset',
      params: EditParams.fromJson(json['params']),
      builtin: json['builtin'] == true,
    );
  }
}

enum ExportFormat {
  jpeg('JPEG', 'jpg'),
  png('PNG', 'png'),
  tiff('TIFF', 'tiff'),
  heic('HEIC', 'heic');

  final String label;
  final String ext;
  const ExportFormat(this.label, this.ext);
}

enum ExportColorSpace {
  srgb('sRGB', 'sRGB'),
  displayP3('Display P3', 'Display P3'),
  adobeRgb('Adobe RGB', 'Adobe RGB');

  final String wire;
  final String label;
  const ExportColorSpace(this.wire, this.label);
}

class ExportSettings {
  ExportFormat format;
  double quality;
  ExportColorSpace colorSpace;
  String customICCProfilePath;
  int maxEdge;
  int depth;
  bool preserveMetadata;
  bool stripGPS;
  bool sharpenForOutput;
  String copyrightText;
  bool exportHDR;
  bool transparentBackground;
  bool foregroundCutout;
  String suffix;
  bool watermarkEnabled;
  String watermarkKind;
  String watermarkText;
  bool watermarkDarkText;
  String watermarkImagePath;
  String watermarkPosition;
  double watermarkScale;
  double watermarkOpacity;
  double watermarkMargin;
  double watermarkRotation;

  ExportSettings({
    this.format = ExportFormat.jpeg,
    this.quality = 0.95,
    this.colorSpace = ExportColorSpace.displayP3,
    this.customICCProfilePath = '',
    this.maxEdge = 0,
    this.depth = 16,
    this.preserveMetadata = true,
    this.stripGPS = true,
    this.sharpenForOutput = true,
    this.copyrightText = '',
    this.exportHDR = false,
    this.transparentBackground = false,
    this.foregroundCutout = false,
    this.suffix = '_phos',
    this.watermarkEnabled = false,
    this.watermarkKind = 'text',
    this.watermarkText = '',
    this.watermarkDarkText = false,
    this.watermarkImagePath = '',
    this.watermarkPosition = 'bottomRight',
    this.watermarkScale = 0.05,
    this.watermarkOpacity = 0.65,
    this.watermarkMargin = 0.03,
    this.watermarkRotation = 0.0,
  });

  Map<String, dynamic> toEngineJson() => {
        'quality': quality,
        'maxEdge': maxEdge,
        'depth': depth,
        'exportHDR': exportHDR,
        'transparentBackground': transparentBackground,
        'foregroundCutout': foregroundCutout,
        'colorSpace': colorSpace.wire,
        'customICCProfilePath': customICCProfilePath,
        'stripGPS': stripGPS,
        'copyrightText': copyrightText,
        'watermarkEnabled': watermarkEnabled,
        'watermarkKind': watermarkKind,
        'watermarkText': watermarkText,
        'watermarkDarkText': watermarkDarkText,
        'watermarkImagePath': watermarkImagePath,
        'watermarkPosition': watermarkPosition,
        'watermarkScale': watermarkScale,
        'watermarkOpacity': watermarkOpacity,
        'watermarkMargin': watermarkMargin,
        'watermarkRotation': watermarkRotation,
      };
}

class EditSnapshot {
  final String id;
  final String name;
  final EditParams params;
  final double created;

  EditSnapshot({
    String? id,
    required this.name,
    required this.params,
    double? created,
  })  : id = id ?? generateId(),
        created = created ?? nowAppleTimestamp();

  DateTime get createdAt =>
      _appleEpoch.add(Duration(milliseconds: (created * 1000).round())).toLocal();

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'params': params.toJson(),
        'created': created,
      };

  factory EditSnapshot.fromJson(dynamic json) {
    if (json is! Map) {
      return EditSnapshot(name: '快照', params: EditParams());
    }
    return EditSnapshot(
      id: json['id']?.toString() ?? generateId(),
      name: json['name']?.toString() ?? '快照',
      params: EditParams.fromJson(json['params']),
      created: json['created'] is num
          ? (json['created'] as num).toDouble()
          : nowAppleTimestamp(),
    );
  }
}

class VirtualCopy {
  final String id;
  String name;
  final double created;
  int rating;
  bool picked;
  ColorLabel colorLabel;
  bool rejected;
  List<String> keywords;
  EditParams params;
  List<EditSnapshot> snapshots;

  VirtualCopy({
    String? id,
    this.name = '副本 1',
    double? created,
    this.rating = 0,
    this.picked = false,
    this.colorLabel = ColorLabel.none,
    this.rejected = false,
    List<String>? keywords,
    EditParams? params,
    List<EditSnapshot>? snapshots,
  })  : id = id ?? generateId(),
        created = created ?? nowAppleTimestamp(),
        keywords = keywords ?? [],
        params = params ?? EditParams(),
        snapshots = snapshots ?? [];

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'created': created,
        'rating': rating,
        'picked': picked,
        'colorLabel': colorLabel.name,
        'rejected': rejected,
        'keywords': keywords,
        'params': params.toJson(),
        'snapshots': snapshots.map((s) => s.toJson()).toList(),
      };

  factory VirtualCopy.fromJson(dynamic json) {
    if (json is! Map) return VirtualCopy();
    return VirtualCopy(
      id: json['id']?.toString() ?? generateId(),
      name: json['name']?.toString() ?? '副本',
      created: json['created'] is num
          ? (json['created'] as num).toDouble()
          : nowAppleTimestamp(),
      rating: json['rating'] is num ? (json['rating'] as num).round() : 0,
      picked: json['picked'] == true,
      colorLabel: ColorLabel.fromWire(json['colorLabel']),
      rejected: json['rejected'] == true,
      keywords: json['keywords'] is List
          ? (json['keywords'] as List).map((e) => e.toString()).toList()
          : [],
      params: EditParams.fromJson(json['params']),
      snapshots: json['snapshots'] is List
          ? (json['snapshots'] as List).map(EditSnapshot.fromJson).toList()
          : [],
    );
  }
}

class Sidecar {
  int version;
  String app;
  int rating;
  bool picked;
  ColorLabel colorLabel;
  bool rejected;
  List<String> keywords;
  EditParams params;
  List<EditSnapshot> snapshots;
  List<VirtualCopy> virtualCopies;

  Sidecar({
    this.version = 2,
    this.app = 'Phos',
    this.rating = 0,
    this.picked = false,
    this.colorLabel = ColorLabel.none,
    this.rejected = false,
    List<String>? keywords,
    EditParams? params,
    List<EditSnapshot>? snapshots,
    List<VirtualCopy>? virtualCopies,
  })  : keywords = keywords ?? [],
        params = params ?? EditParams(),
        snapshots = snapshots ?? [],
        virtualCopies = virtualCopies ?? [];

  Map<String, dynamic> toJson() => {
        'version': version,
        'app': app,
        'rating': rating,
        'picked': picked,
        'colorLabel': colorLabel.name,
        'rejected': rejected,
        'keywords': keywords,
        'params': params.toJson(),
        'snapshots': snapshots.map((s) => s.toJson()).toList(),
        'virtualCopies': virtualCopies.map((v) => v.toJson()).toList(),
      };

  factory Sidecar.fromJson(dynamic json) {
    if (json is! Map) return Sidecar();
    return Sidecar(
      version: json['version'] is num ? (json['version'] as num).round() : 2,
      app: json['app']?.toString() ?? 'Phos',
      rating: json['rating'] is num ? (json['rating'] as num).round() : 0,
      picked: json['picked'] == true,
      colorLabel: ColorLabel.fromWire(json['colorLabel']),
      rejected: json['rejected'] == true,
      keywords: json['keywords'] is List
          ? (json['keywords'] as List).map((e) => e.toString()).toList()
          : [],
      params: EditParams.fromJson(json['params']),
      snapshots: json['snapshots'] is List
          ? (json['snapshots'] as List).map(EditSnapshot.fromJson).toList()
          : [],
      virtualCopies: json['virtualCopies'] is List
          ? (json['virtualCopies'] as List).map(VirtualCopy.fromJson).toList()
          : [],
    );
  }
}

class PhotoItem {
  final String id;
  final String filePath;
  final String? virtualCopyId;
  String? virtualCopyName;
  int rating;
  bool picked;
  bool rejected;
  ColorLabel colorLabel;
  List<String> keywords;
  EditParams params;
  List<EditSnapshot> snapshots;
  Uint8List? thumbRgba;
  int thumbWidth;
  int thumbHeight;
  bool thumbFailed;
  double? cullSharpness;
  bool? cullBlurry;
  bool? cullEyesClosed;

  PhotoItem({
    String? id,
    required this.filePath,
    this.virtualCopyId,
    this.virtualCopyName,
    this.rating = 0,
    this.picked = false,
    this.rejected = false,
    this.colorLabel = ColorLabel.none,
    List<String>? keywords,
    EditParams? params,
    List<EditSnapshot>? snapshots,
    this.thumbRgba,
    this.thumbWidth = 0,
    this.thumbHeight = 0,
    this.thumbFailed = false,
  })  : id = id ?? generateId(),
        keywords = keywords ?? [],
        params = params ?? EditParams(),
        snapshots = snapshots ?? [];

  bool get isVirtualCopy => virtualCopyId != null;
  String get fileName => p.basename(filePath);
  String get extension => p.extension(filePath).replaceFirst('.', '').toUpperCase();
  String get displayName => isVirtualCopy && (virtualCopyName?.isNotEmpty ?? false)
      ? '$fileName (${virtualCopyName!})'
      : fileName;
}

class PhotoImageInfo {
  final int width;
  final int height;
  final bool isRaw;
  final bool hasDisparity;
  final double iso;
  final double shutterSeconds;
  final double aperture;
  final double focalLengthMm;
  final String cameraMake;
  final String cameraModel;
  final String lensModel;

  const PhotoImageInfo({
    this.width = 0,
    this.height = 0,
    this.isRaw = false,
    this.hasDisparity = false,
    this.iso = 0,
    this.shutterSeconds = 0,
    this.aperture = 0,
    this.focalLengthMm = 0,
    this.cameraMake = '',
    this.cameraModel = '',
    this.lensModel = '',
  });
}

class SoftProofConfig {
  bool enabled;
  String profileId;
  int intent; // 0=perceptual, 1=relative
  bool gamutWarning;
  bool simulatePaper;

  SoftProofConfig({
    this.enabled = false,
    this.profileId = 'sRGB',
    this.intent = 0,
    this.gamutWarning = false,
    this.simulatePaper = false,
  });

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'profileId': profileId,
        'intent': intent,
        'gamutWarning': gamutWarning,
        'simulatePaper': simulatePaper,
      };
}

class HistoryStack {
  final List<EditParams> _stack = [];
  int _index = -1;

  bool get canUndo => _index > 0;
  bool get canRedo => _index >= 0 && _index < _stack.length - 1;

  void reset(EditParams initial) {
    _stack
      ..clear()
      ..add(initial.clone());
    _index = 0;
  }

  void push(EditParams params) {
    if (_index >= 0 && _stack[_index].jsonEquals(params)) return;
    if (_index < _stack.length - 1) {
      _stack.removeRange(_index + 1, _stack.length);
    }
    _stack.add(params.clone());
    _index = _stack.length - 1;
    if (_stack.length > 60) {
      final overflow = _stack.length - 60;
      _stack.removeRange(0, overflow);
      _index -= overflow;
    }
  }

  EditParams? undo() {
    if (!canUndo) return null;
    _index--;
    return _stack[_index].clone();
  }

  EditParams? redo() {
    if (!canRedo) return null;
    _index++;
    return _stack[_index].clone();
  }
}
