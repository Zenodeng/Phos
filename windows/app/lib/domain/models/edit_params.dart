import 'dart:convert';
import 'dart:math' as math;

int _idCounter = 0;

String generateId() {
  _idCounter++;
  final now = DateTime.now().microsecondsSinceEpoch.toRadixString(16);
  final rand = math.Random().nextInt(0xFFFFFF).toRadixString(16).padLeft(6, '0');
  return 'phos-$now-$_idCounter-$rand';
}

double _d(dynamic v, [double fallback = 0.0]) {
  if (v is num && v.isFinite) return v.toDouble();
  return fallback;
}

int _i(dynamic v, [int fallback = 0]) {
  if (v is int) return v;
  if (v is num && v.isFinite) return v.round();
  return fallback;
}

bool _b(dynamic v, [bool fallback = false]) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  return fallback;
}

String _s(dynamic v, [String fallback = '']) => v is String ? v : fallback;

class ToneCurve {
  List<List<double>> points;

  ToneCurve([List<List<double>>? pts])
      : points = (pts != null && pts.length >= 2)
            ? _sanitize(pts)
            : [
                [0.0, 0.0],
                [1.0, 1.0],
              ];

  static List<List<double>> _sanitize(List<List<double>> raw) {
    final list = raw
        .where((p) => p.length >= 2)
        .map((p) => [p[0].clamp(0.0, 1.0), p[1].clamp(0.0, 1.0)])
        .toList()
      ..sort((a, b) => a[0].compareTo(b[0]));
    if (list.length < 2) {
      return [
        [0.0, 0.0],
        [1.0, 1.0],
      ];
    }
    return list;
  }

  bool get isIdentity {
    for (int i = 0; i <= 16; i++) {
      final x = i / 16.0;
      if ((evaluate(x) - x).abs() > 0.002) return false;
    }
    return true;
  }

  double evaluate(double x) {
    final p = points.length >= 2
        ? points
        : const [
            [0.0, 0.0],
            [1.0, 1.0],
          ];
    final xc = x.clamp(0.0, 1.0);
    final n = p.length;
    if (xc <= p.first[0]) return p.first[1].clamp(0.0, 1.0);
    if (xc >= p.last[0]) return p.last[1].clamp(0.0, 1.0);

    int k = 0;
    for (int i = 0; i < n - 1; i++) {
      if (xc <= p[i + 1][0]) {
        k = i;
        break;
      }
    }
    final h = p[k + 1][0] - p[k][0];
    if (h <= 1e-9) return p[k][1].clamp(0.0, 1.0);

    double secant(int i) {
      final dx = p[i + 1][0] - p[i][0];
      return dx > 1e-9 ? (p[i + 1][1] - p[i][1]) / dx : 0.0;
    }

    double tangent(int i) {
      if (i == 0) return secant(0);
      if (i == n - 1) return secant(n - 2);
      final d0 = secant(i - 1);
      final d1 = secant(i);
      return d0 * d1 <= 0.0 ? 0.0 : 0.5 * (d0 + d1);
    }

    final d = secant(k);
    double m0 = tangent(k);
    double m1 = tangent(k + 1);
    if (d.abs() < 1e-9) {
      m0 = 0.0;
      m1 = 0.0;
    } else {
      final a = m0 / d;
      final b = m1 / d;
      final s = a * a + b * b;
      if (s > 9.0) {
        final scale = 3.0 / math.sqrt(s);
        m0 = scale * a * d;
        m1 = scale * b * d;
      }
    }

    final t = (xc - p[k][0]) / h;
    final t2 = t * t;
    final t3 = t2 * t;
    final h00 = 2.0 * t3 - 3.0 * t2 + 1.0;
    final h10 = t3 - 2.0 * t2 + t;
    final h01 = -2.0 * t3 + 3.0 * t2;
    final h11 = t3 - t2;
    final v = h00 * p[k][1] + h10 * h * m0 + h01 * p[k + 1][1] + h11 * h * m1;
    return v.clamp(0.0, 1.0);
  }

  ToneCurve clone() => ToneCurve(points.map((p) => [p[0], p[1]]).toList());

  ToneCurve scaled(double amount) => ToneCurve(
        points
            .map((p) => [p[0], (p[0] + (p[1] - p[0]) * amount).clamp(0.0, 1.0)])
            .toList(),
      );

  Map<String, dynamic> toJson() => {
        'points': points.map((p) => [p[0], p[1]]).toList(),
      };

  factory ToneCurve.fromJson(dynamic json) {
    if (json is! Map) return ToneCurve();
    final pts = json['points'];
    if (pts is List && pts.length >= 2) {
      final parsed = <List<double>>[];
      for (final item in pts) {
        if (item is List && item.length >= 2) {
          parsed.add([_d(item[0]).clamp(0.0, 1.0), _d(item[1]).clamp(0.0, 1.0)]);
        }
      }
      if (parsed.length >= 2) return ToneCurve(parsed);
    }
    final ys = json['ys'];
    if (ys is List && ys.length == 5) {
      const xs = [0.0, 0.25, 0.5, 0.75, 1.0];
      return ToneCurve(List.generate(5, (i) => [xs[i], _d(ys[i]).clamp(0.0, 1.0)]));
    }
    return ToneCurve();
  }
}

class HslBand {
  double hue;
  double sat;
  double lum;

  HslBand({this.hue = 0.0, this.sat = 0.0, this.lum = 0.0});

  bool get isNeutral => hue == 0.0 && sat == 0.0 && lum == 0.0;
  HslBand clone() => HslBand(hue: hue, sat: sat, lum: lum);

  HslBand scaled(double amount) => HslBand(
        hue: (hue * amount).clamp(-60.0, 60.0),
        sat: (sat * amount).clamp(-100.0, 100.0),
        lum: (lum * amount).clamp(-100.0, 100.0),
      );

  Map<String, dynamic> toJson() => {'hue': hue, 'sat': sat, 'lum': lum};

  factory HslBand.fromJson(dynamic json) {
    if (json is! Map) return HslBand();
    return HslBand(
      hue: _d(json['hue']),
      sat: _d(json['sat']),
      lum: _d(json['lum']),
    );
  }
}

class HslMix {
  static const names = ['红', '橙', '黄', '绿', '青', '蓝', '紫', '洋红'];

  HslBand red;
  HslBand orange;
  HslBand yellow;
  HslBand green;
  HslBand aqua;
  HslBand blue;
  HslBand purple;
  HslBand magenta;

  HslMix({
    HslBand? red,
    HslBand? orange,
    HslBand? yellow,
    HslBand? green,
    HslBand? aqua,
    HslBand? blue,
    HslBand? purple,
    HslBand? magenta,
  })  : red = red ?? HslBand(),
        orange = orange ?? HslBand(),
        yellow = yellow ?? HslBand(),
        green = green ?? HslBand(),
        aqua = aqua ?? HslBand(),
        blue = blue ?? HslBand(),
        purple = purple ?? HslBand(),
        magenta = magenta ?? HslBand();

  bool get isNeutral =>
      red.isNeutral &&
      orange.isNeutral &&
      yellow.isNeutral &&
      green.isNeutral &&
      aqua.isNeutral &&
      blue.isNeutral &&
      purple.isNeutral &&
      magenta.isNeutral;

  HslBand operator [](int i) => switch (i) {
        0 => red,
        1 => orange,
        2 => yellow,
        3 => green,
        4 => aqua,
        5 => blue,
        6 => purple,
        7 => magenta,
        _ => red,
      };

