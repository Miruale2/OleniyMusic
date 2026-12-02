import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models.dart';

/// Matched Apple metadata, with identities kept separate from a playable track's
/// provider (in particular, Hitmox's numeric artistId).
class SongMetadata {
  final String id;
  final String artistId;
  final String albumId;
  final String title;
  final String artist;
  final String album;
  final String? artwork;
  final int durationMs;

  const SongMetadata({
    required this.id,
    required this.artistId,
    required this.albumId,
    required this.title,
    required this.artist,
    required this.album,
    required this.artwork,
    required this.durationMs,
  });
}

/// Public iTunes Search/Lookup metadata only. No account credentials, preview
/// playback, disk writes or artwork downloads. The UI owns its image cache.
///
/// Requests are serialized and spaced to respect Apple's approximate 20/minute
/// search limit. Cache and in-flight identities include the operation and album.
class MusicMetadata {
  final http.Client _client;
  final bool _ownsClient;
  final Duration requestTimeout;
  final Duration requestInterval;
  final Duration positiveTtl;
  final Duration negativeTtl;
  final int cacheCapacity;
  final _cache = <String, _CacheEntry>{};
  final _inflight = <String, Future<Object?>>{};
  final _requests = Queue<_MetadataRequest>();
  bool _draining = false;
  DateTime? _lastRequest;
  bool _disposed = false;

  MusicMetadata({
    http.Client? client,
    this.requestTimeout = const Duration(seconds: 10),
    this.requestInterval = const Duration(milliseconds: 3100),
    this.positiveTtl = const Duration(hours: 24),
    this.negativeTtl = const Duration(minutes: 5),
    this.cacheCapacity = 256,
  }) : assert(cacheCapacity > 0),
       assert(!requestTimeout.isNegative),
       assert(!requestInterval.isNegative),
       _client = client ?? http.Client(),
       _ownsClient = client == null;

  Map<String, String> get headers => const {
    'Accept': 'application/json',
    'User-Agent': 'OleniyMusic/1.0',
  };

  /// Shared with the discovery resolver: exact normalized title, artist credits
  /// and version, with at most 12 seconds difference if durations are known.
  static bool sameRecording(Track a, Track b) {
    final title = _normalize(a.title);
    final artists = _artists(a.artist);
    if (title.isEmpty ||
        artists.isEmpty ||
        title != _normalize(b.title) ||
        artists != _artists(b.artist) ||
        _versions('${a.title} ${a.album}') !=
            _versions('${b.title} ${b.album}')) {
      return false;
    }
    return a.durationMs <= 0 ||
        b.durationMs <= 0 ||
        (a.durationMs - b.durationMs).abs() <= 12000;
  }

  /// Null means no confident match, including unavailable/malformed responses.
  /// The caller should keep the original track when this returns null.
  /// Existing artwork is retained: only ArtworkCache may promote a downloaded,
  /// validated HQ cover. Metadata alone cannot prove a provider cover is broken.
  Future<Track?> enrich(Track track) async {
    final match = await metadata(track);
    if (match == null) return null;
    return track.copyWith(
      album: track.album.trim().isEmpty ? match.album : track.album,
      artwork: (track.artwork?.trim().isNotEmpty ?? false)
          ? track.artwork
          : match.artwork,
      albumId: track.albumId.isEmpty ? match.albumId : track.albumId,
      durationMs: track.durationMs > 0 ? track.durationMs : match.durationMs,
    );
  }

  /// Provider IDs, artwork and late-arriving duration do not change a search.
  /// Duration is checked against cached candidates on every use instead.
  static String recordingKey(Track track) => jsonEncode([
    _artists(track.artist),
    _normalize(track.title),
    _normalize(track.album),
  ]);

