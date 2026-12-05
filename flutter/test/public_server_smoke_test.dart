// Explicit, bounded deployment check. Never changes the real admin account.
// Requires OLENIY_PUBLIC_SMOKE=1 and OLENIY_TEST_ADMIN_ENV (a private env file).
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:oleniy_music/services/api_client.dart';

void main() {
  final enabled = Platform.environment['OLENIY_PUBLIC_SMOKE'] == '1';
  test(
    'public HTTPS client: accounts, refreshed roles, consent, rank and credentials',
    () async {
      final credentialsPath = Platform.environment['OLENIY_TEST_ADMIN_ENV'];
      expect(credentialsPath, isNotNull);
      final credentials = <String, String>{};
      for (final line in await File(credentialsPath!).readAsLines()) {
        final separator = line.indexOf('=');
        if (separator > 0) {
          credentials[line.substring(0, separator)] = line.substring(
            separator + 1,
          );
        }
      }
      final sockets = HttpClient();
      final forwardedPort = int.tryParse(
        Platform.environment['OLENIY_TEST_TLS_FORWARD_PORT'] ?? '',
      );
      if (forwardedPort != null) {
        // Optional TCP forwarding for this workstation's VPN; TLS still uses
        // the original HTTPS hostname and the default trusted certificate CAs.
        sockets.findProxy = (_) => 'DIRECT';
        sockets.connectionFactory = (uri, proxyHost, proxyPort) async {
          if (uri.origin != ApiClient.defaultBase || proxyHost != null) {
            throw StateError('The test tunnel only allows the public service');
          }
          final task = await Socket.startConnect('127.0.0.1', forwardedPort);
          return ConnectionTask.fromSocket<Socket>(
            task.socket.then(
              (socket) => SecureSocket.secure(socket, host: uri.host),
            ),
            task.cancel,
          );
        };
      }
      // No badCertificateCallback: hostname and CA verification stay enabled.
      final transport = IOClient(sockets);
      final admin = ApiClient(client: transport);
      final listener = ApiClient(client: transport);
      addTearDown(transport.close);
      await admin.authenticate(
        ApiClient.defaultBase,
        credentials['BOOTSTRAP_ADMIN_EMAIL']!,
        credentials['BOOTSTRAP_ADMIN_PASSWORD']!,
      );
      expect(admin.session!.role, 'admin');
      stdout.writeln('HTTPS smoke: administrator authenticated');
      String? createdUser;
      try {
        final unique = DateTime.now().microsecondsSinceEpoch;
        final rng = Random.secure();
        final random = base64Url.encode(
          List<int>.generate(24, (_) => rng.nextInt(256)),
        );
        // Fixture credentials are unrelated to the administrator's credentials.
        final email = 'apk-smoke-$unique@example.com';
        final password = 'Fixture-$unique-$random';
        final account = await listener.authenticate(
          ApiClient.defaultBase,
          email,
          password,
          name: 'Проверка APK',
        );
        createdUser = account.userId;
        stdout.writeln('HTTPS smoke: temporary listener registered');
        expect(account.role, 'user');
        await admin.request(
          '/api/admin/users/$createdUser/role',
          method: 'PUT',
          body: {'role': 'junior_admin'},
        );
        expect((await listener.refreshSession()).role, 'junior_admin');
        await listener.setRecommendationsConsent(true);
        expect(listener.session!.recommendationsConsent, isTrue);
        await listener.request(
          '/api/recommendations/events',
          method: 'POST',
          body: {
            'event_id': 'apk-$unique',
            'track_id': 'fixture',
            'artist': 'Radiohead',
            'kind': 'like',
            'seconds': 0,
          },
        );
        final rank = await listener.request(
          '/api/recommendations/rank',
          method: 'POST',
          body: {
            'candidates': [
              {'id': 'one', 'artist': 'Radiohead'},
              {'id': 'two', 'artist': 'Muse'},
            ],
          },
        );
        expect(rank['strategy'], 'neural-hybrid');
        stdout.writeln(
          'HTTPS smoke: role refresh, consent and neural rank pass',
        );
        expect(await listener.tracks(), isEmpty);
        expect(await listener.playlists(), isEmpty);
        final upload =
            http.MultipartRequest(
                'POST',
                Uri.parse('${ApiClient.defaultBase}/api/upload/tracks'),
              )
              ..headers.addAll(listener.mediaHeaders)
              ..fields.addAll({
                'title': 'APK smoke',
                'artist': 'Test',
                'bitrate': '128',
              })
              ..files.add(
                http.MultipartFile.fromBytes(
                  'file',
                  _wav(),
                  filename: 'smoke.wav',
                ),
              );
        final uploaded = await http.Response.fromStream(
          await transport.send(upload),
        );
        expect(uploaded.statusCode, 202);
        final trackId =
            (jsonDecode(uploaded.body) as Map<String, dynamic>)['id'];
        final deadline = DateTime.now().add(const Duration(seconds: 40));
        while (DateTime.now().isBefore(deadline)) {
          final tracks = await listener.tracks();
          final track = tracks.single;
          expect(track.remoteId, trackId);
          expect(track.status, isNot('failed'));
          if (track.status == 'ready') break;
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        final ready = (await listener.tracks()).single;
        expect(ready.status, 'ready');
        await listener.favorite(ready, true);
        expect((await listener.tracks()).single.liked, isTrue);
        final range = await transport.get(
          listener.streamUri(ready.id),
          headers: {...listener.mediaHeaders, 'Range': 'bytes=0-63'},
        );
        expect(range.statusCode, 206);
        expect(range.bodyBytes.length, 64);
        expect(ascii.decode(range.bodyBytes.take(4).toList()), 'OggS');
        stdout.writeln(
          'HTTPS smoke: upload, Opus worker, favorites and stream range pass',
        );
        await listener.setRecommendationsConsent(false);
        expect(listener.session!.recommendationsConsent, isFalse);
        // Verify the same profile/password APIs used by the admin panel, but
        // only on this throwaway user, never on the supplied administrator.
        final changedEmail = 'renamed-apk-$unique@example.com';
        final changedPassword = 'Changed-fixture-$unique-$random';
        await admin.request(
          '/api/admin/users/$createdUser',
          method: 'PATCH',
          body: {'email': changedEmail},
        );
        await expectLater(
          listener.refreshSession(),
          throwsA(isA<ApiException>()),
        );
        await admin.request(
          '/api/admin/users/$createdUser/password',
          method: 'PUT',
          body: {'password': changedPassword},
        );
        final renamed = await listener.authenticate(
          ApiClient.defaultBase,
          changedEmail,
          changedPassword,
        );
        expect(renamed.userId, createdUser);
        expect(renamed.role, 'junior_admin');
        await listener.logout();
      } finally {
        try {
          if (createdUser != null) {
            await admin.request(
              '/api/admin/users/$createdUser',
              method: 'DELETE',
            );
          }
        } finally {
          await admin.logout();
        }
      }
    },
    skip: enabled
        ? false
        : 'Set OLENIY_PUBLIC_SMOKE=1 for the deployment check',
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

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
