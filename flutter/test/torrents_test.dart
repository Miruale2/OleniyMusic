import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oleniy_music/services/torrents.dart';
import 'package:path/path.dart' as p;

void main() {
  test('local Kubernetes seed downloads verified demo over peerwire', () async {
    final address = Platform.environment['OLENIY_TEST_SEED'];
    if (address == null) return;
    final service = TorrentService()
      ..localSeed = TorrentService.seedAddress(address);
    final directory = await Directory.systemTemp.createTemp(
      'oleniy-seed-test-',
    );
    try {
      final result = (await service.search('aurora')).single;
      final files = await service.download(result, directory);
      expect(files, hasLength(1));
      expect(
        await File(files.single).readAsBytes(),
        await File('assets/audio/aurora.mp3').readAsBytes(),
      );
    } finally {
      service.dispose();
      await directory.delete(recursive: true);
    }
  }, skip: Platform.environment['OLENIY_TEST_SEED'] == null);
  test(
    'search uses original endpoint, filters, deduplicates and sorts',
    () async {
      final first = 'a' * 40, second = 'b' * 40;
      Map<String, Object> item(
        String hash, {
        int category = 100,
        String id = '1',
        String title = 'Album',
        int seeders = 1,
        String size = '1048576',
      }) => {
        'id': id,
        'info_hash': hash,
        'category': '$category',
        'name': title,
        'seeders': '$seeders',
        'size': size,
      };
      final client = MockClient((request) async {
        expect(request.url.origin, 'https://apibay.org');
        expect(request.url.path, '/q.php');
        expect(request.url.queryParameters, {'q': 'a & b', 'cat': '100'});
        expect(request.followRedirects, isFalse);
        expect(request.headers['User-Agent'], 'OleniyMusic/0.5');
        return http.Response(
          jsonEncode([
            item(first.toUpperCase(), seeders: 2),
            item(first, seeders: 20),
            item(second, seeders: 9, title: 'x' * 450),
            item('c' * 40, category: 200),
            item('d' * 40, id: '0'),
            item('e' * 40, title: '  '),
            item('0' * 40),
            item('bad'),
            null,
          ]),
          200,
        );
      });
      final service = TorrentService(client: client);
      addTearDown(service.dispose);
      final results = await service.search(' a & b ');
      expect(results.map((r) => r.infoHash), [second, first]);
      expect(results.first.title.length, 400);
      expect(results.last.seeders, 2);
      expect(results.last.sizeLabel, '1.0 MiB');
    },
  );

  test('search bounds input and only inspects first 100 entries', () async {
    var requests = 0;
    final service = TorrentService(
      client: MockClient((_) async {
        requests++;
        return http.Response(
          jsonEncode(
            List.generate(
              101,
              (i) => {
                'id': '$i',
                'info_hash': i.toRadixString(16).padLeft(40, '0'),
                'category': 100,
                'name': 'Album',
                'seeders': -2,
                'size': -1,
              },
            ),
          ),
          200,
        );
      }),
    );
    addTearDown(service.dispose);
    await expectLater(service.search('x'), throwsArgumentError);
    await expectLater(service.search('x' * 201), throwsArgumentError);
    expect(requests, 0);
    final results = await service.search('ok');
    expect(results.length, 99);
    expect(results.first.seeders, 0);
    expect(results.first.sizeLabel, '0 B');
  });

  test(
    'search rejects HTTP errors, redirects, malformed JSON and body limit',
    () async {
      for (final response in [
        http.Response('[]', 503),
        http.Response('[]', 302, headers: {'location': 'https://example.org'}),
        http.Response('{}', 200),
        http.Response('bad', 200),
        http.Response('x' * (2 * 1024 * 1024 + 1), 200),
      ]) {
        final service = TorrentService(
          client: MockClient((_) async => response),
        );
        await expectLater(service.search('ok'), throwsFormatException);
        service.dispose();
      }
      final service = TorrentService(
        client: MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            Stream.fromIterable([
              List.filled(1024 * 1024, 32),
              List.filled(1024 * 1024 + 1, 32),
            ]),
            200,
          ),
        ),
      );
      addTearDown(service.dispose);
      await expectLater(service.search('ok'), throwsFormatException);
    },
  );

  test('cancel interrupts HTTP headers; service remains reusable', () async {
    final pending = Completer<http.Response>();
    var calls = 0;
    final service = TorrentService(
      client: MockClient((_) {
        calls++;
        return calls == 1
            ? pending.future
            : Future.value(http.Response('[]', 200));
      }),
    );
    addTearDown(service.dispose);
    final result = service.search('ok');
    final check = expectLater(
      result,
      throwsA(isA<TorrentCancelledException>()),
    );
    service.cancel();
    await check;
    pending.complete(http.Response('[]', 200));
    expect(await service.search('ok'), isEmpty);
    service.dispose();
    service.dispose();
    await expectLater(service.search('ok'), throwsStateError);
  });

  test('HTTP body idle timeout and cancellation are bounded', () async {
    final body = StreamController<List<int>>();
    final service = TorrentService(
      client: MockClient.streaming(
        (_, _) async => http.StreamedResponse(body.stream, 200),
      ),
      ioTimeout: const Duration(milliseconds: 80),
    );
    addTearDown(service.dispose);
    final future = service.search('ok');
    await expectLater(future, throwsA(isA<TimeoutException>()));
    await body.close();
  });

  test(
    'real UDP tracker + fragmented BEP9 + peerwire audio extraction',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final directory = await Directory.systemTemp.createTemp('torrent-test-');
      addTearDown(() => directory.delete(recursive: true));
      final service = fixture.service();
      addTearDown(service.dispose);
      final progress = <String>[];
      final files = await service.download(
        fixture.result,
        directory,
        onProgress: progress.add,
      );
      expect(files.length, 2);
      expect(p.basename(files[0]), 'first.MP3');
      expect(p.basename(files[1]), 'second.flac');
      expect(await File(files[0]).readAsBytes(), fixture.audio1);
      expect(await File(files[1]).readAsBytes(), fixture.audio2);
      expect(fixture.metadataRequests, greaterThan(1));
      expect(fixture.requestedPieces, {0, 1, 3});
      expect(fixture.maxOutstanding, greaterThan(1));
      expect(progress.last, contains('3 / 3'));
      expect(await directory.list().length, 1);
      expect(
        await directory
            .list(recursive: true)
            .any((f) => f.path.endsWith('pieces.download')),
        isFalse,
      );
      final again = await service.download(fixture.result, directory);
      expect(again.first, isNot(files.first));
      expect(await File(files.first).readAsBytes(), fixture.audio1);
    },
  );

  test(
    'HTTP manifest hashes original bytes, not re-encoded dictionaries',
    () async {
      final fixture = await _Fixture.create(unsortedInfo: true);
      addTearDown(fixture.close);
      final directory = await Directory.systemTemp.createTemp('torrent-test-');
      addTearDown(() => directory.delete(recursive: true));
      final service = fixture.service(manifest: true);
      addTearDown(service.dispose);
      final files = await service.download(fixture.result, directory);
      expect(await File(files.first).readAsBytes(), fixture.audio1);
      expect(fixture.metadataRequests, 0);
    },
  );

  test('corrupt piece never published; staging removed', () async {
    final fixture = await _Fixture.create(corruptPieces: true);
    addTearDown(fixture.close);
    final directory = await Directory.systemTemp.createTemp('torrent-test-');
    addTearDown(() => directory.delete(recursive: true));
    final sentinel = File(p.join(directory.path, 'existing.mp3'));
    await sentinel.writeAsString('keep');
    final service = fixture.service(manifest: true);
    addTearDown(service.dispose);
    await expectLater(
      service.download(fixture.result, directory),
      throwsFormatException,
    );
    expect(await sentinel.readAsString(), 'keep');
    expect(await directory.list().map((e) => p.basename(e.path)).toList(), [
      'existing.mp3',
    ]);
  });

  test('bad BEP9 metadata hash is rejected', () async {
    final fixture = await _Fixture.create(corruptMetadata: true);
    addTearDown(fixture.close);
    final directory = await Directory.systemTemp.createTemp('torrent-test-');
    addTearDown(() => directory.delete(recursive: true));
    final service = fixture.service();
    addTearDown(service.dispose);
    await expectLater(
      service.download(fixture.result, directory),
      throwsFormatException,
    );
    expect(await directory.list().toList(), isEmpty);
  });

  test('bad HTTP info hash fails before tracker discovery', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final directory = await Directory.systemTemp.createTemp('torrent-test-');
    addTearDown(() => directory.delete(recursive: true));
    final service = fixture.service(
      manifest: true,
      httpInfo: _b({'name': 'bad.mp3'}),
    );
    addTearDown(service.dispose);
    await expectLater(
      service.download(fixture.result, directory),
      throwsFormatException,
    );
    expect(fixture.announces, 0);
  });

  test(
    'unsafe names, private/v2 torrents and malformed bencode are rejected',
    () async {
      final payload = Uint8List.fromList([1, 2, 3]);
      Map<String, Object> info({String name = 'song.mp3'}) => {
        'name': name,
        'piece length': 16384,
        'pieces': sha1.convert(payload).bytes,
        'length': 3,
      };
      final cases = <Uint8List>[
        for (final name in [
          '../song.mp3',
          'C:evil.mp3',
          'NUL.mp3',
          'trailing. ',
          'a\\b.mp3',
          'a\x00.mp3',
        ])
          _b(info(name: name)),
        _b({...info(), 'private': 1}),
        _b({...info()}..remove('pieces')),
        _b({...info(), 'piece length': 5}),
        _b({...info(), 'length': 5 * 1024 * 1024 * 1024 * 1024}),
        _b({...info(), 'attr': 'l'}),
        _b(
          {
            ...info(),
            'files': [
              {
                'path': ['..', 'escape.mp3'],
                'length': 3,
              },
            ],
          }..remove('length'),
        ),
        _b(
          {
            ...info(),
            'files': [
              {
                'path': ['Song.mp3'],
                'length': 1,
              },
              {
                'path': ['song.mp3'],
                'length': 2,
              },
            ],
          }..remove('length'),
        ),
        _b(
          {
            ...info(),
            'files': [
              {
                'path': ['folder'],
                'length': 1,
              },
              {
                'path': ['folder', 'song.mp3'],
                'length': 2,
              },
            ],
          }..remove('length'),
        ),
        _b(info(name: 'readme.txt')),
        Uint8List.fromList(ascii.encode('d4:name1:a4:name1:be')),
        Uint8List.fromList(ascii.encode('d1:xi03ee')),
        Uint8List.fromList(ascii.encode('d1:x99999999:ae')),
        Uint8List.fromList(ascii.encode('d1:x${'l' * 40}${'e' * 40}e')),
      ];
      final directory = await Directory.systemTemp.createTemp('torrent-test-');
      addTearDown(() => directory.delete(recursive: true));
      for (final bytes in cases) {
        final hash = sha1.convert(bytes).toString();
        final service = TorrentService(
          client: MockClient(
            (_) async => http.Response.bytes(_torrent(bytes), 200),
          ),
          manifestUri: (_) => Uri.https('fixture.invalid', '/manifest'),
          trackers: [],
        );
        await expectLater(
          service.download(_result(hash), directory),
          throwsFormatException,
          reason: 'case ${cases.indexOf(bytes)}',
        );
        service.dispose();
      }
      expect(await directory.list().toList(), isEmpty);
    },
  );

  test('public tracker defaults reject loopback peers', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final directory = await Directory.systemTemp.createTemp('torrent-test-');
    addTearDown(() => directory.delete(recursive: true));
    final service = TorrentService(trackers: [fixture.trackerUri]);
    addTearDown(service.dispose);
    await expectLater(
      service.download(fixture.result, directory),
      throwsFormatException,
    );
    expect(fixture.announces, 0);
    expect(fixture.connections, 0);
    expect(TorrentService.defaultTrackers.map((u) => u.host), [
      'tracker.opentrackr.org',
      'open.stealth.si',
      'tracker.torrent.eu.org',
      'exodus.desync.com',
    ]);
  });

  test(
    'cancel stalled TCP, reject concurrent download, and reuse service',
    () async {
      final fixture = await _Fixture.create(stall: true);
      addTearDown(fixture.close);
      final directory = await Directory.systemTemp.createTemp('torrent-test-');
      addTearDown(() => directory.delete(recursive: true));
      final service = fixture.service(manifest: true);
      addTearDown(service.dispose);
      final future = service.download(fixture.result, directory);
      final check = expectLater(
        future,
        throwsA(isA<TorrentCancelledException>()),
      );
      await fixture.connected.future;
      await expectLater(
        service.download(fixture.result, directory),
        throwsStateError,
      );
      service.cancel();
      await check.timeout(const Duration(seconds: 1));
      expect(await directory.list().toList(), isEmpty);
      fixture.stall = false;
      expect(await service.download(fixture.result, directory), hasLength(2));
    },
  );

  test('cancel from progress removes partial files and closes peers', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final directory = await Directory.systemTemp.createTemp('torrent-test-');
    addTearDown(() => directory.delete(recursive: true));
    final service = fixture.service();
    addTearDown(service.dispose);
    await expectLater(
      service.download(
        fixture.result,
        directory,
        onProgress: (text) {
          if (text.startsWith('P2P')) service.cancel();
        },
      ),
      throwsA(isA<TorrentCancelledException>()),
    );
    expect(await directory.list().toList(), isEmpty);
  });

  test('download deadline closes stalled metadata peers', () async {
    final fixture = await _Fixture.create(stall: true);
    addTearDown(fixture.close);
    final directory = await Directory.systemTemp.createTemp('torrent-test-');
    addTearDown(() => directory.delete(recursive: true));
    final service = TorrentService(
      trackers: [fixture.trackerUri],
      allowLocalPeers: true,
      ioTimeout: const Duration(seconds: 2),
      downloadTimeout: const Duration(milliseconds: 120),
    );
    addTearDown(service.dispose);
    await expectLater(
      service.download(fixture.result, directory),
      throwsA(isA<TimeoutException>()),
    );
    expect(await directory.list().toList(), isEmpty);
  });

  test('UDP tracker timeout and transaction mismatch do not hang', () async {
    final tracker = await RawDatagramSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    tracker.listen((event) {
      if (event != RawSocketEvent.read) return;
      final packet = tracker.receive();
      if (packet == null) return;
      final bad = Uint8List(16);
      ByteData.sublistView(bad).setUint32(4, 123);
      tracker.send(bad, packet.address, packet.port);
    });
    addTearDown(tracker.close);
    final directory = await Directory.systemTemp.createTemp('torrent-test-');
    addTearDown(() => directory.delete(recursive: true));
    final service = TorrentService(
      trackers: [Uri.parse('udp://127.0.0.1:${tracker.port}')],
      allowLocalPeers: true,
      ioTimeout: const Duration(milliseconds: 80),
    );
    addTearDown(service.dispose);
    await expectLater(
      service.download(_result('a' * 40), directory),
      throwsFormatException,
    );
  });

  test(
    'real HTTP manifest transport and four-peer corruption recovery',
    () async {
      final fixture = await _Fixture.create(peerCount: 4, badFirstPeer: true);
      addTearDown(fixture.close);
      final directory = await Directory.systemTemp.createTemp('torrent-test-');
      addTearDown(() => directory.delete(recursive: true));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var requests = 0;
      server.listen((request) async {
        requests++;
        expect(request.uri.path, '/fixture.torrent');
        request.response.headers.contentType = ContentType(
          'application',
          'x-bittorrent',
        );
        request.response.add(_torrent(fixture.info));
        await request.response.close();
      });
      final service = TorrentService(
        trackers: [fixture.trackerUri],
        allowLocalPeers: true,
        maxPeerFailures: 3,
        manifestUri: (_) =>
            Uri.parse('http://127.0.0.1:${server.port}/fixture.torrent'),
      );
      addTearDown(service.dispose);
      final files = await service.download(fixture.result, directory);
      expect(await File(files.first).readAsBytes(), fixture.audio1);
      expect(await File(files.last).readAsBytes(), fixture.audio2);
      expect(requests, 1);
      expect(fixture.metadataRequests, 0);
      expect(fixture.connections, greaterThan(3));
      expect(fixture.maxConnections, lessThanOrEqualTo(4));
      expect(fixture.maxConnections, greaterThan(1));
    },
  );

  test(
    'races bounded BEP9 peers and downloads with independent writers',
    () async {
      final fixture = await _Fixture.create(peerCount: 4);
      addTearDown(fixture.close);
      final directory = await Directory.systemTemp.createTemp('torrent-test-');
      addTearDown(() => directory.delete(recursive: true));
      final service = fixture.service();
      addTearDown(service.dispose);
      final files = await service.download(fixture.result, directory);
      expect(await File(files.first).readAsBytes(), fixture.audio1);
      expect(await File(files.last).readAsBytes(), fixture.audio2);
      expect(fixture.metadataRequests, greaterThanOrEqualTo(2));
    },
  );

  test('metadata deadline and dispose interrupt active operations', () async {
    final fixture = await _Fixture.create(stall: true);
    addTearDown(fixture.close);
    final directory = await Directory.systemTemp.createTemp('torrent-test-');
    addTearDown(() => directory.delete(recursive: true));
    final service = TorrentService(
      trackers: [fixture.trackerUri],
      allowLocalPeers: true,
      metadataTimeout: const Duration(milliseconds: 80),
    );
    addTearDown(service.dispose);
    await expectLater(
      service.download(fixture.result, directory),
      throwsA(isA<TimeoutException>()),
    );
    final future = service.download(fixture.result, directory);
    final check = expectLater(
      future,
      throwsA(isA<TorrentCancelledException>()),
    );
    service.dispose();
    await check;
    await expectLater(
      service.download(fixture.result, directory),
      throwsStateError,
    );
    expect(await directory.list().toList(), isEmpty);
  });

  test(
    'oversized peer frame rejected without allocating its declared length',
    () async {
      final fixture = await _Fixture.create(oversizedFrame: true);
      addTearDown(fixture.close);
      final directory = await Directory.systemTemp.createTemp('torrent-test-');
      addTearDown(() => directory.delete(recursive: true));
      final service = fixture.service();
      addTearDown(service.dispose);
      await expectLater(
        service.download(fixture.result, directory),
        throwsFormatException,
      );
      expect(await directory.list().toList(), isEmpty);
    },
  );
}

