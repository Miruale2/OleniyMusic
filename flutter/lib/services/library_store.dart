import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import '../models.dart';
import 'json_bytes.dart';

/// File-backed storage for native Flutter platforms (not Flutter Web).
///
/// Supply an app-private directory, e.g. one obtained from path_provider's
/// getApplicationSupportDirectory. Audio and library.json are CLEARTEXT: this
/// service does not encrypt media or protect credentials stored in JSON. Keep
/// credentials in secure storage instead. The caller owns library membership:
/// importing/downloading returns tracks; call [write] to persist their metadata.
///
/// Requires archive >=4.7.1 <5.0.0, crypto ^3.0.8, and path ^1.9.1.
class LibraryStore {
  LibraryStore(this.directory);

  final Directory directory;

  // Serialize metadata changes and media publication within this instance.
  // Callers should share one store per directory; there is no process lock.
  Future<void> _pending = Future<void>.value();

  File get _libraryFile => File(p.join(directory.path, 'library.json'));
  Directory get _mediaDirectory => Directory(p.join(directory.path, 'media'));

  /// Missing metadata returns null. Corrupt/unreadable metadata throws so the
  /// caller can report or recover it without silently resetting the library.
  Future<Map<String, dynamic>?> read() => _serial(() async {
    final file = _libraryFile;
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file) {
      throw FileSystemException(
        'Library metadata is not a regular file',
        file.path,
      );
    }
    final bytes = await file.readAsBytes();
    final value = await decodeJsonBytes(bytes);
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Library metadata must be a JSON object');
    }
    return value;
  });

  /// Flush a complete snapshot before a same-filesystem rename over library.json.
  /// A failed encode/write leaves the previous snapshot intact. Atomic rename
  /// requires a local filesystem supporting replacement; no delete-first
  /// fallback is used. Dart's Windows implementation uses MoveFileExW with
  /// MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH for regular files.
  /// Directory fsync is not available through dart:io; power-loss durability
  /// and replacement on remote/unusual filesystems are not guaranteed here.
  Future<void> write(Map<String, dynamic> value) {
    // Controller snapshots own their lists and immutable model objects.
    // Keep synchronous snapshot semantics for arbitrary caller-owned maps.
    final tracks = value['tracks'];
    final large = tracks is List<Track> && tracks.length >= 128;
    final encoded = large ? null : jsonEncode(value);
    final background = large ? _encodeLibrary(value) : null;
    // Observe errors while queued. The serial operation forwards them.
    background?.ignore();
    return _serial(() async {
      final bytes = encoded == null ? await background! : utf8.encode(encoded);
      final staging = await _createStaging();
      try {
        final temporary = File(p.join(staging.path, 'library.json'));
        await temporary.writeAsBytes(bytes, flush: true);
        final type = await FileSystemEntity.type(
          _libraryFile.path,
          followLinks: false,
        );
        if (type != FileSystemEntityType.notFound &&
            type != FileSystemEntityType.file) {
          throw FileSystemException(
            'Library metadata is not a regular file',
            _libraryFile.path,
          );
        }
        await temporary.rename(_libraryFile.path);
      } finally {
        await staging.delete(recursive: true);
      }
    });
  }

  /// Copy supported audio files without modifying their sources. Paths may be
  /// native filesystem paths or file: URIs. A platform picker must first make
  /// content: / security-scoped resources accessible as local files.
  ///
  /// Progress counts input paths, including skipped unsupported extensions.
  /// Duplicate content is returned once and reuses the already stored file.
  Future<List<Track>> importFiles(
    List<String> paths, {
    void Function(int done, int total)? onProgress,
  }) async {
    final sources = List<String>.of(paths);
    final staging = await _createStaging();
    try {
      final prepared = <_PreparedAudio>[];
      onProgress?.call(0, sources.length);
      for (var index = 0; index < sources.length; index++) {
        final source = _localFile(sources[index]);
        final extension = _audioExtension(source.path);
        if (extension != null) {
          final stat = await source.stat();
          if (stat.type != FileSystemEntityType.file) {
            throw FileSystemException('Not a readable audio file', source.path);
          }
          _checkMediaSize(stat.size);
          final temporary = File(p.join(staging.path, '$index.part'));
          final digest = await _copyAndHash(
            source.openRead(),
            temporary,
            contentLength: stat.size,
          );
          prepared.add(
            _PreparedAudio(
              path: temporary.path,
              digest: digest,
              extension: extension,
              title: _title(source.path),
            ),
          );
        }
        if (index + 1 < sources.length) {
          onProgress?.call(index + 1, sources.length);
        }
      }
      final tracks = await _publishImports(prepared);
      if (sources.isNotEmpty) onProgress?.call(sources.length, sources.length);
      return tracks;
    } finally {
      await staging.delete(recursive: true);
    }
  }

  /// Stream a ZIP from disk in a worker isolate. Never requests entry.content
  /// or reads the archive into a byte array. Only supported audio is extracted;
  /// nested archives are skipped. All entries are checked before extraction.
  ///
  /// Limits: 10,000 entries, 32 MiB central directory, 2 GiB per entry, 8 GiB
  /// total expanded data, and 200:1 expansion for entries larger than 1 MiB.
  /// Links, traversal paths, encrypted entries, split archives, and compression
  /// methods other than stored/deflate are rejected. CRC/size errors propagate.
  /// Progress counts supported audio entries before content deduplication.
  Future<List<Track>> importZip(
    String path, {
    void Function(int done, int total)? onProgress,
  }) async {
    final source = _localFile(path);
    final staging = await _createStaging();
    final progress = ReceivePort();
    Object? callbackError;
    StackTrace? callbackStack;
    final subscription = progress.listen((dynamic message) {
      final values = message as List<int>;
      // The final notification is emitted after publication on this isolate.
      if (callbackError == null && values[0] < values[1]) {
        try {
          onProgress?.call(values[0], values[1]);
        } catch (error, stack) {
          callbackError = error;
          callbackStack = stack;
        }
      }
    });
    try {
      final result = await _runZipWorker(
        source.absolute.path,
        staging.absolute.path,
        progress.sendPort,
      );
      if (callbackError != null) {
        Error.throwWithStackTrace(callbackError!, callbackStack!);
      }
      final tracks = await _publishImports(result.audio);
      onProgress?.call(result.total, result.total);
      return tracks;
    } finally {
      await subscription.cancel();
      progress.close();
      await staging.delete(recursive: true);
    }
  }

  /// Store a download with bounded memory and verify its length when supplied.
  /// The media filename is content-addressed, but the original track identity,
  /// account scope, source URL, and metadata are retained for server favorites
  /// and playlist references. Only localPath changes.
  Future<Track> saveDownload(
    Track track,
    Stream<List<int>> bytes, {
    int? contentLength,
    String? extension,
  }) async {
    if (contentLength != null) _checkMediaSize(contentLength);
    final staging = await _createStaging();
    try {
      final temporary = File(p.join(staging.path, 'download.part'));
      final digest = await _copyAndHash(
        bytes,
        temporary,
        contentLength: contentLength,
      );
      final sourcePath = Uri.tryParse(track.source)?.path ?? track.source;
      final requested = extension?.toLowerCase();
      final resolvedExtension =
          requested != null && _audioExtensions.contains(requested)
          ? requested
          : _audioExtension(sourcePath) ??
                _audioExtension(track.title) ??
                '.bin';
      final stored = await _serial(
        () => _publish(
          _PreparedAudio(
            path: temporary.path,
            digest: digest,
            extension: resolvedExtension,
            title: track.title,
          ),
        ),
      );
      return track.copyWith(localPath: stored.path);
    } finally {
      await staging.delete(recursive: true);
    }
  }

  /// Logical bytes of committed media plus library.json; excludes temporary
  /// imports, filesystem allocation overhead, and symlink targets.
  Future<int> storedBytes() => _serial(() async {
    var total = 0;
    final mediaType = await FileSystemEntity.type(
      _mediaDirectory.path,
      followLinks: false,
    );
    if (mediaType == FileSystemEntityType.directory) {
      await for (final entity in _mediaDirectory.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) total += await entity.length();
      }
    }
    if (await FileSystemEntity.type(_libraryFile.path, followLinks: false) ==
        FileSystemEntityType.file) {
      total += await _libraryFile.length();
    }
    return total;
  });

  Future<T> _serial<T>(Future<T> Function() action) {
    final result = _pending.then((_) => action());
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<Directory> _createStaging() async {
    await directory.create(recursive: true);
    return directory.createTemp('.staging-');
  }

  Future<List<Track>> _publishImports(List<_PreparedAudio> prepared) =>
      _serial(() async {
        final tracks = <Track>[];
        final seen = <String>{};
        for (final audio in prepared) {
          if (!seen.add(audio.digest)) continue;
          final stored = await _publish(audio);
          tracks.add(
            Track(
              id: 'local:${audio.digest}',
              title: audio.title,
              artist: '',
              source: stored.path,
              localPath: stored.path,
            ),
          );
        }
        return tracks;
      });

  Future<File> _publish(_PreparedAudio audio) async {
    await _ensureDirectory(_mediaDirectory);
    // A directory per hash deduplicates identical content even if the source
    // extensions differ. User filenames never become destination paths.
    final targetDirectory = Directory(
      p.join(_mediaDirectory.path, audio.digest),
    );
    await _ensureDirectory(targetDirectory);
    await for (final entity in targetDirectory.list(followLinks: false)) {
      if (entity is File &&
          p.basenameWithoutExtension(entity.path) == 'audio' &&
          (_audioExtension(entity.path) != null ||
              p.extension(entity.path) == '.bin')) {
        return entity;
      }
    }
    final target = p.join(targetDirectory.path, 'audio${audio.extension}');
    if (await FileSystemEntity.type(target, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw FileSystemException(
        'Media destination is not a regular file',
        target,
      );
    }
    return File(audio.path).rename(target);
  }
}

const _maxMediaBytes = 2 * 1024 * 1024 * 1024;
const _maxZipExpandedBytes = 8 * 1024 * 1024 * 1024;
const _maxZipEntries = 10000;
const _maxZipDirectoryBytes = 32 * 1024 * 1024;
const _maxZipRatio = 200;
const _ratioThreshold = 1024 * 1024;
const _audioExtensions = <String>{
  '.mp3',
  '.mp2',
  '.m4a',
  '.aac',
  '.ogg',
  '.oga',
  '.opus',
  '.flac',
  '.wav',
  '.wave',
  '.aif',
  '.aiff',
  '.alac',
  '.wma',
  '.webm',
  '.mp4',
  '.mka',
  '.amr',
  '.ape',
};

String _basename(String name) => p.posix.basename(name.replaceAll('\\', '/'));

String? _audioExtension(String name) {
  final extension = p.posix.extension(_basename(name)).toLowerCase();
  return _audioExtensions.contains(extension) ? extension : null;
}

String _title(String name) => p.posix.basenameWithoutExtension(_basename(name));

File _localFile(String path) {
  if (path.startsWith('file:')) return File.fromUri(Uri.parse(path));
  if (RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(path) ||
      path.startsWith('content:')) {
    throw UnsupportedError('Import requires a readable local file path');
  }
  return File(path);
}

Future<void> _ensureDirectory(Directory directory) async {
  var type = await FileSystemEntity.type(directory.path, followLinks: false);
  if (type == FileSystemEntityType.notFound) {
    await directory.create();
    type = await FileSystemEntity.type(directory.path, followLinks: false);
  }
  if (type != FileSystemEntityType.directory) {
    throw FileSystemException(
      'Storage path is not a directory',
      directory.path,
    );
  }
}

void _checkMediaSize(int size) {
  if (size < 0 || size > _maxMediaBytes) {
    throw const FormatException('Audio exceeds the 2 GiB storage limit');
  }
}

class _DigestSink implements Sink<crypto.Digest> {
  crypto.Digest? value;

  @override
  void add(crypto.Digest data) => value = data;

  @override
  void close() {}
}

Future<String> _copyAndHash(
  Stream<List<int>> bytes,
  File destination, {
  int? contentLength,
}) async {
  final digest = _DigestSink();
  final hasher = crypto.sha256.startChunkedConversion(digest);
  final output = await destination.open(mode: FileMode.write);
  var length = 0;
  try {
    await for (final chunk in bytes) {
      length += chunk.length;
      _checkMediaSize(length);
      if (contentLength != null && length > contentLength) {
        throw const FormatException(
          'Audio exceeds its advertised content length',
        );
      }
      await output.writeFrom(chunk);
      hasher.add(chunk);
    }
    if (contentLength != null && length != contentLength) {
      throw const FormatException(
        'Audio is shorter than its advertised content length',
      );
    }
    if (length == 0) throw const FormatException('Audio file is empty');
    await output.flush();
  } finally {
    hasher.close();
    await output.close();
  }
  return digest.value!.toString();
}

class _PreparedAudio {
  const _PreparedAudio({
    required this.path,
    required this.digest,
    required this.extension,
    required this.title,
  });

  final String path;
  final String digest;
  final String extension;
  final String title;
}

class _ZipResult {
  const _ZipResult(this.audio, this.total);

  final List<_PreparedAudio> audio;
  final int total;
}

// Kept outside LibraryStore so the isolate closure cannot capture its pending
// futures, caller callbacks, or other objects that cannot cross isolate ports.
Future<_ZipResult> _runZipWorker(
  String path,
  String staging,
  SendPort progress,
) => Isolate.run(() => _extractZip(path, staging, progress));

Future<_ZipResult> _extractZip(
  String path,
  String staging,
  SendPort progress,
) async {
  final input = InputFileStream(path);
  try {
    // Preflight is essential: ZipDecoder reads symlink targets into RAM while
    // decoding, before the caller can reject an ArchiveFile. Iterate bounded
    // headers first, without decompressing data or retaining every header.
    final directory = ZipDirectory();
    var count = 0;
    var expanded = 0;
    for (final header in directory.headers(input, verify: true)) {
      if (++count > _maxZipEntries ||
          directory.centralDirectorySize > _maxZipDirectoryBytes) {
        throw const FormatException(
          'ZIP has too many entries or too much metadata',
        );
      }
      _checkZipPath(header.filename);
      final type = (header.externalFileAttributes >> 16) & 0xf000;
      if (type != 0 && type != 0x8000 && type != 0x4000) {
        throw const FormatException(
          'ZIP links and special files are not supported',
        );
      }
      if ((header.generalPurposeBitFlag & 1) != 0) {
        throw const FormatException('Encrypted ZIP entries are not supported');
      }
      if (header.compressionMethod != 0 && header.compressionMethod != 8) {
        throw const FormatException(
          'Only stored and deflate ZIP entries are supported',
        );
      }
      // A forged local header must not select an encrypted/non-streaming codec
      // after passing the central-directory checks above.
      final local = header.file;
      if (local == null ||
          (local.flags & 1) != 0 ||
          (local.compressionMethod != CompressionType.none &&
              local.compressionMethod != CompressionType.deflate) ||
          local.unsupportedMethod != null) {
        throw const FormatException('Unsupported ZIP local file header');
      }
      _checkMediaSize(header.uncompressedSize);
      if (header.compressedSize < 0 || header.compressedSize > input.length) {
        throw const FormatException('Invalid ZIP compressed size');
      }
      if (header.uncompressedSize > _ratioThreshold &&
          header.uncompressedSize > header.compressedSize * _maxZipRatio) {
        throw const FormatException('ZIP expansion ratio exceeds 200:1');
      }
      expanded += header.uncompressedSize;
      if (expanded > _maxZipExpandedBytes) {
        throw const FormatException(
          'ZIP exceeds the 8 GiB expanded size limit',
        );
      }
    }
    if (directory.filePosition < 0 ||
        directory.numberOfThisDisk != 0 ||
        directory.diskWithTheStartOfTheCentralDirectory != 0 ||
        directory.totalCentralDirectoryEntries != count ||
        directory.totalCentralDirectoryEntriesOnThisDisk != count ||
        directory.centralDirectorySize > _maxZipDirectoryBytes) {
      throw const FormatException('Invalid, oversized, or split ZIP archive');
    }
    input.position = 0;
    final archive = ZipDecoder().decodeStream(input, verify: true);
    final entries = archive.files.where((entry) {
      final name = entry.name.replaceAll('\\', '/');
      return entry.isFile &&
          !entry.isSymbolicLink &&
          !name.split('/').contains('__MACOSX') &&
          !_basename(name).startsWith('._') &&
          _audioExtension(name) != null;
    }).toList();
    progress.send(<int>[0, entries.length]);
    final prepared = <_PreparedAudio>[];
    var written = 0;
    for (var index = 0; index < entries.length; index++) {
      final entry = entries[index];
      _checkZipPath(entry.name);
      _checkMediaSize(entry.size);
      final temporary = File(p.join(staging, '$index.part'));
      final output = _LimitedZipOutput(
        temporary.path,
        entry.size,
        _maxZipExpandedBytes - written,
      );
      try {
        entry.writeContent(output);
        output.flush();
        if (output.length != entry.size) {
          throw const FormatException(
            'ZIP entry has an incorrect expanded size',
          );
        }
        written += output.length;
      } finally {
        await output.close();
      }
      // A second sequential disk pass avoids caching decompressed audio and
      // keeps the archive output API independent of the hashing implementation.
      final digest = await crypto.sha256.bind(temporary.openRead()).first;
      if (entry.size == 0) {
        throw const FormatException('ZIP audio entry is empty');
      }
      prepared.add(
        _PreparedAudio(
          path: temporary.path,
          digest: digest.toString(),
          extension: _audioExtension(entry.name)!,
          title: _title(entry.name),
        ),
      );
      progress.send(<int>[index + 1, entries.length]);
    }
    return _ZipResult(prepared, entries.length);
  } finally {
    await input.close();
  }
}

void _checkZipPath(String name) {
  final normalized = name.replaceAll('\\', '/');
  if (name.isEmpty ||
      name.length > 4096 ||
      name.contains('\u0000') ||
      p.posix.isAbsolute(normalized) ||
      p.windows.isAbsolute(name) ||
      RegExp(r'^[a-zA-Z]:').hasMatch(normalized) ||
      normalized.split('/').contains('..')) {
    throw const FormatException('Unsafe ZIP entry path');
  }
}

/// Limit actual writes as well as advertised sizes, including ZIPs with forged
/// size fields. Do not rely solely on the archive library's decompression guard.
class _LimitedZipOutput extends OutputFileStream {
  _LimitedZipOutput(String path, this.entryLimit, this.remainingTotal)
    : super.withFileHandle(FileHandle(path, mode: FileAccess.write));

  final int entryLimit;
  final int remainingTotal;

  void _check(int count) {
    if (count < 0 ||
        count > entryLimit - length ||
        count > remainingTotal - length) {
      throw const FormatException('ZIP output exceeds its expanded size limit');
    }
  }

  @override
  void writeByte(int value) {
    _check(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _check(length ?? bytes.length);
    super.writeBytes(bytes, length: length);
  }

  @override
  void writeRange(Uint8List bytes, int start, int end) {
    _check(end - start);
    super.writeRange(bytes, start, end);
  }

  @override
  void writeZeros(int count) {
    _check(count);
    super.writeZeros(count);
  }
}

// Keep the isolate closure free of file handles and pending store operations.
Future<List<int>> _encodeLibrary(Map<String, dynamic> snapshot) =>
    Isolate.run(() => JsonUtf8Encoder().convert(snapshot));
