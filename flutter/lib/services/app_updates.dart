import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

class AppUpdate {
  const AppUpdate({
    required this.version,
    required this.build,
    required this.platform,
    required this.page,
    required this.download,
    required this.fileName,
    required this.bytes,
    required this.sha256,
  });
  final String version, platform, fileName, sha256;
  final int build, bytes;
  final Uri page, download;
  String get key => '$platform:$version+$build';
}

/// No app/session credentials are sent to GitHub. Only immutable release assets
/// from our repository are accepted, with an exact platform/version manifest.
class AppUpdates {
  AppUpdates({http.Client? client, String? platform})
    : _client = client ?? http.Client(),
      _ownsClient = client == null,
      platform = platform ?? currentPlatform;

  static const currentVersion = '1.4.2';
  static const currentBuild = 24;
  static const releases = 'https://github.com/Miruale2/OleniyMusic/releases';
  static const certificateSha256 =
      '64e6dd07529381caa08d5ac29034a012f635a1e52b0287964bd064c828fdda33';
  static const endpoint =
      'https://api.github.com/repos/Miruale2/OleniyMusic/releases/latest';
  static String get currentPlatform => Platform.isAndroid
      ? 'android'
      : Platform.isWindows
      ? 'windows-x64'
      : Platform.isLinux
      ? 'linux-x64'
      : Platform.isMacOS
      ? 'macos'
      : Platform.isIOS
      ? 'ios'
      : 'unsupported';

  final http.Client _client;
  final bool _ownsClient;
  final String platform;
  bool _closed = false;
  Future<AppUpdate?>? _checking;

