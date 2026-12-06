import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;

import '../models.dart';

/// Chunked, authenticated offline audio with a process-local playback endpoint.
/// The caller owns key persistence and removes plaintext only after saving Track.
class EncryptedAudio {
  EncryptedAudio(this.directory, List<int> key) : _key = _checkedKey(key);

  final Directory directory;
  final SecretKey _key;
  final AesGcm _cipher = AesGcm.with256bits();
  final Random _random = Random.secure();
  final Map<String, _AudioEntry> _entries = {};
  final Map<String, String> _tokens = {};
  final Set<Future<void>> _requests = {};
  Future<HttpServer>? _serverFuture;
  Future<void>? _closing;
  bool _closed = false;
  String? _warmIdentity;
  List<int>? _warmChunk;

  /// One authenticated first block (<=1MiB), only RAM, never whole plaintext.
  Future<void> prefetch(Track track) async {
    if (!isEncrypted(track) || _closed) return;
    final opened = await _open(_entry(track));
    try {
      if (opened.size == 0) return;
      final chunk = await _chunk(opened, 0);
      if (!_closed) {
        clearPrefetch();
        _warmIdentity = base64.encode(opened.header);
        _warmChunk = chunk;
      }
    } finally {
      await opened.file.close();
    }
  }

  void clearPrefetch() {
    final chunk = _warmChunk;
    if (chunk != null) chunk.fillRange(0, chunk.length, 0);
    _warmChunk = null;
    _warmIdentity = null;
  }

  // V1 (big endian): magic[8], version:u32, chunkSize:u32, size:u64,
  // count:u64, zero-padded MIME[32], random file identity[32], SHA256(id)[32].
  // Data records: nonce[12], ciphertext[<=1 MiB], tag[16]. Final record:
  // nonce[12], tag[16] for empty plaintext. AAD = header || index:u64 || kind:u8
  // (0=data, 1=EOF). Thus even empty files authenticate all metadata, and a
  // valid prefix cannot be presented as a shorter file. Never reuse a nonce.
  static const _magic = [0x4f, 0x50, 0x56, 0x41, 0x55, 0x44, 0x30, 0x31];
  static const _headerSize = 128;
  static const _chunkSize = 1024 * 1024;
  static const _nonceSize = 12;
  static const _tagSize = 16;
  static const _overhead = _nonceSize + _tagSize;
  static const _maxSize = 0x1fffffffffffff;
  static const _mimeTypes = {
    '.mp3': 'audio/mpeg',
    '.mp2': 'audio/mpeg',
    '.m4a': 'audio/mp4',
    '.mp4': 'audio/mp4',
    '.aac': 'audio/aac',
    '.flac': 'audio/flac',
    '.wav': 'audio/wav',
    '.wave': 'audio/wav',
    '.ogg': 'audio/ogg',
    '.oga': 'audio/ogg',
    '.opus': 'audio/ogg',
    '.webm': 'audio/webm',
    '.aif': 'audio/aiff',
    '.aiff': 'audio/aiff',
    '.alac': 'audio/mp4',
  };

  static SecretKey _checkedKey(List<int> key) {
    if (key.length != 32 || key.any((byte) => byte < 0 || byte > 255)) {
      throw ArgumentError('EncryptedAudio requires a 32-byte key');
    }
    return SecretKey(List<int>.of(key));
  }

  void _checkOpen() {
    if (_closed) throw StateError('EncryptedAudio is closed');
  }

  bool isEncrypted(Track track) =>
      p.extension(track.localPath ?? '').toLowerCase() == '.opv';

  String _path(Track track) => p.join(
    directory.path,
    'encrypted',
    '${crypto.sha256.convert(utf8.encode(track.id))}.opv',
  );

