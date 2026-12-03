import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

/// Search metadata; downloading is always an explicit separate operation.
class TorrentResult {
  final String title;
  final String infoHash;
  final int seeders;
  final String sizeLabel;
  final Uri? seedOrigin;

  const TorrentResult({
    required this.title,
    required this.infoHash,
    required this.seeders,
    required this.sizeLabel,
    this.seedOrigin,
  });
}

class TorrentCancelledException implements Exception {
  const TorrentCancelledException();

  @override
  String toString() => 'Torrent operation cancelled';
}

/// A bounded, download-only BEP 15/10/9/3 client, matching the Kotlin engine.
///
/// No DHT, PEX, uTP, seeding, private torrents, or BitTorrent v2-only support.
/// Uses the original APIBay endpoint and four UDP trackers by default. An
/// optional [manifestUri] can supply a caller-approved HTTP(S) .torrent source;
/// the original Kotlin implementation has no HTTP manifest endpoint to copy.
/// All metadata and audio pieces are hash checked regardless of their source.
class TorrentService {
  Uri? localSeed;
  static final Uri searchEndpoint = Uri.https('apibay.org', '/q.php');
  static final List<Uri> defaultTrackers = List.unmodifiable([
    Uri.parse('udp://tracker.opentrackr.org:1337'),
    Uri.parse('udp://open.stealth.si:80'),
    Uri.parse('udp://tracker.torrent.eu.org:451'),
    Uri.parse('udp://exodus.desync.com:6969'),
  ]);

  final http.Client _client;
  final bool _ownsClient;
  final List<Uri> _trackers;
  final Uri? Function(TorrentResult)? manifestUri;
  final Duration ioTimeout;
  final Duration metadataTimeout;
  final Duration downloadTimeout;
  final int maxPeerFailures;
  final bool _allowLocalPeers;
  final Set<_Operation> _operations = {};
  final Random _random = Random.secure();
  late final Uint8List _peerId = Uint8List.fromList([
    ...ascii.encode('-OM0600-'),
    ...List.generate(12, (_) => _random.nextInt(256)),
  ]);
  bool _disposed = false;
  bool _downloading = false;

