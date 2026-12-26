import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../models.dart';
import 'music_metadata.dart';

/// A lazy, native image cache. Call [resolve] only for artwork being displayed.
///
/// [enrich] may supply an exact metadata match when the original cover fails.
/// An injected client remains owned by its caller and must be a public client
/// without backend authentication middleware.
class ArtworkCache {
  static const _maxBytes = 8 * 1024 * 1024;
  static const _parallelism = 4;
  static const _maxPending = 256;
  static const _maxNegative = 256;
  static const _negativeTtl = Duration(minutes: 5);
  static const _connectTimeout = Duration(seconds: 12);
  static const _readTimeout = Duration(seconds: 20);
  // Enrichment may wait behind the metadata service's rate limited queue.
  static const _metadataTimeout = Duration(seconds: 90);

  final Directory _directory;
  final Directory _networkDirectory;
  final http.Client _client;
  final bool _ownsClient;
  final Future<Track?> Function(Track)? _enrich;
  final _pending = <String, _ArtworkJob>{};
  final MusicMetadata _metadata;
  final bool _ownsMetadata;
  final bool _hasSharedMetadata;
  final bool Function()? allowNetwork;
  bool get networkAvailable => allowNetwork?.call() ?? true;
  final _lookupFlights = <String, Future<_ArtworkLookup>>{};
  final _lookups = <String, _ArtworkLookup>{};
  final _queue = Queue<_ImageJob>();
  final _downloads = <String, Future<String?>>{};
  final Map<String, Timer> _negative = {};
  final _validatedFiles = <String, FileStat>{};
  int _running = 0;
  bool _disposed = false;

  ArtworkCache(
    Directory directory, {
    http.Client? client,
    Future<Track?> Function(Track)? enrich,
    MusicMetadata? metadata,
    this.allowNetwork,
  }) : _directory = Directory(p.normalize(directory.absolute.path)),
       _networkDirectory = Directory(
         p.join(p.normalize(directory.absolute.path), 'artwork-cache'),
       ),
       _client = client ?? http.Client(),
       _ownsClient = client == null,
       _enrich = enrich,
       _metadata = metadata ?? MusicMetadata(client: client),
       _ownsMetadata = metadata == null,
       _hasSharedMetadata = metadata != null;

  /// Returns a persisted absolute filename, or null on any unavailable cover.
  /// [refresh] bypasses both disk reuse and the five minute failure cache.
  Future<String?> resolveThumbnail(Track track, {bool refresh = false}) =>
      resolve(track, refresh: refresh);

  /// Full covers explicitly opt into matched iTunes artwork. This never calls
  /// the legacy, possibly mutating [enrich] callback. Keep showing the thumbnail
  /// while awaiting this future; the returned path is validated and persisted.
  Future<String?> resolve(
    Track track, {
    bool refresh = false,
    bool highQuality = false,
  }) {
    if (_disposed ||
        (track.artwork?.length ?? 0) > ((_maxBytes + 2) ~/ 3) * 4 + 128 ||
        (track.kind == 'demo' && (track.artwork?.trim().isEmpty ?? true))) {
      return Future.value(null);
    }
    final key = _hash(
      jsonEncode([
        track.id,
        track.kind,
        if (track.yandexId.isNotEmpty) track.yandexId,
        track.title,
        track.artist,
        track.album,
        track.artwork,
        highQuality,
        track.durationMs,
      ]),
    );
    final pending = _pending[key];
    if (pending != null) return pending.result.future;
    if (!refresh && _negative.containsKey(key)) return Future.value(null);
    if (_pending.length >= _maxPending) return Future.value(null);
    _negative.remove(key)?.cancel();
    final job = _ArtworkJob(key, track, refresh, highQuality);
    _pending[key] = job;
    // Only HTTP image transfers occupy image slots. Metadata can wait on its
    // own bounded, rate-limited queue without starving visible thumbnails.
    unawaited(_run(job));
    return job.result.future;
  }

  void _pump() {
    while (!_disposed && _running < _parallelism && _queue.isNotEmpty) {
      final job = _queue.removeFirst();
      _running++;
      unawaited(_runImage(job));
    }
  }

  Future<void> _runImage(_ImageJob job) async {
    try {
      final path = await _loadImage(job.uri, job.owner);
      if (!job.result.isCompleted) job.result.complete(path);
    } catch (_) {
      if (!job.result.isCompleted) job.result.complete(null);
    } finally {
      _downloads.remove(job.uri.toString());
      _running--;
      _pump();
    }
  }

