import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import '../../domain/models/edit_params.dart';
import '../../domain/models/sidecar_models.dart';

class PresetStore {
  static String get userDataDir {
    final local = Platform.environment['LOCALAPPDATA'] ?? Directory.current.path;
    return p.join(local, 'Phos');
  }

  static String get presetsFilePath => p.join(userDataDir, 'presets.json');

  static List<Preset> defaultPresets() => [
        Preset(
          name: '通透',
          builtin: true,
          params: EditParams(contrast: 12, clarity: 15, vibrance: 12),
        ),
        Preset(
          name: '黑白',
          builtin: true,
          params: EditParams(mono: true, contrast: 18, clarity: 20),
        ),
        Preset(
          name: '提亮暗部',
          builtin: true,
          params: EditParams(shadows: 35, blacks: -10, clarity: 10),
        ),
        Preset(
          name: '温暖电影感',
          builtin: true,
          params: EditParams(
            temperature: 10,
            contrast: 10,
            highlights: -18,
            shadows: 16,
            grain: 18,
            filmPrintPreset: FilmPrintPreset.cinePrint,
            filmPrintStrength: 0.72,
          ),
        ),
      ];

  static List<Preset> load() {
    final file = File(presetsFilePath);
    if (!file.existsSync()) return defaultPresets();
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is List) {
        final list = decoded.map(Preset.fromJson).toList();
        return list.isEmpty ? defaultPresets() : list;
      }
      return defaultPresets();
    } catch (_) {
      return defaultPresets();
    }
  }

  static bool save(List<Preset> presets) {
    try {
      final dir = Directory(userDataDir);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final encoded = const JsonEncoder.withIndent('  ')
          .convert(presets.map((e) => e.toJson()).toList());
      File(presetsFilePath).writeAsStringSync(encoded);
      return true;
    } catch (_) {
      return false;
    }
  }
}
