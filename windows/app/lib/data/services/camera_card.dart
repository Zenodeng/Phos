import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../../domain/models/sidecar_models.dart';
import 'camera_card_metadata.dart';
import 'sidecar_store.dart';

enum CardFolderLayout { flat, date, rating, dateAndRating }

class CameraCardPhoto {
  final String path;
  final DateTime captured;
  final int rating;
  final bool protected;
  const CameraCardPhoto(this.path, this.captured, this.rating, this.protected);

  String get day => captured.toIso8601String().split('T').first;
  PhotoItem toPhotoItem() => PhotoItem(
    filePath: path,
    rating: rating.clamp(0, 5),
    rejected: rating < 0,
    picked: protected,
  );
}

class CameraCardScan {
  final String source;
  final List<CameraCardPhoto> photos;
  const CameraCardScan(this.source, this.photos);
}

class CameraCardImportResult {
  final List<String> paths;
  final List<String> errors;
  const CameraCardImportResult(this.paths, this.errors);
}

class CameraCardService {
  static final _kernel = DynamicLibrary.open('kernel32.dll');
  static final _getDrives = _kernel
      .lookupFunction<Uint32 Function(), int Function()>('GetLogicalDrives');
  static final _driveType = _kernel
      .lookupFunction<
        Uint32 Function(Pointer<Utf16>),
        int Function(Pointer<Utf16>)
      >('GetDriveTypeW');
  static final _attributes = _kernel
      .lookupFunction<
        Uint32 Function(Pointer<Utf16>),
        int Function(Pointer<Utf16>)
      >('GetFileAttributesW');

  static Future<List<String>> detect() => Isolate.run(() {
    if (!Platform.isWindows) return <String>[];
    final mask = _getDrives();
    final volumes = <String>[];
    for (var drive = 0; drive < 26; drive++) {
      if ((mask & (1 << drive)) == 0) continue;
      final root = '${String.fromCharCode(65 + drive)}:\\';
      final type = using(
        (arena) => _driveType(root.toNativeUtf16(allocator: arena)),
      );
      // Some USB readers report as fixed disks. DCIM is required for both types.
      if ((type == 2 || type == 3) &&
          Directory(p.join(root, 'DCIM')).existsSync()) {
        volumes.add(root);
      }
    }
    return volumes;
  });

  static Future<CameraCardScan> scan(String path, Set<String> extensions) =>
      Isolate.run(() => _scan(path, extensions));

  static CameraCardScan _scan(String path, Set<String> extensions) {
    final requested = Directory(path).resolveSymbolicLinksSync();
    final entry = Directory(p.join(requested, 'DCIM'));
    final directory = entry.existsSync() ? entry : Directory(requested);
    final base = directory.resolveSymbolicLinksSync();
    if (!containsPath(requested, base))
      throw FileSystemException('DCIM is outside the selected source.', path);
    final source =
        Platform.isWindows &&
            p.basename(requested).toUpperCase() == 'DCIM' &&
            p.dirname(requested) == p.rootPrefix(requested)
        ? p.dirname(requested)
        : requested;
    final photos = <CameraCardPhoto>[];
    final explicitRatings = <String, int>{};
    final protectedPairs = <String>{};
    for (final entity in directory.listSync(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File ||
          !extensions.contains(p.extension(entity.path).toLowerCase()))
        continue;
      final resolved = entity.resolveSymbolicLinksSync();
      if (!containsPath(base, resolved)) continue;
      final stat = entity.statSync();
      if (stat.type != FileSystemEntityType.file) continue;
      ({int? rating, DateTime? captured}) meta = (rating: null, captured: null);
      try {
        meta = readCameraCardMetadata(entity);
      } on FileSystemException {
        // An unreadable metadata block should not hide the rest of the card.
      }
      final attributes = Platform.isWindows
          ? using(
              (arena) =>
                  _attributes(entity.path.toNativeUtf16(allocator: arena)),
            )
          : (stat.mode & 0x80) == 0
          ? 1
          : 0;
      final locked = attributes != 0xffffffff && (attributes & 1) != 0;
      final group = _pairKey(resolved);
      if (meta.rating case final int rating) {
        final previous = explicitRatings[group];
        if (previous == null || rating > previous)
          explicitRatings[group] = rating;
      }
      if (locked) protectedPairs.add(group);
      photos.add(
        CameraCardPhoto(
          resolved,
          meta.captured ?? stat.modified,
          meta.rating ?? 0,
          locked,
        ),
      );
    }
    return CameraCardScan(
      source,
      photos.map((photo) {
        final key = _pairKey(photo.path);
        return CameraCardPhoto(
          photo.path,
          photo.captured,
          explicitRatings[key] ?? photo.rating,
          protectedPairs.contains(key),
        );
      }).toList()..sort((a, b) {
        final date = b.captured.compareTo(a.captured);
        return date == 0 ? a.path.compareTo(b.path) : date;
      }),
    );
  }