  HslMix clone() => HslMix(
        red: red.clone(),
        orange: orange.clone(),
        yellow: yellow.clone(),
        green: green.clone(),
        aqua: aqua.clone(),
        blue: blue.clone(),
        purple: purple.clone(),
        magenta: magenta.clone(),
      );

  HslMix scaled(double amount) => HslMix(
        red: red.scaled(amount),
        orange: orange.scaled(amount),
        yellow: yellow.scaled(amount),
        green: green.scaled(amount),
        aqua: aqua.scaled(amount),
        blue: blue.scaled(amount),
        purple: purple.scaled(amount),
        magenta: magenta.scaled(amount),
      );

  Map<String, dynamic> toJson() => {
        'red': red.toJson(),
        'orange': orange.toJson(),
        'yellow': yellow.toJson(),
        'green': green.toJson(),
        'aqua': aqua.toJson(),
        'blue': blue.toJson(),
        'purple': purple.toJson(),
        'magenta': magenta.toJson(),
      };

  factory HslMix.fromJson(dynamic json) {
    if (json is! Map) return HslMix();
    return HslMix(
      red: HslBand.fromJson(json['red']),
      orange: HslBand.fromJson(json['orange']),
      yellow: HslBand.fromJson(json['yellow']),
      green: HslBand.fromJson(json['green']),
      aqua: HslBand.fromJson(json['aqua']),
      blue: HslBand.fromJson(json['blue']),
      purple: HslBand.fromJson(json['purple']),
      magenta: HslBand.fromJson(json['magenta']),
    );
  }
}

class ColorGrade {
  double hue;
  double sat;
  double lum;

  ColorGrade({this.hue = 0.0, this.sat = 0.0, this.lum = 0.0});

  bool get isNeutral => sat == 0.0 && lum == 0.0;
  ColorGrade clone() => ColorGrade(hue: hue, sat: sat, lum: lum);

  ColorGrade scaled(double amount) => ColorGrade(
        hue: hue,
        sat: (sat * amount).clamp(0.0, 100.0),
        lum: (lum * amount).clamp(-100.0, 100.0),
      );

  Map<String, dynamic> toJson() => {'hue': hue, 'sat': sat, 'lum': lum};

  factory ColorGrade.fromJson(dynamic json) {
    if (json is! Map) return ColorGrade();
    return ColorGrade(
      hue: _d(json['hue']),
      sat: _d(json['sat']),
      lum: _d(json['lum']),
    );
  }
}

class PrimaryAdj {
  double hue;
  double sat;

  PrimaryAdj({this.hue = 0.0, this.sat = 0.0});

  bool get isNeutral => hue == 0.0 && sat == 0.0;
  PrimaryAdj clone() => PrimaryAdj(hue: hue, sat: sat);

  PrimaryAdj scaled(double amount) => PrimaryAdj(
        hue: (hue * amount).clamp(-60.0, 60.0),
        sat: (sat * amount).clamp(-100.0, 100.0),
      );

  Map<String, dynamic> toJson() => {'hue': hue, 'sat': sat};

  factory PrimaryAdj.fromJson(dynamic json) {
    if (json is! Map) return PrimaryAdj();
    return PrimaryAdj(hue: _d(json['hue']), sat: _d(json['sat']));
  }
}

enum ColorLabel {
  none('无', ''),
  red('红', 'Red'),
  yellow('黄', 'Yellow'),
  green('绿', 'Green'),
  blue('蓝', 'Blue'),
  purple('紫', 'Purple');

  final String label;
  final String xmpName;
  const ColorLabel(this.label, this.xmpName);

  static ColorLabel fromWire(dynamic raw) {
    final s = (raw?.toString() ?? '').trim().toLowerCase();
    return switch (s) {
      'red' || '红' || '红色' => ColorLabel.red,
      'yellow' || '黄' || '黄色' => ColorLabel.yellow,
      'green' || '绿' || '绿色' => ColorLabel.green,
      'blue' || '蓝' || '蓝色' => ColorLabel.blue,
      'purple' || '紫' || '紫色' => ColorLabel.purple,
      _ => ColorLabel.none,
    };
  }
}

class PointColorSwatch {
  String id;
  String name;
  List<double> sampleRGB;
  double hueShift;
  double chromaShift;
  double lumaShift;
  double range;
  double hueRange;
  double chromaRange;
  double lumaRange;
  bool enabled;

  PointColorSwatch({
    String? id,
    this.name = '取样点',
    List<double>? sampleRGB,
    this.hueShift = 0.0,
    this.chromaShift = 0.0,
    this.lumaShift = 0.0,
    this.range = 0.4,
    this.hueRange = 0.45,
    this.chromaRange = 0.6,
    this.lumaRange = 0.7,
    this.enabled = true,
  })  : id = id ?? generateId(),
        sampleRGB = sampleRGB != null && sampleRGB.length >= 3
            ? [sampleRGB[0], sampleRGB[1], sampleRGB[2]]
            : [0.5, 0.5, 0.5];

  bool get isNeutral =>
      !enabled || (hueShift == 0.0 && chromaShift == 0.0 && lumaShift == 0.0);

  PointColorSwatch clone() => PointColorSwatch(
        id: id,
        name: name,
        sampleRGB: List<double>.from(sampleRGB),
        hueShift: hueShift,
        chromaShift: chromaShift,
        lumaShift: lumaShift,
        range: range,
        hueRange: hueRange,
        chromaRange: chromaRange,
        lumaRange: lumaRange,
        enabled: enabled,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'sampleRGB': sampleRGB,
        'hueShift': hueShift,
        'chromaShift': chromaShift,
        'lumaShift': lumaShift,
        'range': range,
        'hueRange': hueRange,
        'chromaRange': chromaRange,
        'lumaRange': lumaRange,
        'enabled': enabled,
      };

  factory PointColorSwatch.fromJson(dynamic json) {
    if (json is! Map) return PointColorSwatch();
    final rgbRaw = json['sampleRGB'];
    final rgb = rgbRaw is List && rgbRaw.length >= 3
        ? [_d(rgbRaw[0], 0.5), _d(rgbRaw[1], 0.5), _d(rgbRaw[2], 0.5)]
        : [0.5, 0.5, 0.5];
    return PointColorSwatch(
      id: _s(json['id'], generateId()),
      name: _s(json['name'], '取样点'),
      sampleRGB: rgb,
      hueShift: _d(json['hueShift']),
      chromaShift: _d(json['chromaShift']),
      lumaShift: _d(json['lumaShift']),
      range: _d(json['range'], 0.4),
      hueRange: _d(json['hueRange'], 0.45),
      chromaRange: _d(json['chromaRange'], 0.6),
      lumaRange: _d(json['lumaRange'], 0.7),
      enabled: _b(json['enabled'], true),
    );
  }
}

enum RetouchMode { heal, clone, remove }

class RetouchSpot {
  String id;
  RetouchMode mode;
  List<List<double>> points;
  double radius;
  double feather;
  double opacity;
  double? sourceX;
  double? sourceY;
  bool enabled;

  RetouchSpot({
    String? id,
    this.mode = RetouchMode.heal,
    List<List<double>>? points,
    this.radius = 0.025,
    this.feather = 0.5,
    this.opacity = 1.0,
    this.sourceX,
    this.sourceY,
    this.enabled = true,
  })  : id = id ?? generateId(),
        points = points ?? [];

  Map<String, dynamic> toJson() => {
        'id': id,
        'mode': mode.name,
        'points': points,
        'radius': radius,
        'feather': feather,
        'opacity': opacity,
        if (sourceX != null) 'sourceX': sourceX,
        if (sourceY != null) 'sourceY': sourceY,
        'enabled': enabled,
      };

