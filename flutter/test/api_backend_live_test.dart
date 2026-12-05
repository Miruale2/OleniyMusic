// Opt-in smoke test against an isolated Go backend with a running worker.
// OLENIY_TEST_SERVER=http://127.0.0.1:18080 flutter test test/api_backend_live_test.dart
// Creates test accounts/media; NEVER point it at a real user database.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/api_client.dart';

void main() {
  final base = Platform.environment['OLENIY_TEST_SERVER'];
  test(
    'Flutter client authenticates, uploads, streams and isolates Go accounts',
    () async {
      final uri = Uri.parse(ApiClient.normalizeBase(base!));
      expect(
        uri.host,
        isIn(['127.0.0.1', '::1', 'localhost']),
        reason: 'This smoke test must use an isolated local backend',
      );
      final owner = ApiClient();
      final other = ApiClient();
      final transport = http.Client();
      addTearDown(owner.close);
      addTearDown(other.close);
      addTearDown(transport.close);
      final health = await transport.get(uri.resolve('/health/ready'));
      expect(health.statusCode, 200);

      final suffix = DateTime.now().microsecondsSinceEpoch;
      final email = 'flutter-$suffix@example.com';
      const password = 'smoke-music-password-123';
      final account = await owner.authenticate(
        base,
        email,
        password,
        name: 'Тест Go',
      );
      expect(account.displayName, 'Тест Go');
      expect((await owner.request('/api/auth/me'))['email'], email);
      await owner.logout();
      await owner.authenticate(base, email, password);

      final upload =
          http.MultipartRequest('POST', uri.resolve('/api/upload/tracks'))
            ..headers.addAll(owner.mediaHeaders)
            ..fields.addAll({
              'title': 'Проверка Flutter → Go',
              'artist': 'Тестовый исполнитель',
              'bitrate': '128',
            })
            ..files.add(
              http.MultipartFile.fromBytes(
                'file',
                _wav(),
                filename: 'tone.wav',
              ),
            );
      final uploaded = await http.Response.fromStream(
        await transport.send(upload),
      );
      expect(uploaded.statusCode, 202, reason: uploaded.body);
      final remoteId =
          (jsonDecode(uploaded.body) as Map<String, dynamic>)['id'];
      expect(remoteId, isA<String>());

      Track? track;
      final deadline = DateTime.now().add(const Duration(seconds: 35));
      while (DateTime.now().isBefore(deadline)) {
        final tracks = await owner.tracks();
        final matches = tracks.where((item) => item.remoteId == remoteId);
        if (matches.isNotEmpty) {
          track = matches.single;
          expect(track.status, isNot('failed'));
          if (track.status == 'ready') break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      expect(track, isNotNull);
      final ready = track!;
      expect(ready.status, 'ready', reason: 'Start the Go worker as well');
      expect(ready.kind, 'server');
      expect(ready.scope, owner.session!.scope);
      expect(ready.title, 'Проверка Flutter → Go');
      expect(ready.durationMs, inInclusiveRange(990, 1010));

      await owner.favorite(ready, true);
      expect((await owner.tracks()).single.liked, isTrue);
      await owner.favorite(ready, false);
      expect((await owner.tracks()).single.liked, isFalse);

      final stream = owner.streamUri(ready.id);
      final audio = await transport.get(stream, headers: owner.mediaHeaders);
      expect(audio.statusCode, 200);
      expect(ascii.decode(audio.bodyBytes.take(4).toList()), 'OggS');
      final range = await transport.get(
        stream,
        headers: {...owner.mediaHeaders, 'Range': 'bytes=0-63'},
      );
      expect(range.statusCode, 206);
      expect(range.bodyBytes, audio.bodyBytes.sublist(0, 64));
      final denied = await transport.get(stream);
      expect(denied.statusCode, 401);

      final created = await owner.request(
        '/api/catalog/playlists',
        method: 'POST',
        body: {'title': 'Плейлист Go'},
      );
      final playlists = await owner.playlists();
      expect(playlists.single.title, 'Плейлист Go');
      expect(await owner.playlistTracks(playlists.single.id), isEmpty);
      expect(created['id'], isNotEmpty);

      await other.authenticate(
        base,
        'other-$suffix@example.com',
        password,
        name: 'Другой слушатель',
      );
      expect(await other.tracks(), isEmpty);
      expect(
        (await transport.get(stream, headers: other.mediaHeaders)).statusCode,
        404,
      );
      await expectLater(
        other.favorite(ready, true),
        throwsA(isA<ApiException>()),
      );
      final oldHeaders = owner.mediaHeaders;
      await owner.logout();
      expect(owner.session, isNull);
      expect(
        (await transport.get(stream, headers: oldHeaders)).statusCode,
        401,
      );
      await other.logout();
    },
    skip: base == null
        ? 'Set OLENIY_TEST_SERVER for an isolated Go backend'
        : false,
    timeout: const Timeout(Duration(seconds: 60)),
  );
}

// One second of silent 16-bit PCM; valid audio without external fixture files.
Uint8List _wav() {
  const samples = 48000;
  final data = ByteData(44 + samples * 2);
  final bytes = data.buffer.asUint8List();
  bytes.setRange(0, 4, ascii.encode('RIFF'));
  data.setUint32(4, bytes.length - 8, Endian.little);
  bytes.setRange(8, 16, ascii.encode('WAVEfmt '));
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, samples, Endian.little);
  data.setUint32(28, samples * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  bytes.setRange(36, 40, ascii.encode('data'));
  data.setUint32(40, samples * 2, Endian.little);
  return bytes;
}