  Future<void> _run(_ArtworkJob job) async {
    String? result;
    try {
      result = await _resolve(job);
    } catch (_) {
      // Transport, filesystem and metadata failures are optional UI artwork.
    } finally {
      if (_disposed) result = null;
      if (!_disposed && result == null && (allowNetwork?.call() ?? true)) {
        if (_negative.length >= _maxNegative) {
          _negative.remove(_negative.keys.first)?.cancel();
        }
        _negative[job.key] = Timer(_negativeTtl, () {
          _negative.remove(job.key);
        });
      }
      _pending.remove(job.key);
      if (!job.result.isCompleted) job.result.complete(result);
    }
  }

  Future<String?> _resolve(_ArtworkJob job) async {
    final local = await _localArtwork(job.track.artwork);
    if (local != null) return local;
    final inline = await _inlineArtwork(
      job.track.artwork,
      refresh: job.refresh,
    );
    if (inline != null) return inline;
    final id = job.track.yandexId;
    if (job.track.kind == 'server' && RegExp(r'^[0-9]{1,18}$').hasMatch(id)) {
      // The exact recording takes precedence over stale title-based matches.
      final key = Uri.https('api.music.yandex.net', '/tracks/$id');
      if (!job.refresh) {
        final saved = await _cached(key);
        if (saved != null) return saved;
      }
      if (allowNetwork?.call() ?? true) {
        final path = await _image(key, job);
        if (path != null) return path;
      }
    }
    final original = _safeUrl(job.track.artwork);
    if ((allowNetwork?.call() ?? true) &&
        job.highQuality &&
        job.track.providerLink == null &&
        job.track.kind != 'album' &&
        job.track.kind != 'demo') {
      final hq = await _highQuality(job);
      if (hq != null) return hq;
    }
    if (!job.refresh) {
      if (original != null) {
        final cached = await _cached(original);
        if (cached != null) return cached;
      }
      // Persist the fallback URL, not a filename supplied by metadata. This
      // permits reuse after restart without repeating the metadata request.
      final alias = _alias(job.key);
      try {
        if (await alias.exists() && await alias.length() <= 4096) {
          final uri = _safeUrl(await alias.readAsString());
          if (uri != null) {
            final cached = await _cached(uri);
            if (cached != null) return cached;
          }
        }
      } on FileSystemException {
        // A deleted or unreadable alias must not prevent a fresh download.
      } on FormatException {
        // Treat corrupt metadata exactly like a missing alias.
      }
    }
    if (!(allowNetwork?.call() ?? true)) return null;
    _checkOpen();
    if (original != null) {
      final path = await _image(original, job);
      if (path != null) return path;
    }
    _checkOpen();
    final enrich = _enrich;
    if (job.highQuality || job.track.kind == 'album') return null;
    // A supplied pure metadata service is preferred over a legacy callback.
    // Only request the original 100px artwork for a thumbnail miss.
    if (_hasSharedMetadata) return _metadataThumbnail(job, original);
    if (enrich == null) return null;
    final enriched = await _wait(
      Future.sync(() => enrich(job.track)),
      job,
      _metadataTimeout,
    );
    if (enriched == null || !_sameMetadata(job.track, enriched)) return null;
    final inlineFallback = await _inlineArtwork(
      enriched.artwork,
      refresh: job.refresh,
    );
    if (inlineFallback != null) return inlineFallback;
    final fallback = _safeUrl(enriched.artwork);
    if (fallback == null || fallback == original) return null;
    final path = await _image(fallback, job);
    if (path != null) {
      try {
        await _atomicWrite(_alias(job.key), utf8.encode(fallback.toString()));
      } on FileSystemException {
        // The image itself is already persisted even if the alias cannot be.
      }
    }
    return path;
  }

  Future<String?> _metadataThumbnail(_ArtworkJob job, Uri? original) async {
    final key = _hash('itunes-v1:${MusicMetadata.recordingKey(job.track)}');
    final lookup = await _wait(_lookup(key, job), job, _metadataTimeout);
    final match = lookup.match;
    if (match == null || !MusicMetadata.matches(job.track, match)) return null;
    final uri = _safeUrl(match.artwork);
    if (uri == null || uri == original || !_domain(uri.host, 'mzstatic.com')) {
      return null;
    }
    // Use artworkUrl100 verbatim; size negotiation is exclusive to HQ jobs.
    final path = await _image(uri, job);
    if (path != null) {
      try {
        await _atomicWrite(_alias(job.key), utf8.encode(uri.toString()));
      } on FileSystemException {
        // The downloaded image remains usable without an alias.
      }
    }
    return path;
  }