  factory RetouchSpot.fromJson(dynamic json) {
    if (json is! Map) return RetouchSpot();
    final mStr = _s(json['mode'], 'heal').toLowerCase();
    final mode = switch (mStr) {
      'clone' => RetouchMode.clone,
      'remove' => RetouchMode.remove,
      _ => RetouchMode.heal,
    };
    final pts = <List<double>>[];
    if (json['points'] is List) {
      for (final p in json['points']) {
        if (p is List && p.length >= 2) pts.add([_d(p[0]), _d(p[1])]);
      }
    }
    return RetouchSpot(
      id: _s(json['id'], generateId()),
      mode: mode,
      points: pts,
      radius: _d(json['radius'], 0.025),
      feather: _d(json['feather'], 0.5),
      opacity: _d(json['opacity'], 1.0),
      sourceX: json['sourceX'] is num ? (json['sourceX'] as num).toDouble() : null,
      sourceY: json['sourceY'] is num ? (json['sourceY'] as num).toDouble() : null,
      enabled: _b(json['enabled'], true),
    );
  }
}

class LocalAdjust {
  double exposure;
  double contrast;
  double saturation;
  double temperature;
  double tint;
  double clarity;
  double sharpen;
  double highlights;
  double shadows;
  double whites;
  double blacks;
  double texture;
  double dehaze;
  double denoise;
  double hueShift;
  PointColorSwatch? pointColor;
  ToneCurve? curve;
  String clutName;
  double clutStrength;

  LocalAdjust({
    this.exposure = 0.0,
    this.contrast = 0.0,
    this.saturation = 0.0,
    this.temperature = 0.0,
    this.tint = 0.0,
    this.clarity = 0.0,
    this.sharpen = 0.0,
    this.highlights = 0.0,
    this.shadows = 0.0,
    this.whites = 0.0,
    this.blacks = 0.0,
    this.texture = 0.0,
    this.dehaze = 0.0,
    this.denoise = 0.0,
    this.hueShift = 0.0,
    this.pointColor,
    this.curve,
    this.clutName = '',
    this.clutStrength = 1.0,
  });

  bool get isNeutral =>
      exposure == 0 &&
      contrast == 0 &&
      saturation == 0 &&
      temperature == 0 &&
      tint == 0 &&
      clarity == 0 &&
      sharpen == 0 &&
      highlights == 0 &&
      shadows == 0 &&
      whites == 0 &&
      blacks == 0 &&
      texture == 0 &&
      dehaze == 0 &&
      denoise == 0 &&
      hueShift == 0 &&
      (pointColor == null || pointColor!.isNeutral) &&
      (curve == null || curve!.isIdentity) &&
      clutName.isEmpty;

  Map<String, dynamic> toJson() => {
        'exposure': exposure,
        'contrast': contrast,
        'saturation': saturation,
        'temperature': temperature,
        'tint': tint,
        'clarity': clarity,
        'sharpen': sharpen,
        'highlights': highlights,
        'shadows': shadows,
        'whites': whites,
        'blacks': blacks,
        'texture': texture,
        'dehaze': dehaze,
        'denoise': denoise,
        'hueShift': hueShift,
        if (pointColor != null) 'pointColor': pointColor!.toJson(),
        if (curve != null) 'curve': curve!.toJson(),
        'clutName': clutName,
        'clutStrength': clutStrength,
      };

  factory LocalAdjust.fromJson(dynamic json) {
    if (json is! Map) return LocalAdjust();
    return LocalAdjust(
      exposure: _d(json['exposure']),
      contrast: _d(json['contrast']),
      saturation: _d(json['saturation']),
      temperature: _d(json['temperature']),
      tint: _d(json['tint']),
      clarity: _d(json['clarity']),
      sharpen: _d(json['sharpen']),
      highlights: _d(json['highlights']),
      shadows: _d(json['shadows']),
      whites: _d(json['whites']),
      blacks: _d(json['blacks']),
      texture: _d(json['texture']),
      dehaze: _d(json['dehaze']),
      denoise: _d(json['denoise']),
      hueShift: _d(json['hueShift']),
      pointColor: json['pointColor'] is Map
          ? PointColorSwatch.fromJson(json['pointColor'])
          : null,
      curve: json['curve'] is Map ? ToneCurve.fromJson(json['curve']) : null,
      clutName: _s(json['clutName']),
      clutStrength: _d(json['clutStrength'], 1.0),
    );
  }
}

enum FilmPrintPreset {
  none('', '不启用'),
  naturalNegative('naturalNegative', '日常人像负片'),
  cinePrint('cinePrint', '电影印片'),
  slideVivid('slideVivid', '反转正片'),
  pastelAiry('pastelAiry', '柔调日系');

  final String wire;
  final String label;
  const FilmPrintPreset(this.wire, this.label);

  static FilmPrintPreset fromWire(dynamic v) {
    final s = (v?.toString() ?? '').trim();
    for (final p in values) {
      if (p.wire.toLowerCase() == s.toLowerCase() || p.name == s) return p;
    }
    return FilmPrintPreset.none;
  }
}

enum RawDecoderMode {
  auto('auto', '自动'),
  appleRaw('appleRAW', '标准'),
  libRaw('libRaw', 'LibRaw');

  final String wire;
  final String label;
  const RawDecoderMode(this.wire, this.label);

  static RawDecoderMode fromWire(dynamic v) {
    final s = (v?.toString() ?? '').trim().toLowerCase();
    return switch (s) {
      'appleraw' => RawDecoderMode.appleRaw,
      'libraw' => RawDecoderMode.libRaw,
      _ => RawDecoderMode.auto,
    };
  }
}

class UprightGuide {
  String id;
  double x0;
  double y0;
  double x1;
  double y1;

  UprightGuide({
    String? id,
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
  }) : id = id ?? generateId();

  bool get isHorizontal => (x1 - x0).abs() >= (y1 - y0).abs();

  Map<String, dynamic> toJson() => {
        'id': id,
        'x0': x0,
        'y0': y0,
        'x1': x1,
        'y1': y1,
      };

  factory UprightGuide.fromJson(dynamic json) {
    if (json is! Map) return UprightGuide(x0: 0.2, y0: 0.2, x1: 0.2, y1: 0.8);
    return UprightGuide(
      id: _s(json['id'], generateId()),
      x0: _d(json['x0']),
      y0: _d(json['y0']),
      x1: _d(json['x1']),
      y1: _d(json['y1']),
    );
  }
}

enum MaskBoolOp {
  add('add', '添加'),
  subtract('subtract', '减去'),
  intersect('intersect', '交叉');

  final String wire;
  final String label;
  const MaskBoolOp(this.wire, this.label);

  static MaskBoolOp fromWire(dynamic v) {
    return switch ((v?.toString() ?? '').toLowerCase()) {
      'subtract' => MaskBoolOp.subtract,
      'intersect' => MaskBoolOp.intersect,
      _ => MaskBoolOp.add,
    };
  }
}

enum MaskKind {
  linear('linear', '线性渐变', false),
  radial('radial', '径向渐变', false),
  brush('brush', '画笔', false),
  colorRange('colorRange', '颜色范围', false),
  luminanceRange('luminanceRange', '亮度范围', false),
  subject('subject', '选择主体', true),
  person('person', '选择人物', true),
  foreground('foreground', '抠出前景（导出可透明）', true),
  sky('sky', '选择天空', true),
  background('background', '选择背景', true),
  faceSkin('faceSkin', '面部皮肤', true),
  bodySkin('bodySkin', '身体皮肤', true),
  eyes('eyes', '眼睛', true),
  eyebrows('eyebrows', '眉毛', true),
  lips('lips', '嘴唇', true),
  teeth('teeth', '牙齿', true),
  hair('hair', '头发', true),
  clothes('clothes', '服装', true),
  depth('depth', '散景深度画笔', false);