  /// Apple identities are exposed here, never substituted for Hitmox artistId.
  Future<SongMetadata?> metadata(
    Track track, {
    bool refresh = false,
    bool highPriority = false,
  }) async {
    if (_disposed ||
        _normalize(track.artist).isEmpty ||
        _normalize(track.title).isEmpty) {
      return null;
    }
    final key = 'song:${recordingKey(track)}';
    if (refresh) _cache.remove(key);
    final results = await _cached<List<Map<String, dynamic>>>(key, () async {
      final rows = await _results('search', {
        'term': '${track.artist.trim()} ${track.title.trim()}',
        'entity': 'song',
        'limit': '10',
      }, highPriority: highPriority);
      // Cache only plausible candidates. A match miss gets negativeTtl,
      // while duration is still evaluated independently for every caller.
      return rows
          .where(
            (row) =>
                _song(row) &&
                _songMetadata(row).artwork != null &&
                matches(track.copyWith(durationMs: 0), _songMetadata(row)),
          )
          .toList();
    });
    SongMetadata? best;
    var bestScore = -1;
    for (final row in results) {
      if (!_song(row)) continue;
      final match = _songMetadata(row);
      if (match.artwork == null || !matches(track, match)) continue;
      final score =
          _normalize(track.album).isNotEmpty &&
              _normalize(match.album) == _normalize(track.album)
          ? 1
          : 0;
      if (score > bestScore) {
        best = match;
        bestScore = score;
      }
    }
    return best;
  }

  static bool matches(Track track, SongMetadata match) => sameRecording(
    track,
    Track(
      id: '',
      title: match.title,
      artist: match.artist,
      album: match.album,
      durationMs: match.durationMs,
      source: '',
    ),
  );

  Future<List<Album>> albums(String artist) async {
    final normalized = _normalize(artist);
    if (_disposed || normalized.isEmpty) return const [];
    return _cached<List<Album>>(jsonEncode(['albums', normalized]), () async {
      final artists = await _results('search', {
        'term': artist.trim(),
        'entity': 'musicArtist',
        'attribute': 'artistTerm',
        'limit': '25',
      });
      final ids = artists
          .where(
            (row) =>
                row['wrapperType'] == 'artist' &&
                _normalize(_text(row, 'artistName')) == normalized,
          )
          .map((row) => _appleId(row['artistId']))
          .where((id) => id.isNotEmpty)
          .toSet()
          .take(3);
      final results = <Map<String, dynamic>>[];
      for (final id in ids) {
        results.addAll(
          await _results('lookup', {
            'id': _lookupId(id)!,
            'entity': 'album',
            'limit': '200',
          }),
        );
      }
      if (!results.any((row) => row['wrapperType'] == 'collection')) {
        results.addAll(
          await _results('search', {
            'term': artist.trim(),
            'entity': 'album',
            'attribute': 'artistTerm',
            'media': 'music',
            'limit': '200',
          }),
        );
      }
      final albums = <String, Album>{};
      for (final row in results) {
        final id = _appleId(row['collectionId']);
        if (row['wrapperType'] != 'collection' ||
            row['collectionType'] != 'Album' ||
            _normalize(_text(row, 'artistName')) != normalized ||
            id.isEmpty ||
            _text(row, 'collectionName').isEmpty) {
          continue;
        }
        albums.putIfAbsent(
          id,
          () => Album(
            id: id,
            title: _text(row, 'collectionName'),
            artist: _text(row, 'artistName'),
            artistId: _appleId(row['artistId']),
            artwork: _artwork(row['artworkUrl100']),
          ),
        );
      }
      return List<Album>.unmodifiable(albums.values);
    });
  }

  /// Metadata rows only. previewUrl/trackViewUrl are deliberately never sources.
  Future<List<Track>> albumTracks(Album album) async {
    final id = _lookupId(album.id);
    if (_disposed || id == null) return const [];
    return _cached<List<Track>>(
      jsonEncode(['albumTracks', album.id]),
      () async {
        final results = await _results('lookup', {
          'id': id,
          'entity': 'song',
          'limit': '200',
        });
        final rows = <Map<String, dynamic>>[];
        final seen = <String>{};
        for (final row in results) {
          final trackId = _appleId(row['trackId']);
          if (!_song(row) ||
              _appleId(row['collectionId']) != album.id ||
              trackId.isEmpty ||
              _text(row, 'trackName').isEmpty ||
              _text(row, 'artistName').isEmpty ||
              !seen.add(trackId)) {
            continue;
          }
          rows.add(row);
        }
        // The original response index breaks ties (including absent numbers).
        final order = {for (var i = 0; i < rows.length; i++) rows[i]: i};
        rows.sort((a, b) {
          final disc = _sequence(
            a,
            'discNumber',
          ).compareTo(_sequence(b, 'discNumber'));
          if (disc != 0) return disc;
          final track = _sequence(
            a,
            'trackNumber',
          ).compareTo(_sequence(b, 'trackNumber'));
          return track != 0 ? track : order[a]!.compareTo(order[b]!);
        });
        return List<Track>.unmodifiable(
          rows.map((row) {
            final song = _songMetadata(row);
            return Track(
              id: song.id,
              title: song.title,
              artist: song.artist,
              album: song.album.isEmpty ? album.title : song.album,
              artistId: song.artistId,
              albumId: album.id,
              artwork: song.artwork ?? _artwork(album.artwork),
              durationMs: song.durationMs,
              source: '',
              kind: 'discovery',
            );
          }),
        );
      },
    );
  }

