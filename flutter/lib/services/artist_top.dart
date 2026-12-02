import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models.dart';

class ArtistTopException implements Exception {
  final String message;
  const ArtistTopException(this.message);

  @override
  String toString() => message;
}

/// Discovery metadata from Deezer's public artist /top endpoint. Its response
/// order is the provider's top order, not a local sort of the numeric rank field.
/// No preview URL is used as a playable source or requested by this service.
class ArtistTop {
  static const _maxBytes = 2 * 1024 * 1024;
  static const _maxPending = 16;
  final http.Client _client;
  final bool _ownsClient;
  final Duration requestTimeout;
  final Duration requestInterval;
  final Duration positiveTtl;
  final Duration negativeTtl;
  final int cacheCapacity;
  final _cache = <String, _TopCache>{};
  final _inflight = <String, Future<List<Track>>>{};
  Future<void> _tail = Future<void>.value();
  DateTime? _lastRequest;
  bool _disposed = false;

  ArtistTop({
    http.Client? client,
    this.requestTimeout = const Duration(seconds: 10),
    this.requestInterval = const Duration(milliseconds: 250),
    this.positiveTtl = const Duration(hours: 1),
    this.negativeTtl = const Duration(minutes: 5),
    this.cacheCapacity = 64,
  }) : assert(cacheCapacity > 0),
       assert(requestTimeout > Duration.zero),
       assert(!requestInterval.isNegative),
       _client = client ?? http.Client(),
       _ownsClient = client == null;

  Future<List<Track>> songs(String artist) async {
    _checkOpen();
    artist = artist.replaceAll(RegExp(r'[\s\u00a0]+'), ' ').trim();
    if (artist.length > 200) artist = artist.substring(0, 200);
    final key = _normalize(artist);
    if (key.isEmpty) return const [];
    final cached = _cache.remove(key);
    if (cached != null && cached.expires.isAfter(DateTime.now())) {
      _cache[key] = cached;
      return cached.tracks;
    }
    final pending = _inflight[key];
    if (pending != null) return pending;
    if (_inflight.length >= _maxPending) {
      throw const ArtistTopException(
        'Слишком много запросов к Deezer. Повторите позже',
      );
    }
    final future = _load(artist, key);
    _inflight[key] = future;
    try {
      final tracks = await future;
      if (!_disposed) {
        _cache[key] = _TopCache(
          tracks,
          DateTime.now().add(tracks.isEmpty ? negativeTtl : positiveTtl),
        );
        while (_cache.length > cacheCapacity) {
          _cache.remove(_cache.keys.first);
        }
      }
      return tracks;
    } finally {
      _inflight.remove(key);
    }
  }

  Future<List<Track>> _load(String artist, String key) async {
    final search = await _data('/search/artist', {'q': artist, 'limit': '25'});
    String? id;
    for (final row in search.take(25).whereType<Map<String, dynamic>>()) {
      if (row['type'] == 'artist' && _normalize(_text(row['name'])) == key) {
        id = _id(row['id']);
        if (id != null) break;
      }
    }
    if (id == null) return const [];
    // Construct a fixed trusted URL; never follow tracklist/next from JSON.
    final rows = await _data('/artist/$id/top', {'limit': '100'});
    final tracks = <String, Track>{};
    for (final row in rows.take(100).whereType<Map<String, dynamic>>()) {
      final trackId = _id(row['id']);
      final credit = row['artist'];
      final album = row['album'];
      if (trackId == null ||
          row['type'] != 'track' ||
          credit is! Map<String, dynamic> ||
          _text(row['title']).isEmpty ||
          _text(credit['name']).isEmpty) {
        continue;
      }
      // Top includes collaborations where the requested artist is a contributor
      // rather than the primary artist. Preserve those and their primary credit.
      final contributors = row['contributors'];
      final credited =
          _id(credit['id']) == id ||
          (contributors is List &&
              contributors.whereType<Map<String, dynamic>>().any(
                (person) => _id(person['id']) == id,
              ));
      if (!credited) continue;
      final duration = row['duration'];
      tracks.putIfAbsent(
        trackId,
        () => Track(
          id: 'deezer:$trackId',
          title: _text(row['title']),
          artist: _text(credit['name']),
          album: album is Map<String, dynamic> ? _text(album['title']) : '',
          artwork: album is Map<String, dynamic>
              ? _artwork(album['cover_xl'])
              : null,
          durationMs: duration is int && duration >= 0 && duration <= 604800
              ? duration * 1000
              : 0,
          source: '',
          kind: 'discovery',
          // Deezer ids must not be interpreted as Hitmox or Apple identities.
          artistId: '',
          albumId: '',
        ),
      );
    }
    return List<Track>.unmodifiable(tracks.values);
  }