  final String wire;
  final String label;
  final bool usesVision;
  const MaskKind(this.wire, this.label, this.usesVision);

  static MaskKind fromWire(dynamic v) {
    final s = (v?.toString() ?? '').trim();
    for (final k in values) {
      if (k.wire == s || k.name.toLowerCase() == s.toLowerCase()) return k;
    }
    return MaskKind.linear;
  }
}

class BrushStroke {
  List<List<double>> pts;
  double radius;
  double feather;
  bool erasing;
  List<double> pressures;
  bool autoMask;
  double autoMaskTolerance;
  List<double>? sampleRGB;

  BrushStroke({
    List<List<double>>? pts,
    this.radius = 0.05,
    this.feather = 0.5,
    this.erasing = false,
    List<double>? pressures,
    this.autoMask = false,
    this.autoMaskTolerance = 0.16,
    this.sampleRGB,
  })  : pts = pts ?? [],
        pressures = pressures ?? [];

  Map<String, dynamic> toJson() => {
        'pts': pts,
        'radius': radius,
        'feather': feather,
        'erasing': erasing,
        'pressures': pressures,
        'autoMask': autoMask,
        'autoMaskTolerance': autoMaskTolerance,
        if (sampleRGB != null) 'sampleRGB': sampleRGB,
      };

  factory BrushStroke.fromJson(dynamic json) {
    if (json is! Map) return BrushStroke();
    final pts = <List<double>>[];
    if (json['pts'] is List) {
      for (final p in json['pts']) {
        if (p is List && p.length >= 2) pts.add([_d(p[0]), _d(p[1])]);
      }
    }
    final pressures = <double>[];
    if (json['pressures'] is List) {
      for (final pr in json['pressures']) {
        pressures.add(_d(pr, 1.0));
      }
    }
    List<double>? rgb;
    if (json['sampleRGB'] is List && (json['sampleRGB'] as List).length >= 3) {
      final r = json['sampleRGB'] as List;
      rgb = [_d(r[0]), _d(r[1]), _d(r[2])];
    }
    return BrushStroke(
      pts: pts,
      radius: _d(json['radius'], 0.05),
      feather: _d(json['feather'], 0.5),
      erasing: _b(json['erasing']),
      pressures: pressures,
      autoMask: _b(json['autoMask']),
      autoMaskTolerance: _d(json['autoMaskTolerance'], 0.16),
      sampleRGB: rgb,
    );
  }
}

class MaskComponent {
  String id;
  MaskBoolOp op;
  MaskKind kind;
  bool enabled;
  bool inverted;
  double x0;
  double y0;
  double x1;
  double y1;
  double radius;
  double? radiusX;
  double? radiusY;
  double radialAngle;
  double feather;
  int? gradientVersion;
  List<BrushStroke> strokes;
  List<double> sampleRGB;
  double tolerance;
  double lumLow;
  double lumHigh;
  double lumSoft;

  MaskComponent({
    String? id,
    this.op = MaskBoolOp.add,
    this.kind = MaskKind.linear,
    this.enabled = true,
    this.inverted = false,
    this.x0 = 0.5,
    this.y0 = 0.25,
    this.x1 = 0.5,
    this.y1 = 0.75,
    this.radius = 0.3,
    this.radiusX,
    this.radiusY,
    this.radialAngle = 0.0,
    this.feather = 0.6,
    this.gradientVersion = 1,
    List<BrushStroke>? strokes,
    List<double>? sampleRGB,
    this.tolerance = 0.25,
    this.lumLow = 0.2,
    this.lumHigh = 0.8,
    this.lumSoft = 0.15,
  })  : id = id ?? generateId(),
        strokes = strokes ?? [],
        sampleRGB = sampleRGB ?? [0.5, 0.5, 0.5];

  Map<String, dynamic> toJson() => {
        'id': id,
        'op': op.wire,
        'kind': kind.wire,
        'enabled': enabled,
        'inverted': inverted,
        'x0': x0,
        'y0': y0,
        'x1': x1,
        'y1': y1,
        'radius': radius,
        if (radiusX != null) 'radiusX': radiusX,
        if (radiusY != null) 'radiusY': radiusY,
        'radialAngle': radialAngle,
        'feather': feather,
        if (gradientVersion != null) 'gradientVersion': gradientVersion,
        'strokes': strokes.map((s) => s.toJson()).toList(),
        'sampleRGB': sampleRGB,
        'tolerance': tolerance,
        'lumLow': lumLow,
        'lumHigh': lumHigh,
        'lumSoft': lumSoft,
      };

  factory MaskComponent.fromJson(dynamic json) {
    if (json is! Map) return MaskComponent();
    final strokes = <BrushStroke>[];
    if (json['strokes'] is List) {
      for (final s in json['strokes']) {
        strokes.add(BrushStroke.fromJson(s));
      }
    }
    final rgb = json['sampleRGB'] is List && (json['sampleRGB'] as List).length >= 3
        ? [
            _d(json['sampleRGB'][0], 0.5),
            _d(json['sampleRGB'][1], 0.5),
            _d(json['sampleRGB'][2], 0.5),
          ]
        : [0.5, 0.5, 0.5];
    return MaskComponent(
      id: _s(json['id'], generateId()),
      op: MaskBoolOp.fromWire(json['op']),
      kind: MaskKind.fromWire(json['kind']),
      enabled: _b(json['enabled'], true),
      inverted: _b(json['inverted']),
      x0: _d(json['x0'], 0.5),
      y0: _d(json['y0'], 0.25),
      x1: _d(json['x1'], 0.5),
      y1: _d(json['y1'], 0.75),
      radius: _d(json['radius'], 0.3),
      radiusX: json['radiusX'] is num ? (json['radiusX'] as num).toDouble() : null,
      radiusY: json['radiusY'] is num ? (json['radiusY'] as num).toDouble() : null,
      radialAngle: _d(json['radialAngle']),
      feather: _d(json['feather'], 0.6),
      gradientVersion: json['gradientVersion'] is num
          ? (json['gradientVersion'] as num).round()
          : 1,
      strokes: strokes,
      sampleRGB: rgb,
      tolerance: _d(json['tolerance'], 0.25),
      lumLow: _d(json['lumLow'], 0.2),
      lumHigh: _d(json['lumHigh'], 0.8),
      lumSoft: _d(json['lumSoft'], 0.15),
    );
  }
}

class PhotoMask {
  String id;
  String name;
  MaskKind kind;
  bool enabled;
  bool inverted;
  double x0;
  double y0;
  double x1;
  double y1;
  double radius;
  double? radiusX;
  double? radiusY;
  double radialAngle;
  double feather;
  int? gradientVersion;
  List<BrushStroke> strokes;
  List<double> sampleRGB;
  double tolerance;
  double lumLow;
  double lumHigh;
  double lumSoft;
  bool refineEdges;
  List<BrushStroke> refinements;
  List<MaskComponent> components;
  LocalAdjust adjust;

