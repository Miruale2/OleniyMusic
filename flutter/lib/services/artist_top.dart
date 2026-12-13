import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models.dart';
import 'public_catalog.dart' show CatalogArtist;

/// Catalog cards for the search screen. Audio is resolved elsewhere.
class DiscoverySearch {
  final List<Track> tracks;
  final List<CatalogArtist> artists;
  final List<Album> albums;

  const DiscoverySearch({
    this.tracks = const [],
    this.artists = const [],
    this.albums = const [],
  });
}

class ArtistTopException implements Exception {
  final String message;
  const ArtistTopException(this.message);

  @override
  String toString() => message;
}

/// Discovery metadata from Deezer's public search and artist endpoints. Response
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

  Future<DiscoverySearch> search(String query) async {
    _checkOpen();
    query = query.replaceAll(RegExp(r'[\s\u00a0]+'), ' ').trim();
    if (query.length > 200) query = query.substring(0, 200);
    if (query.isEmpty) return const DiscoverySearch();
    final songRows = await _data('/search', {'q': query, 'limit': '25'});
    final artistRows = await _data('/search/artist', {
      'q': query,
      'limit': '10',
    });
    final albumRows = await _data('/search/album', {'q': query, 'limit': '18'});
    final artists = <String, CatalogArtist>{};
    for (final row in artistRows.take(10).whereType<Map<String, dynamic>>()) {
      final id = _id(row['id']);
      final name = _text(row['name']);
      if (id == null || row['type'] != 'artist' || name.isEmpty) continue;
      artists.putIfAbsent(
        id,
        () => CatalogArtist(
          id: id,
          name: name,
          artwork: _artwork(row['picture_xl']),
        ),
      );
    }
    final albums = <String, Album>{};
    for (final row in albumRows.take(18).whereType<Map<String, dynamic>>()) {
      final id = _id(row['id']);
      final title = _text(row['title']);
      final credit = row['artist'];
      final artist = credit is Map<String, dynamic>
          ? _text(credit['name'])
          : '';
      if (id == null ||
          row['type'] != 'album' ||
          title.isEmpty ||
          artist.isEmpty) {
        continue;
      }
      albums.putIfAbsent(
        id,
        () => Album(
          id: 'deezer:$id',
          title: title,
          artist: artist,
          artwork: _artwork(row['cover_xl']),
        ),
      );
    }
    return DiscoverySearch(
      tracks: _tracks(songRows.take(25)),
      artists: List.unmodifiable(artists.values),
      albums: List.unmodifiable(albums.values),
    );
  }

  /// Tracks of an album found by [search], in Deezer's disc order.
  Future<List<Track>> albumTracks(Album album) async {
    _checkOpen();
    final id = album.id.startsWith('deezer:')
        ? _id(album.id.substring('deezer:'.length))
        : null;
    if (id == null) return const [];
    final rows = await _data('/album/$id/tracks', {'limit': '200'});
    return _tracks(rows.take(200), album: album);
  }

  static List<Track> _tracks(Iterable<dynamic> rows, {Album? album}) {
    final tracks = <String, Track>{};
    for (final row in rows.whereType<Map<String, dynamic>>()) {
      final track = _track(row, album: album);
      if (track != null) tracks.putIfAbsent(track.id, () => track);
    }
    return List.unmodifiable(tracks.values);
  }

  static Track? _track(Map<String, dynamic> row, {Album? album}) {
    final trackId = _id(row['id']);
    final credit = row['artist'];
    // Album track rows carry no album object of their own.
    final rowAlbum = row['album'];
    if (trackId == null ||
        row['type'] != 'track' ||
        credit is! Map<String, dynamic> ||
        _text(row['title']).isEmpty ||
        _text(credit['name']).isEmpty) {
      return null;
    }
    final duration = row['duration'];
    return Track(
      id: 'deezer:$trackId',
      title: _text(row['title']),
      artist: _text(credit['name']),
      album:
          album?.title ??
          (rowAlbum is Map<String, dynamic> ? _text(rowAlbum['title']) : ''),
      artwork:
          album?.artwork ??
          (rowAlbum is Map<String, dynamic>
              ? _artwork(rowAlbum['cover_xl'])
              : null),
      durationMs: duration is int && duration >= 0 && duration <= 604800
          ? duration * 1000
          : 0,
      source: '',
      kind: 'discovery',
      // Deezer ids must not be interpreted as Hitmox or Apple identities.
      artistId: '',
      albumId: album?.id ?? '',
    );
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
      final track = _track(row);
      if (track == null) continue;
      // Top includes collaborations where the requested artist is a contributor
      // rather than the primary artist. Preserve those and their primary credit.
      final contributors = row['contributors'];
      final credited =
          _id((row['artist'] as Map)['id']) == id ||
          (contributors is List &&
              contributors.whereType<Map<String, dynamic>>().any(
                (person) => _id(person['id']) == id,
              ));
      if (credited) tracks.putIfAbsent(track.id, () => track);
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
