import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';
import '../../domain/models/edit_params.dart';
import '../../domain/models/sidecar_models.dart';

class SidecarLoadResult {
  final Sidecar sidecar;
  final bool exists;
  final bool readFailed;
  const SidecarLoadResult(this.sidecar, {this.exists = false, this.readFailed = false});
}

class SidecarStore {
  static String primaryPath(String photoPath) => '$photoPath.rawforge.json';
  static String legacyPath(String photoPath) =>
      '${p.withoutExtension(photoPath)}.rawforge.json';
  static String xmpPath(String photoPath) => '${p.withoutExtension(photoPath)}.xmp';

  static SidecarLoadResult load(String photoPath) {
    for (final path in [primaryPath(photoPath), legacyPath(photoPath)]) {
      final file = File(path);
      if (!file.existsSync()) continue;
      try {
        final raw = file.readAsStringSync();
        final decoded = jsonDecode(raw);
        return SidecarLoadResult(Sidecar.fromJson(decoded), exists: true);
      } catch (_) {
        return SidecarLoadResult(Sidecar(), exists: true, readFailed: true);
      }
    }
    return SidecarLoadResult(Sidecar());
  }

  static bool save(String photoPath, Sidecar sidecar) {
    final target = primaryPath(photoPath);
    final tmp = '$target.tmp.${DateTime.now().microsecondsSinceEpoch}';
    try {
      final dir = Directory(p.dirname(target));
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final encoded = const JsonEncoder.withIndent('  ').convert(sidecar.toJson());
      File(tmp).writeAsStringSync(encoded);
      File(tmp).renameSync(target);
      return true;
    } catch (_) {
      try {
        final f = File(tmp);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
      return false;
    }
  }

  static bool exportXmp(String photoPath, PhotoItem item, {
    String? destination,
    EditParams? currentEdits,
  }) {
    final pth = destination ?? xmpPath(photoPath);
    if (p.extension(pth).toLowerCase() != '.xmp' ||
        p.equals(p.absolute(pth), p.absolute(photoPath))) {
      return false;
    }
    final ep = currentEdits ?? item.params;
    final builder = XmlBuilder();
    builder.element('x:xmpmeta', attributes: {'xmlns:x': 'adobe:ns:meta/'}, nest: () {
      builder.element('rdf:RDF',
          attributes: {'xmlns:rdf': 'http://www.w3.org/1999/02/22-rdf-syntax-ns#'},
          nest: () {
        builder.element('rdf:Description', attributes: {
          'xmlns:xmp': 'http://ns.adobe.com/xap/1.0/',
          'xmlns:crs': 'http://ns.adobe.com/camera-raw-settings/1.0/',
          'xmlns:dc': 'http://purl.org/dc/elements/1.1/',
          'rdf:about': '',
          'crs:HasSettings': 'True',
          'xmp:Rating': '${item.rejected ? -1 : item.rating}',
          if (item.colorLabel != ColorLabel.none) 'xmp:Label': item.colorLabel.xmpName,
          'crs:IncrementalTemperature': ep.temperature.toStringAsFixed(2),
          'crs:IncrementalTint': ep.tint.toStringAsFixed(2),
          'crs:Exposure2012': ep.exposure.toStringAsFixed(3),
          'crs:Contrast2012': ep.contrast.toStringAsFixed(1),
          'crs:Highlights2012': ep.highlights.toStringAsFixed(1),
          'crs:Shadows2012': ep.shadows.toStringAsFixed(1),
          'crs:Whites2012': ep.whites.toStringAsFixed(1),
          'crs:Blacks2012': ep.blacks.toStringAsFixed(1),
          'crs:Texture': ep.texture.toStringAsFixed(1),
          'crs:Clarity2012': ep.clarity.toStringAsFixed(1),
          'crs:Dehaze': ep.dehaze.toStringAsFixed(1),
          'crs:Vibrance': ep.vibrance.toStringAsFixed(1),
          'crs:Saturation': ep.saturation.toStringAsFixed(1),
          'crs:ConvertToGrayscale': ep.mono ? 'True' : 'False',
          'crs:Sharpness': (ep.sharpen * 75).round().toString(),
          'crs:LuminanceSmoothing': ep.denoise.round().toString(),
          'crs:ColorNoiseReduction': ep.denoiseColor.round().toString(),
          'crs:GrainAmount': ep.grain.round().toString(),
          'crs:PostCropVignetteAmount': ep.vignette.round().toString(),
          if (ep.cameraProfileName.isNotEmpty) 'crs:CameraProfile': ep.cameraProfileName,
        }, nest: () {
          if (item.keywords.isNotEmpty) {
            builder.element('dc:subject', nest: () {
              builder.element('rdf:Bag', nest: () {
                for (final kw in item.keywords) {
                  builder.element('rdf:li', nest: kw);
                }
              });
            });
          }
        });
      });
    });
    Directory? stage;
    try {
      if (FileSystemEntity.typeSync(pth, followLinks: false) == FileSystemEntityType.link) {
        return false;
      }
      stage = Directory(p.dirname(p.absolute(pth))).createTempSync('.phos-xmp-');
      final pending = File(p.join(stage.path, 'sidecar.xmp'));
      pending.writeAsStringSync(builder.buildDocument().toXmlString(pretty: true), flush: true);
      pending.renameSync(pth);
      return true;
    } on FileSystemException {
      return false;
    } finally {
      try { stage?.deleteSync(recursive: true); } on FileSystemException { /* Export outcome is independent of cleanup. */ }
    }
  }

  static Preset? parseXmpPreset(String filePath) {
    final file = File(filePath);
    if (!file.existsSync()) return null;
    try {
      final doc = XmlDocument.parse(file.readAsStringSync());
      final desc = doc.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'Description')
          .firstOrNull;
      if (desc == null) return null;

      String? attr(String local) {
        for (final a in desc.attributes) {
          if (a.name.local == local) return a.value;
        }
        for (final c in desc.childElements) {
          if (c.name.local == local) return c.innerText.trim();
        }
        return null;
      }

      double? numAttr(String local) => double.tryParse(attr(local) ?? '');

      final ep = EditParams();
      final incT = numAttr('IncrementalTemperature');
      if (incT != null) ep.temperature = incT.clamp(-100.0, 100.0);
      final tint = numAttr('IncrementalTint') ?? numAttr('Tint');
      if (tint != null) ep.tint = tint.clamp(-100.0, 100.0);
      final exp = numAttr('Exposure2012') ?? numAttr('Exposure');
      if (exp != null) ep.exposure = exp.clamp(-5.0, 5.0);
      final con = numAttr('Contrast2012') ?? numAttr('Contrast');
      if (con != null) ep.contrast = con.clamp(-100.0, 100.0);
      final hi = numAttr('Highlights2012');
      if (hi != null) ep.highlights = hi.clamp(-100.0, 100.0);
      final sh = numAttr('Shadows2012');
      if (sh != null) ep.shadows = sh.clamp(-100.0, 100.0);
      final wh = numAttr('Whites2012');
      if (wh != null) ep.whites = wh.clamp(-100.0, 100.0);
      final bl = numAttr('Blacks2012');
      if (bl != null) ep.blacks = bl.clamp(-100.0, 100.0);
      final tex = numAttr('Texture');
      if (tex != null) ep.texture = tex.clamp(-100.0, 100.0);
      final cla = numAttr('Clarity2012');
      if (cla != null) ep.clarity = cla.clamp(0.0, 100.0);
      final deh = numAttr('Dehaze');
      if (deh != null) ep.dehaze = deh.clamp(-100.0, 100.0);
      final vib = numAttr('Vibrance');
      if (vib != null) ep.vibrance = vib.clamp(-100.0, 100.0);
      final sat = numAttr('Saturation');
      if (sat != null) ep.saturation = sat.clamp(-100.0, 100.0);
      final gr = numAttr('GrainAmount');
      if (gr != null) ep.grain = gr.clamp(0.0, 100.0);
      final vig = numAttr('PostCropVignetteAmount');
      if (vig != null) ep.vignette = vig.clamp(-100.0, 100.0);
      if ((attr('ConvertToGrayscale') ?? '').toLowerCase() == 'true') {
        ep.mono = true;
      }

      final name = attr('Name')?.trim().isNotEmpty == true
          ? attr('Name')!.trim()
          : p.basenameWithoutExtension(filePath);
      return Preset(name: name, params: ep);
    } catch (_) {
      return null;
    }
  }
}
