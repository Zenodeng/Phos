import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import '../../domain/models/edit_params.dart';
import 'preset_store.dart';

class AiPlanResult {
  final EditParams edits;
  final String summary;
  final List<String> changedParameters;
  const AiPlanResult(this.edits, this.summary, this.changedParameters);
}

/// Live status of the hot-loaded v4.9.2 36-Layer Stage-2 SFT v2 + 4-bit QAT2 AI Adapter.
class AiAdapterStatusInfo {
  static const String recommendedVersion = 'v4.9.2-v2-qat2';
  static const String recommendedArchive = 'Phos-AI-Adapter-Qwen3-VL-4B-v2-QAT2.zip';
  static const String recommendedSha256 =
      'e0265428a1b91b585bb51b2f1ce6bf713e6c11996694f7ccfbb9a5017241124e';

  final bool installed;
  final String displayName;
  final String version;
  final String sourceLabel;
  final String path;

  const AiAdapterStatusInfo({
    required this.installed,
    required this.displayName,
    required this.version,
    required this.sourceLabel,
    required this.path,
  });

  static AiAdapterStatusInfo detect() {
    final envOverride = Platform.environment['PHOS_PHOTO_AI_ADAPTER'];
    final candidates = <(String dirOrFile, String label)>[
      if (envOverride != null && envOverride.trim().isNotEmpty)
        (envOverride.trim(), 'PHOS_PHOTO_AI_ADAPTER'),
      (p.join(PresetStore.userDataDir, 'AI', 'Adapter'), '用户热更新目录'),
      (p.join(PresetStore.userDataDir, 'AI', 'Prepared'), '预置目录'),
    ];

    for (final (cand, label) in candidates) {
      final f = File(cand);
      if (f.existsSync() && cand.toLowerCase().endsWith('.gguf')) {
        return AiAdapterStatusInfo(
          installed: true,
          displayName: 'Phos Qwen3-VL-4B 36 层 QAT2 适配器',
          version: recommendedVersion,
          sourceLabel: label,
          path: cand,
        );
      }
      final dir = Directory(cand);
      if (!dir.existsSync()) continue;
      File? gguf;
      try {
        for (final ent in dir.listSync()) {
          if (ent is File && ent.path.toLowerCase().endsWith('.gguf')) {
            final lower = p.basename(ent.path).toLowerCase();
            if (!lower.startsWith('qwen') && !lower.startsWith('mmproj')) {
              gguf = ent;
              break;
            }
          }
        }
      } catch (_) {}
      if (gguf != null) {
        String name = 'Phos Qwen3-VL-4B 36 层 QAT2 适配器';
        String ver = recommendedVersion;
        final manifestFile = File(p.join(cand, 'manifest.json'));
        if (manifestFile.existsSync()) {
          try {
            final m = jsonDecode(manifestFile.readAsStringSync());
            if (m is Map<String, dynamic>) {
              if (m['name'] is String && (m['name'] as String).isNotEmpty) {
                name = m['name'] as String;
              }
              if (m['version'] is String && (m['version'] as String).isNotEmpty) {
                ver = m['version'] as String;
              }
            }
          } catch (_) {}
        }
        return AiAdapterStatusInfo(
          installed: true,
          displayName: name,
          version: ver,
          sourceLabel: label,
          path: gguf.path,
        );
      }
    }

    return AiAdapterStatusInfo(
      installed: false,
      displayName: 'Phos 4.9.2 · 36 层审美增强 QAT2 适配器',
      version: recommendedVersion,
      sourceLabel: '未安装（内置离线编排引擎已就绪）',
      path: p.join(PresetStore.userDataDir, 'AI', 'Adapter'),
    );
  }
}

class OptionalOnnxModelInfo {
  final String name;
  final String fileName;
  final String description;
  final int expectedMB;

  const OptionalOnnxModelInfo({
    required this.name,
    required this.fileName,
    required this.description,
    required this.expectedMB,
  });

  String get filePath => p.join(PresetStore.userDataDir, 'Models', fileName);
  bool get installed => File(filePath).existsSync();

