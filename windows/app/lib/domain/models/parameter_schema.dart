import 'edit_params.dart';

enum InspectorCategory {
  light('明暗'),
  color('色彩'),
  detail('细节'),
  geometry('变换'),
  masks('蒙版');

  final String zhLabel;
  const InspectorCategory(this.zhLabel);
}

class ParameterDescriptor {
  final String id;
  final String label;
  final String group;
  final double min;
  final double max;
  final double Function(EditParams p) get;
  final void Function(EditParams p, double v) set;
  final String unit;
  final int decimals;
  final double step;
  final double response;

  const ParameterDescriptor({
    required this.id,
    required this.label,
    required this.group,
    required this.min,
    required this.max,
    required this.get,
    required this.set,
    this.unit = '',
    this.decimals = 0,
    this.step = 1.0,
    this.response = 1.0,
  });

  static final EditParams _defaults = EditParams();

  double get defaultValue => get(_defaults);
  bool isModified(EditParams p) => (get(p) - defaultValue).abs() > 1e-6;

  static final List<ParameterDescriptor> all = [
    ParameterDescriptor(id: 'temperature', label: '色温', group: '白平衡', min: -100, max: 100, get: (p) => p.temperature, set: (p, v) => p.temperature = v),
    ParameterDescriptor(id: 'tint', label: '色调', group: '白平衡', min: -100, max: 100, get: (p) => p.tint, set: (p, v) => p.tint = v),

    ParameterDescriptor(id: 'exposure', label: '曝光', group: '基本', min: -5, max: 5, get: (p) => p.exposure, set: (p, v) => p.exposure = v, unit: 'EV', decimals: 2, step: 0.01),
    ParameterDescriptor(id: 'contrast', label: '对比度', group: '基本', min: -100, max: 100, get: (p) => p.contrast, set: (p, v) => p.contrast = v, response: 1.8),
    ParameterDescriptor(id: 'contrastPivot', label: '对比中心', group: '基本', min: -1, max: 1, get: (p) => p.contrastPivot, set: (p, v) => p.contrastPivot = v, decimals: 2, step: 0.05),
    ParameterDescriptor(id: 'highlightRolloff', label: '高光滚降', group: '基本', min: 0, max: 100, get: (p) => p.highlightRolloff, set: (p, v) => p.highlightRolloff = v),
    ParameterDescriptor(id: 'highlights', label: '高光', group: '基本', min: -100, max: 100, get: (p) => p.highlights, set: (p, v) => p.highlights = v),
    ParameterDescriptor(id: 'shadows', label: '阴影', group: '基本', min: -100, max: 100, get: (p) => p.shadows, set: (p, v) => p.shadows = v),
    ParameterDescriptor(id: 'whites', label: '白色', group: '基本', min: -100, max: 100, get: (p) => p.whites, set: (p, v) => p.whites = v),
    ParameterDescriptor(id: 'blacks', label: '黑色', group: '基本', min: -100, max: 100, get: (p) => p.blacks, set: (p, v) => p.blacks = v),

    ParameterDescriptor(id: 'texture', label: '纹理', group: '质感与饱和度', min: -100, max: 100, get: (p) => p.texture, set: (p, v) => p.texture = v),
    ParameterDescriptor(id: 'clarity', label: '清晰度', group: '质感与饱和度', min: 0, max: 100, get: (p) => p.clarity, set: (p, v) => p.clarity = v),
    ParameterDescriptor(id: 'dehaze', label: '去朦胧', group: '质感与饱和度', min: -100, max: 100, get: (p) => p.dehaze, set: (p, v) => p.dehaze = v),
    ParameterDescriptor(id: 'vibrance', label: '鲜艳度', group: '质感与饱和度', min: -100, max: 100, get: (p) => p.vibrance, set: (p, v) => p.vibrance = v),
    ParameterDescriptor(id: 'saturation', label: '饱和度', group: '质感与饱和度', min: -100, max: 100, get: (p) => p.saturation, set: (p, v) => p.saturation = v),
    ParameterDescriptor(id: 'hdrLimit', label: 'HDR 极限', group: '质感与饱和度', min: 0, max: 100, get: (p) => p.hdrLimit, set: (p, v) => p.hdrLimit = v),

    ParameterDescriptor(id: 'refineSat', label: '饱和度补偿', group: '曲线', min: 0, max: 100, get: (p) => p.refineSat, set: (p, v) => p.refineSat = v),
    ParameterDescriptor(id: 'gradeBlend', label: '混合', group: '颜色分级', min: 0, max: 100, get: (p) => p.gradeBlend, set: (p, v) => p.gradeBlend = v),
    ParameterDescriptor(id: 'gradeBalance', label: '平衡', group: '颜色分级', min: -100, max: 100, get: (p) => p.gradeBalance, set: (p, v) => p.gradeBalance = v),

    ParameterDescriptor(id: 'monoRed', label: '红', group: '黑白', min: 0, max: 1, get: (p) => p.monoRed, set: (p, v) => p.monoRed = v, decimals: 2, step: 0.01),
    ParameterDescriptor(id: 'monoGreen', label: '绿', group: '黑白', min: 0, max: 1, get: (p) => p.monoGreen, set: (p, v) => p.monoGreen = v, decimals: 2, step: 0.01),
    ParameterDescriptor(id: 'monoBlue', label: '蓝', group: '黑白', min: 0, max: 1, get: (p) => p.monoBlue, set: (p, v) => p.monoBlue = v, decimals: 2, step: 0.01),

    ParameterDescriptor(id: 'sharpen', label: '锐化', group: '细节', min: 0, max: 2, get: (p) => p.sharpen, set: (p, v) => p.sharpen = v, decimals: 2, step: 0.01),
    ParameterDescriptor(id: 'sharpenRadius', label: '半径', group: '细节', min: 0.3, max: 3, get: (p) => p.sharpenRadius, set: (p, v) => p.sharpenRadius = v, unit: 'px', decimals: 2, step: 0.01),
    ParameterDescriptor(id: 'sharpenDetail', label: '细节', group: '细节', min: 0, max: 1, get: (p) => p.sharpenDetail, set: (p, v) => p.sharpenDetail = v, decimals: 2, step: 0.01),
    ParameterDescriptor(id: 'sharpenMask', label: '边缘蒙版', group: '细节', min: 0, max: 100, get: (p) => p.sharpenMask, set: (p, v) => p.sharpenMask = v),
    ParameterDescriptor(id: 'denoise', label: '明度降噪', group: '细节', min: 0, max: 100, get: (p) => p.denoise, set: (p, v) => p.denoise = v),
    ParameterDescriptor(id: 'denoiseColor', label: '颜色降噪', group: '细节', min: 0, max: 100, get: (p) => p.denoiseColor, set: (p, v) => p.denoiseColor = v),
    ParameterDescriptor(id: 'aiDenoise', label: 'AI RAW 降噪', group: '细节', min: 0, max: 100, get: (p) => p.aiDenoise, set: (p, v) => p.aiDenoise = v),
    ParameterDescriptor(id: 'aiDenoiseDetail', label: 'AI 细节保留', group: '细节', min: 0, max: 100, get: (p) => p.aiDenoiseDetail, set: (p, v) => p.aiDenoiseDetail = v),
    ParameterDescriptor(id: 'grain', label: '颗粒', group: '细节', min: 0, max: 100, get: (p) => p.grain, set: (p, v) => p.grain = v),
    ParameterDescriptor(id: 'grainSize', label: '颗粒大小', group: '细节', min: 0, max: 1, get: (p) => p.grainSize, set: (p, v) => p.grainSize = v, decimals: 2, step: 0.01),
    ParameterDescriptor(id: 'grainRoughness', label: '颗粒粗糙度', group: '细节', min: 0, max: 1, get: (p) => p.grainRoughness, set: (p, v) => p.grainRoughness = v, decimals: 2, step: 0.05),

    ParameterDescriptor(id: 'vignette', label: '暗角', group: '效果', min: -100, max: 100, get: (p) => p.vignette, set: (p, v) => p.vignette = v),
    ParameterDescriptor(id: 'vignetteStart', label: '暗角范围', group: '效果', min: 0, max: 1, get: (p) => p.vignetteStart, set: (p, v) => p.vignetteStart = v, decimals: 2, step: 0.01),
    ParameterDescriptor(id: 'halation', label: '光晕', group: '效果', min: 0, max: 100, get: (p) => p.halation, set: (p, v) => p.halation = v),
    ParameterDescriptor(id: 'halationThreshold', label: '高光阈值', group: '效果', min: 0, max: 100, get: (p) => p.halationThreshold, set: (p, v) => p.halationThreshold = v),
    ParameterDescriptor(id: 'halationRadius', label: '光晕半径', group: '效果', min: 0, max: 1, get: (p) => p.halationRadius, set: (p, v) => p.halationRadius = v, decimals: 2, step: 0.01),

    ParameterDescriptor(id: 'bokehAmount', label: '强度', group: '焦外散景', min: 0, max: 100, get: (p) => p.bokehAmount, set: (p, v) => p.bokehAmount = v),
    ParameterDescriptor(id: 'bokehFocusDepth', label: '对焦深度', group: '焦外散景', min: 0, max: 1, get: (p) => p.bokehFocusDepth, set: (p, v) => p.bokehFocusDepth = v, decimals: 2, step: 0.01),
    ParameterDescriptor(id: 'bokehFocusRange', label: '景深范围', group: '焦外散景', min: 0.02, max: 0.6, get: (p) => p.bokehFocusRange, set: (p, v) => p.bokehFocusRange = v, decimals: 2, step: 0.01),
    ParameterDescriptor(id: 'bokehHighlightBoost', label: '散景光斑', group: '焦外散景', min: 0, max: 100, get: (p) => p.bokehHighlightBoost, set: (p, v) => p.bokehHighlightBoost = v),
    ParameterDescriptor(id: 'bokehCatEye', label: '猫眼口径蚀', group: '焦外散景', min: 0, max: 100, get: (p) => p.bokehCatEye, set: (p, v) => p.bokehCatEye = v),

    ParameterDescriptor(id: 'caAmount', label: '色差', group: '镜头校正', min: -100, max: 100, get: (p) => p.caAmount, set: (p, v) => p.caAmount = v),
    ParameterDescriptor(id: 'purpleFringe', label: '紫边', group: '镜头校正', min: 0, max: 100, get: (p) => p.purpleFringe, set: (p, v) => p.purpleFringe = v),
    ParameterDescriptor(id: 'calibShadowTint', label: '阴影色', group: '校准', min: -100, max: 100, get: (p) => p.calibShadowTint, set: (p, v) => p.calibShadowTint = v),
    ParameterDescriptor(id: 'cameraProfileAmount', label: '配置强度', group: '校准', min: 0, max: 2, get: (p) => p.cameraProfileAmount, set: (p, v) => p.cameraProfileAmount = v, decimals: 2, step: 0.01),
    ParameterDescriptor(id: 'clutStrength', label: '浓度', group: '胶片 CLUT', min: 0, max: 1, get: (p) => p.clutStrength, set: (p, v) => p.clutStrength = v, decimals: 2, step: 0.01),
    ParameterDescriptor(id: 'filmPrintStrength', label: '显影强度', group: '胶片 CLUT', min: 0, max: 1, get: (p) => p.filmPrintStrength, set: (p, v) => p.filmPrintStrength = v, decimals: 2, step: 0.01),
    ParameterDescriptor(id: 'filmPrintLatitude', label: '宽容度保护', group: '胶片 CLUT', min: -100, max: 100, get: (p) => p.filmPrintLatitude, set: (p, v) => p.filmPrintLatitude = v),
    ParameterDescriptor(id: 'filmPrintDIR', label: '成色剂 DIR', group: '胶片 CLUT', min: -100, max: 100, get: (p) => p.filmPrintDIR, set: (p, v) => p.filmPrintDIR = v),
    ParameterDescriptor(id: 'filmPrintPreFlash', label: '暗部预闪', group: '胶片 CLUT', min: -100, max: 100, get: (p) => p.filmPrintPreFlash, set: (p, v) => p.filmPrintPreFlash = v),
    ParameterDescriptor(id: 'filmPrintWarmth', label: '滤色暖冷', group: '胶片 CLUT', min: -100, max: 100, get: (p) => p.filmPrintWarmth, set: (p, v) => p.filmPrintWarmth = v),

    ParameterDescriptor(id: 'straighten', label: '矫正', group: '变换与裁剪', min: -45, max: 45, get: (p) => p.straighten, set: (p, v) => p.straighten = v, unit: '°', decimals: 2, step: 0.1),
    ParameterDescriptor(id: 'perspectiveV', label: '垂直透视', group: '变换与裁剪', min: -100, max: 100, get: (p) => p.perspectiveV, set: (p, v) => p.perspectiveV = v),
    ParameterDescriptor(id: 'perspectiveH', label: '水平透视', group: '变换与裁剪', min: -100, max: 100, get: (p) => p.perspectiveH, set: (p, v) => p.perspectiveH = v),
  ];

