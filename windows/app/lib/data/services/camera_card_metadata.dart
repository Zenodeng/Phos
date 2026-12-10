import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Reads camera-written ratings and capture dates without decoding the image.
({int? rating, DateTime? captured}) readCameraCardMetadata(File file) {
  const maxMetadataBytes = 2 * 1024 * 1024;
  final reader = file.openSync();
  try {
    final data = reader.readSync(maxMetadataBytes);
    if (data.length < 8) return (rating: null, captured: null);
    final result = _CameraMetadata();
    if (data[0] == 0xff && data[1] == 0xd8) {
      var cursor = 2;
      while (cursor + 4 <= data.length && data[cursor] == 0xff) {
        while (cursor < data.length && data[cursor] == 0xff) {
          cursor++;
        }
        if (cursor + 3 > data.length) break;
        final marker = data[cursor];
        if (marker == 0xda || marker == 0xd9) break;
        final length = data[cursor + 1] * 256 + data[cursor + 2];
        final start = cursor + 3;
        final end = cursor + 1 + length;
        if (length < 2 || end > data.length) break;
        if (marker == 0xe1 && end - start >= 6) {
          final payload = Uint8List.sublistView(data, start, end);
          if (latin1.decode(payload.take(6).toList()) == 'Exif\u0000\u0000') {
            result.readTiff(Uint8List.sublistView(payload, 6));
          } else {
            result.readXmp(payload);
          }
        }
        cursor = end;
      }
    } else {
      result.readTiff(data);
      if (result.explicitRating == null && result.percentRating == null) {
        result.readXmp(data);
      }
    }
    return (
      rating: result.xmpRating ?? result.explicitRating ?? result.percentRating,
      captured: result.originalDate ?? result.imageDate,
    );
  } finally {
    reader.closeSync();
  }
}

class _CameraMetadata {
  int? xmpRating;
  int? explicitRating;
  int? percentRating;
  DateTime? originalDate;
  DateTime? imageDate;

  void readXmp(Uint8List bytes) {
    final text = utf8.decode(bytes, allowMalformed: true);
    final match = RegExp(
      r'''(?:xmp:Rating\s*=\s*["']|<xmp:Rating>\s*)(-?[0-5])(?=["'\s<])''',
      caseSensitive: false,
    ).firstMatch(text);
    xmpRating ??= int.tryParse(match?.group(1) ?? '');
  }

  void readTiff(Uint8List bytes) {
    if (bytes.length < 8) return;
    final Endian endian;
    if (bytes[0] == 0x49 && bytes[1] == 0x49) {
      endian = Endian.little;
    } else if (bytes[0] == 0x4d && bytes[1] == 0x4d) {
      endian = Endian.big;
    } else {
      return;
    }
    final view = ByteData.sublistView(bytes);
    int word(int offset) => view.getUint16(offset, endian);
    int long(int offset) => view.getUint32(offset, endian);
    if (word(2) != 42) return;
    final pending = <int>[long(4)];
    final seen = <int>{};
    while (pending.isNotEmpty && seen.length < 8) {
      final offset = pending.removeLast();
      if (offset < 8 || offset + 2 > bytes.length || !seen.add(offset))
        continue;
      final count = word(offset);
      final end = offset + 2 + count * 12;
      if (count > 512 || end + 4 > bytes.length) continue;
      pending.add(long(end));
      for (var entry = offset + 2; entry < end; entry += 12) {
        final tag = word(entry);
        final type = word(entry + 2);
        final items = long(entry + 4);
        final value = entry + 8;
        if (items == 1 && (type == 3 || type == 4 || type == 8 || type == 9)) {
          final int number = switch (type) {
            3 => word(value),
            4 => long(value),
            8 => view.getInt16(value, endian),
            _ => view.getInt32(value, endian),
          };
          if (tag == 0x8769) pending.add(number);
          if (tag == 0x4746 &&
              (number >= -1 && number <= 5 ||
                  number == 0xffff ||
                  number == 0xffffffff))
            explicitRating ??= number > 5 ? -1 : number;
          if (tag == 0x4749 && number >= 0 && number <= 100) {
            percentRating ??= number == 0
                ? 0
                : number < 13
                ? 1
                : number < 38
                ? 2
                : number < 63
                ? 3
                : number < 88
                ? 4
                : 5;
          }
        }
        if (items == 0 ||
            items > 262144 ||
            !(type == 1 || type == 2 || type == 7))
          continue;
        final start = items <= 4 ? value : long(value);
        if (start + items > bytes.length) continue;
        if (tag == 700)
          readXmp(Uint8List.sublistView(bytes, start, start + items));
        if ((tag == 0x132 || tag == 0x9003) && type == 2 && items >= 19) {
          final raw = ascii.decode(
            bytes.sublist(start, start + 19),
            allowInvalid: true,
          );
          final normalized = raw.replaceFirst(
            RegExp(r'^(\d{4}):(\d{2}):'),
            '${raw.substring(0, 4)}-${raw.substring(5, 7)}-',
          );
          final when = DateTime.tryParse(normalized);
          if (tag == 0x9003) {
            originalDate ??= when;
          } else {
            imageDate ??= when;
          }
        }
      }
    }
  }
}