  static const List<OptionalOnnxModelInfo> allSlots = [
    OptionalOnnxModelInfo(
      name: 'Real-ESRGAN ×2',
      fileName: 'superRes.onnx',
      description: '导出端 2× 超分辨率；未安装时自动使用 Lanczos 2×',
      expectedMB: 64,
    ),
    OptionalOnnxModelInfo(
      name: 'Depth Anything V2 Small',
      fileName: 'depth-anything-v2-small.onnx',
      description: '单目物理散景深度估计；未安装时使用内置单目估计',
      expectedMB: 94,
    ),
    OptionalOnnxModelInfo(
      name: 'Big-LaMa',
      fileName: 'lama_fp32.onnx',
      description: '无痕内容感知消除；未安装时使用内置局部修补引擎',
      expectedMB: 198,
    ),
    OptionalOnnxModelInfo(
      name: 'Sky Segmentation',
      fileName: 'skyseg.onnx',
      description: '高精度天空分割；未安装时使用离线天空分割算法',
      expectedMB: 168,
    ),
    OptionalOnnxModelInfo(
      name: 'Neural Denoise ONNX',
      fileName: 'denoise.onnx',
      description: '端侧 AI RAW 降噪；未安装时使用 GPU 线性 YCoCg 降噪',
      expectedMB: 28,
    ),
  ];
}

class NativePhotoPlanner {
  static const List<String> quickPrompts = [
    '自然通透，平衡明暗',
    '人像通透肤色，柔和光影',
    '日系清新通透，柔和暗部',
    '温暖电影感，加少量颗粒与光晕',
    '压暗过曝天空，增强蓝天层次',
    '夜景纯净降噪，高光滑柔',
    '高反差银盐黑白',
  ];

