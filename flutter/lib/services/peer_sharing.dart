import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../models.dart';

/// Explicit, expiring device-to-device transfer on a trusted local network.
/// No relay, DHT or automatic sharing of the library. EncryptedAudio supplies
/// a loopback source: plaintext is streamed without exporting the container key.
class PeerSharing {
  PeerSharing({this.maxBytes = 2 * 1024 * 1024 * 1024});
  final int maxBytes;
  HttpServer? _server;
  HttpClient? _outbound;
  Timer? _expiry;
  Uri? invitation;
  DateTime? expiresAt;
  int _generation = 0;
  final Set<HttpClient> _receivers = {};

  static bool privateAddress(String host) {
    final address = InternetAddress.tryParse(host);
    if (address == null || address.type != InternetAddressType.IPv4) {
      return false;
    }
    final b = address.rawAddress;
    return b[0] == 10 ||
        b[0] == 127 ||
        (b[0] == 192 && b[1] == 168) ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31);
  }

  static Uri validateInvitation(String text) {
    final host = RegExp(
      r'^http://([^/:?#]+)(?::[0-9]+)?/',
    ).firstMatch(text.trim())?.group(1);
    if (host == null || !privateAddress(host)) {
      throw const FormatException(
        'Нужен IPv4-адрес устройства в локальной сети',
      );
    }
    final uri = Uri.parse(text.trim());
    if (uri.scheme != 'http' ||
        !privateAddress(uri.host) ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        !RegExp(r'^/share/[A-Za-z0-9_-]{43}$').hasMatch(uri.path) ||
        uri.port < 1 ||
        uri.port > 65535) {
      throw const FormatException(
        'Нужна P2P-ссылка из приложения в локальной сети',
      );
    }
    return uri;
  }

  static Future<List<InternetAddress>> addresses() async => [
    for (final interface in await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    ))
      for (final address in interface.addresses)
        if (privateAddress(address.address) && !address.isLoopback) address,
  ];

  Future<Uri> start({
    required Track track,
    required String source,
    required InternetAddress address,
    Duration lifetime = const Duration(minutes: 15),
  }) async {
    if (!privateAddress(address.address) ||
        lifetime <= Duration.zero ||
        lifetime > const Duration(hours: 1)) {
      throw ArgumentError('Нужны локальный адрес и срок раздачи до часа');
    }
    final local = Uri.tryParse(source);
    final isFile =
        p.isAbsolute(source) ||
        local == null ||
        !local.hasScheme ||
        local.scheme == 'file';
    if (!isFile && !(local.scheme == 'http' && local.host == '127.0.0.1')) {
      throw StateError('Делиться можно только скачанным треком');
    }
    await stop();
    final generation = ++_generation;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    _outbound = client;
    Future<(Stream<List<int>>, int?, String)> open() async {
      if (isFile) {
        final file = source.startsWith('file:')
            ? File.fromUri(Uri.parse(source))
            : File(source);
        return (
          file.openRead(),
          await file.length(),
          _mime(p.extension(file.path)),
        );
      }
      final request = await client.getUrl(local);
      request.followRedirects = false;
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      if (response.statusCode != 200) {
        throw StateError('Контейнер трека недоступен');
      }
      return (
        response,
        response.contentLength < 0 ? null : response.contentLength,
        response.headers.contentType?.mimeType ?? 'application/octet-stream',
      );
    }

    try {
      final (input, _, mime) = await open();
      var bytes = 0;
      final digest = await sha256
          .bind(
            input
                .map((chunk) {
                  bytes += chunk.length;
                  if (bytes > maxBytes || generation != _generation) {
                    throw StateError(
                      'Раздача отменена или трек слишком большой',
                    );
                  }
                  return chunk;
                })
                .timeout(const Duration(seconds: 30)),
          )
          .first;
      if (bytes == 0 || generation != _generation) {
        throw StateError('Трек пуст или раздача отменена');
      }
      final extension = _extension(mime);
      final token = base64Url
          .encode(List.generate(32, (_) => Random.secure().nextInt(256)))
          .replaceAll('=', '');
      final server = await HttpServer.bind(address, 0);
      server.idleTimeout = const Duration(seconds: 30);
      if (generation != _generation) {
        await server.close(force: true);
        throw StateError('Раздача отменена');
      }
      _server = server;
      final deadline = DateTime.now().add(lifetime);
      expiresAt = deadline;
      invitation = Uri(
        scheme: 'http',
        host: address.address,
        port: server.port,
        path: '/share/$token',
      );
      _expiry = Timer(lifetime, () => unawaited(stop()));
      var active = 0;
      server.listen((request) async {
        try {
          request.response.headers.set('Cache-Control', 'no-store');
          final root = '/share/$token';
          if (DateTime.now().isAfter(deadline) ||
              generation != _generation ||
              request.method != 'GET' ||
              request.uri.hasQuery ||
              (request.uri.path != root && request.uri.path != '$root/audio')) {
            request.response.statusCode = 404;
          } else if (active >= 2) {
            request.response.statusCode = 429;
          } else if (request.uri.path == root) {
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              jsonEncode({
                'protocol': 1,
                'title': track.title,
                'artist': track.artist,
                'album': track.album,
                'bytes': bytes,
                'sha256': '$digest',
                'extension': extension,
                'expires_at': deadline.toUtc().toIso8601String(),
              }),
            );
          } else {
            active++;
            try {
              final (stream, _, _) = await open();
              request.response.headers.contentType = ContentType.parse(mime);
              request.response.contentLength = bytes;
              await request.response.addStream(
                stream.timeout(const Duration(seconds: 30)),
              );
            } finally {
              active--;
            }
          }
        } catch (_) {
          // Revocation/client disconnect must not become an unhandled server error.
        } finally {
          try {
            await request.response.close();
          } catch (_) {}
        }
      });
      return invitation!;
    } catch (_) {
      client.close(force: true);
      if (generation == _generation) await stop();
      rethrow;
    }
  }

  Future<({File file, String title, String artist, String album})> receive(
    String link,
    Directory staging, {
    void Function(int received, int total)? onProgress,
  }) async {
    final uri = validateInvitation(link);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    _receivers.add(client);
    Directory? temporary;
    Future<HttpClientResponse> get(Uri endpoint) async {
      final request = await client.getUrl(endpoint);
      request.followRedirects = false;
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      if (response.statusCode != 200) {
        throw StateError('Раздача недоступна или истекла');
      }
      return response;
    }

    try {
      final response = await get(uri);
      final data = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 20))) {
        data.addAll(chunk);
        if (data.length > 16384) {
          throw const FormatException('Некорректные метаданные P2P');
        }
      }
      final meta = jsonDecode(utf8.decode(data));
      if (meta is! Map ||
          meta['protocol'] != 1 ||
          meta['bytes'] is! int ||
          meta['bytes'] <= 0 ||
          meta['bytes'] > maxBytes ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch('${meta['sha256']}') ||
          !const [
            '.mp3',
            '.m4a',
            '.aac',
            '.ogg',
            '.flac',
            '.wav',
            '.webm',
            '.aiff',
          ].contains(meta['extension'])) {
        throw const FormatException('Неподдерживаемая P2P-раздача');
      }
      for (final key in ['title', 'artist', 'album']) {
        if (meta[key] is! String || (meta[key] as String).length > 1000) {
          throw const FormatException('Некорректное описание трека');
        }
      }
      await staging.create(recursive: true);
      temporary = await staging.createTemp('peer-');
      final file = File(p.join(temporary.path, 'audio${meta['extension']}'));
      final audio = await get(uri.replace(path: '${uri.path}/audio'));
      if (audio.contentLength >= 0 && audio.contentLength != meta['bytes']) {
        throw const FormatException('Размер трека не совпадает');
      }
      var received = 0;
      final output = await file.open(mode: FileMode.write);
      late Digest digest;
      try {
        digest = await sha256
            .bind(
              audio.timeout(const Duration(seconds: 30)).asyncMap((
                chunk,
              ) async {
                received += chunk.length;
                if (received > meta['bytes']) {
                  throw const FormatException('Слишком большой P2P-трек');
                }
                await output.writeFrom(chunk);
                onProgress?.call(received, meta['bytes']);
                return chunk;
              }),
            )
            .first;
        await output.flush();
      } finally {
        await output.close();
      }
      if (received != meta['bytes'] || '$digest' != meta['sha256']) {
        throw const FormatException('P2P-трек повреждён: SHA-256 не совпал');
      }
      return (
        file: file,
        title: meta['title'] as String,
        artist: meta['artist'] as String,
        album: meta['album'] as String,
      );
    } catch (_) {
      if (temporary != null && await temporary.exists()) {
        await temporary.delete(recursive: true);
      }
      rethrow;
    } finally {
      client.close(force: true);
      _receivers.remove(client);
    }
  }

  Future<void> stop() async {
    ++_generation;
    _expiry?.cancel();
    _expiry = null;
    invitation = null;
    expiresAt = null;
    _outbound?.close(force: true);
    _outbound = null;
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }

  Future<void> close() async {
    for (final receiver in _receivers.toList()) {
      receiver.close(force: true);
    }
    await stop();
  }

  static String _mime(String ext) =>
      {
        '.mp3': 'audio/mpeg',
        '.m4a': 'audio/mp4',
        '.aac': 'audio/aac',
        '.ogg': 'audio/ogg',
        '.opus': 'audio/ogg',
        '.flac': 'audio/flac',
        '.wav': 'audio/wav',
        '.webm': 'audio/webm',
        '.aiff': 'audio/aiff',
      }[ext.toLowerCase()] ??
      'application/octet-stream';
  static String _extension(String mime) =>
      {
        'audio/mpeg': '.mp3',
        'audio/mp4': '.m4a',
        'audio/aac': '.aac',
        'audio/ogg': '.ogg',
        'audio/flac': '.flac',
        'audio/wav': '.wav',
        'audio/webm': '.webm',
        'audio/aiff': '.aiff',
      }[mime] ??
      (throw const FormatException('Неподдерживаемый формат для P2P'));
}