  PhotoMask({
    String? id,
    this.name = '蒙版',
    this.kind = MaskKind.linear,
    this.enabled = true,
    this.inverted = false,
    this.x0 = 0.5,
    this.y0 = 0.2,
    this.x1 = 0.5,
    this.y1 = 0.65,
    this.radius = 0.3,
    this.radiusX,
    this.radiusY,
    this.radialAngle = 0.0,
    this.feather = 0.6,
    this.gradientVersion = 1,
    List<BrushStroke>? strokes,
    List<double>? sampleRGB,
    this.tolerance = 0.25,
    this.lumLow = 0.2,
    this.lumHigh = 0.8,
    this.lumSoft = 0.15,
    this.refineEdges = true,
    List<BrushStroke>? refinements,
    List<MaskComponent>? components,
    LocalAdjust? adjust,
  })  : id = id ?? generateId(),
        strokes = strokes ?? [],
        sampleRGB = sampleRGB ?? [0.5, 0.5, 0.5],
        refinements = refinements ?? [],
        components = components ?? [],
        adjust = adjust ?? LocalAdjust();

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'kind': kind.wire,
        'enabled': enabled,
        'inverted': inverted,
        'x0': x0,
        'y0': y0,
        'x1': x1,
        'y1': y1,
        'radius': radius,
        if (radiusX != null) 'radiusX': radiusX,
        if (radiusY != null) 'radiusY': radiusY,
        'radialAngle': radialAngle,
        'feather': feather,
        if (gradientVersion != null) 'gradientVersion': gradientVersion,
        'strokes': strokes.map((s) => s.toJson()).toList(),
        'sampleRGB': sampleRGB,
        'tolerance': tolerance,
        'lumLow': lumLow,
        'lumHigh': lumHigh,
        'lumSoft': lumSoft,
        'refineEdges': refineEdges,
        'refinements': refinements.map((s) => s.toJson()).toList(),
        'components': components.map((c) => c.toJson()).toList(),
        'adjust': adjust.toJson(),
      };

  factory PhotoMask.fromJson(dynamic json) {
    if (json is! Map) return PhotoMask();
    final strokes = <BrushStroke>[];
    if (json['strokes'] is List) {
      for (final s in json['strokes']) {
        strokes.add(BrushStroke.fromJson(s));
      }
    }
    final refinements = <BrushStroke>[];
    if (json['refinements'] is List) {
      for (final s in json['refinements']) {
        refinements.add(BrushStroke.fromJson(s));
      }
    }
    final components = <MaskComponent>[];
    if (json['components'] is List) {
      for (final c in json['components']) {
        components.add(MaskComponent.fromJson(c));
      }
    }
    final rgb = json['sampleRGB'] is List && (json['sampleRGB'] as List).length >= 3
        ? [
            _d(json['sampleRGB'][0], 0.5),
            _d(json['sampleRGB'][1], 0.5),
            _d(json['sampleRGB'][2], 0.5),
          ]
        : [0.5, 0.5, 0.5];
    return PhotoMask(
      id: _s(json['id'], generateId()),
      name: _s(json['name'], '蒙版'),
      kind: MaskKind.fromWire(json['kind']),
      enabled: _b(json['enabled'], true),
      inverted: _b(json['inverted']),
      x0: _d(json['x0'], 0.5),
      y0: _d(json['y0'], 0.2),
      x1: _d(json['x1'], 0.5),
      y1: _d(json['y1'], 0.65),
      radius: _d(json['radius'], 0.3),
      radiusX: json['radiusX'] is num ? (json['radiusX'] as num).toDouble() : null,
      radiusY: json['radiusY'] is num ? (json['radiusY'] as num).toDouble() : null,
      radialAngle: _d(json['radialAngle']),
      feather: _d(json['feather'], 0.6),
      gradientVersion: json['gradientVersion'] is num
          ? (json['gradientVersion'] as num).round()
          : 1,
      strokes: strokes,
      sampleRGB: rgb,
      tolerance: _d(json['tolerance'], 0.25),
      lumLow: _d(json['lumLow'], 0.2),
      lumHigh: _d(json['lumHigh'], 0.8),
      lumSoft: _d(json['lumSoft'], 0.15),
      refineEdges: _b(json['refineEdges'], true),
      refinements: refinements,
      components: components,
      adjust: LocalAdjust.fromJson(json['adjust']),
    );
  }
}

class LensCalibration {
  String model;
  double focal;
  double aperture;
  double distance;
  double crop;
  double aspect;
  List<double> coefficients;

  LensCalibration({
    this.model = '',
    this.focal = 0.0,
    this.aperture = 0.0,
    this.distance = 0.0,
    this.crop = 1.0,
    this.aspect = 1.5,
    List<double>? coefficients,
  }) : coefficients = coefficients ?? [];

  Map<String, dynamic> toJson() => {
        'model': model,
        'focal': focal,
        'aperture': aperture,
        'distance': distance,
        'crop': crop,
        'aspect': aspect,
        'coefficients': coefficients,
      };

  factory LensCalibration.fromJson(dynamic json) {
    if (json is! Map) return LensCalibration();
    final coeffs = <double>[];
    if (json['coefficients'] is List) {
      for (final c in json['coefficients']) {
        coeffs.add(_d(c));
      }
    }
    return LensCalibration(
      model: _s(json['model']),
      focal: _d(json['focal']),
      aperture: _d(json['aperture']),
      distance: _d(json['distance']),
      crop: _d(json['crop'], 1.0),
      aspect: _d(json['aspect'], 1.5),
      coefficients: coeffs,
    );
  }
}

class LensCorrection {
  String name;
  String? profileID;
  String? selectionMethod;
  double? captureFocal;
  double? captureAperture;
  double? captureDistance;
  double cameraCrop;
  bool enabled;
  bool correctDistortion;
  bool correctTCA;
  bool correctVignetting;
  bool autoCrop;
  LensCalibration? distortion;
  LensCalibration? tca;
  LensCalibration? vignetting;

  LensCorrection({
    this.name = '',
    this.profileID,
    this.selectionMethod,
    this.captureFocal,
    this.captureAperture,
    this.captureDistance,
    this.cameraCrop = 1.0,
    this.enabled = true,
    this.correctDistortion = true,
    this.correctTCA = true,
    this.correctVignetting = false,
    this.autoCrop = true,
    this.distortion,
    this.tca,
    this.vignetting,
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        if (profileID != null) 'profileID': profileID,
        if (selectionMethod != null) 'selectionMethod': selectionMethod,
        if (captureFocal != null) 'captureFocal': captureFocal,
        if (captureAperture != null) 'captureAperture': captureAperture,
        if (captureDistance != null) 'captureDistance': captureDistance,
        'cameraCrop': cameraCrop,
        'enabled': enabled,
        'correctDistortion': correctDistortion,
        'correctTCA': correctTCA,
        'correctVignetting': correctVignetting,
        'autoCrop': autoCrop,
        if (distortion != null) 'distortion': distortion!.toJson(),
        if (tca != null) 'tca': tca!.toJson(),
        if (vignetting != null) 'vignetting': vignetting!.toJson(),
      };

  factory LensCorrection.fromJson(dynamic json) {
    if (json is! Map) return LensCorrection();
    return LensCorrection(
      name: _s(json['name']),
      profileID: json['profileID'] is String ? json['profileID'] as String : null,
      selectionMethod: json['selectionMethod'] is String
          ? json['selectionMethod'] as String
          : null,
      captureFocal:
          json['captureFocal'] is num ? (json['captureFocal'] as num).toDouble() : null,
      captureAperture: json['captureAperture'] is num
          ? (json['captureAperture'] as num).toDouble()
          : null,
      captureDistance: json['captureDistance'] is num
          ? (json['captureDistance'] as num).toDouble()
          : null,
      cameraCrop: _d(json['cameraCrop'], 1.0),
      enabled: _b(json['enabled'], true),
      correctDistortion: _b(json['correctDistortion'], true),
      correctTCA: _b(json['correctTCA'], true),
      correctVignetting: _b(json['correctVignetting'], false),
      autoCrop: _b(json['autoCrop'], true),
      distortion: json['distortion'] is Map
          ? LensCalibration.fromJson(json['distortion'])
          : null,
      tca: json['tca'] is Map ? LensCalibration.fromJson(json['tca']) : null,
      vignetting: json['vignetting'] is Map
          ? LensCalibration.fromJson(json['vignetting'])
          : null,
    );
  }
}

class EditParams {
  double temperature;
  double tint;
  List<double> whiteBalanceGains;