  Future<List<dynamic>> _data(String path, Map<String, String> query) async {
    final previous = _tail;
    final finished = Completer<void>();
    _tail = finished.future;
    try {
      await previous;
      _checkOpen();
      final last = _lastRequest;
      if (last != null) {
        final delay = requestInterval - DateTime.now().difference(last);
        if (delay > Duration.zero) await Future<void>.delayed(delay);
      }
      _checkOpen();
      _lastRequest = DateTime.now();
      return await _fetch(Uri.https('api.deezer.com', path, query));
    } on TimeoutException {
      throw const ArtistTopException(
        'Deezer не ответил вовремя. Повторите запрос',
      );
    } on http.ClientException {
      throw const ArtistTopException('Не удалось подключиться к Deezer');
    } on FormatException {
      throw const ArtistTopException('Deezer вернул некорректные данные');
    } finally {
      finished.complete();
    }
  }

  Future<List<dynamic>> _fetch(Uri uri) async {
    final request = http.Request('GET', uri)
      ..followRedirects = false
      ..headers.addAll(const {
        'Accept': 'application/json',
        'User-Agent': 'OleniyMusic/1.0',
      });
    final clock = Stopwatch()..start();
    var expired = false;
    final response = await _client
        .send(request)
        .then((response) {
          if (expired || _disposed) {
            unawaited(response.stream.listen(null).cancel());
            throw const ArtistTopException('Запрос Deezer отменён');
          }
          return response;
        })
        .timeout(
          requestTimeout,
          onTimeout: () {
            expired = true;
            throw TimeoutException('Deezer');
          },
        );
    if (response.statusCode != 200 ||
        (response.contentLength ?? 0) > _maxBytes) {
      await response.stream.listen(null).cancel();
      throw ArtistTopException(
        response.statusCode != 200
            ? 'Deezer недоступен (HTTP ${response.statusCode})'
            : 'Ответ Deezer слишком большой',
      );
    }
    final reader = StreamIterator<List<int>>(response.stream);
    final bytes = BytesBuilder(copy: false);
    try {
      while (await reader.moveNext().timeout(requestTimeout - clock.elapsed)) {
        _checkOpen();
        if (bytes.length + reader.current.length > _maxBytes) {
          throw const ArtistTopException('Ответ Deezer слишком большой');
        }
        bytes.add(reader.current);
      }
    } finally {
      await reader.cancel();
    }
    _checkOpen();
    final decoded = jsonDecode(utf8.decode(bytes.takeBytes()));
    if (decoded is! Map<String, dynamic> ||
        decoded['data'] is! List ||
        decoded.containsKey('error')) {
      throw const ArtistTopException(
        'Deezer вернул некорректные данные или ошибку',
      );
    }
    return decoded['data'] as List;
  }

  void _checkOpen() {
    if (_disposed) throw StateError('ArtistTop disposed');
  }

  /// Injected clients remain owned by the caller.
  void dispose() {
    _disposed = true;
    _cache.clear();
    if (_ownsClient) _client.close();
  }

  static String _normalize(String value) => value
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();

  static String _text(Object? value) => value is String
      ? value.trim().substring(0, value.trim().length.clamp(0, 300))
      : '';

  static String? _id(Object? value) {
    final text = value is int || value is String ? value.toString() : '';
    return RegExp(r'^[1-9][0-9]{0,19}$').hasMatch(text) ? text : null;
  }

  static String? _artwork(Object? value) {
    if (value is! String ||
        value.contains(RegExp(r'[\x00-\x20\x7f\\]')) ||
        RegExp(r'^https://[^/?#]*@').hasMatch(value)) {
      return null;
    }
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'cdn-images.dzcdn.net' ||
        uri.authority.contains('@') ||
        uri.port != 443 ||
        uri.hasFragment) {
      return null;
    }
    return uri.toString();
  }
}

class _TopCache {
  final List<Track> tracks;
  final DateTime expires;
  _TopCache(this.tracks, this.expires);
}
