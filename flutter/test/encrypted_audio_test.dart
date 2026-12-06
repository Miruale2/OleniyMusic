import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/encrypted_audio.dart';
import 'package:path/path.dart' as p;

// V1 layout, deliberately independent of private service implementation.
const _chunk = 1024 * 1024;
const _header = 128;
const _recordOverhead = 28;
const _timeout = Duration(seconds: 15);

class _Reply {
  _Reply(this.status, this.headers, this.bytes);
  final int status;
  final HttpHeaders headers;
  final List<int> bytes;
}

void main() {
  late Directory root;
  late Directory managed;
  late List<int> key;
  late EncryptedAudio service;
  late HttpClient client;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('encrypted-audio-test-');
    managed = Directory(p.join(root.path, 'library'));
    key = List.generate(32, (i) => i);
    service = EncryptedAudio(managed, key);
    client = HttpClient()..connectionTimeout = _timeout;
  });

  tearDown(() async {
    client.close(force: true);
    await service.close();
    await root.delete(recursive: true);
  });

  Future<Track> input({
    int size = 4097,
    String id = 'local:test/../track',
    String extension = 'mp3',
    int seed = 0,
  }) async {
    final file = File(p.join(root.path, 'input-$seed.$extension'));
    final output = await file.open(mode: FileMode.write);
    try {
      // Generate on disk, at most one chunk at a time.
      var position = 0;
      while (position < size) {
        final length = size - position > _chunk ? _chunk : size - position;
        await output.writeFrom(
          List.generate(length, (i) => ((i + position) * 31 + seed) % 251),
        );
        position += length;
      }
    } finally {
      await output.close();
    }
    return Track(
      id: id,
      title: 'Title',
      artist: 'Artist',
      source: 'https://example.test/audio',
      album: 'Album',
      liked: true,
      localPath: file.path,
    );
  }

  List<int> expected(int start, int end, {int seed = 0}) =>
      List.generate(end - start, (i) => ((start + i) * 31 + seed) % 251);

  Future<_Reply> fetch(
    String url, {
    String method = 'GET',
    String? range,
  }) async {
    final request = await client.openUrl(method, Uri.parse(url));
    if (range != null) request.headers.set(HttpHeaders.rangeHeader, range);
    final response = await request.close().timeout(_timeout);
    final bytes = await response
        .fold<List<int>>([], (all, bytes) => all..addAll(bytes))
        .timeout(_timeout);
    return _Reply(response.statusCode, response.headers, bytes);
  }

  Future<void> flip(String path, int offset) async {
    final file = await File(path).open(mode: FileMode.append);
    try {
      await file.setPosition(offset);
      final value = (await file.read(1)).single;
      await file.setPosition(offset);
      await file.writeByte(value ^ 1);
    } finally {
      await file.close();
    }
  }

  test(
    'lookahead authenticates one block and clearing/replacing preserves ranges',
    () async {
      final first = await service.seal(
        await input(size: _chunk + 3000, id: 'warm-a', seed: 1),
      );
      final second = await service.seal(
        await input(size: _chunk + 2000, id: 'warm-b', seed: 2),
      );
      await service.prefetch(first);
      final url = await service.source(first);
      expect(
        (await fetch(url, range: 'bytes=0-511')).bytes,
        expected(0, 512, seed: 1),
      );
      await service.prefetch(second);
      expect(
        (await fetch(url, range: 'bytes=0-511')).bytes,
        expected(0, 512, seed: 1),
      );
      service.clearPrefetch();
      final other = await service.source(second);
      expect(
        (await fetch(other, range: 'bytes=10-1023')).bytes,
        expected(10, 1024, seed: 2),
      );
      await service.prefetch(second);
      // Corrupt header must still be rejected before a cached data block is used.
      await flip(second.localPath!, 64);
      await expectLater(
        service.source(second),
        throwsA(isA<FormatException>()),
      );
    },
  );

  test('requires a copied, valid 256-bit key', () async {
    for (final bad in [
      <int>[],
      List.filled(31, 0),
      List.filled(33, 0),
      List.filled(32, -1),
      List.filled(32, 256),
    ]) {
      expect(() => EncryptedAudio(managed, bad), throwsArgumentError);
    }
    key.fillRange(0, key.length, 255);
    final sealed = await service.seal(await input());
    final other = EncryptedAudio(managed, List.generate(32, (i) => i));
    try {
      expect(
        (await fetch(await other.source(sealed))).bytes,
        expected(0, 4097),
      );
    } finally {
      await other.close();
    }
  });

  test(
    'atomically seals by SHA256(id), retains input and Track fields',
    () async {
      final original = await input();
      final sealed = await service.seal(original);
      expect(
        sealed.localPath,
        p.join(
          managed.path,
          'encrypted',
          '${crypto.sha256.convert(utf8.encode(original.id))}.opv',
        ),
      );
      expect(
        sealed.toJson()..remove('localPath'),
        original.toJson()..remove('localPath'),
      );
      expect(await File(original.localPath!).readAsBytes(), expected(0, 4097));
      final ciphertext = await File(sealed.localPath!).readAsBytes();
      expect(ciphertext.length, _header + 4097 + 2 * _recordOverhead);
      expect(
        ciphertext.sublist(_header + 12, _header + 12 + 64),
        isNot(expected(0, 64)),
      );
      expect(await service.seal(sealed), same(sealed));
      expect(
        (await Directory(
          p.dirname(sealed.localPath!),
        ).list().toList()).map((entry) => p.basename(entry.path)),
        [p.basename(sealed.localPath!)],
      );
      final first = List<int>.of(ciphertext);
      await service.seal(original);
      expect(await File(sealed.localPath!).readAsBytes(), isNot(first));
      expect(
        (await fetch(await service.source(sealed))).bytes,
        expected(0, 4097),
      );
    },
  );

  test(
    'failed seal preserves existing ciphertext and cleans staging',
    () async {
      final original = await input();
      final sealed = await service.seal(original);
      final before = await File(sealed.localPath!).readAsBytes();
      await expectLater(
        service.seal(
          original.copyWith(localPath: p.join(root.path, 'missing.mp3')),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(await File(sealed.localPath!).readAsBytes(), before);
      expect(await File(original.localPath!).exists(), isTrue);
      expect(await Directory(p.dirname(sealed.localPath!)).list().length, 1);
    },
  );

  for (final grow in [true, false]) {
    test(
      'rejects input ${grow ? 'growth' : 'shrinkage'} during sealing',
      () async {
        final original = await input(size: 16 * _chunk);
        final sealing = service.seal(original);
        // Attach the error listener immediately, while mutating the source below.
        final rejected = expectLater(sealing, throwsA(isA<FormatException>()));
        final encrypted = Directory(p.join(managed.path, 'encrypted'));
        final deadline = DateTime.now().add(_timeout);
        var started = false;
        while (!started && DateTime.now().isBefore(deadline)) {
          if (await encrypted.exists()) {
            final entries = await encrypted.list().toList();
            for (final entry in entries.whereType<Directory>()) {
              // Created only after the service captures the original input size.
              if (await File(p.join(entry.path, 'audio.tmp')).exists()) {
                started = true;
                break;
              }
            }
          }
          if (!started) {
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }
        }
        expect(started, isTrue);
        final writer = await File(
          original.localPath!,
        ).open(mode: FileMode.append);
        try {
          if (grow) {
            await writer.writeByte(42);
          } else {
            await writer.truncate(1);
          }
        } finally {
          await writer.close();
        }
        await rejected;
        expect(await encrypted.list().isEmpty, isTrue);
        expect(await File(original.localPath!).exists(), isTrue);
      },
    );
  }

  test(
    'plaintext sources pass through; missing local input is rejected',
    () async {
      final track = await input();
      expect(service.isEncrypted(track), isFalse);
      expect(await service.source(track), track.localPath);
      const remote = Track(
        id: 'r',
        title: 't',
        artist: 'a',
        source: 'https://x/a',
      );
      expect(await service.source(remote), remote.source);
      await expectLater(service.seal(remote), throwsArgumentError);
    },
  );

  test('serves complete multi-chunk GET and HEAD with original MIME', () async {
    const size = 2 * _chunk + 137;
    final sealed = await service.seal(
      await input(size: size, extension: 'FLAC'),
    );
    final url = await service.source(sealed);
    final uri = Uri.parse(url);
    expect(uri.host, '127.0.0.1');
    expect(uri.port, greaterThan(0));
    expect(uri.path.length, greaterThan(40));
    final full = await fetch(url);
    expect(full.status, 200);
    expect(full.bytes, expected(0, size));
    expect(full.headers.contentLength, size);
    expect(full.headers.value('content-type'), 'audio/flac');
    expect(full.headers.value('accept-ranges'), 'bytes');
    expect(full.headers.value('cache-control'), 'no-store');
    final head = await fetch(url, method: 'HEAD');
    expect(head.status, 200);
    expect(head.bytes, isEmpty);
    expect(head.headers.contentLength, size);
    expect(head.headers.value('content-type'), 'audio/flac');
  });

  test(
    'single, cross-chunk, suffix, open-ended, clamped and concurrent ranges',
    () async {
      const size = 2 * _chunk + 137;
      final sealed = await service.seal(await input(size: size));
      final urls = await Future.wait(
        List.generate(4, (_) => service.source(sealed)),
      );
      expect(urls.toSet().length, 1);
      final cases = <String, List<int>>{
        'bytes=0-0': [0, 0],
        'bytes=${_chunk - 10}-${_chunk + 19}': [_chunk - 10, _chunk + 19],
        'bytes=${2 * _chunk}-': [2 * _chunk, size - 1],
        'bytes=-37': [size - 37, size - 1],
        'bytes=${size - 20}-${size + 500}': [size - 20, size - 1],
        'bytes=-${size + 10}': [0, size - 1],
      };
      await Future.wait(
        cases.entries.map((entry) async {
          final reply = await fetch(urls.first, range: entry.key);
          final start = entry.value[0];
          final end = entry.value[1];
          expect(reply.status, 206);
          expect(
            reply.headers.value('content-range'),
            'bytes $start-$end/$size',
          );
          expect(reply.headers.contentLength, end - start + 1);
          expect(reply.bytes, expected(start, end + 1));
        }),
      );
      final head = await fetch(
        urls.first,
        method: 'HEAD',
        range: 'bytes=10-29',
      );
      expect(head.status, 206);
      expect(head.headers.contentLength, 20);
      expect(head.headers.value('content-range'), 'bytes 10-29/$size');
      expect(head.bytes, isEmpty);
    },
  );

  test('rejects malformed and unsatisfiable ranges with 416', () async {
    final url = await service.source(
      await service.seal(await input(size: 100)),
    );
    for (final range in [
      'bytes=100-',
      'bytes=40-20',
      'bytes=-0',
      'bytes=-',
      'bytes=0-1,3-4',
      'items=0-1',
      'bytes=abc-2',
      'bytes=999999999999999999999999999-',
      'bytes=0-999999999999999999999999999',
    ]) {
      final reply = await fetch(url, range: range);
      expect(reply.status, 416, reason: range);
      expect(reply.headers.value('content-range'), 'bytes */100');
      expect(reply.bytes, isEmpty);
    }
  });

  test('authenticates empty audio and handles exact chunk boundary', () async {
    final empty = await service.seal(await input(size: 0));
    final url = await service.source(empty);
    final reply = await fetch(url);
    expect(reply.status, 200);
    expect(reply.headers.contentLength, 0);
    expect(reply.bytes, isEmpty);
    expect((await fetch(url, range: 'bytes=0-')).status, 416);
    final full = await service.seal(
      await input(size: _chunk, seed: 1, id: 'exact-chunk'),
    );
    expect(
      (await fetch(await service.source(full), range: 'bytes=-2')).bytes,
      expected(_chunk - 2, _chunk, seed: 1),
    );
    await flip(empty.localPath!, _header + 12);
    expect((await fetch(url)).status, 500);
    await expectLater(service.source(empty), throwsA(isA<FormatException>()));
  });

  test('unknown extensions use octet-stream', () async {
    final url = await service.source(
      await service.seal(await input(extension: 'bin')),
    );
    expect(
      (await fetch(url)).headers.value('content-type'),
      'application/octet-stream',
    );
  });

  test('only registered bearer paths, GET and HEAD are accepted', () async {
    final sealed = await service.seal(await input());
    final url = await service.source(sealed);
    final uri = Uri.parse(url);
    for (final path in [
      '/',
      '/unknown',
      sealed.localPath!,
      '/%2e%2e/input.mp3',
    ]) {
      expect((await fetch(uri.replace(path: path).toString())).status, 404);
    }
    expect((await fetch('$url?file=${sealed.localPath}')).status, 404);
    final post = await fetch(url, method: 'POST');
    expect(post.status, 405);
    expect(post.headers.value('allow'), 'GET, HEAD');
    await expectLater(
      service.source(
        sealed.copyWith(localPath: p.join(root.path, 'arbitrary.opv')),
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('wrong key and wrong track ID cannot register ciphertext', () async {
    final sealed = await service.seal(await input());
    final wrong = EncryptedAudio(managed, List.filled(32, 255));
    try {
      await expectLater(wrong.source(sealed), throwsA(isA<FormatException>()));
    } finally {
      await wrong.close();
    }
    final other = await input(id: 'other');
    final otherPath = p.join(
      managed.path,
      'encrypted',
      '${crypto.sha256.convert(utf8.encode(other.id))}.opv',
    );
    await File(sealed.localPath!).copy(otherPath);
    await expectLater(
      service.source(other.copyWith(localPath: otherPath)),
      throwsA(isA<FormatException>()),
    );
  });

  for (final field in <String, int>{
    'magic': 0,
    'version': 11,
    'chunk size': 15,
    'size': 23,
    'chunk count': 31,
    'MIME': 32,
    'file identity': 64,
    'track identity': 96,
    'EOF nonce': _header + 4097 + _recordOverhead,
    'EOF tag': _header + 4097 + _recordOverhead + 12,
  }.entries) {
    test(
      'rejects modified ${field.key} at registration and existing URL',
      () async {
        final sealed = await service.seal(await input());
        final url = await service.source(sealed);
        await flip(sealed.localPath!, field.value);
        await expectLater(
          service.source(sealed),
          throwsA(isA<FormatException>()),
        );
        expect((await fetch(url)).status, 500);
      },
    );
  }

  for (final adjustment in [-1, -28, -4100, 1, 28]) {
    test('rejects file length adjustment $adjustment', () async {
      final sealed = await service.seal(await input());
      final file = await File(sealed.localPath!).open(mode: FileMode.append);
      try {
        await file.truncate(await file.length() + adjustment);
      } finally {
        await file.close();
      }
      await expectLater(
        service.source(sealed),
        throwsA(isA<FormatException>()),
      );
    });
  }

  for (final offset in [0, 12, 12 + 4097]) {
    test('authenticates data nonce/ciphertext/tag at offset $offset', () async {
      final sealed = await service.seal(await input());
      final url = await service.source(sealed);
      await flip(sealed.localPath!, _header + offset);
      final reply = await fetch(url, range: 'bytes=0-5');
      expect(reply.status, 500);
      expect(reply.bytes, isEmpty);
    });
  }

  test(
    'decrypts only affected chunks and terminates a late corrupt stream',
    () async {
      const size = 2 * _chunk + 17;
      final sealed = await service.seal(await input(size: size));
      final url = await service.source(sealed);
      await flip(sealed.localPath!, _header + _chunk + _recordOverhead + 12);
      expect((await fetch(url, range: 'bytes=0-19')).bytes, expected(0, 20));
      expect(
        (await fetch(url, range: 'bytes=${2 * _chunk}-')).bytes,
        expected(2 * _chunk, size),
      );
      expect(
        (await fetch(url, range: 'bytes=$_chunk-${_chunk + 10}')).status,
        500,
      );
      await expectLater(fetch(url), throwsA(isA<HttpException>()));
    },
  );

  test(
    'rejects reordered chunks and records spliced from another encryption',
    () async {
      final original = await input(size: 2 * _chunk);
      final sealed = await service.seal(original);
      final url = await service.source(sealed);
      final file = File(sealed.localPath!);
      final bytes = await file.readAsBytes();
      final first = bytes.sublist(_header, _header + _chunk + _recordOverhead);
      final second = bytes.sublist(
        _header + _chunk + _recordOverhead,
        _header + 2 * (_chunk + _recordOverhead),
      );
      final swapped = Uint8List.fromList(bytes)
        ..setRange(_header, _header + second.length, second)
        ..setRange(
          _header + second.length,
          _header + second.length + first.length,
          first,
        );
      await file.writeAsBytes(swapped);
      expect((await fetch(url, range: 'bytes=0-0')).status, 500);
      await service.seal(original);
      final fresh = await file.readAsBytes();
      fresh.setRange(_header, _header + first.length, first);
      await file.writeAsBytes(fresh);
      expect((await fetch(url, range: 'bytes=0-0')).status, 500);
    },
  );

  test(
    'multiple instances have separate ports and tokens; close is final',
    () async {
      final sealed = await service.seal(await input());
      final second = EncryptedAudio(managed, key);
      try {
        final url = await service.source(sealed);
        final other = await second.source(sealed);
        expect(Uri.parse(url).port, isNot(Uri.parse(other).port));
        expect(Uri.parse(url).path, isNot(Uri.parse(other).path));
        expect(
          (await fetch(
            Uri.parse(other).replace(path: Uri.parse(url).path).toString(),
          )).status,
          404,
        );
        await Future.wait([service.close(), service.close()]);
        await expectLater(fetch(url), throwsA(isA<SocketException>()));
        await expectLater(service.source(sealed), throwsStateError);
        await expectLater(service.seal(sealed), throwsStateError);
        expect((await fetch(other)).bytes, expected(0, 4097));
      } finally {
        await second.close();
      }
    },
  );
}