  static final Map<String, ParameterDescriptor> byId = {
    for (final d in all) d.id: d,
  };

  static ParameterDescriptor named(String id) => byId[id]!;
}

class ParameterGroupSchema {
  static final EditParams _d = EditParams();

  static bool _diff(double a, double b) => (a - b).abs() > 1e-6;

  static bool isModified(String group, EditParams p) {
    return switch (group) {
      '白平衡' => _diff(p.temperature, _d.temperature) ||
          _diff(p.tint, _d.tint) ||
          p.whiteBalanceGains.length != 3 ||
          _diff(p.whiteBalanceGains[0], 1) ||
          _diff(p.whiteBalanceGains[1], 1) ||
          _diff(p.whiteBalanceGains[2], 1),
      '基本' => _diff(p.exposure, _d.exposure) ||
          _diff(p.contrast, _d.contrast) ||
          _diff(p.contrastPivot, _d.contrastPivot) ||
          _diff(p.highlightRolloff, _d.highlightRolloff) ||
          _diff(p.highlights, _d.highlights) ||
          _diff(p.shadows, _d.shadows) ||
          _diff(p.whites, _d.whites) ||
          _diff(p.blacks, _d.blacks),
      '质感与饱和度' => _diff(p.texture, _d.texture) ||
          _diff(p.clarity, _d.clarity) ||
          _diff(p.dehaze, _d.dehaze) ||
          _diff(p.vibrance, _d.vibrance) ||
          _diff(p.saturation, _d.saturation) ||
          p.hdrMode != _d.hdrMode ||
          _diff(p.hdrLimit, _d.hdrLimit),
      '曲线' => !p.curve.isIdentity ||
          !p.lumaCurve.isIdentity ||
          !p.curveR.isIdentity ||
          !p.curveG.isIdentity ||
          !p.curveB.isIdentity ||
          _diff(p.refineSat, _d.refineSat),
      '颜色分级' => !p.gradeShadow.isNeutral ||
          !p.gradeMid.isNeutral ||
          !p.gradeHigh.isNeutral ||
          _diff(p.gradeBlend, _d.gradeBlend) ||
          _diff(p.gradeBalance, _d.gradeBalance),
      'HSL · 混色' => !p.hsl.isNeutral || p.pointColors.isNotEmpty,
      '黑白' => p.mono != _d.mono ||
          _diff(p.monoRed, _d.monoRed) ||
          _diff(p.monoGreen, _d.monoGreen) ||
          _diff(p.monoBlue, _d.monoBlue),
      '细节' => _diff(p.sharpen, _d.sharpen) ||
          _diff(p.sharpenRadius, _d.sharpenRadius) ||
          _diff(p.sharpenDetail, _d.sharpenDetail) ||
          _diff(p.sharpenMask, _d.sharpenMask) ||
          _diff(p.denoise, _d.denoise) ||
          _diff(p.denoiseColor, _d.denoiseColor) ||
          _diff(p.aiDenoise, _d.aiDenoise) ||
          _diff(p.aiDenoiseDetail, _d.aiDenoiseDetail) ||
          p.superResolution != _d.superResolution ||
          _diff(p.grain, _d.grain) ||
          _diff(p.grainSize, _d.grainSize) ||
          _diff(p.grainRoughness, _d.grainRoughness) ||
          p.retouchSpots.isNotEmpty,
      '效果' => _diff(p.vignette, _d.vignette) ||
          _diff(p.vignetteStart, _d.vignetteStart) ||
          _diff(p.halation, _d.halation) ||
          _diff(p.halationThreshold, _d.halationThreshold) ||
          _diff(p.halationRadius, _d.halationRadius),
      '焦外散景' => _diff(p.bokehAmount, _d.bokehAmount) ||
          _diff(p.bokehFocusDepth, _d.bokehFocusDepth) ||
          _diff(p.bokehFocusRange, _d.bokehFocusRange) ||
          p.bokehBlades != _d.bokehBlades ||
          _diff(p.bokehHighlightBoost, _d.bokehHighlightBoost) ||
          _diff(p.bokehCatEye, _d.bokehCatEye),
      '镜头校正' => p.lensCorrection != null ||
          p.rawEmbeddedLensCorrection != _d.rawEmbeddedLensCorrection ||
          _diff(p.caAmount, _d.caAmount) ||
          _diff(p.purpleFringe, _d.purpleFringe),
      '校准' => !p.primRed.isNeutral ||
          !p.primGreen.isNeutral ||
          !p.primBlue.isNeutral ||
          _diff(p.calibShadowTint, _d.calibShadowTint) ||
          p.cameraProfileName.isNotEmpty ||
          _diff(p.cameraProfileAmount, _d.cameraProfileAmount),
      '胶片 CLUT' => p.clutName.isNotEmpty ||
          _diff(p.clutStrength, _d.clutStrength) ||
          p.filmPrintPreset != FilmPrintPreset.none ||
          _diff(p.filmPrintStrength, _d.filmPrintStrength) ||
          _diff(p.filmPrintLatitude, _d.filmPrintLatitude) ||
          _diff(p.filmPrintDIR, _d.filmPrintDIR) ||
          _diff(p.filmPrintPreFlash, _d.filmPrintPreFlash) ||
          _diff(p.filmPrintWarmth, _d.filmPrintWarmth),
      '变换与裁剪' => p.rotation != 0 ||
          p.flipped ||
          _diff(p.straighten, 0) ||
          _diff(p.cropX, 0) ||
          _diff(p.cropY, 0) ||
          _diff(p.cropW, 1) ||
          _diff(p.cropH, 1) ||
          p.perspectiveAuto ||
          _diff(p.perspectiveV, 0) ||
          _diff(p.perspectiveH, 0) ||
          p.uprightGuides.isNotEmpty,
      '局部调整（蒙版）' => p.masks.isNotEmpty,
      _ => false,
    };
  }