  double exposure;
  double contrast;
  double contrastPivot;
  double highlightRolloff;
  double highlights;
  double shadows;
  double whites;
  double blacks;
  double clarity;
  double texture;
  double dehaze;
  bool hdrMode;
  double hdrLimit;
  double vibrance;
  double saturation;

  ToneCurve curve;
  ToneCurve lumaCurve;
  ToneCurve curveR;
  ToneCurve curveG;
  ToneCurve curveB;
  double refineSat;

  HslMix hsl;
  List<PointColorSwatch> pointColors;

  ColorGrade gradeShadow;
  ColorGrade gradeMid;
  ColorGrade gradeHigh;
  double gradeBlend;
  double gradeBalance;

  bool mono;
  double monoRed;
  double monoGreen;
  double monoBlue;

  double sharpen;
  double sharpenRadius;
  double sharpenDetail;
  double sharpenMask;
  double denoise;
  double denoiseColor;
  double aiDenoise;
  double aiDenoiseDetail;
  bool superResolution;
  double grain;
  double grainSize;
  double grainRoughness;

  double vignette;
  double vignetteStart;
  double halation;
  double halationThreshold;
  double halationRadius;

  double bokehAmount;
  double bokehFocusDepth;
  double bokehFocusRange;
  int bokehBlades;
  double bokehHighlightBoost;
  double bokehCatEye;
  bool bokehAutoDepth;

  bool rawEmbeddedLensCorrection;
  LensCorrection? lensCorrection;
  double caAmount;
  double purpleFringe;

  bool perspectiveAuto;
  double perspectiveV;
  double perspectiveH;
  List<UprightGuide> uprightGuides;
  bool uprightConstrainCrop;

  RawDecoderMode rawDecoderMode;
  int libRawHighlightMode;
  String cameraProfileName;
  double cameraProfileAmount;

  PrimaryAdj primRed;
  PrimaryAdj primGreen;
  PrimaryAdj primBlue;
  double calibShadowTint;

  String clutName;
  double clutStrength;
  bool clutHighlightProtect;
  FilmPrintPreset filmPrintPreset;
  double filmPrintStrength;
  double filmPrintLatitude;
  double filmPrintDIR;
  double filmPrintPreFlash;
  double filmPrintWarmth;

  int rotation;
  bool flipped;
  double straighten;
  double cropX;
  double cropY;
  double cropW;
  double cropH;

  List<RetouchSpot> retouchSpots;
  List<PhotoMask> masks;

  EditParams({
    this.temperature = 0.0,
    this.tint = 0.0,
    List<double>? whiteBalanceGains,
    this.exposure = 0.0,
    this.contrast = 0.0,
    this.contrastPivot = 0.0,
    this.highlightRolloff = 0.0,
    this.highlights = 0.0,
    this.shadows = 0.0,
    this.whites = 0.0,
    this.blacks = 0.0,
    this.clarity = 0.0,
    this.texture = 0.0,
    this.dehaze = 0.0,
    this.hdrMode = false,
    this.hdrLimit = 50.0,
    this.vibrance = 0.0,
    this.saturation = 0.0,
    ToneCurve? curve,
    ToneCurve? lumaCurve,
    ToneCurve? curveR,
    ToneCurve? curveG,
    ToneCurve? curveB,
    this.refineSat = 0.0,
    HslMix? hsl,
    List<PointColorSwatch>? pointColors,
    ColorGrade? gradeShadow,
    ColorGrade? gradeMid,
    ColorGrade? gradeHigh,
    this.gradeBlend = 50.0,
    this.gradeBalance = 0.0,
    this.mono = false,
    this.monoRed = 0.4,
    this.monoGreen = 0.4,
    this.monoBlue = 0.2,
    this.sharpen = 0.35,
    this.sharpenRadius = 1.0,
    this.sharpenDetail = 0.5,
    this.sharpenMask = 0.0,
    this.denoise = 0.0,
    this.denoiseColor = 0.0,
    this.aiDenoise = 0.0,
    this.aiDenoiseDetail = 50.0,
    this.superResolution = false,
    this.grain = 0.0,
    this.grainSize = 0.6,
    this.grainRoughness = 0.5,
    this.vignette = 0.0,
    this.vignetteStart = 0.6,
    this.halation = 0.0,
    this.halationThreshold = 60.0,
    this.halationRadius = 0.33,
    this.bokehAmount = 0.0,
    this.bokehFocusDepth = 0.12,
    this.bokehFocusRange = 0.20,
    this.bokehBlades = 0,
    this.bokehHighlightBoost = 35.0,
    this.bokehCatEye = 20.0,
    this.bokehAutoDepth = true,
    this.rawEmbeddedLensCorrection = true,
    this.lensCorrection,
    this.caAmount = 0.0,
    this.purpleFringe = 0.0,
    this.perspectiveAuto = false,
    this.perspectiveV = 0.0,
    this.perspectiveH = 0.0,
    List<UprightGuide>? uprightGuides,
    this.uprightConstrainCrop = true,
    this.rawDecoderMode = RawDecoderMode.auto,
    this.libRawHighlightMode = 5,
    this.cameraProfileName = '',
    this.cameraProfileAmount = 1.0,
    PrimaryAdj? primRed,
    PrimaryAdj? primGreen,
    PrimaryAdj? primBlue,
    this.calibShadowTint = 0.0,
    this.clutName = '',
    this.clutStrength = 1.0,
    this.clutHighlightProtect = true,
    this.filmPrintPreset = FilmPrintPreset.none,
    this.filmPrintStrength = 1.0,
    this.filmPrintLatitude = 0.0,
    this.filmPrintDIR = 0.0,
    this.filmPrintPreFlash = 0.0,
    this.filmPrintWarmth = 0.0,
    this.rotation = 0,
    this.flipped = false,
    this.straighten = 0.0,
    this.cropX = 0.0,
    this.cropY = 0.0,
    this.cropW = 1.0,
    this.cropH = 1.0,
    List<RetouchSpot>? retouchSpots,
    List<PhotoMask>? masks,
  })  : whiteBalanceGains = whiteBalanceGains ?? [1.0, 1.0, 1.0],
        curve = curve ?? ToneCurve(),
        lumaCurve = lumaCurve ?? ToneCurve(),
        curveR = curveR ?? ToneCurve(),
        curveG = curveG ?? ToneCurve(),
        curveB = curveB ?? ToneCurve(),
        hsl = hsl ?? HslMix(),
        pointColors = pointColors ?? [],
        gradeShadow = gradeShadow ?? ColorGrade(),
        gradeMid = gradeMid ?? ColorGrade(),
        gradeHigh = gradeHigh ?? ColorGrade(),
        uprightGuides = uprightGuides ?? [],
        primRed = primRed ?? PrimaryAdj(),
        primGreen = primGreen ?? PrimaryAdj(),
        primBlue = primBlue ?? PrimaryAdj(),
        retouchSpots = retouchSpots ?? [],
        masks = masks ?? [];