TorrentResult _result(String hash) => TorrentResult(
  title: 'Fixture',
  infoHash: hash,
  seeders: 1,
  sizeLabel: '80 KiB',
);

Uint8List _b(Object item, {bool sort = true}) {
  if (item is int) return Uint8List.fromList(ascii.encode('i${item}e'));
  if (item is String) {
    return _b(utf8.encode(item));
  }
  if (item is List<int>) {
    return Uint8List.fromList([...ascii.encode('${item.length}:'), ...item]);
  }
  if (item is List) {
    return Uint8List.fromList([
      108,
      ...item.expand((e) => _b(e as Object)),
      101,
    ]);
  }
  final map = item as Map<String, Object>;
  final keys = map.keys.toList();
  if (sort) keys.sort();
  return Uint8List.fromList([
    100,
    for (final key in keys) ...[..._b(key), ..._b(map[key]!)],
    101,
  ]);
}

Uint8List _torrent(Uint8List info) =>
    Uint8List.fromList([...ascii.encode('d4:info'), ...info, 101]);

class _Fixture {
  late ServerSocket tcp;
  final List<ServerSocket> servers = [];
  int activeConnections = 0;
  int maxConnections = 0;
  late RawDatagramSocket udp;
  final List<Socket> sockets = [];
  final List<Future<void>> handlers = [];
  late Uint8List info;
  late Uint8List payload;
  late Uint8List audio1;
  late Uint8List audio2;
  late Uint8List hash;
  bool corruptPieces;
  bool corruptMetadata;
  bool stall;
  bool oversizedFrame;
  int metadataRequests = 0;
  int announces = 0;
  int connections = 0;
  int maxOutstanding = 0;
  final Set<int> requestedPieces = {};
  final connected = Completer<void>();