  static EditParams reset(String group, EditParams original) {
    final p = original.clone();
    final d = EditParams();
    for (final field in ParameterDescriptor.all.where((f) => f.group == group)) {
      field.set(p, field.defaultValue);
    }
    switch (group) {
      case '白平衡':
        p.whiteBalanceGains = [1.0, 1.0, 1.0];
      case '质感与饱和度':
        p.hdrMode = d.hdrMode;
      case '曲线':
        p.curve = ToneCurve();
        p.lumaCurve = ToneCurve();
        p.curveR = ToneCurve();
        p.curveG = ToneCurve();
        p.curveB = ToneCurve();
      case '颜色分级':
        p.gradeShadow = ColorGrade();
        p.gradeMid = ColorGrade();
        p.gradeHigh = ColorGrade();
      case 'HSL · 混色':
        p.hsl = HslMix();
        p.pointColors = [];
      case '黑白':
        p.mono = false;
      case '细节':
        p.retouchSpots = [];
        p.superResolution = false;
      case '焦外散景':
        p.bokehBlades = 0;
        p.bokehAutoDepth = true;
      case '镜头校正':
        p.lensCorrection = null;
        p.rawEmbeddedLensCorrection = true;
      case '校准':
        p.primRed = PrimaryAdj();
        p.primGreen = PrimaryAdj();
        p.primBlue = PrimaryAdj();
        p.cameraProfileName = '';
        p.cameraProfileAmount = 1.0;
        p.rawDecoderMode = RawDecoderMode.auto;
        p.libRawHighlightMode = 5;
      case '胶片 CLUT':
        p.clutName = '';
        p.clutHighlightProtect = true;
        p.filmPrintPreset = FilmPrintPreset.none;
      case '变换与裁剪':
        p.rotation = 0;
        p.flipped = false;
        p.cropX = 0;
        p.cropY = 0;
        p.cropW = 1;
        p.cropH = 1;
        p.perspectiveAuto = false;
        p.uprightGuides = [];
        p.uprightConstrainCrop = true;
      case '局部调整（蒙版）':
        p.masks = [];
    }
    return p;
  }
}