  Map<String, dynamic> toJson() => {
        'temperature': temperature,
        'tint': tint,
        'whiteBalanceGains': whiteBalanceGains,
        'exposure': exposure,
        'contrast': contrast,
        'contrastPivot': contrastPivot,
        'highlightRolloff': highlightRolloff,
        'highlights': highlights,
        'shadows': shadows,
        'whites': whites,
        'blacks': blacks,
        'clarity': clarity,
        'texture': texture,
        'dehaze': dehaze,
        'hdrMode': hdrMode,
        'hdrLimit': hdrLimit,
        'vibrance': vibrance,
        'saturation': saturation,
        'curve': curve.toJson(),
        'lumaCurve': lumaCurve.toJson(),
        'curveR': curveR.toJson(),
        'curveG': curveG.toJson(),
        'curveB': curveB.toJson(),
        'refineSat': refineSat,
        'hsl': hsl.toJson(),
        'pointColors': pointColors.map((e) => e.toJson()).toList(),
        'gradeShadow': gradeShadow.toJson(),
        'gradeMid': gradeMid.toJson(),
        'gradeHigh': gradeHigh.toJson(),
        'gradeBlend': gradeBlend,
        'gradeBalance': gradeBalance,
        'mono': mono,
        'monoRed': monoRed,
        'monoGreen': monoGreen,
        'monoBlue': monoBlue,
        'sharpen': sharpen,
        'sharpenRadius': sharpenRadius,
        'sharpenDetail': sharpenDetail,
        'sharpenMask': sharpenMask,
        'denoise': denoise,
        'denoiseColor': denoiseColor,
        'aiDenoise': aiDenoise,
        'aiDenoiseDetail': aiDenoiseDetail,
        'superResolution': superResolution,
        'grain': grain,
        'grainSize': grainSize,
        'grainRoughness': grainRoughness,
        'vignette': vignette,
        'vignetteStart': vignetteStart,
        'halation': halation,
        'halationThreshold': halationThreshold,
        'halationRadius': halationRadius,
        'bokehAmount': bokehAmount,
        'bokehFocusDepth': bokehFocusDepth,
        'bokehFocusRange': bokehFocusRange,
        'bokehBlades': bokehBlades,
        'bokehHighlightBoost': bokehHighlightBoost,
        'bokehCatEye': bokehCatEye,
        'bokehAutoDepth': bokehAutoDepth,
        'rawEmbeddedLensCorrection': rawEmbeddedLensCorrection,
        if (lensCorrection != null) 'lensCorrection': lensCorrection!.toJson(),
        'caAmount': caAmount,
        'purpleFringe': purpleFringe,
        'perspectiveAuto': perspectiveAuto,
        'perspectiveV': perspectiveV,
        'perspectiveH': perspectiveH,
        'uprightGuides': uprightGuides.map((e) => e.toJson()).toList(),
        'uprightConstrainCrop': uprightConstrainCrop,
        'rawDecoderMode': rawDecoderMode.wire,
        'libRawHighlightMode': libRawHighlightMode,
        'cameraProfileName': cameraProfileName,
        'cameraProfileAmount': cameraProfileAmount,
        'primRed': primRed.toJson(),
        'primGreen': primGreen.toJson(),
        'primBlue': primBlue.toJson(),
        'calibShadowTint': calibShadowTint,
        'clutName': clutName,
        'clutStrength': clutStrength,
        'clutHighlightProtect': clutHighlightProtect,
        'filmPrintPreset': filmPrintPreset.wire,
        'filmPrintStrength': filmPrintStrength,
        'filmPrintLatitude': filmPrintLatitude,
        'filmPrintDIR': filmPrintDIR,
        'filmPrintPreFlash': filmPrintPreFlash,
        'filmPrintWarmth': filmPrintWarmth,
        'rotation': rotation,
        'flipped': flipped,
        'straighten': straighten,
        'cropX': cropX,
        'cropY': cropY,
        'cropW': cropW,
        'cropH': cropH,
        'retouchSpots': retouchSpots.map((e) => e.toJson()).toList(),
        'masks': masks.map((e) => e.toJson()).toList(),
      };

  String toJsonString() => jsonEncode(toJson());

  factory EditParams.fromJson(dynamic json) {
    if (json is! Map) return EditParams();
    final wbRaw = json['whiteBalanceGains'];
    final wb = wbRaw is List && wbRaw.length >= 3
        ? [_d(wbRaw[0], 1.0), _d(wbRaw[1], 1.0), _d(wbRaw[2], 1.0)]
        : [1.0, 1.0, 1.0];
    return EditParams(
      temperature: _d(json['temperature']),
      tint: _d(json['tint']),
      whiteBalanceGains: wb,
      exposure: _d(json['exposure']),
      contrast: _d(json['contrast']),
      contrastPivot: _d(json['contrastPivot']),
      highlightRolloff: _d(json['highlightRolloff']),
      highlights: _d(json['highlights']),
      shadows: _d(json['shadows']),
      whites: _d(json['whites']),
      blacks: _d(json['blacks']),
      clarity: _d(json['clarity']),
      texture: _d(json['texture']),
      dehaze: _d(json['dehaze']),
      hdrMode: _b(json['hdrMode']),
      hdrLimit: _d(json['hdrLimit'], 50.0),
      vibrance: _d(json['vibrance']),
      saturation: _d(json['saturation']),
      curve: ToneCurve.fromJson(json['curve']),
      lumaCurve: ToneCurve.fromJson(json['lumaCurve']),
      curveR: ToneCurve.fromJson(json['curveR']),
      curveG: ToneCurve.fromJson(json['curveG']),
      curveB: ToneCurve.fromJson(json['curveB']),
      refineSat: _d(json['refineSat']),
      hsl: HslMix.fromJson(json['hsl']),
      pointColors: (json['pointColors'] is List)
          ? (json['pointColors'] as List).map(PointColorSwatch.fromJson).toList()
          : [],
      gradeShadow: ColorGrade.fromJson(json['gradeShadow']),
      gradeMid: ColorGrade.fromJson(json['gradeMid']),
      gradeHigh: ColorGrade.fromJson(json['gradeHigh']),
      gradeBlend: _d(json['gradeBlend'], 50.0),
      gradeBalance: _d(json['gradeBalance']),
      mono: _b(json['mono']),
      monoRed: _d(json['monoRed'], 0.4),
      monoGreen: _d(json['monoGreen'], 0.4),
      monoBlue: _d(json['monoBlue'], 0.2),
      sharpen: _d(json['sharpen'], 0.35),
      sharpenRadius: _d(json['sharpenRadius'], 1.0),
      sharpenDetail: _d(json['sharpenDetail'], 0.5),
      sharpenMask: _d(json['sharpenMask']),
      denoise: _d(json['denoise']),
      denoiseColor: _d(json['denoiseColor']),
      aiDenoise: _d(json['aiDenoise']),
      aiDenoiseDetail: _d(json['aiDenoiseDetail'], 50.0),
      superResolution: _b(json['superResolution']),
      grain: _d(json['grain']),
      grainSize: _d(json['grainSize'], 0.6),
      grainRoughness: _d(json['grainRoughness'], 0.5),
      vignette: _d(json['vignette']),
      vignetteStart: _d(json['vignetteStart'], 0.6),
      halation: _d(json['halation']),
      halationThreshold: _d(json['halationThreshold'], 60.0),
      halationRadius: _d(json['halationRadius'], 0.33),
      bokehAmount: _d(json['bokehAmount']),
      bokehFocusDepth: _d(json['bokehFocusDepth'], 0.12),
      bokehFocusRange: _d(json['bokehFocusRange'], 0.20),
      bokehBlades: _i(json['bokehBlades']),
      bokehHighlightBoost: _d(json['bokehHighlightBoost'], 35.0),
      bokehCatEye: _d(json['bokehCatEye'], 20.0),
      bokehAutoDepth: _b(json['bokehAutoDepth'], true),
      rawEmbeddedLensCorrection: _b(json['rawEmbeddedLensCorrection'], true),
      lensCorrection: json['lensCorrection'] is Map
          ? LensCorrection.fromJson(json['lensCorrection'])
          : null,
      caAmount: _d(json['caAmount']),
      purpleFringe: _d(json['purpleFringe']),
      perspectiveAuto: _b(json['perspectiveAuto']),
      perspectiveV: _d(json['perspectiveV']),
      perspectiveH: _d(json['perspectiveH']),
      uprightGuides: (json['uprightGuides'] is List)
          ? (json['uprightGuides'] as List).map(UprightGuide.fromJson).toList()
          : [],
      uprightConstrainCrop: _b(json['uprightConstrainCrop'], true),
      rawDecoderMode: RawDecoderMode.fromWire(json['rawDecoderMode']),
      libRawHighlightMode: _i(json['libRawHighlightMode'], 5),
      cameraProfileName: _s(json['cameraProfileName']),
      cameraProfileAmount: _d(json['cameraProfileAmount'], 1.0),
      primRed: PrimaryAdj.fromJson(json['primRed']),
      primGreen: PrimaryAdj.fromJson(json['primGreen']),
      primBlue: PrimaryAdj.fromJson(json['primBlue']),
      calibShadowTint: _d(json['calibShadowTint']),
      clutName: _s(json['clutName']),
      clutStrength: _d(json['clutStrength'], 1.0),
      clutHighlightProtect: _b(json['clutHighlightProtect'], true),
      filmPrintPreset: FilmPrintPreset.fromWire(json['filmPrintPreset']),
      filmPrintStrength: _d(json['filmPrintStrength'], 1.0),
      filmPrintLatitude: _d(json['filmPrintLatitude']),
      filmPrintDIR: _d(json['filmPrintDIR']),
      filmPrintPreFlash: _d(json['filmPrintPreFlash']),
      filmPrintWarmth: _d(json['filmPrintWarmth']),
      rotation: _i(json['rotation']),
      flipped: _b(json['flipped']),
      straighten: _d(json['straighten']),
      cropX: _d(json['cropX']),
      cropY: _d(json['cropY']),
      cropW: _d(json['cropW'], 1.0),
      cropH: _d(json['cropH'], 1.0),
      retouchSpots: (json['retouchSpots'] is List)
          ? (json['retouchSpots'] as List).map(RetouchSpot.fromJson).toList()
          : [],
      masks: (json['masks'] is List)
          ? (json['masks'] as List).map(PhotoMask.fromJson).toList()
          : [],
    );
  }