  _Fixture({
    this.corruptPieces = false,
    this.corruptMetadata = false,
    this.stall = false,
    this.oversizedFrame = false,
  });

  static Future<_Fixture> create({
    bool corruptPieces = false,
    bool corruptMetadata = false,
    bool stall = false,
    bool unsortedInfo = false,
    bool oversizedFrame = false,
    int peerCount = 1,
    bool badFirstPeer = false,
  }) async {
    final f = _Fixture(
      corruptPieces: corruptPieces,
      corruptMetadata: corruptMetadata,
      stall: stall,
      oversizedFrame: oversizedFrame,
    );
    f.audio1 = Uint8List.fromList(List.generate(40000, (i) => i % 251));
    f.audio2 = Uint8List.fromList(List.generate(1000, (i) => i % 127));
    // 32768-byte pieces: audio spans 0/1 and 3; piece 2 is not audio.
    f.payload = Uint8List.fromList([
      ...f.audio1,
      ...List.filled(3 * 32768 - f.audio1.length, 42),
      ...f.audio2,
    ]);
    f.info = _b({
      'pieces': [
        for (var i = 0; i < f.payload.length; i += 32768)
          ...sha1
              .convert(f.payload.sublist(i, min(i + 32768, f.payload.length)))
              .bytes,
      ],
      'piece length': 32768,
      'name': 'Fixture',
      'files': [
        {
          'length': f.audio1.length,
          'path': ['disc', 'first.MP3'],
        },
        {
          'length': 3 * 32768 - f.audio1.length,
          'path': ['cover.bin'],
        },
        {
          'length': f.audio2.length,
          'path': ['second.flac'],
        },
      ],
      // Force multiple BEP9 chunks, including binary non-UTF8 bytes.
      'padding': List<int>.filled(17000, 255),
    }, sort: !unsortedInfo);
    f.hash = Uint8List.fromList(sha1.convert(f.info).bytes);
    for (var i = 0; i < peerCount; i++) {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      f.servers.add(server);
      final badPeer = badFirstPeer && i == 0;
      server.listen((socket) {
        f.sockets.add(socket);
        f.handlers.add(f._serve(socket, badPeer: badPeer));
      });
    }
    f.tcp = f.servers.first;
    f.udp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    f.udp.listen((event) {
      if (event != RawSocketEvent.read) return;
      final packet = f.udp.receive();
      if (packet == null) return;
      final request = ByteData.sublistView(packet.data);
      final action = request.getUint32(8);
      final tx = request.getUint32(12);
      if (action == 0) {
        expect(packet.data.length, 16);
        expect(request.getUint64(0), 0x41727101980);
        final reply = Uint8List(16);
        ByteData.sublistView(reply)
          ..setUint32(4, tx)
          ..setUint64(8, 99);
        f.udp.send(reply, packet.address, packet.port);
      } else {
        expect(action, 1);
        expect(packet.data.length, 98);
        expect(packet.data.sublist(16, 36), f.hash);
        expect(request.getUint32(80), 2);
        expect(request.getInt32(92), 80);
        f.announces++;
        final reply = Uint8List(20 + 6 * f.servers.length);
        ByteData.sublistView(reply)
          ..setUint32(0, 1)
          ..setUint32(4, tx)
          ..setUint32(8, 60);
        for (var i = 0; i < f.servers.length; i++) {
          reply.setRange(20 + i * 6, 24 + i * 6, [127, 0, 0, 1]);
          ByteData.sublistView(reply).setUint16(24 + i * 6, f.servers[i].port);
        }
        f.udp.send(reply, packet.address, packet.port);
      }
    });
    return f;
  }