  static String _pairKey(String path) => p.withoutExtension(path).toLowerCase();

  static bool containsPath(String root, String path) {
    final parent = p.normalize(p.absolute(root));
    final child = p.normalize(p.absolute(path));
    return p.equals(parent, child) || p.isWithin(parent, child);
  }

  static bool isOnCard(String source, String destination) {
    if (containsPath(source, destination)) return true;
    // Check existing parents too. Junctions and links can point back at the card.
    var parent = p.absolute(destination);
    while (!Directory(parent).existsSync() && p.dirname(parent) != parent) {
      parent = p.dirname(parent);
    }
    try {
      return containsPath(source, Directory(parent).resolveSymbolicLinksSync());
    } on FileSystemException {
      return false;
    }
  }

  static Future<CameraCardImportResult> import(
    CameraCardScan scan,
    List<CameraCardPhoto> selected,
    String target,
    CardFolderLayout layout,
  ) => Isolate.run(() => _copy(scan, selected, target, layout));

  static CameraCardImportResult _copy(
    CameraCardScan scan,
    List<CameraCardPhoto> selected,
    String target,
    CardFolderLayout layout,
  ) {
    final destination = Directory(target).resolveSymbolicLinksSync();
    if (containsPath(scan.source, destination)) {
      throw FileSystemException(
        'Choose a destination outside the camera card.',
        target,
      );
    }
    final paths = <String>[];
    final failures = <String>[];
    for (final photo in selected) {
      File? reserved;
      try {
        final source = File(photo.path);
        final original = source.resolveSymbolicLinksSync();
        if (!containsPath(scan.source, original))
          throw FileSystemException('Photo is outside the card.', original);
        final ratingFolder = photo.rating > 0
            ? '${photo.rating}-stars'
            : 'Unrated';
        final folder = switch (layout) {
          CardFolderLayout.flat => destination,
          CardFolderLayout.date => p.join(destination, photo.day),
          CardFolderLayout.rating => p.join(destination, ratingFolder),
          CardFolderLayout.dateAndRating => p.join(
            destination,
            photo.day,
            ratingFolder,
          ),
        };
        if (isOnCard(scan.source, folder))
          throw FileSystemException('Destination points to the card.', folder);
        Directory(folder).createSync(recursive: true);
        final actualFolder = Directory(folder).resolveSymbolicLinksSync();
        if (!containsPath(destination, actualFolder) ||
            containsPath(scan.source, actualFolder)) {
          throw FileSystemException(
            'Destination folder points outside the import root.',
            folder,
          );
        }
        final base = p.basenameWithoutExtension(original);
        final ext = p.extension(original);
        for (var suffix = 1; reserved == null; suffix++) {
          final name = suffix == 1 ? '$base$ext' : '$base ($suffix)$ext';
          final candidate = File(p.join(actualFolder, name));
          if (FileSystemEntity.typeSync(candidate.path, followLinks: false) !=
                  FileSystemEntityType.notFound ||
              File(SidecarStore.primaryPath(candidate.path)).existsSync() ||
              File(SidecarStore.legacyPath(candidate.path)).existsSync()) {
            continue;
          }
          try {
            candidate.createSync(exclusive: true);
            reserved = candidate;
          } on PathExistsException {
            continue;
          }
        }
        // Stream the bytes into a new file so a camera's read-only attribute stays on the original.
        final sourceBytes = source.lengthSync();
        final input = source.openSync();
        try {
          final output = reserved.openSync(mode: FileMode.writeOnly);
          try {
            for (
              var bytes = input.readSync(1024 * 1024);
              bytes.isNotEmpty;
              bytes = input.readSync(1024 * 1024)
            ) {
              output.writeFromSync(bytes);
            }
            output.flushSync();
          } finally {
            output.closeSync();
          }
        } finally {
          input.closeSync();
        }
        if (reserved.lengthSync() != sourceBytes)
          throw FileSystemException(
            'Photo size changed during copy.',
            original,
          );
        final imported = reserved.path;
        paths.add(imported);
        reserved = null;
        if ((photo.rating != 0 || photo.protected) &&
            !SidecarStore.save(
              imported,
              Sidecar(
                rating: photo.rating.clamp(0, 5),
                picked: photo.protected,
                rejected: photo.rating < 0,
              ),
            )) {
          failures.add(
            '${p.basename(imported)} · rating/flag sidecar could not be saved',
          );
        }
      } on FileSystemException catch (error) {
        try {
          reserved?.deleteSync();
        } on FileSystemException {
          /* Retain the original error. */
        }
        failures.add('${p.basename(photo.path)} · ${error.message}');
      }
    }
    return CameraCardImportResult(paths, failures);
  }
}