  Future<String?> _image(Uri uri, _ArtworkJob job) {
    final key = uri.toString();
    final pending = _downloads[key];
    if (pending != null) return pending;
    _checkOpen();
    if (_queue.length >= _maxPending) return Future.value(null);
    final image = _ImageJob(uri, job);
    _downloads[key] = image.result.future;
    if (job.highQuality) {
      _queue.addFirst(image);
    } else {
      _queue.addLast(image);
    }
    _pump();
    return image.result.future;
  }

  Future<String?> _highQuality(_ArtworkJob job) async {
    try {
      final key = _hash('itunes-v1:${MusicMetadata.recordingKey(job.track)}');
      final lookup = await _wait(_lookup(key, job), job, _metadataTimeout);
      final match = lookup.match;
      if (match == null || !MusicMetadata.matches(job.track, match)) {
        return null;
      }
      final original = _safeUrl(match.artwork);
      if (original == null || !_domain(original.host, 'mzstatic.com')) {
        return null;
      }
      if (!job.refresh && lookup.retryAfter?.isAfter(DateTime.now()) == true) {
        final winner = _safeUrl(lookup.winner);
        return winner == null ? null : await _cached(winner);
      }
      if (!job.refresh && lookup.winner != null) {
        final winner = _safeUrl(lookup.winner);
        if (winner != null) {
          final cached = await _cached(winner);
          if (cached != null) return cached;
        }
      }
      final candidates = <Uri>[];
      if (original.pathSegments.lastOrNull == '100x100bb.jpg') {
        for (final size in ['3000x3000bb.jpg', '1000x1000bb.jpg']) {
          candidates.add(
            original.replace(
              pathSegments: [
                ...original.pathSegments.take(original.pathSegments.length - 1),
                size,
              ],
            ),
          );
        }
      }
      candidates.add(original);
      for (final candidate in candidates) {
        final path = await _image(candidate, job);
        if (path == null) continue;
        lookup.winner = candidate.toString();
        lookup.retryAfter = null;
        await _saveLookup(key, lookup);
        return path;
      }
      // A matched URL whose sizes are all unavailable also needs a retry TTL.
      // Preserve the match, but do not redownload failures on every rebuild.
      lookup.winner = null;
      lookup.retryAfter = DateTime.now().add(_negativeTtl);
      await _saveLookup(key, lookup);
    } catch (_) {
      // An unavailable metadata service must still allow the provider cover.
    }
    return null;
  }

  Future<_ArtworkLookup> _lookup(String key, _ArtworkJob job) async {
    final pending = _lookupFlights[key];
    if (pending != null) return pending;
    final future = _loadLookup(key, job);
    _lookupFlights[key] = future;
    try {
      return await future;
    } finally {
      _lookupFlights.remove(key);
    }
  }

  Future<_ArtworkLookup> _loadLookup(String key, _ArtworkJob job) async {
    if (!job.refresh) {
      final memory = _lookups[key];
      if (memory != null && memory.expires.isAfter(DateTime.now())) {
        return memory;
      }
      try {
        final file = _lookupFile(key);
        if (await file.exists() && await file.length() <= 16384) {
          final lookup = _ArtworkLookup.fromJson(
            jsonDecode(await file.readAsString()),
          );
          if (lookup.expires.isAfter(DateTime.now())) {
            _rememberLookup(key, lookup);
            return lookup;
          }
        }
      } catch (_) {
        // Missing, expired or corrupt disk lookups are safe to replace.
      }
    }
    final match = await _wait(
      // Persist a duration-independent candidate. Duration often arrives after
      // playback starts and is validated separately by each resolving caller.
      _metadata.metadata(
        job.track.copyWith(durationMs: 0),
        refresh: job.refresh,
        highPriority: job.highQuality,
      ),
      job,
      _metadataTimeout,
    );
    _checkOpen();
    final lookup = _ArtworkLookup(
      match,
      DateTime.now().add(
        match == null ? _negativeTtl : const Duration(hours: 24),
      ),
    );
    _rememberLookup(key, lookup);
    await _saveLookup(key, lookup);
    return lookup;
  }

  void _rememberLookup(String key, _ArtworkLookup value) {
    _lookups.remove(key);
    _lookups[key] = value;
    while (_lookups.length > _maxNegative) {
      _lookups.remove(_lookups.keys.first);
    }
  }