  static AiPlanResult suggest(String instruction, EditParams baseline) {
    final edits = baseline.clone();
    final changed = <String>[];
    final notes = <String>[];
    final text = instruction.trim().toLowerCase();

    bool has(List<String> keys) => keys.any((k) => text.contains(k));
    void mark(String id) {
      if (!changed.contains(id)) changed.add(id);
    }

    if (has(['提亮', '亮一点', '太暗', 'bright'])) {
      edits.exposure = (edits.exposure + 0.45).clamp(-5.0, 5.0);
      mark('exposure');
      notes.add('提亮整体曝光 +0.45 EV');
    } else if (has(['压暗', '暗一点', '过曝', 'darken'])) {
      edits.exposure = (edits.exposure - 0.40).clamp(-5.0, 5.0);
      mark('exposure');
      notes.add('压低高光曝光 -0.40 EV');
    }

    if (has(['高光', '过曝', '柔化高光', 'highlight'])) {
      edits.highlights = (edits.highlights - 36).clamp(-100.0, 100.0);
      edits.highlightRolloff = (edits.highlightRolloff + 22).clamp(0.0, 100.0);
      mark('highlights');
      notes.add('柔化高光并保留层次');
    }

    if (has(['暗部', '阴影', '提暗', 'shadow', '明暗', '柔和'])) {
      edits.shadows = (edits.shadows + 28).clamp(-100.0, 100.0);
      mark('shadows');
      notes.add('提亮暗部与中间调');
    }

    if (has(['通透', '层次', '反差', '清晰', 'clarity', 'contrast'])) {
      edits.contrast = (edits.contrast + 12).clamp(-100.0, 100.0);
      edits.clarity = (edits.clarity + 14).clamp(0.0, 100.0);
      edits.dehaze = (edits.dehaze + 10).clamp(-100.0, 100.0);
      mark('contrast');
      mark('clarity');
      notes.add('增强反差与通透度');
    }

    if (has(['暖', '温暖', '夕阳', '黄昏', 'warm', 'golden'])) {
      edits.temperature = (edits.temperature + 12).clamp(-100.0, 100.0);
      edits.vibrance = (edits.vibrance + 12).clamp(-100.0, 100.0);
      mark('temperature');
      notes.add('营造温暖高光与氛围');
    } else if (has(['冷', '清冷', '蓝调', '日系', 'cool'])) {
      edits.temperature = (edits.temperature - 10).clamp(-100.0, 100.0);
      edits.blacks = (edits.blacks + 10).clamp(-100.0, 100.0);
      mark('temperature');
      notes.add('呈现清冷柔和空气感');
    }

    if (has(['电影', '胶片', '复古', '颗粒', '光晕', 'film', 'cine'])) {
      edits.grain = edits.grain < 18 ? 20.0 : edits.grain;
      edits.halation = edits.halation < 15 ? 18.0 : edits.halation;
      edits.gradeShadow = ColorGrade(hue: 215, sat: 12);
      edits.gradeHigh = ColorGrade(hue: 44, sat: 16);
      edits.filmPrintPreset = FilmPrintPreset.cinePrint;
      edits.filmPrintStrength = 0.65;
      mark('grain');
      mark('filmPrint');
      notes.add('加入电影曲线、银盐颗粒与胶片色温分级');
    }

    if (has(['黑白', '银盐', '单色', 'bw', 'mono'])) {
      edits.mono = true;
      edits.contrast = (edits.contrast + 22).clamp(-100.0, 100.0);
      edits.grain = edits.grain < 16 ? 22.0 : edits.grain;
      mark('mono');
      notes.add('转为高反差银盐黑白');
    }

    if (has(['天空', '蓝天', 'sky'])) {
      if (!edits.masks.any((m) => m.kind == MaskKind.sky)) {
        edits.masks.add(PhotoMask(
          name: '天空压暗',
          kind: MaskKind.sky,
          adjust: LocalAdjust(exposure: -0.35, saturation: 16, dehaze: 14),
        ));
        mark('masks');
      }
      notes.add('新建天空蒙版压暗并增强层次');
    }

    if (has(['人像', '肤色', '皮肤', '美颜', 'portrait', 'skin'])) {
      edits.exposure = (edits.exposure + 0.14).clamp(-5.0, 5.0);
      edits.highlights = (edits.highlights - 18).clamp(-100.0, 100.0);
      edits.highlightRolloff = (edits.highlightRolloff + 16).clamp(0.0, 100.0);
      edits.shadows = (edits.shadows + 22).clamp(-100.0, 100.0);
      edits.hsl[1].lum = (edits.hsl[1].lum + 10).clamp(-100.0, 100.0);
      edits.hsl[1].sat = (edits.hsl[1].sat - 6).clamp(-100.0, 100.0);
      edits.curve = ToneCurve([
        [0.0, 0.02],
        [0.25, 0.27],
        [0.55, 0.57],
        [0.82, 0.84],
        [1.0, 0.99],
      ]);
      edits.gradeHigh = ColorGrade(hue: 38, sat: 6);
      mark('exposure');
      mark('hsl');
      mark('curve');
      mark('gradeHigh');
      notes.add('人像肤色通透优化（HSL 橙色通道微调 + 柔和亮度曲线 + 高光滚降）');
    }

    if (has(['夜景', '降噪', '纯净', 'night', 'denoise'])) {
      edits.aiDenoise = edits.aiDenoise < 45 ? 48.0 : edits.aiDenoise;
      edits.denoiseColor = edits.denoiseColor < 25 ? 25.0 : edits.denoiseColor;
      mark('aiDenoise');
      notes.add('开启端侧纯净降噪');
    }

    if (changed.isEmpty) {
      edits.exposure = (edits.exposure + 0.12).clamp(-5.0, 5.0);
      edits.highlights = (edits.highlights - 16).clamp(-100.0, 100.0);
      edits.shadows = (edits.shadows + 18).clamp(-100.0, 100.0);
      edits.vibrance = (edits.vibrance + 12).clamp(-100.0, 100.0);
      mark('exposure');
      notes.add('执行自然通透动态范围均衡');
    }

    return AiPlanResult(edits, notes.join('；'), changed);
  }
}