  Future<T> _cached<T>(String key, Future<T> Function() load) async {
    final entry = _cache.remove(key);
    if (entry != null && entry.expires.isAfter(DateTime.now())) {
      _cache[key] = entry;
      return entry.value as T;
    }
    final pending = _inflight[key];
    if (pending != null) return (await pending) as T;
    final future = load();
    _inflight[key] = future;
    try {
      final value = await future;
      if (!_disposed) {
        final negative = value == null || (value is List && value.isEmpty);
        _cache[key] = _CacheEntry(
          value,
          DateTime.now().add(negative ? negativeTtl : positiveTtl),
        );
        while (_cache.length > cacheCapacity) {
          _cache.remove(_cache.keys.first);
        }
      }
      return value;
    } finally {
      _inflight.remove(key);
    }
  }

  Future<List<Map<String, dynamic>>> _results(
    String path,
    Map<String, String> parameters, {
    bool highPriority = false,
  }) {
    if (_disposed || _requests.length >= 64) return Future.value(const []);
    final request = _MetadataRequest(
      Uri.https('itunes.apple.com', '/$path', parameters),
    );
    // Current-cover requests go ahead of queued discovery work. Images use an
    // independent queue, so this rate limiter never holds an image slot.
    if (highPriority) {
      _requests.addFirst(request);
    } else {
      _requests.addLast(request);
    }
    if (!_draining) unawaited(_drain());
    return request.result.future;
  }

  Future<void> _drain() async {
    _draining = true;
    try {
      while (!_disposed && _requests.isNotEmpty) {
        if (_lastRequest != null) {
          final delay =
              requestInterval - DateTime.now().difference(_lastRequest!);
          if (delay > Duration.zero) await Future<void>.delayed(delay);
        }
        if (_disposed) break;
        final request = _requests.removeFirst();
        _lastRequest = DateTime.now();
        try {
          final rows = await _fetch(request.uri).timeout(requestTimeout);
          if (!request.result.isCompleted) request.result.complete(rows);
        } on Exception {
          if (!request.result.isCompleted) request.result.complete(const []);
        }
      }
    } finally {
      _draining = false;
    }
  }

