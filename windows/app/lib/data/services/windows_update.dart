import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

const windowsBuildVersion = String.fromEnvironment('PHOS_WINDOWS_VERSION');

class WindowsUpdate {
  final String version;
  final Uri url;
  final String sha256Hex;
  final int bytes;
  const WindowsUpdate({
    required this.version,
    required this.url,
    required this.sha256Hex,
    required this.bytes,
  });
}

class WindowsUpdateService {
  static final _releases = Uri.https(
    'api.github.com',
    '/repos/Zenodeng/Phos/releases',
    {'per_page': '100'},
  );
  static final _tag = RegExp(r'^windows-(\d+)\.(\d+)\.(\d+)$');
  static final _sha = RegExp(r'^sha256:([a-f0-9]{64})$');
  static const _maxBytes = 1024 * 1024 * 1024;
  final HttpClient _client;

  WindowsUpdateService()
    : _client = HttpClient()..connectionTimeout = const Duration(seconds: 15);

  static Directory? get installDirectory {
    if (!Platform.isWindows || windowsBuildVersion.isEmpty) return null;
    final executable = p.dirname(Platform.resolvedExecutable);
    if (p.basename(executable).toLowerCase() != 'bin') return null;
    final root = p.dirname(executable);
    return File(p.join(root, 'Phos.exe')).existsSync() &&
            File(p.join(root, 'apply_update.ps1')).existsSync()
        ? Directory(root)
        : null;
  }

  static WindowsUpdate? selectRelease(Object? json, String installed) {
    final current = _tag.firstMatch('windows-$installed');
    if (json is! List || current == null)
      throw const FormatException('Invalid Windows release response');
    WindowsUpdate? selected;
    RegExpMatch highest = current;
    for (final release in json.whereType<Map>()) {
      if (release['draft'] != false || release['assets'] is! List) continue;
      final tag = release['tag_name'];
      if (tag is! String) continue;
      final candidate = _tag.firstMatch(tag);
      if (candidate == null || _compare(candidate, highest) <= 0) continue;
      final version = tag.substring('windows-'.length);
      final name = 'Phos-$version-Windows-x64.zip';
      final url = Uri.https(
        'github.com',
        '/Zenodeng/Phos/releases/download/$tag/$name',
      );
      for (final asset in (release['assets'] as List).whereType<Map>()) {
        final size = asset['size'];
        final hash = _sha.firstMatch(
          asset['digest']?.toString().toLowerCase() ?? '',
        );
        if (asset['name'] != name ||
            asset['state'] != 'uploaded' ||
            asset['browser_download_url'] != url.toString() ||
            hash == null ||
            size is! int ||
            size <= 0 ||
            size > _maxBytes) {
          continue;
        }
        highest = candidate;
        selected = WindowsUpdate(
          version: version,
          url: url,
          sha256Hex: hash[1]!,
          bytes: size,
        );
        break;
      }
    }
    return selected;
  }

  static int _compare(RegExpMatch a, RegExpMatch b) {
    for (var i = 1; i <= 3; i++) {
      final result = int.parse(a[i]!).compareTo(int.parse(b[i]!));
      if (result != 0) return result;
    }
    return 0;
  }

  static final _mirrors = [
    Uri.https('zenodeng.com', '/windows-update.json'),
    Uri.https('zenodeng.github.io', '/Phos/windows-update.json'),
  ];

  static Future<WindowsUpdate?> checkSources(
    String installed,
    Future<Object?> Function(Uri) read,
  ) async {
    for (final uri in [_releases, ..._mirrors]) {
      try {
        final releases = await read(uri);
        // An empty or malformed response cannot establish that we are current.
        if (selectRelease(releases, '0.0.0') == null) {
          throw const FormatException('No verified Windows release');
        }
        return selectRelease(releases, installed);
      } on Exception {
        if (uri == _mirrors.last) rethrow;
      }
    }
    throw const FormatException('No Windows update source available');
  }

  Future<WindowsUpdate?> check() =>
      checkSources(windowsBuildVersion, (uri) async {
        final response = await _get(uri, api: true);
        final text = await response
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 30));
        return jsonDecode(text);
      });

  Future<File> download(
    WindowsUpdate release,
    void Function(double) progress,
  ) async {
    final stage = await Directory.systemTemp.createTemp('phos-update-');
    final target = File(p.join(stage.path, p.basename(release.url.path)));
    try {
      final response = await _get(release.url);
      if (response.contentLength >= 0 &&
          response.contentLength != release.bytes) {
        throw const FormatException('Unexpected release asset size');
      }
      var count = 0;
      final output = await target.open(mode: FileMode.writeOnly);
      try {
        await for (final chunk in response.timeout(
          const Duration(seconds: 45),
        )) {
          count += chunk.length;
          if (count > release.bytes)
            throw const FormatException('Update exceeds expected size');
          await output.writeFrom(chunk);
          progress(count / release.bytes);
        }
      } finally {
        await output.close();
      }
      final digest = await sha256.bind(target.openRead()).first;
      if (count != release.bytes || digest.toString() != release.sha256Hex) {
        throw const FormatException('Update SHA-256 verification failed');
      }
      return target;
    } catch (_) {
      await stage.delete(recursive: true);
      rethrow;
    }
  }

  Future<HttpClientResponse> _get(Uri uri, {bool api = false}) async {
    for (var n = 0; n < 5; n++) {
      const releaseHosts = {
        'github.com',
        'release-assets.githubusercontent.com',
        'objects.githubusercontent.com',
      };
      if (uri.scheme != 'https' ||
          uri.userInfo.isNotEmpty ||
          uri.port != 443 ||
          !(api
              ? uri == _releases || _mirrors.contains(uri)
              : releaseHosts.contains(uri.host))) {
        throw const FormatException('Unexpected update host');
      }
      final request = await _client
          .getUrl(uri)
          .timeout(const Duration(seconds: 20));
      request.followRedirects = false;
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'Phos-Windows/$windowsBuildVersion',
      );
      if (uri == _releases)
        request.headers.set(
          HttpHeaders.acceptHeader,
          'application/vnd.github+json',
        );
      final response = await request.close().timeout(
        const Duration(seconds: 25),
      );
      if (response.statusCode == HttpStatus.ok) return response;
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (!api &&
          const {301, 302, 303, 307, 308}.contains(response.statusCode) &&
          location != null) {
        uri = uri.resolve(location);
        await response.drain<void>().timeout(const Duration(seconds: 15));
        continue;
      }
      await response.drain<void>().timeout(const Duration(seconds: 15));
      throw HttpException(
        'GitHub returned HTTP ${response.statusCode}',
        uri: uri,
      );
    }
    throw const FormatException('Too many update redirects');
  }

  static Future<void> launchInstaller(
    File archive,
    WindowsUpdate release,
  ) async {
    final root = installDirectory;
    if (root == null)
      throw const FileSystemException(
        'The portable installation could not be located',
      );
    final script = await File(p.join(root.path, 'apply_update.ps1'))
        .copy(p.join(archive.parent.path, 'apply_update.ps1'));
    final system = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    await Process.start(
      p.join(system, 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe'),
      [
        '-NoProfile',
        '-NonInteractive',
        '-WindowStyle',
        'Hidden',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        script.path,
        '-InstallRoot',
        root.path,
        '-ArchivePath',
        archive.path,
        '-ExpectedSha',
        release.sha256Hex,
        '-Version',
        release.version,
        '-ParentPid',
        '$pid',
      ],
      mode: ProcessStartMode.detached,
    );
  }

  void close() => _client.close(force: true);
}