  File _lookupFile(String key) =>
      File(p.join(_networkDirectory.path, '$key.itunes.json'));

  Future<void> _saveLookup(String key, _ArtworkLookup lookup) async {
    try {
      await _atomicWrite(
        _lookupFile(key),
        utf8.encode(jsonEncode(lookup.toJson())),
      );
    } on FileSystemException {
      // Disk persistence is optional; the in-memory lookup remains usable.
    }
  }

  Future<Uri?> _yandexCover(Uri uri, _ArtworkJob job) async {
    final request = http.Request('GET', uri)..followRedirects = false;
    final response = await _wait(_client.send(request), job, _connectTimeout);
    final reader = StreamIterator<List<int>>(response.stream);
    try {
      if (response.statusCode != 200) return null;
      final data = await _wait(
        _body(reader, limit: 512 * 1024),
        job,
        _readTimeout,
      );
      if (data == null) return null;
      final rows = jsonDecode(utf8.decode(data))['result'];
      if (rows is! List) return null;
      for (final row in rows.whereType<Map>()) {
        if (row['id'].toString() != job.track.yandexId) continue;
        final albums = row['albums'];
        final album = albums is List
            ? albums.whereType<Map>().firstOrNull
            : null;
        final cover = row['coverUri'] ?? album?['coverUri'];
        if (cover is! String) return null;
        final url = _safeUrl('https://${cover.replaceAll("%%", "600x600")}');
        if (url?.host == 'avatars.yandex.net' ||
            url?.host == 'avatars.mds.yandex.net')
          return url;
      }
      return null;
    } finally {
      unawaited(reader.cancel().catchError((Object _) {}));
    }
  }

  Future<String?> _loadImage(Uri uri, _ArtworkJob job) async {
    try {
      if (!job.refresh) {
        final cached = await _cached(uri);
        if (cached != null) return cached;
      }
      _checkOpen();
      final imageUri = uri.host == 'api.music.yandex.net'
          ? await _yandexCover(uri, job)
          : uri;
      if (imageUri == null || !(allowNetwork?.call() ?? true)) return null;
      _checkOpen();
      final abort = Completer<void>();
      void cancel() {
        if (!abort.isCompleted) abort.complete();
      }

      final request =
          http.AbortableRequest('GET', imageUri, abortTrigger: abort.future)
            ..followRedirects = false
            ..maxRedirects = 0
            ..headers['Accept'] = 'image/*';
      var abandoned = false;
      try {
        final response = await _wait(
          _client.send(request).then((response) {
            if (abandoned || _disposed) {
              unawaited(response.stream.listen((_) {}).cancel());
              throw const _ArtworkCancelled();
            }
            return response;
          }),
          job,
          _connectTimeout,
        );
        final length = response.contentLength;
        final mime = response.headers['content-type']
            ?.split(';')
            .first
            .trim()
            .toLowerCase();
        if (response.statusCode != 200 ||
            (length != null && (length <= 0 || length > _maxBytes)) ||
            (mime != null &&
                !const {
                  'image/png',
                  'image/jpeg',
                  'image/webp',
                  'image/gif',
                  'application/octet-stream',
                }.contains(mime))) {
          unawaited(response.stream.listen((_) {}).cancel());
          return null;
        }
        final reader = StreamIterator<List<int>>(response.stream);
        try {
          final data = await _wait(_body(reader), job, _readTimeout);
          if (data == null ||
              (length != null && data.length != length) ||
              !await _validImage(data)) {
            return null;
          }
          _checkOpen();
          final file = _file(uri);
          await _atomicWrite(file, data);
          return file.path;
        } finally {
          // Cancels stalled/oversized bodies, without awaiting an uncooperative
          // transport's cancellation future before releasing the queue slot.
          unawaited(reader.cancel().catchError((Object _) {}));
        }
      } finally {
        abandoned = true;
        cancel();
      }
    } catch (_) {
      return null;
    }
  }