  /// Atomically publishes a complete ciphertext. The input is never deleted.
  Future<Track> seal(Track track) async {
    _checkOpen();
    if (isEncrypted(track)) {
      final opened = await _open(_entry(track));
      await opened.file.close();
      return track;
    }
    final inputPath = track.localPath;
    if (inputPath == null || inputPath.isEmpty) {
      throw ArgumentError('Track has no local audio');
    }
    final destination = File(_path(track));
    final folder = destination.parent;
    await folder.create(recursive: true);
    if (await FileSystemEntity.type(folder.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw FileSystemException('Encrypted directory must not be a link');
    }
    final staging = await folder.createTemp('.seal-');
    RandomAccessFile? input;
    RandomAccessFile? output;
    try {
      input = await File(inputPath).open();
      final size = await input.length();
      if (size < 0 || size > _maxSize) {
        throw const FormatException('Audio file is too large');
      }
      final count = (size + _chunkSize - 1) ~/ _chunkSize;
      final header = Uint8List(_headerSize);
      final view = ByteData.sublistView(header);
      header.setRange(0, 8, _magic);
      view.setUint32(8, 1);
      view.setUint32(12, _chunkSize);
      view.setUint64(16, size);
      view.setUint64(24, count);
      final mime =
          _mimeTypes[p.extension(inputPath).toLowerCase()] ??
          'application/octet-stream';
      header.setRange(32, 32 + mime.length, ascii.encode(mime));
      header.setRange(64, 96, _randomBytes(32));
      header.setRange(
        96,
        128,
        crypto.sha256.convert(utf8.encode(track.id)).bytes,
      );
      final temporary = File(p.join(staging.path, 'audio.tmp'));
      output = await temporary.open(mode: FileMode.write);
      await output.writeFrom(header);
      for (var index = 0; index < count; index++) {
        final plain = await _readExactly(
          input,
          min(_chunkSize, size - index * _chunkSize),
        );
        await _writeRecord(output, header, index, plain, eof: false);
      }
      // Detect both shrinking and growing inputs before publishing anything.
      if (await input.length() != size || (await input.read(1)).isNotEmpty) {
        throw const FormatException('Audio length changed during encryption');
      }
      await _writeRecord(output, header, count, const [], eof: true);
      await output.flush();
      await output.close();
      output = null;
      _checkOpen();
      await temporary.rename(destination.path);
      return track.copyWith(localPath: destination.path);
    } finally {
      try {
        await output?.close();
      } finally {
        try {
          await input?.close();
        } finally {
          await staging.delete(recursive: true);
        }
      }
    }
  }

  List<int> _randomBytes(int length) =>
      List<int>.generate(length, (_) => _random.nextInt(256));

  Uint8List _aad(Uint8List header, int index, bool eof) {
    final aad = Uint8List(_headerSize + 9)..setRange(0, _headerSize, header);
    ByteData.sublistView(aad).setUint64(_headerSize, index);
    aad.last = eof ? 1 : 0;
    return aad;
  }

  Future<void> _writeRecord(
    RandomAccessFile output,
    Uint8List header,
    int index,
    List<int> plain, {
    required bool eof,
  }) async {
    final box = await _cipher.encrypt(
      plain,
      secretKey: _key,
      nonce: _cipher.newNonce(),
      aad: _aad(header, index, eof),
    );
    await output.writeFrom(box.nonce);
    await output.writeFrom(box.cipherText);
    await output.writeFrom(box.mac.bytes);
  }

  _AudioEntry _entry(Track track) {
    final path = track.localPath!;
    if (p.normalize(p.absolute(path)) !=
        p.normalize(p.absolute(_path(track)))) {
      throw const FormatException('Audio is outside its managed location');
    }
    return _AudioEntry(
      path,
      crypto.sha256.convert(utf8.encode(track.id)).bytes,
    );
  }

  /// Returns a loopback bearer URL for encrypted audio, otherwise its source.
  /// Registration verifies the header and EOF; data is authenticated on demand.
  Future<String> source(Track track) async {
    _checkOpen();
    if (!isEncrypted(track)) return track.localPath ?? track.source;
    final entry = _entry(track);
    final opened = await _open(entry);
    await opened.file.close();
    _checkOpen();
    final server = await (_serverFuture ??= _bind());
    _checkOpen();
    final token = _tokens.putIfAbsent(
      entry.path,
      () => base64Url.encode(_randomBytes(32)).replaceAll('=', ''),
    );
    _entries['/$token'] = entry;
    return 'http://127.0.0.1:${server.port}/$token';
  }

  Future<HttpServer> _bind() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    if (_closed) {
      await server.close(force: true);
      throw StateError('EncryptedAudio is closed');
    }
    server.listen((request) {
      final future = _serve(request);
      _requests.add(future);
      unawaited(future.whenComplete(() => _requests.remove(future)));
    });
    return server;
  }