  Future<List<Map<String, dynamic>>> _fetch(Uri uri) async {
    final request = http.Request('GET', uri)
      ..followRedirects = false
      ..headers.addAll(headers);
    final response = await _client.send(request);
    const maxBytes = 2 * 1024 * 1024;
    if (response.statusCode != 200 ||
        (response.contentLength ?? 0) > maxBytes) {
      await response.stream.listen(null).cancel();
      return const [];
    }
    final bytes = <int>[];
    await for (final chunk in response.stream.timeout(requestTimeout)) {
      if (_disposed || bytes.length + chunk.length > maxBytes) return const [];
      bytes.addAll(chunk);
    }
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic> || decoded['results'] is! List) {
      return const [];
    }
    return (decoded['results'] as List)
        .take(500)
        .whereType<Map<String, dynamic>>()
        .toList();
  }

  /// An injected client remains owned by the caller.
  void dispose() {
    _disposed = true;
    _cache.clear();
    for (final request in _requests) {
      request.result.complete(const []);
    }
    _requests.clear();
    if (_ownsClient) _client.close();
  }

  static bool _song(Map<String, dynamic> row) =>
      row['wrapperType'] == 'track' && row['kind'] == 'song';

  static SongMetadata _songMetadata(Map<String, dynamic> row) => SongMetadata(
    id: _appleId(row['trackId']),
    artistId: _appleId(row['artistId']),
    albumId: _appleId(row['collectionId']),
    title: _text(row, 'trackName'),
    artist: _text(row, 'artistName'),
    album: _text(row, 'collectionName'),
    artwork: _artwork(row['artworkUrl100']),
    durationMs: _integer(row['trackTimeMillis']),
  );

  static String _text(Map<String, dynamic> row, String key) =>
      row[key] is String ? (row[key] as String).trim() : '';

  static int _integer(Object? value) =>
      value is num && value.isFinite && value > 0 ? value.toInt() : 0;

  static int _sequence(Map<String, dynamic> row, String key) {
    final value = _integer(row[key]);
    return value == 0 ? 1 : value;
  }

  static String _appleId(Object? value) {
    final text = value?.toString() ?? '';
    return RegExp(r'^[1-9][0-9]*$').hasMatch(text) ? 'itunes:$text' : '';
  }

  static String? _lookupId(String value) =>
      RegExp(r'^itunes:([1-9][0-9]*)$').firstMatch(value)?.group(1);

  static String _artists(String value) {
    final credits = value.toLowerCase().split(
      RegExp(r'\s+(?:feat\.?|ft\.?|featuring|with|x|×)\s+|\s*[&,;]\s*'),
    );
    final names =
        credits
            .map(_normalize)
            .where((name) => name.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    return names.join('\u0000');
  }

  static String? _artwork(Object? value) {
    if (value is! String) return null;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        (uri.hasPort && uri.port != 443) ||
        uri.hasFragment ||
        !(uri.host == 'mzstatic.com' || uri.host.endsWith('.mzstatic.com'))) {
      return null;
    }
    // Keep artworkUrl100 verbatim; size negotiation belongs to ArtworkCache.
    return value;
  }

  // Common Latin diacritics and combining accents, Cyrillic ё, punctuation and
  // compatibility-width ASCII. Exact normalized words remain mandatory.
  static String _normalize(String value) {
    var normalized = value.toLowerCase().replaceAll('ё', 'е');
    const accents = {
      'a': 'àáâãäåāăą',
      'c': 'çćĉċč',
      'd': 'ďđ',
      'e': 'èéêëēĕėęě',
      'g': 'ĝğġģ',
      'h': 'ĥħ',
      'i': 'ìíîïĩīĭįı',
      'j': 'ĵ',
      'k': 'ķ',
      'l': 'ĺļľŀł',
      'n': 'ñńņň',
      'o': 'òóôõöøōŏő',
      'r': 'ŕŗř',
      's': 'śŝşš',
      't': 'ţťŧ',
      'u': 'ùúûüũūŭůűų',
      'w': 'ŵ',
      'y': 'ýÿŷ',
      'z': 'źżž',
    };
    for (final entry in accents.entries) {
      normalized = normalized.replaceAll(RegExp('[${entry.value}]'), entry.key);
    }
    normalized = String.fromCharCodes(
      normalized.runes.map(
        (rune) => rune >= 0xff01 && rune <= 0xff5e ? rune - 0xfee0 : rune,
      ),
    ).toLowerCase();
    return normalized
        .replaceAll(RegExp(r'\p{M}+', unicode: true), '')
        .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
        .trim();
  }

  static String _versions(String value) {
    final words = _normalize(value).split(' ').toSet();
    const groups = [
      ['remix', 'ремикс', 'mix', 'микс'],
      ['cover', 'кавер', 'tribute', 'трибьют', 'karaoke', 'караоке'],
      [
        'live',
        'концерт',
        'концертная',
        'концертный',
        'концертное',
        'концерте',
        'concert',
      ],
      ['acoustic', 'акустика', 'акустическая', 'акустический'],
      ['sped', 'speed', 'slowed', 'nightcore', 'ускоренная', 'замедленная'],
      ['instrumental', 'инструментал', 'инструментальная'],
    ];
    return groups.map((group) => group.any(words.contains) ? '1' : '0').join();
  }
}

class _CacheEntry {
  final Object? value;
  final DateTime expires;

  const _CacheEntry(this.value, this.expires);
}

class _MetadataRequest {
  final Uri uri;
  final result = Completer<List<Map<String, dynamic>>>();
  _MetadataRequest(this.uri);
}