  /// [trackers] and [manifestUri] are explicit source overrides, also useful for
  /// deterministic fixtures. Never enable [allowLocalPeers] for public trackers.
  /// The supplied HTTP client remains owned by its caller.
  TorrentService({
    http.Client? client,
    List<Uri>? trackers,
    this.manifestUri,
    this.ioTimeout = const Duration(seconds: 6),
    this.metadataTimeout = const Duration(seconds: 90),
    this.downloadTimeout = const Duration(hours: 6),
    this.maxPeerFailures = 40,
    bool allowLocalPeers = false,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null,
       _trackers = List.unmodifiable(trackers ?? defaultTrackers),
       _allowLocalPeers = allowLocalPeers {
    if (ioTimeout <= Duration.zero ||
        metadataTimeout <= Duration.zero ||
        downloadTimeout <= Duration.zero ||
        maxPeerFailures < 1 ||
        maxPeerFailures > 40 ||
        _trackers.length > 16) {
      throw ArgumentError('Invalid torrent limits');
    }
    for (final tracker in _trackers) {
      if (tracker.scheme != 'udp' ||
          tracker.host.isEmpty ||
          !tracker.hasPort ||
          tracker.port < 1 ||
          tracker.port > 65535) {
        throw ArgumentError('Expected a UDP tracker with a valid port');
      }
    }
  }

  Future<List<TorrentResult>> search(String query) async {
    query = query.trim();
    if (query.length < 2 || query.length > 200) {
      throw ArgumentError('Введите от 2 до 200 символов');
    }
    final op = _begin(const Duration(seconds: 25));
    try {
      final seed = localSeed;
      if (seed != null) {
        final bytes = await _get(
          seed.resolve('/v1/search').replace(queryParameters: {'q': query}),
          2 * 1024 * 1024,
          op,
        );
        final data = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
        return (data['items'] as List).take(100).map((raw) {
          final row = raw as Map<String, dynamic>;
          final hash = '${row['info_hash']}';
          _require(_validHash(hash), 'Invalid local seed hash');
          return TorrentResult(
            title: '${row['title']}',
            infoHash: hash,
            seeders: 1,
            sizeLabel: _sizeLabel(row['bytes'] as int),
            seedOrigin: seed,
          );
        }).toList();
      }
      final bytes = await _get(
        searchEndpoint.replace(queryParameters: {'q': query, 'cat': '100'}),
        2 * 1024 * 1024,
        op,
        accept: 'application/json',
      );
      final json = jsonDecode(utf8.decode(bytes));
      _require(json is List, 'Invalid torrent search response');
      final items = <String, TorrentResult>{};
      for (final raw in (json as List).take(100)) {
        if (raw is! Map) continue;
        final hash = '${raw['info_hash'] ?? ''}'.toLowerCase();
        final id = '${raw['id'] ?? ''}';
        final category = int.tryParse('${raw['category']}') ?? 0;
        final title = '${raw['name'] ?? ''}';
        if (!RegExp(r'^[0-9]{1,20}$').hasMatch(id) ||
            id == '0' ||
            !_validHash(hash) ||
            category < 100 ||
            category > 199 ||
            title.trim().isEmpty) {
          continue;
        }
        items.putIfAbsent(
          hash,
          () => TorrentResult(
            title: title.substring(0, min(400, title.length)),
            infoHash: hash,
            seeders: max(0, int.tryParse('${raw['seeders']}') ?? 0),
            sizeLabel: _sizeLabel(max(0, int.tryParse('${raw['size']}') ?? 0)),
          ),
        );
      }
      return items.values.toList()
        ..sort((a, b) => b.seeders.compareTo(a.seeders));
    } finally {
      _end(op);
    }
  }

  /// Returns absolute paths to original audio bytes, without transcoding.
  ///
  /// Writes to a unique staging directory, then publishes a unique subdirectory
  /// of [destination] only on success. Existing files are never overwritten.
  /// A service allows one download at a time; searches may run concurrently.
  Future<List<String>> download(
    TorrentResult result,
    Directory destination, {
    void Function(String)? onProgress,
  }) async {
    _checkAlive();
    if (_downloading) throw StateError('A torrent download is already running');
    if (!_validHash(result.infoHash.toLowerCase())) {
      throw ArgumentError('Нужен BitTorrent v1 info-hash');
    }
    _downloading = true;
    final op = _begin(downloadTimeout);
    Directory? staging;
    RandomAccessFile? data;
    try {
      final hash = _unhex(result.infoHash);
      void progress(String text) {
        op.check();
        onProgress?.call(text);
        op.check();
      }

      final local = result.seedOrigin;
      _require(
        local == null || local == localSeed,
        'Локальный источник изменился. Повтори поиск',
      );
      final uri =
          local?.resolve('/v1/torrents/${result.infoHash}') ??
          manifestUri?.call(result);
      _Manifest? manifest;
      if (uri != null) {
        progress('Получение HTTP torrent-метаданных');
        final bytes = await _get(uri, 8 * 1024 * 1024, op);
        manifest = _Manifest.parse(_torrentInfo(bytes), hash);
      }
      progress('Поиск пиров на torrent-трекерах');
      final peers = local != null
          ? await _seedPeers(local, result.infoHash, op)
          : (await Future.wait(
              _trackers.map((tracker) async {
                try {
                  return await _announce(tracker, hash, op);
                } catch (_) {
                  op.check();
                  return <_Peer>[];
                }
              }),
            )).expand((list) => list).toSet().take(100).toList();
      op.check();
      _require(
        peers.isNotEmpty,
        'Нет доступных пиров. Нужны сиды и доступ к UDP-трекерам',
      );
      if (manifest == null) {
        progress('Получение torrent-метаданных · пиров ${peers.length}');
        manifest = await _metadata(peers, hash, op);
      }
      op.check();
      await destination.create(recursive: true);
      final root = Directory(await destination.resolveSymbolicLinks());
      staging = await root.createTemp('.torrent-');
      op.check();
      final piecesFile = File(p.join(staging.path, 'pieces.download'));
      data = await piecesFile.open(mode: FileMode.write);
      await data.truncate(manifest.size);
      final needed = SplayTreeSet<int>();
      for (final file in manifest.audioFiles) {
        for (
          var i = file.offset ~/ manifest.pieceLength;
          i <= (file.offset + file.length - 1) ~/ manifest.pieceLength;
          i++
        ) {
          needed.add(i);
        }
      }
      // At most four piece buffers (each <= 4 MiB). Peer workers return their
      // verified piece to a single writer: no shared seek/write races.
      final queue = Queue<int>.of(needed);
      final verified = <int>{};
      var writing = Future<void>.value();
      final activeManifest = manifest;
      final output = data;
      Future<void> worker(int workerIndex) async {
        var peerIndex = workerIndex;
        var failures = 0;
        _PeerWire? wire;
        try {
          while (queue.isNotEmpty && failures < maxPeerFailures) {
            op.check();
            final index = queue.removeFirst();
            Uint8List bytes;
            try {
              wire ??= await _PeerWire.connect(
                peers[peerIndex % peers.length],
                hash,
                _peerId,
                op,
                ioTimeout,
              );
              bytes = await wire.piece(index, activeManifest.length(index));
              _require(
                activeManifest.verifies(index, bytes),
                'SHA-1 куска не совпадает',
              );
            } catch (_) {
              op.check();
              failures++;
              peerIndex++;
              wire?.close();
              wire = null;
              queue.addLast(index);
              continue;
            }
            // Keep file and callback failures outside the peer-retry handler.
            final previous = writing;
            final write = () async {
              await previous;
              op.check();
              await output.setPosition(index * activeManifest.pieceLength);
              await output.writeFrom(bytes);
              verified.add(index);
              progress(
                'P2P · ${verified.length} / ${needed.length} '
                'проверенных кусков · до 4 пиров',
              );
            }();
            // Observe the chain even if this worker is cancelled while waiting.
            writing = write.then<void>(
              (_) {},
              onError: (Object _, StackTrace _) {},
            );
            await write;
          }
        } finally {
          wire?.close();
        }
      }

      final workers = List.generate(min(4, peers.length), (index) async {
        try {
          await worker(index);
        } catch (error) {
          op.cancel(error);
          rethrow;
        }
      });
      await Future.wait(
        workers,
      ); // Wait for every writer before closing its file.
      op.check();
      _require(
        verified.length == needed.length,
        'Пиры недоступны или не отдали все куски с верным SHA-1',
      );
      final audioRoot = await Directory(p.join(staging.path, 'audio')).create();
      final relativePaths = <String>[];
      final buffer = Uint8List(64 * 1024);
      for (final file in manifest.audioFiles) {
        op.check();
        final relative = p.joinAll(file.parts);
        final target = File(p.join(audioRoot.path, relative));
        await target.parent.create(recursive: true);
        final sink = await target.open(mode: FileMode.write);
        try {
          await data.setPosition(file.offset);
          var remaining = file.length;
          while (remaining > 0) {
            op.check();
            final count = await data.readInto(
              buffer,
              0,
              min(buffer.length, remaining),
            );
            _require(count > 0, 'Unexpected end of verified piece file');
            await sink.writeFrom(buffer, 0, count);
            remaining -= count;
          }
        } finally {
          await sink.close();
        }
        relativePaths.add(relative);
      }
      await data.close();
      data = null;
      await piecesFile.delete();
      op.check();
      // Reuse the random staging suffix for a collision-free final directory.
      final finalPath = p.join(
        root.path,
        'torrent-${result.infoHash.toLowerCase()}-${p.basename(staging.path).substring(9)}',
      );
      _require(
        !await FileSystemEntity.isFile(finalPath) &&
            await FileSystemEntity.type(finalPath, followLinks: false) ==
                FileSystemEntityType.notFound,
        'Output directory already exists',
      );
      await staging.rename(finalPath);
      staging = null;
      return relativePaths
          .map((path) => p.join(finalPath, 'audio', path))
          .toList();
    } finally {
      try {
        await data?.close();
      } finally {
        try {
          if (staging != null) await staging.delete(recursive: true);
        } finally {
          _downloading = false;
          _end(op);
        }
      }
    }
  }

  static Uri? seedAddress(String value) {
    if (value.trim().isEmpty) return null;
    final uri = Uri.parse(value.trim());
    if (!['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      throw ArgumentError(
        'Нужен HTTP(S)-адрес локального P2P-сервера без пути',
      );
    }
    return uri.replace(path: '');
  }

  Future<List<_Peer>> _seedPeers(Uri origin, String hash, _Operation op) async {
    final data =
        jsonDecode(
              utf8.decode(
                await _get(origin.resolve('/v1/peers/$hash'), 4096, op),
              ),
            )
            as Map<String, dynamic>;
    final port = data['port'] as int;
    _require(port > 0 && port <= 65535, 'Invalid seed port');
    final hosts = await op
        .wait(
          InternetAddress.lookup(origin.host, type: InternetAddressType.IPv4),
        )
        .timeout(ioTimeout);
    _require(hosts.isNotEmpty, 'P2P-сервер не найден');
    // Private peers allowed only at the exact user-configured seed host, never tracker responses.
    return hosts.take(4).map((host) => _Peer(host, port)).toList();
  }

  /// Cancels every currently active search/download; the service can be reused.
  void cancel() {
    for (final op in _operations.toList()) {
      op.cancel(const TorrentCancelledException());
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    cancel();
    if (_ownsClient) _client.close();
  }

  void _checkAlive() {
    if (_disposed) throw StateError('TorrentService is disposed');
  }

  _Operation _begin(Duration timeout) {
    _checkAlive();
    final op = _Operation(timeout);
    _operations.add(op);
    return op;
  }

  void _end(_Operation op) {
    op.close();
    _operations.remove(op);
  }

  Future<Uint8List> _get(
    Uri uri,
    int limit,
    _Operation op, {
    String accept = 'application/x-bittorrent',
  }) async {
    _require(
      (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty &&
          !uri.hasFragment,
      'Expected an HTTP(S) metadata URL',
    );
    final abort = Completer<void>();
    void stop() {
      if (!abort.isCompleted) abort.complete();
    }

    op.add(stop);
    StreamIterator<List<int>>? input;
    try {
      final request =
          http.AbortableRequest('GET', uri, abortTrigger: abort.future)
            ..followRedirects = false
            ..headers.addAll({
              'Accept': accept,
              'User-Agent': 'OleniyMusic/0.5',
            });
      final response = await op.wait(_client.send(request)).timeout(ioTimeout);
      _require(
        response.statusCode >= 200 && response.statusCode < 300,
        'Torrent HTTP ${response.statusCode}',
      );
      _require(
        response.contentLength == null || response.contentLength! <= limit,
        'Слишком большой ответ torrent-сервера',
      );
      input = StreamIterator(response.stream);
      final bytes = BytesBuilder(copy: false);
      while (await op.wait(input.moveNext()).timeout(ioTimeout)) {
        op.check();
        _require(
          bytes.length + input.current.length <= limit,
          'Слишком большой ответ torrent-сервера',
        );
        bytes.add(input.current);
      }
      return bytes.takeBytes();
    } finally {
      stop();
      // Do not let an uncooperative injected stream prevent cancellation.
      unawaited(
        input?.cancel().catchError((Object _) {}) ?? Future<void>.value(),
      );
      op.remove(stop);
    }
  }

  Future<List<_Peer>> _announce(
    Uri tracker,
    Uint8List hash,
    _Operation op,
  ) async {
    final addresses = await op
        .wait(
          InternetAddress.lookup(tracker.host, type: InternetAddressType.IPv4),
        )
        .timeout(ioTimeout);
    final allowed = addresses.where(
      (a) => _allowLocalPeers || _publicIPv4(a.rawAddress),
    );
    if (allowed.isEmpty) return [];
    final address = allowed.first;
    final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    void stop() => socket.close();
    final events = StreamIterator(socket);
    try {
      op.add(stop);
      Future<Uint8List> exchange(Uint8List request, int tx, int action) async {
        _require(
          socket.send(request, address, tracker.port) == request.length,
          'UDP tracker send failed',
        );
        final deadline = Stopwatch()..start();
        for (var messages = 0; messages < 32; messages++) {
          final remaining = ioTimeout - deadline.elapsed;
          if (remaining <= Duration.zero) {
            throw TimeoutException('UDP tracker timed out');
          }
          if (!await op.wait(events.moveNext()).timeout(remaining)) {
            throw const SocketException('UDP tracker closed');
          }
          if (events.current != RawSocketEvent.read) continue;
          final packet = socket.receive();
          if (packet == null ||
              packet.address != address ||
              packet.port != tracker.port) {
            continue;
          }
          final bytes = packet.data;
          if (bytes.length < 8 || _u32(bytes, 4) != tx) continue;
          _require(_u32(bytes, 0) == action, 'Invalid UDP tracker action');
          return bytes;
        }
        throw const FormatException('Too many unrelated tracker packets');
      }

      final tx = _random.nextInt(0x100000000);
      final connect = Uint8List(16);
      final c = ByteData.sublistView(connect);
      c.setUint64(0, 0x41727101980);
      c.setUint32(12, tx);
      final connection = await exchange(connect, tx, 0);
      _require(connection.length >= 16, 'Truncated tracker connect response');
      final announceTx = _random.nextInt(0x100000000);
      final request = Uint8List(98);
      request.setRange(0, 8, connection, 8);
      final a = ByteData.sublistView(request);
      a.setUint32(8, 1);
      a.setUint32(12, announceTx);
      request.setRange(16, 36, hash);
      request.setRange(36, 56, _peerId);
      a.setUint64(64, 1); // left unknown until metadata, as in Kotlin.
      a.setUint32(80, 2); // started
      a.setUint32(88, _random.nextInt(0x100000000));
      a.setInt32(92, 80);
      a.setUint16(96, 6881); // Download-only: no listening TCP port.
      final response = await exchange(request, announceTx, 1);
      _require(
        response.length >= 20 && (response.length - 20) % 6 == 0,
        'Malformed compact peer list',
      );
      final peers = <_Peer>{};
      for (var i = 20; i < response.length && peers.length < 100; i += 6) {
        final ip = Uint8List.sublistView(response, i, i + 4);
        final port = ByteData.sublistView(response).getUint16(i + 4);
        if (port > 0 && (_allowLocalPeers || _publicIPv4(ip))) {
          peers.add(_Peer(InternetAddress.fromRawAddress(ip), port));
        }
      }
      return peers.toList();
    } finally {
      socket.close();
      await events.cancel();
      op.remove(stop);
    }
  }

  Future<_Manifest> _metadata(
    List<_Peer> peers,
    Uint8List hash,
    _Operation parent,
  ) async {
    final op = _Operation(metadataTimeout);
    void stop() =>
        op.cancel(parent.reason ?? const TorrentCancelledException());
    parent.add(stop);
    final result = Completer<_Manifest>();
    var remaining = min(16, peers.length);
    final jobs = peers.take(16).map((peer) async {
      _PeerWire? wire;
      try {
        wire = await _PeerWire.connect(peer, hash, _peerId, op, ioTimeout);
        final manifest = _Manifest.parse(await wire.metadata(), hash);
        if (!result.isCompleted) result.complete(manifest);
      } catch (_) {
        // Other peers may have valid metadata; the group deadline is bounded.
      } finally {
        wire?.close();
        if (--remaining == 0 && !result.isCompleted) {
          result.completeError(
            const FormatException('Пиры не отдали подходящие метаданные'),
          );
        }
      }
    }).toList();
    try {
      return await op.wait(result.future);
    } finally {
      op.close();
      await Future.wait(jobs);
      parent.remove(stop);
      parent.check();
    }
  }
}

class _Operation {
  final Set<void Function()> _closers = {};
  late final Timer _timer;
  Object? reason;

  _Operation(Duration timeout) {
    _timer = Timer(
      timeout,
      () => cancel(TimeoutException('Torrent operation timed out', timeout)),
    );
  }

  void check() {
    if (reason != null) throw reason!;
  }

  void add(void Function() close) {
    if (reason != null) {
      close();
      check();
    }
    _closers.add(close);
  }

  void remove(void Function() close) => _closers.remove(close);

  Future<T> wait<T>(Future<T> future) {
    final result = Completer<T>();
    void stop() {
      if (!result.isCompleted) result.completeError(reason!);
    }

    // Always observe late failures, including futures passed after cancellation.
    future.then(
      (value) {
        remove(stop);
        if (!result.isCompleted) result.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        remove(stop);
        if (!result.isCompleted) result.completeError(error, stack);
      },
    );
    if (reason != null) {
      stop();
    } else {
      _closers.add(stop);
    }
    return result.future;
  }

  void cancel(Object error) {
    if (reason != null) return;
    reason = error;
    _timer.cancel();
    for (final close in _closers.toList()) {
      close();
    }
    _closers.clear();
  }

  void close() => cancel(const TorrentCancelledException());
}

class _Peer {
  final InternetAddress address;
  final int port;
  _Peer(this.address, this.port);
  @override
  bool operator ==(Object other) =>
      other is _Peer && address == other.address && port == other.port;
  @override
  int get hashCode => Object.hash(address, port);
}

class _PeerWire {
  final Socket socket;
  final _Operation op;
  final Duration timeout;
  late final _ByteReader _input = _ByteReader(socket, op, timeout);
  bool _choked = true;
  Uint8List? _available;
  final Set<int> _have = {};
  int _metadataId = 0;
  int _metadataSize = 0;
  bool _closed = false;

  _PeerWire(this.socket, this.op, this.timeout);

  static Future<_PeerWire> connect(
    _Peer peer,
    Uint8List hash,
    Uint8List peerId,
    _Operation op,
    Duration timeout,
  ) async {
    op.check();
    var abandoned = false;
    final connection = Socket.connect(
      peer.address,
      peer.port,
      timeout: timeout,
    );
    // Socket.connect cannot be cancelled; destroy a late connection as well.
    unawaited(
      connection.then<void>((socket) {
        if (abandoned || op.reason != null) socket.destroy();
      }, onError: (Object _, StackTrace _) {}),
    );
    Socket socket;
    try {
      socket = await op.wait(connection).timeout(timeout);
    } catch (_) {
      abandoned = true;
      rethrow;
    }
    unawaited(
      socket.done.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
    final wire = _PeerWire(socket, op, timeout);
    try {
      op.add(wire.close);
      socket.setOption(SocketOption.tcpNoDelay, true);
      final handshake = Uint8List(68);
      handshake[0] = 19;
      handshake.setRange(1, 20, ascii.encode('BitTorrent protocol'));
      handshake[25] = 0x10;
      handshake.setRange(28, 48, hash);
      handshake.setRange(48, 68, peerId);
      socket.add(handshake);
      final response = await wire._input.read(68);
      _require(
        response[0] == 19 &&
            _equal(response.sublist(1, 20), handshake.sublist(1, 20)) &&
            _equal(response.sublist(28, 48), hash),
        'Неверный handshake пира',
      );
      wire._send(2);
      if (response[25] & 0x10 != 0) {
        wire._send(20, [
          0,
          ..._encode({
            'm': {'ut_metadata': 1},
            'reqq': 8,
          }),
        ]);
      }
      return wire;
    } catch (_) {
      wire.close();
      rethrow;
    }
  }

  void _send(int id, [List<int> payload = const []]) {
    op.check();
    final header = Uint8List(5);
    ByteData.sublistView(header).setUint32(0, payload.length + 1);
    header[4] = id;
    socket.add(header);
    if (payload.isNotEmpty) socket.add(payload);
  }

  Future<(int, Uint8List)> _message() async {
    for (var i = 0; i < 200; i++) {
      final size = _u32(await _input.read(4), 0);
      _require(
        size <= 4 * 1024 * 1024 + 1024,
        'Слишком большое сообщение пира',
      );
      if (size == 0) continue;
      final message = await _input.read(size);
      return (message[0], Uint8List.sublistView(message, 1));
    }
    throw const FormatException('Пир не отвечает');
  }

  void _control(int id, Uint8List data) {
    switch (id) {
      case 0:
        _choked = true;
      case 1:
        _choked = false;
      case 4:
        if (data.length == 4) {
          final index = _u32(data, 0);
          if (index <= 400000) _have.add(index);
        }
      case 5:
        _require(data.length <= 50001, 'Oversized peer bitfield');
        _available = data;
      case 20:
        if (data.isNotEmpty && data[0] == 0) {
          final map = _dictionary(_decode(data, start: 1).value);
          final extensions = map['m'];
          final metadataId = extensions is Map
              ? extensions['ut_metadata']
              : null;
          final metadataSize = map['metadata_size'];
          _metadataId =
              metadataId is int && metadataId >= 1 && metadataId <= 255
              ? metadataId
              : 0;
          _metadataSize =
              metadataSize is int &&
                  metadataSize >= 1 &&
                  metadataSize <= 4 * 1024 * 1024
              ? metadataSize
              : 0;
        }
    }
  }

  Future<Uint8List> metadata() async {
    for (var i = 0; i < 60 && (_metadataId == 0 || _metadataSize == 0); i++) {
      final (id, data) = await _message();
      _control(id, data);
    }
    _require(
      _metadataId > 0 && _metadataSize > 0,
      'Пир не поддерживает magnet-метаданные',
    );
    final size = _metadataSize;
    final result = Uint8List(size);
    for (var piece = 0; piece * 16384 < size; piece++) {
      _send(20, [
        _metadataId,
        ..._encode({'msg_type': 0, 'piece': piece}),
      ]);
      var received = false;
      for (var attempt = 0; attempt < 200; attempt++) {
        final (id, data) = await _message();
        if (id == 20 && data.isNotEmpty && data[0] == 1) {
          final decoded = _decode(data, start: 1);
          final header = _dictionary(decoded.value);
          final offset = piece * 16384;
          final length = min(16384, size - offset);
          _require(
            header['msg_type'] == 1 &&
                header['piece'] == piece &&
                header['total_size'] == size &&
                data.length - decoded.end == length,
            'Некорректные magnet-метаданные',
          );
          result.setRange(offset, offset + length, data, decoded.end);
          received = true;
          break;
        }
        _control(id, data);
      }
      _require(received, 'Пир не отдал метаданные');
    }
    return result;
  }

  Future<Uint8List> piece(int index, int size) async {
    for (var attempts = 0; _choked; attempts++) {
      _require(attempts < 200, 'Пир не разрешил загрузку');
      final (id, data) = await _message();
      _control(id, data);
    }
    final available = _available;
    _require(
      available == null ||
          _have.contains(index) ||
          (index ~/ 8 < available.length &&
              available[index ~/ 8] & (128 >> (index % 8)) != 0),
      'У пира нет куска',
    );
    final bytes = Uint8List(size);
    final count = (size + 16383) ~/ 16384;
    final received = List.filled(count, false);
    var requested = 0;
    var done = 0;
    var messages = 0;
    while (done < count) {
      while (requested < count && requested - done < 8) {
        final begin = requested * 16384;
        final request = Uint8List(12);
        final b = ByteData.sublistView(request);
        b.setUint32(0, index);
        b.setUint32(4, begin);
        b.setUint32(8, min(16384, size - begin));
        _send(6, request);
        requested++;
      }
      _require(++messages < count * 8 + 400, 'Пир не отдаёт кусок');
      final (id, data) = await _message();
      if (id != 7) {
        _control(id, data);
        _require(!_choked, 'Пир приостановил передачу');
        continue;
      }
      _require(data.length >= 8, 'Truncated piece message');
      final number = _u32(data, 0);
      final begin = _u32(data, 4);
      _require(
        number == index &&
            begin % 16384 == 0 &&
            begin ~/ 16384 < requested &&
            begin < size,
        'Unsolicited piece block',
      );
      final length = min(16384, size - begin);
      _require(data.length - 8 == length, 'Invalid piece block length');
      if (!received[begin ~/ 16384]) {
        bytes.setRange(begin, begin + length, data, 8);
        received[begin ~/ 16384] = true;
        done++;
      }
    }
    return bytes;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    socket.destroy();
    _input.close();
    op.remove(close);
  }
}

/// StreamIterator pauses the socket between chunks; no unbounded receive queue.
class _ByteReader {
  final StreamIterator<Uint8List> _stream;
  final _Operation op;
  final Duration timeout;
  Uint8List _chunk = Uint8List(0);
  int _offset = 0;
  _ByteReader(Socket socket, this.op, this.timeout)
    : _stream = StreamIterator(socket);

  Future<Uint8List> read(int count) async {
    _require(
      count >= 0 && count <= 4 * 1024 * 1024 + 1024,
      'Read limit exceeded',
    );
    final result = Uint8List(count);
    var position = 0;
    final deadline = Stopwatch()..start();
    while (position < count) {
      op.check();
      if (_offset == _chunk.length) {
        final remaining = timeout - deadline.elapsed;
        if (remaining <= Duration.zero ||
            !await op.wait(_stream.moveNext()).timeout(remaining)) {
          throw const SocketException('Peer closed or timed out');
        }
        _chunk = _stream.current;
        _offset = 0;
      }
      final length = min(count - position, _chunk.length - _offset);
      result.setRange(position, position + length, _chunk, _offset);
      position += length;
      _offset += length;
    }
    return result;
  }

  void close() {
    unawaited(_stream.cancel().catchError((Object _) {}));
  }
}

class _TorrentFile {
  final List<String> parts;
  final int offset;
  final int length;
  _TorrentFile(this.parts, this.offset, this.length);
  bool get audio =>
      length > 0 &&
      const {
        'mp3',
        'm4a',
        'aac',
        'ogg',
        'opus',
        'flac',
        'wav',
      }.contains(p.extension(parts.last).toLowerCase().replaceFirst('.', ''));
}

class _Manifest {
  static const maxSize = 20 * 1024 * 1024 * 1024;
  final int pieceLength;
  final Uint8List pieces;
  final List<_TorrentFile> files;
  final int size;
  _Manifest(this.pieceLength, this.pieces, this.files, this.size);
  Iterable<_TorrentFile> get audioFiles => files.where((file) => file.audio);
  int length(int index) => min(pieceLength, size - index * pieceLength);
  bool verifies(int index, Uint8List bytes) =>
      bytes.length == length(index) &&
      _equal(
        sha1.convert(bytes).bytes,
        pieces.sublist(index * 20, index * 20 + 20),
      );

  static _Manifest parse(Uint8List info, Uint8List expectedHash) {
    _require(
      _equal(sha1.convert(info).bytes, expectedHash),
      'Info-hash раздачи не совпадает',
    );
    final decoded = _decode(info);
    _require(decoded.end == info.length, 'Trailing torrent metadata');
    final map = _dictionary(decoded.value);
    _require(
      map['private'] != 1,
      'Для приватных раздач используй клиент своего трекера',
    );
    final name = _text(map['name.utf-8'] ?? map['name']);
    _require(_safePart(name), 'Небезопасное имя torrent');
    final pieceLength = map['piece length'];
    _require(
      pieceLength is int &&
          pieceLength >= 16384 &&
          pieceLength <= 4 * 1024 * 1024,
      'Неподдерживаемый размер куска',
    );
    final pieces = map['pieces'];
    _require(
      pieces is Uint8List && pieces.isNotEmpty && pieces.length % 20 == 0,
      'Поддерживаются только BitTorrent v1/hybrid',
    );
    final files = <_TorrentFile>[];
    var offset = 0;
    void add(List<String> parts, Object? length, Object? attr) {
      _require(
        parts.isNotEmpty && parts.length <= 32 && parts.every(_safePart),
        'Небезопасный путь torrent',
      );
      _require(!_text(attr).contains('l'), 'Символические ссылки запрещены');
      _require(
        length is int &&
            length >= 0 &&
            length <= maxSize &&
            offset <= maxSize - length,
        'Invalid torrent file size',
      );
      files.add(_TorrentFile(parts, offset, length as int));
      offset += length;
    }

    final rawFiles = map['files'];
    if (rawFiles == null) {
      add([name], map['length'], map['attr']);
    } else {
      _require(
        rawFiles is List && rawFiles.isNotEmpty && rawFiles.length <= 10000,
        'Invalid torrent file list',
      );
      for (final raw in rawFiles as List) {
        final file = _dictionary(raw);
        final path = file['path.utf-8'] ?? file['path'];
        _require(path is List, 'Invalid torrent path');
        add((path as List).map(_text).toList(), file['length'], file['attr']);
      }
    }
    _require(
      offset > 0 &&
          offset <= maxSize &&
          (offset + (pieceLength as int) - 1) ~/ pieceLength ==
              (pieces as Uint8List).length ~/ 20,
      'Invalid torrent piece count or total size',
    );
    // Also reject portable case-insensitive aliases and file/directory clashes.
    final paths = <String>{};
    final directories = <String>{};
    for (final file in files) {
      final key = file.parts.join('/').toLowerCase();
      _require(
        !paths.contains(key) && !directories.contains(key),
        'Повтор путей в torrent',
      );
      for (var i = 1; i < file.parts.length; i++) {
        final parent = file.parts.take(i).join('/').toLowerCase();
        _require(!paths.contains(parent), 'Torrent file/directory collision');
        directories.add(parent);
      }
      paths.add(key);
    }
    final manifest = _Manifest(
      pieceLength as int,
      pieces as Uint8List,
      files,
      offset,
    );
    _require(
      manifest.audioFiles.isNotEmpty,
      'В раздаче нет поддерживаемых аудиофайлов',
    );
    return manifest;
  }
}

bool _safePart(String value) =>
    value.trim().isNotEmpty &&
    value != '.' &&
    value != '..' &&
    value.length <= 255 &&
    utf8.encode(value).length <= 255 &&
    !RegExp(r'[/\\:<>"|?*\x00-\x1f\x7f]').hasMatch(value) &&
    !value.endsWith('.') &&
    !value.endsWith(' ') &&
    !RegExp(
      r'^(con|prn|aux|nul|com[0-9]|lpt[0-9])(?:\.|$)',
      caseSensitive: false,
    ).hasMatch(value);

bool _publicIPv4(List<int> bytes) {
  if (bytes.length != 4) return false;
  final a = bytes[0], b = bytes[1];
  return !(a == 0 ||
      a == 10 ||
      a == 127 ||
      a >= 224 ||
      a == 169 && b == 254 ||
      a == 172 && b >= 16 && b <= 31 ||
      a == 192 && (b == 168 || b == 0 || b == 2) ||
      a == 100 && b >= 64 && b <= 127 ||
      a == 198 && b >= 18 && b <= 19 ||
      a == 198 && b == 51 && bytes[2] == 100 ||
      a == 203 && b == 0 && bytes[2] == 113);
}

class _Decoded {
  final Object value;
  final int end;
  _Decoded(this.value, this.end);
}

_Decoded _decode(
  Uint8List bytes, {
  int start = 0,
  void Function(String, int, int)? entry,
}) {
  _require(bytes.length <= 8 * 1024 * 1024, 'Torrent metadata limit exceeded');
  var position = start;
  var nodes = 0;
  Object read(int depth) {
    _require(
      depth <= 32 && ++nodes <= 150000 && position < bytes.length,
      'Некорректные torrent-метаданные',
    );
    final tag = bytes[position];
    if (tag == 105) {
      final begin = ++position;
      while (position < bytes.length && bytes[position] != 101) {
        position++;
      }
      _require(
        position < bytes.length && position - begin <= 20,
        'Invalid bencode integer',
      );
      final text = ascii.decode(bytes.sublist(begin, position++));
      _require(
        RegExp(r'^(0|-?[1-9][0-9]*)$').hasMatch(text),
        'Invalid bencode integer',
      );
      final number = int.tryParse(text);
      _require(number != null, 'Bencode integer out of range');
      return number!;
    }
    if (tag == 108 || tag == 100) {
      position++;
      final list = <Object>[];
      final map = <String, Object>{};
      while (position < bytes.length && bytes[position] != 101) {
        if (tag == 108) {
          list.add(read(depth + 1));
        } else {
          final key = _text(read(depth + 1));
          _require(!map.containsKey(key), 'Повтор ключа torrent');
          final begin = position;
          map[key] = read(depth + 1);
          if (depth == 0) entry?.call(key, begin, position);
        }
      }
      _require(position < bytes.length, 'Unterminated bencode collection');
      position++;
      return tag == 108 ? list : map;
    }
    final begin = position;
    while (position < bytes.length &&
        bytes[position] >= 48 &&
        bytes[position] <= 57) {
      position++;
    }
    _require(
      position < bytes.length &&
          bytes[position] == 58 &&
          position > begin &&
          position - begin <= 8,
      'Invalid bencode byte length',
    );
    final text = ascii.decode(bytes.sublist(begin, position++));
    _require(
      text == '0' || !text.startsWith('0'),
      'Noncanonical bencode length',
    );
    final length = int.parse(text);
    _require(length <= bytes.length - position, 'Truncated bencode bytes');
    final result = Uint8List.sublistView(bytes, position, position + length);
    position += length;
    return result;
  }

  final value = read(0);
  return _Decoded(value, position);
}

/// Hash the exact original info span, never a decoded/re-encoded dictionary.
Uint8List _torrentInfo(Uint8List bytes) {
  Uint8List? info;
  final decoded = _decode(
    bytes,
    entry: (key, begin, end) {
      if (key == 'info') info = Uint8List.sublistView(bytes, begin, end);
    },
  );
  _require(
    decoded.value is Map && decoded.end == bytes.length && info != null,
    'Invalid HTTP torrent manifest',
  );
  return info!;
}

Uint8List _encode(Object value) {
  final out = BytesBuilder(copy: false);
  void write(Object item) {
    if (item is int) {
      out.add(ascii.encode('i${item}e'));
    } else if (item is String) {
      write(utf8.encode(item));
    } else if (item is List<int>) {
      out.add(ascii.encode('${item.length}:'));
      out.add(item);
    } else if (item is List) {
      out.addByte(108);
      for (final value in item) {
        write(value as Object);
      }
      out.addByte(101);
    } else if (item is Map<String, Object>) {
      out.addByte(100);
      for (final key in item.keys.toList()..sort()) {
        write(key);
        write(item[key]!);
      }
      out.addByte(101);
    } else {
      throw const FormatException('Unsupported bencode type');
    }
  }

  write(value);
  return out.takeBytes();
}

Map<String, Object> _dictionary(Object? value) {
  _require(value is Map<String, Object>, 'Expected a bencode dictionary');
  return value as Map<String, Object>;
}

String _text(Object? value) {
  if (value == null) return '';
  _require(value is Uint8List, 'Expected bencode bytes');
  return utf8.decode(value as Uint8List);
}

void _require(bool condition, String message) {
  if (!condition) throw FormatException(message);
}

bool _equal(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

int _u32(Uint8List bytes, int offset) =>
    ByteData.sublistView(bytes).getUint32(offset);
bool _validHash(String hash) =>
    RegExp(r'^[0-9a-f]{40}$').hasMatch(hash) && hash != '0' * 40;
Uint8List _unhex(String text) => Uint8List.fromList([
  for (var i = 0; i < text.length; i += 2)
    int.parse(text.substring(i, i + 2), radix: 16),
]);
String _sizeLabel(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KiB', 'MiB', 'GiB', 'TiB'];
  var size = bytes / 1024;
  var unit = 0;
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  return '${size.toStringAsFixed(1)} ${units[unit]}';
}