  factory EditParams.fromJsonString(String raw) {
    try {
      return EditParams.fromJson(jsonDecode(raw));
    } catch (_) {
      return EditParams();
    }
  }

  EditParams clone() => EditParams.fromJson(jsonDecode(jsonEncode(toJson())));

  EditParams scaled(double amount) {
    if ((amount - 1.0).abs() < 1e-6) return clone();
    final s = clone();
    final def = EditParams();
    s.temperature = (temperature * amount).clamp(-100.0, 100.0);
    s.tint = (tint * amount).clamp(-100.0, 100.0);
    s.whiteBalanceGains = [
      (1.0 + (whiteBalanceGains[0] - 1.0) * amount).clamp(0.25, 4.0),
      (1.0 + (whiteBalanceGains[1] - 1.0) * amount).clamp(0.25, 4.0),
      (1.0 + (whiteBalanceGains[2] - 1.0) * amount).clamp(0.25, 4.0),
    ];
    s.exposure = (exposure * amount).clamp(-5.0, 5.0);
    s.contrast = (contrast * amount).clamp(-100.0, 100.0);
    s.contrastPivot = (contrastPivot * amount).clamp(-1.0, 1.0);
    s.highlightRolloff = (highlightRolloff * amount).clamp(0.0, 100.0);
    s.highlights = (highlights * amount).clamp(-100.0, 100.0);
    s.shadows = (shadows * amount).clamp(-100.0, 100.0);
    s.whites = (whites * amount).clamp(-100.0, 100.0);
    s.blacks = (blacks * amount).clamp(-100.0, 100.0);
    s.clarity = (clarity * amount).clamp(0.0, 100.0);
    s.texture = (texture * amount).clamp(-100.0, 100.0);
    s.dehaze = (dehaze * amount).clamp(-100.0, 100.0);
    s.hdrMode = amount > 0 && hdrMode;
    s.vibrance = (vibrance * amount).clamp(-100.0, 100.0);
    s.saturation = (saturation * amount).clamp(-100.0, 100.0);
    s.curve = curve.scaled(amount);
    s.lumaCurve = lumaCurve.scaled(amount);
    s.curveR = curveR.scaled(amount);
    s.curveG = curveG.scaled(amount);
    s.curveB = curveB.scaled(amount);
    s.refineSat = (refineSat * amount).clamp(0.0, 100.0);
    s.hsl = hsl.scaled(amount);
    s.gradeShadow = gradeShadow.scaled(amount);
    s.gradeMid = gradeMid.scaled(amount);
    s.gradeHigh = gradeHigh.scaled(amount);
    s.gradeBalance = (gradeBalance * amount).clamp(-100.0, 100.0);
    s.mono = amount >= 0.5 && mono;
    if (!s.mono) {
      s.monoRed = def.monoRed;
      s.monoGreen = def.monoGreen;
      s.monoBlue = def.monoBlue;
    }
    s.sharpen = (def.sharpen + (sharpen - def.sharpen) * amount).clamp(0.0, 2.0);
    s.denoise = (denoise * amount).clamp(0.0, 100.0);
    s.denoiseColor = (denoiseColor * amount).clamp(0.0, 100.0);
    s.aiDenoise = (aiDenoise * amount).clamp(0.0, 100.0);
    s.grain = (grain * amount).clamp(0.0, 100.0);
    s.vignette = (vignette * amount).clamp(-100.0, 100.0);
    s.halation = (halation * amount).clamp(0.0, 100.0);
    s.primRed = primRed.scaled(amount);
    s.primGreen = primGreen.scaled(amount);
    s.primBlue = primBlue.scaled(amount);
    s.calibShadowTint = (calibShadowTint * amount).clamp(-100.0, 100.0);
    if (s.clutName.isNotEmpty) {
      s.clutStrength = (clutStrength * amount).clamp(0.0, 1.0);
      if (s.clutStrength <= 0.0001) s.clutName = '';
    }
    s.filmPrintStrength = (filmPrintStrength * amount).clamp(0.0, 1.0);
    if (s.filmPrintStrength <= 0.0001) s.filmPrintPreset = FilmPrintPreset.none;
    s.filmPrintLatitude = (filmPrintLatitude * amount).clamp(-100.0, 100.0);
    s.filmPrintDIR = (filmPrintDIR * amount).clamp(-100.0, 100.0);
    s.filmPrintPreFlash = (filmPrintPreFlash * amount).clamp(-100.0, 100.0);
    s.filmPrintWarmth = (filmPrintWarmth * amount).clamp(-100.0, 100.0);
    return s;
  }

  bool jsonEquals(EditParams other) => toJsonString() == other.toJsonString();
}