  Future<_OpenedAudio> _open(_AudioEntry entry) async {
    if (await FileSystemEntity.type(entry.path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const FormatException('Encrypted audio is not a regular file');
    }
    final file = await File(entry.path).open();
    try {
      final header = await _readExactly(file, _headerSize);
      final view = ByteData.sublistView(header);
      final size = view.getUint64(16);
      final count = view.getUint64(24);
      if (!_equal(header.sublist(0, 8), _magic) ||
          view.getUint32(8) != 1 ||
          view.getUint32(12) != _chunkSize ||
          size < 0 ||
          size > _maxSize ||
          count != (size + _chunkSize - 1) ~/ _chunkSize ||
          !_equal(header.sublist(96, 128), entry.idHash)) {
        throw const FormatException('Invalid encrypted audio header');
      }
      final mimeBytes = header.sublist(32, 64);
      final end = mimeBytes.indexOf(0);
      if (end < 0 || mimeBytes.skip(end).any((byte) => byte != 0)) {
        throw const FormatException('Invalid encrypted audio MIME');
      }
      final mime = ascii.decode(mimeBytes.sublist(0, end));
      if (mime != 'application/octet-stream' &&
          !_mimeTypes.containsValue(mime)) {
        throw const FormatException('Invalid encrypted audio MIME');
      }
      final eofOffset = _headerSize + size + count * _overhead;
      if (await file.length() != eofOffset + _overhead) {
        throw const FormatException('Truncated or extended encrypted audio');
      }
      final opened = _OpenedAudio(file, header, size, mime);
      await file.setPosition(eofOffset);
      await _decryptRecord(opened, count, 0, eof: true);
      return opened;
    } catch (_) {
      await file.close();
      rethrow;
    }
  }

  static bool _equal(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var i = 0; i < a.length; i++) {
      difference |= a[i] ^ b[i];
    }
    return difference == 0;
  }

  static Future<Uint8List> _readExactly(
    RandomAccessFile file,
    int count,
  ) async {
    final bytes = Uint8List(count);
    var read = 0;
    while (read < count) {
      final n = await file.readInto(bytes, read, count);
      if (n == 0) throw const FormatException('Truncated audio');
      read += n;
    }
    return bytes;
  }

  Future<List<int>> _decryptRecord(
    _OpenedAudio audio,
    int index,
    int length, {
    required bool eof,
  }) async {
    final record = await _readExactly(audio.file, length + _overhead);
    try {
      return await _cipher.decrypt(
        SecretBox(
          Uint8List.sublistView(record, _nonceSize, _nonceSize + length),
          nonce: Uint8List.sublistView(record, 0, _nonceSize),
          mac: Mac(Uint8List.sublistView(record, _nonceSize + length)),
        ),
        secretKey: _key,
        aad: _aad(audio.header, index, eof),
      );
    } on SecretBoxAuthenticationError {
      throw const FormatException('Encrypted audio authentication failed');
    }
  }