  Uri get trackerUri => Uri.parse('udp://127.0.0.1:${udp.port}');
  TorrentResult get result => _result(sha1.convert(info).toString());

  TorrentService service({bool manifest = false, Uint8List? httpInfo}) =>
      TorrentService(
        trackers: [trackerUri],
        allowLocalPeers: true,
        maxPeerFailures: 2,
        ioTimeout: const Duration(seconds: 1),
        metadataTimeout: const Duration(seconds: 3),
        manifestUri: manifest
            ? (_) => Uri.https('fixture.invalid', '/manifest')
            : null,
        client: MockClient((request) async {
          expect(request.url.toString(), 'https://fixture.invalid/manifest');
          return http.Response.bytes(_torrent(httpInfo ?? info), 200);
        }),
      );

  Future<void> _serve(Socket socket, {bool badPeer = false}) async {
    unawaited(
      socket.done.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    final input = _Reader(socket);
    void send(int id, List<int> bytes) {
      final header = Uint8List(5);
      ByteData.sublistView(header).setUint32(0, bytes.length + 1);
      header[4] = id;
      // Split headers and payloads, including inside BEP9 dictionaries.
      socket.add(header.sublist(0, 2));
      socket.add(header.sublist(2));
      for (var i = 0; i < bytes.length; i += 173) {
        socket.add(bytes.sublist(i, min(i + 173, bytes.length)));
      }
    }

    try {
      connections++;
      activeConnections++;
      maxConnections = max(maxConnections, activeConnections);
      if (!connected.isCompleted) connected.complete();
      final handshake = await input.read(68);
      expect(handshake.sublist(28, 48), hash);
      if (stall) {
        await input.read(1);
        return;
      }
      socket.add(handshake.sublist(0, 17));
      socket.add(handshake.sublist(17));
      if (oversizedFrame) {
        final header = Uint8List(4);
        ByteData.sublistView(header).setUint32(0, 0x7fffffff);
        socket.add(header);
        await socket.flush();
        return;
      }
      send(20, [
        0,
        ..._b({
          'm': {'ut_metadata': 7},
          'metadata_size': info.length,
        }),
      ]);
      send(5, [0xf0]);
      send(1, []);
      final blocks = <Uint8List>[];
      void flushBlocks() {
        maxOutstanding = max(maxOutstanding, blocks.length);
        // Replies may be out of order and duplicates are legal.
        for (final block in blocks.reversed) {
          send(7, block);
        }

        blocks.clear();
      }

      while (true) {
        final length = ByteData.sublistView(await input.read(4)).getUint32(0);
        if (length == 0) continue;
        final message = await input.read(length);
        if (message[0] == 20 && message[1] == 7) {
          // Fixture requests have the deterministic encoder's small header.
          final text = ascii.decode(message.sublist(2));
          final piece = int.parse(
            RegExp(r'5:piecei([0-9]+)e').firstMatch(text)!.group(1)!,
          );
          metadataRequests++;
          final chunk = info.sublist(
            piece * 16384,
            min((piece + 1) * 16384, info.length),
          );
          if (corruptMetadata) chunk[0] ^= 1;
          send(20, [
            1,
            ..._b({'msg_type': 1, 'piece': piece, 'total_size': info.length}),
            ...chunk,
          ]);
        } else if (message[0] == 6) {
          final request = ByteData.sublistView(message, 1);
          final index = request.getUint32(0);
          final begin = request.getUint32(4);
          final count = request.getUint32(8);
          requestedPieces.add(index);
          expect(count, lessThanOrEqualTo(16384));
          final block = Uint8List(8 + count);
          ByteData.sublistView(block)
            ..setUint32(0, index)
            ..setUint32(4, begin);
          block.setRange(8, block.length, payload, index * 32768 + begin);
          if (corruptPieces || badPeer) block[8] ^= 1;
          blocks.add(block);
          final pieceSize = min(32768, payload.length - index * 32768);
          if (begin + count == pieceSize) flushBlocks();
        }
      }
    } on SocketException {
      // Client closes peers on completion, bad hashes, deadlines or cancel.
    } on StateError {
      // EOF from fixture reader.
    } finally {
      activeConnections--;
      socket.destroy();
      await input.close();
    }
  }

  Future<void> close() async {
    udp.close();
    for (final server in servers) {
      await server.close();
    }
    for (final socket in sockets) {
      socket.destroy();
    }
    await Future.wait(handlers);
  }
}

class _Reader {
  final StreamIterator<Uint8List> input;
  Uint8List chunk = Uint8List(0);
  int offset = 0;
  _Reader(Socket socket) : input = StreamIterator(socket);
  Future<Uint8List> read(int count) async {
    final out = Uint8List(count);
    var written = 0;
    while (written < count) {
      if (offset == chunk.length) {
        if (!await input.moveNext()) throw StateError('EOF');
        chunk = input.current;
        offset = 0;
      }
      final length = min(count - written, chunk.length - offset);
      out.setRange(written, written + length, chunk, offset);
      offset += length;
      written += length;
    }
    return out;
  }

  Future<void> close() => input.cancel();
}