  static Future<Uint8List?> _body(
    StreamIterator<List<int>> reader, {
    int limit = _maxBytes,
  }) async {
    final bytes = BytesBuilder(copy: false);
    while (await reader.moveNext()) {
      final chunk = reader.current;
      if (chunk.length > limit - bytes.length) return null;
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  Future<T> _wait<T>(
    Future<T> future,
    _ArtworkJob job,
    Duration timeout,
  ) async {
    _checkOpen();
    final result = Completer<T>();
    void cancel() {
      if (!result.isCompleted) result.completeError(const _ArtworkCancelled());
    }

    job.cancellers.add(cancel);
    final timer = Timer(timeout, () {
      if (!result.isCompleted) {
        result.completeError(TimeoutException('Artwork'));
      }
    });
    future.then(
      (value) {
        if (!result.isCompleted) result.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        if (!result.isCompleted) {
          result.completeError(error, stack);
        }
      },
    );
    try {
      return await result.future;
    } finally {
      timer.cancel();
      job.cancellers.remove(cancel);
    }
  }

  File _file(Uri uri) =>
      File(p.join(_networkDirectory.path, '${_hash(uri.toString())}.img'));

  File _alias(String key) => File(p.join(_networkDirectory.path, '$key.cover'));

  Future<String?> _inlineArtwork(String? value, {required bool refresh}) async {
    if (value == null ||
        !value.startsWith('data:') ||
        value.length > ((_maxBytes + 2) ~/ 3) * 4 + 128) {
      return null;
    }
    try {
      final data = UriData.parse(value);
      const magic = {
        'image/png': [0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10],
        'image/jpeg': [0xff, 0xd8, 0xff],
        'image/webp': [0x52, 0x49, 0x46, 0x46],
        'image/gif': [0x47, 0x49, 0x46],
      };
      final prefix = magic[data.mimeType.toLowerCase()];
      if (prefix == null || !data.isBase64) return null;
      final file = File(p.join(_networkDirectory.path, '${_hash(value)}.img'));
      if (!refresh) {
        final cached = await _localArtwork(file.path);
        if (cached != null) return cached;
      }
      final bytes = data.contentAsBytes();
      if (bytes.length > _maxBytes ||
          !await _validImage(bytes) ||
          bytes.length < prefix.length) {
        return null;
      }
      for (var i = 0; i < prefix.length; i++) {
        if (bytes[i] != prefix[i]) return null;
      }
      await _atomicWrite(file, bytes);
      return file.path;
    } on FormatException {
      return null;
    }
  }

  Future<String?> _localArtwork(String? value) async {
    if (value == null || !p.isAbsolute(value)) return null;
    final path = p.normalize(value);
    if (!p.isWithin(_directory.path, path)) return null;
    try {
      final root = await _directory.resolveSymbolicLinks();
      final file = File(await File(path).resolveSymbolicLinks());
      if (!p.isWithin(root, file.path)) return null;
      return await _checkedFile(file) == null ? null : path;
    } on FileSystemException {
      return null;
    }
  }

  Future<String?> _cached(Uri uri) => _localArtwork(_file(uri).path);

  Future<String?> _checkedFile(File file) async {
    try {
      final stat = await file.stat();
      if (stat.type != FileSystemEntityType.file ||
          stat.size == 0 ||
          stat.size > _maxBytes) {
        return null;
      }
      final known = _validatedFiles[file.path];
      if (known != null &&
          known.size == stat.size &&
          known.modified == stat.modified &&
          known.changed == stat.changed) {
        return file.path;
      }
      if (!await _validImage(await file.readAsBytes())) return null;
      _validatedFiles[file.path] = stat;
      while (_validatedFiles.length > _maxPending) {
        _validatedFiles.remove(_validatedFiles.keys.first);
      }
      return file.path;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> _atomicWrite(File target, List<int> bytes) async {
    _checkOpen();
    await _networkDirectory.create(recursive: true);
    final temporary = await _networkDirectory.createTemp('.artwork-');
    try {
      final file = File(p.join(temporary.path, 'data'));
      await file.writeAsBytes(bytes, flush: true);
      _checkOpen();
      await file.rename(target.path);
    } finally {
      await temporary.delete(recursive: true);
    }
  }

  static String _hash(String text) =>
      sha256.convert(utf8.encode(text)).toString();

  static bool _domain(String host, String root) =>
      host == root || host.endsWith('.$root');

  static Uri? _safeUrl(String? value) {
    if (value == null ||
        value.length > 4096 ||
        value.contains(RegExp(r'[\x00-\x20\x7f\\]')) ||
        RegExp(r'^https://[^/?#]*@', caseSensitive: false).hasMatch(value)) {
      return null;
    }
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        uri.port != 443 ||
        uri.hasFragment ||
        !(uri.host == 'avatars.yandex.net' ||
            uri.host == 'avatars.mds.yandex.net' ||
            _domain(uri.host, 'ytimg.com') ||
            _domain(uri.host, 'googleusercontent.com') ||
            _domain(uri.host, 'ggpht.com') ||
            _domain(uri.host, 'mzstatic.com') ||
            uri.host == 'cdn-images.dzcdn.net')) {
      return null;
    }
    return uri;
  }

  static bool _sameMetadata(Track a, Track b) {
    String normalize(String s) =>
        s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    return normalize(a.title) == normalize(b.title) &&
        normalize(a.artist) == normalize(b.artist) &&
        (a.album.trim().isEmpty || normalize(a.album) == normalize(b.album));
  }

  /// HTTP success, MIME and magic bytes alone cannot identify truncated images.
  /// The engine codec must decode a frame before a cover can replace the source.
  static Future<bool> _validImage(Uint8List bytes) async {
    if (!_signature(bytes)) return false;
    ui.Codec? codec;
    ui.Image? image;
    try {
      codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 1,
        targetHeight: 1,
      );
      image = (await codec.getNextFrame()).image;
      return image.width > 0 && image.height > 0;
    } catch (_) {
      return false;
    } finally {
      image?.dispose();
      codec?.dispose();
    }
  }

  static bool _signature(List<int> bytes) {
    bool starts(List<int> magic, [int offset = 0]) =>
        bytes.length >= offset + magic.length &&
        List.generate(
          magic.length,
          (i) => bytes[offset + i] == magic[i],
        ).every((equal) => equal);
    return starts([0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10]) ||
        starts([0xff, 0xd8, 0xff]) ||
        starts(ascii.encode('GIF87a')) ||
        starts(ascii.encode('GIF89a')) ||
        (starts(ascii.encode('RIFF')) && starts(ascii.encode('WEBP'), 8));
  }

  void _checkOpen() {
    if (_disposed) throw const _ArtworkCancelled();
  }

  /// Settles active/queued callers with null and cancels outstanding requests.
  /// A supplied client is never closed, so other public consumers can use it.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    for (final timer in _negative.values) {
      timer.cancel();
    }
    _negative.clear();
    for (final job in _pending.values) {
      for (final cancel in job.cancellers.toList()) {
        cancel();
      }
      job.result.complete(null);
    }
    _pending.clear();
    for (final image in _queue) {
      if (!image.result.isCompleted) image.result.complete(null);
    }
    _queue.clear();
    _downloads.clear();
    _lookups.clear();
    _validatedFiles.clear();
    if (_ownsMetadata) _metadata.dispose();
    if (_ownsClient) _client.close();
  }
}