  Future<Map<String, dynamic>> _json(Uri uri) async {
    final request = http.Request('GET', uri)
      ..headers['Accept'] = 'application/vnd.github+json';
    final response = await _client
        .send(request)
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      final subscription = response.stream.listen((_) {});
      await subscription.cancel();
      throw StateError('Сервис обновлений недоступен (${response.statusCode})');
    }
    final chunks = <int>[];
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 15),
    )) {
      if (chunks.length + chunk.length > 1024 * 1024) {
        throw const FormatException('Слишком большой manifest обновления');
      }
      chunks.addAll(chunk);
    }
    return Map<String, dynamic>.from(jsonDecode(utf8.decode(chunks)) as Map);
  }

  Future<AppUpdate?> check() =>
      _checking ??= _check().whenComplete(() => _checking = null);

  Future<AppUpdate?> _check() async {
    if (_closed || platform == 'unsupported') return null;
    final release = await _json(Uri.parse(endpoint));
    if (release['draft'] == true || release['prerelease'] == true) return null;
    final tag = release['tag_name'];
    if (tag is! String || !RegExp(r'^android-v\d+\.\d+\.\d+$').hasMatch(tag))
      return null;
    final version = tag.substring(9);
    if (!_newer(version)) return null;
    final page = Uri.tryParse('${release['html_url']}');
    if (page == null || page.toString() != '$releases/tag/$tag') {
      throw const FormatException('Недоверенный адрес релиза');
    }
    final assets = (release['assets'] as List? ?? []).whereType<Map>().toList();
    final prefix = 'Oleniy-Music-$version';
    final manifestName = platform == 'android'
        ? '$prefix.json'
        : '$prefix-$platform.json';
    final manifests = assets.where((a) => a['name'] == manifestName).toList();
    // Platform jobs can finish after Android: retry next time, never substitute
    // another platform, debug APK or simulator package.
    if (manifests.isEmpty) return null;
    if (manifests.length != 1)
      throw const FormatException('Неоднозначный manifest');
    final manifest = await _json(
      _assetUrl(manifests.single, tag, manifestName),
    );
    final build = manifest['build_number'];
    if (manifest['version'] != version ||
        build is! int ||
        build <= currentBuild ||
        build > 2100000000 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch('${manifest['source_commit']}')) {
      throw const FormatException('Версия manifest не совпадает с релизом');
    }
    late String fileName, checksum;
    late int bytes;
    if (platform == 'android') {
      if (manifest['application_id'] != 'dev.oleniy.music' ||
          manifest['certificate_sha256'] != certificateSha256 ||
          manifest['tag'] != tag) {
        throw const FormatException(
          'Подпись или пакет обновления не совпадает',
        );
      }
      fileName = '$prefix.apk';
      if (manifest['apk'] != fileName)
        throw const FormatException('Неверный APK');
      checksum = '${manifest['sha256']}';
      bytes = manifest['bytes'] as int;
    } else {
      if (manifest['platform'] != platform)
        throw const FormatException('Неверная платформа');
      final suffix = switch (platform) {
        'windows-x64' => '-windows-x64-Setup.exe',
        'linux-x64' => '-linux-x64.tar.gz',
        'macos' => '-macos.dmg',
        'ios' => '-ios-unsigned.ipa',
        _ => throw const FormatException('Платформа не поддерживается'),
      };
      fileName = '$prefix$suffix';
      final rows = (manifest['assets'] as List)
          .whereType<Map>()
          .where((a) => a['name'] == fileName)
          .toList();
      if (rows.length != 1)
        throw const FormatException('Пакет платформы не найден');
      checksum = '${rows.single['sha256']}';
      bytes = rows.single['bytes'] as int;
    }
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(checksum) ||
        bytes < 1024 ||
        bytes > 512 * 1024 * 1024) {
      throw const FormatException('Неверный размер или checksum обновления');
    }
    final rows = assets.where((a) => a['name'] == fileName).toList();
    if (rows.length != 1 ||
        rows.single['size'] != bytes ||
        rows.single['digest'] != 'sha256:$checksum') {
      throw const FormatException('Контрольная сумма asset не совпадает');
    }
    return AppUpdate(
      version: version,
      build: build,
      platform: platform,
      page: page,
      download: _assetUrl(rows.single, tag, fileName),
      fileName: fileName,
      bytes: bytes,
      sha256: checksum,
    );
  }

  static bool _newer(String version) {
    final offered = version.split('.').map(int.parse).toList();
    final installed = currentVersion.split('.').map(int.parse).toList();
    for (var i = 0; i < 3; i++) {
      if (offered[i] != installed[i]) return offered[i] > installed[i];
    }
    return false;
  }

  static Uri _assetUrl(Map asset, String tag, String name) {
    final uri = Uri.tryParse('${asset['browser_download_url']}');
    final expected = '$releases/download/$tag/$name';
    if (uri == null || uri.toString() != expected)
      throw const FormatException('Недоверенный asset URL');
    return uri;
  }

  Future<File> download(
    AppUpdate update,
    Directory directory, {
    void Function(int received, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    if (_closed) throw StateError('Обновлялка закрыта');
    if (p.basename(update.fileName) != update.fileName ||
        !update.fileName.startsWith('Oleniy-Music-') ||
        update.bytes > 512 * 1024 * 1024) {
      throw const FormatException('Некорректный файл обновления');
    }
    await directory.create(recursive: true);
    final target = File(p.join(directory.path, update.fileName));
    if (await target.exists()) {
      if (await target.length() == update.bytes &&
          (await sha256.bind(target.openRead()).first).toString() ==
              update.sha256)
        return target;
      await target.delete();
    }
    final partial = File('${target.path}.partial');
    IOSink? sink;
    final progressClock = Stopwatch()..start();
    var lastProgress = -100;
    try {
      final response = await _client
          .send(http.Request('GET', update.download))
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200 ||
          response.contentLength != null &&
              response.contentLength != update.bytes) {
        final subscription = response.stream.listen((_) {});
        await subscription.cancel();
        throw StateError('Скачивание обновления не удалось');
      }
      sink = partial.openWrite();
      var received = 0;
      final deadline = DateTime.now().add(const Duration(minutes: 15));
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 20),
      )) {
        if (_closed ||
            cancelled?.call() == true ||
            DateTime.now().isAfter(deadline)) {
          throw StateError('Загрузка обновления отменена');
        }
        received += chunk.length;
        if (received > update.bytes)
          throw const FormatException('Превышен размер обновления');
        sink.add(chunk);
        await sink.flush();
        if (received == update.bytes ||
            progressClock.elapsedMilliseconds - lastProgress >= 100) {
          lastProgress = progressClock.elapsedMilliseconds;
          onProgress?.call(received, update.bytes);
        }
      }
      await sink.close();
      sink = null;
      if (received != update.bytes ||
          (await sha256.bind(partial.openRead()).first).toString() !=
              update.sha256) {
        throw const FormatException('Checksum обновления не совпадает');
      }
      if (_closed || cancelled?.call() == true)
        throw StateError('Загрузка отменена');
      return await partial.rename(target.path);
    } finally {
      await sink?.close();
      if (await partial.exists()) await partial.delete();
    }
  }

  void close() {
    _closed = true;
    if (_ownsClient) _client.close();
  }
}
