import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/encrypted_audio.dart';
import 'package:oleniy_music/services/peer_sharing.dart';

void main() {
  const track = Track(
    id: 'peer-demo',
    title: 'Тест',
    artist: 'Исполнитель',
    source: '',
  );

  test(
    'invitations reject public URLs, redirects, credentials and traversal',
    () {
      final token = 'A' * 43;
      expect(
        PeerSharing.validateInvitation(
          'http://192.168.1.2:4321/share/$token',
        ).host,
        '192.168.1.2',
      );
      for (final link in [
        'http://example.com/share/$token',
        'https://192.168.1.2/share/$token',
        'http://8.8.8.8/share/$token',
        'http://2130706433/share/$token',
        'http://127.1/share/$token',
        'http://user:pass@192.168.1.2/share/$token',
        'http://192.168.1.2/share/$token?token=x',
        'http://192.168.1.2/share/$token#fragment',
        'http://192.168.1.2/../../$token',
      ]) {
        expect(
          () => PeerSharing.validateInvitation(link),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'real local peers transfer an encrypted track without exporting its key',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'oleniy-peer-test-',
      );
      final sender = PeerSharing();
      final receiver = PeerSharing();
      final encrypted = EncryptedAudio(directory, List.generate(32, (i) => i));
      try {
        final input = File('${directory.path}/sample.mp3');
        final bytes = List.generate(240000, (i) => i % 251);
        await input.writeAsBytes(bytes);
        final sealed = await encrypted.seal(
          track.copyWith(localPath: input.path),
        );
        await input.delete();
        final link = await sender.start(
          track: track,
          source: await encrypted.source(sealed),
          address: InternetAddress.loopbackIPv4,
        );
        final received = await receiver.receive(
          '$link',
          Directory('${directory.path}/received'),
        );
        expect(await received.file.readAsBytes(), bytes);
        expect(received.title, track.title);
        final client = HttpClient();
        try {
          final request = await client.getUrl(link);
          final response = await request.close();
          final meta =
              jsonDecode(await utf8.decoder.bind(response).join()) as Map;
          expect(meta.keys, isNot(contains('key')));
          expect(meta.keys, isNot(contains('source')));
          expect(meta.keys, isNot(contains('localPath')));
        } finally {
          client.close(force: true);
        }
        await sender.stop();
        await expectLater(
          receiver.receive('$link', directory),
          throwsA(isA<Exception>()),
        );
        expect(await File(sealed.localPath!).exists(), isTrue);
      } finally {
        await sender.close();
        await receiver.close();
        await encrypted.close();
        await directory.delete(recursive: true);
      }
    },
  );

  test('wrong bearer token cannot read metadata or audio', () async {
    final directory = await Directory.systemTemp.createTemp(
      'oleniy-peer-auth-',
    );
    final service = PeerSharing();
    final client = HttpClient();
    try {
      final audio = File('${directory.path}/sample.mp3');
      await audio.writeAsBytes([1, 2, 3]);
      final link = await service.start(
        track: track,
        source: audio.path,
        address: InternetAddress.loopbackIPv4,
      );
      for (final suffix in ['', '/audio']) {
        final request = await client.getUrl(
          link.replace(path: '/share/${'B' * 43}$suffix'),
        );
        final response = await request.close();
        expect(response.statusCode, 404);
        await response.drain<void>();
      }
    } finally {
      client.close(force: true);
      await service.close();
      await directory.delete(recursive: true);
    }
  });

  test('sharing expires and remote sources cannot be proxied', () async {
    final directory = await Directory.systemTemp.createTemp(
      'oleniy-peer-expiry-',
    );
    final service = PeerSharing();
    try {
      await expectLater(
        service.start(
          track: track,
          source: 'https://example.com/audio.mp3',
          address: InternetAddress.loopbackIPv4,
        ),
        throwsStateError,
      );
      final audio = File('${directory.path}/sample.mp3');
      await audio.writeAsBytes([1, 2, 3]);
      await service.start(
        track: track,
        source: audio.path,
        address: InternetAddress.loopbackIPv4,
        lifetime: const Duration(milliseconds: 50),
      );
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(service.invitation, isNull);
    } finally {
      await service.close();
      await directory.delete(recursive: true);
    }
  });

  test(
    'corrupt transfer is rejected and its temporary file is removed',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final directory = await Directory.systemTemp.createTemp(
        'oleniy-peer-corrupt-',
      );
      final receiver = PeerSharing();
      final token = 'A' * 43;
      server.listen((request) async {
        if (request.uri.path.endsWith('/audio')) {
          request.response.add([1, 2, 3]);
        } else {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'protocol': 1,
              'title': 'Track',
              'artist': 'Artist',
              'album': '',
              'bytes': 3,
              'sha256': '0' * 64,
              'extension': '.mp3',
            }),
          );
        }
        await request.response.close();
      });
      try {
        await expectLater(
          receiver.receive(
            'http://127.0.0.1:${server.port}/share/$token',
            directory,
          ),
          throwsFormatException,
        );
        expect(await directory.list().toList(), isEmpty);
      } finally {
        await receiver.close();
        await server.close(force: true);
        await directory.delete(recursive: true);
      }
    },
  );
}