class _ArtworkJob {
  final String key;
  final Track track;
  final bool refresh;
  final bool highQuality;
  final result = Completer<String?>();
  final cancellers = <void Function()>{};

  _ArtworkJob(this.key, this.track, this.refresh, this.highQuality);
}

class _ArtworkCancelled implements Exception {
  const _ArtworkCancelled();
}

class _ImageJob {
  final Uri uri;
  final _ArtworkJob owner;
  final result = Completer<String?>();
  _ImageJob(this.uri, this.owner);
}

class _ArtworkLookup {
  final SongMetadata? match;
  final DateTime expires;
  String? winner;
  DateTime? retryAfter;

  _ArtworkLookup(this.match, this.expires, {this.winner, this.retryAfter});

  Map<String, Object?> toJson() => {
    'expires': expires.millisecondsSinceEpoch,
    'winner': winner,
    'retryAfter': retryAfter?.millisecondsSinceEpoch,
    'match': match == null
        ? null
        : {
            'id': match!.id,
            'artistId': match!.artistId,
            'albumId': match!.albumId,
            'title': match!.title,
            'artist': match!.artist,
            'album': match!.album,
            'artwork': match!.artwork,
            'durationMs': match!.durationMs,
          },
  };

  factory _ArtworkLookup.fromJson(dynamic value) {
    final map = value as Map<String, dynamic>;
    final row = map['match'] as Map<String, dynamic>?;
    return _ArtworkLookup(
      row == null
          ? null
          : SongMetadata(
              id: row['id'] as String,
              artistId: row['artistId'] as String,
              albumId: row['albumId'] as String,
              title: row['title'] as String,
              artist: row['artist'] as String,
              album: row['album'] as String,
              artwork: row['artwork'] as String?,
              durationMs: row['durationMs'] as int,
            ),
      DateTime.fromMillisecondsSinceEpoch(map['expires'] as int),
      winner: map['winner'] as String?,
      retryAfter: map['retryAfter'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(map['retryAfter'] as int),
    );
  }
}