  Future<List<int>> _chunk(_OpenedAudio audio, int index) async {
    if (index == 0 &&
        _warmChunk != null &&
        _warmIdentity == base64.encode(audio.header)) {
      // Copy: clearing/replacing the next-track cache must not mutate a response.
      return List<int>.of(_warmChunk!);
    }
    await audio.file.setPosition(
      _headerSize + index * (_chunkSize + _overhead),
    );
    return _decryptRecord(
      audio,
      index,
      min(_chunkSize, audio.size - index * _chunkSize),
      eof: false,
    );
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    _OpenedAudio? audio;
    var streaming = false;
    try {
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      final entry = _entries[request.uri.path];
      if (_closed || entry == null || request.uri.hasQuery) {
        response.statusCode = HttpStatus.notFound;
        response.contentLength = 0;
      } else if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        response.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
        response.contentLength = 0;
      } else {
        audio = await _open(entry);
        final rangeHeaders = request.headers[HttpHeaders.rangeHeader];
        final range = rangeHeaders == null
            ? _ByteRange(0, audio.size - 1)
            : rangeHeaders.length == 1
            ? _range(rangeHeaders.single, audio.size)
            : null;
        response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        if (range == null) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes */${audio.size}',
          );
          response.contentLength = 0;
        } else {
          // Authenticate the first affected chunk before committing headers.
          // Later corrupt chunks terminate the response short of Content-Length;
          // no bytes from an unauthenticated chunk ever reach the player.
          final first = request.method == 'GET' && range.length > 0
              ? await _chunk(audio, range.start ~/ _chunkSize)
              : null;
          response.statusCode = rangeHeaders == null
              ? HttpStatus.ok
              : HttpStatus.partialContent;
          response.headers.set(HttpHeaders.contentTypeHeader, audio.mime);
          response.contentLength = range.length;
          if (rangeHeaders != null) {
            response.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes ${range.start}-${range.end}/${audio.size}',
            );
          }
          if (first != null) {
            streaming = true;
            await response.addStream(_body(audio, range, first));
          }
        }
      }
      await response.close();
    } catch (_) {
      try {
        if (streaming) {
          (await response.detachSocket(writeHeaders: false)).destroy();
        } else {
          response.statusCode = HttpStatus.internalServerError;
          response.contentLength = 0;
          await response.close();
        }
      } catch (_) {
        // A client may disconnect during a seek or while close() shuts down.
      }
    } finally {
      await audio?.file.close();
    }
  }

  Stream<List<int>> _body(
    _OpenedAudio audio,
    _ByteRange range,
    List<int> first,
  ) async* {
    final firstIndex = range.start ~/ _chunkSize;
    final lastIndex = range.end ~/ _chunkSize;
    for (var index = firstIndex; index <= lastIndex; index++) {
      final chunk = index == firstIndex ? first : await _chunk(audio, index);
      final start = index == firstIndex ? range.start % _chunkSize : 0;
      final end = min(chunk.length, range.end - index * _chunkSize + 1);
      yield chunk.sublist(start, end);
    }
  }

  // Deliberately support a single RFC byte range. Unsupported multipart ranges
  // are rejected with 416 rather than returning an ambiguous partial body.
  static _ByteRange? _range(String header, int size) {
    final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header.trim());
    if (match == null || size == 0) return null;
    final left = match[1]!;
    final right = match[2]!;
    if (left.isEmpty) {
      final suffix = int.tryParse(right);
      if (suffix == null || suffix <= 0) return null;
      return _ByteRange(max(0, size - suffix), size - 1);
    }
    final start = int.tryParse(left);
    final end = right.isEmpty ? size - 1 : int.tryParse(right);
    if (start == null || end == null || start >= size || end < start) {
      return null;
    }
    return _ByteRange(start, min(end, size - 1));
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    clearPrefetch();
    final pending = _serverFuture;
    if (pending != null) {
      HttpServer? server;
      try {
        server = await pending;
      } catch (_) {
        // A bind interrupted by close() closes its own server.
      }
      await server?.close(force: true);
    }
    await Future.wait(_requests.toList());
    _entries.clear();
    _tokens.clear();
  }
}

class _AudioEntry {
  const _AudioEntry(this.path, this.idHash);
  final String path;
  final List<int> idHash;
}

class _OpenedAudio {
  const _OpenedAudio(this.file, this.header, this.size, this.mime);
  final RandomAccessFile file;
  final Uint8List header;
  final int size;
  final String mime;
}

class _ByteRange {
  const _ByteRange(this.start, this.end);
  final int start;
  final int end;
  int get length => end - start + 1;
}
