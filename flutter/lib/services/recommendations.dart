import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models.dart';
import 'deezer.dart';

/// Personal discovery metadata, never preview audio. The caller supplies only
/// the current account's library and resolves discovery tracks to full audio.
/// An empty/demo-only library returns [] so the caller can offer its demo mix.
class Recommendations {
  static const _maxBytes = 2 * 1024 * 1024;
  static const _timeout = Duration(seconds: 8);
  static const _positiveTtl = Duration(hours: 1);
  static const _negativeTtl = Duration(minutes: 2);
  final Deezer? _deezer;
  final http.Client _client;
  final bool _ownsClient;
  final _cache = <Uri, _CachedRows>{};
  final _inflight = <Uri, Future<List<dynamic>>>{};
  final _waiting = <Completer<void>>[];
  final _aborts = <Completer<void>>{};
  final _closed = Completer<void>();
  int _active = 0;
  bool _disposed = false;

  Recommendations({Deezer? deezer, http.Client? client})
    : _deezer = deezer,
      _client = client ?? http.Client(),
      _ownsClient = client == null;

  /// Provider-independent artist identity. Composite credits stay whole: a ban
  /// for A does not imply a ban for "A & B" without known contributor metadata.
  static String artistKey(String artist) => _normal(artist);

  /// History is oldest first, matching MusicController.history; listened values
  /// are accumulated seconds, not play counts. Ranking is deterministic:
  /// library ownership +10, liked +40, up to +40 for listening (90 s/point),
  /// and up to +20 for recency in the last 200 history entries. Artist affinity
  /// uses the strongest recording plus a small breadth bonus. Related artists
  /// inherit 70% of that affinity; /top order breaks ties, never numeric rank.
  /// [exclude] contains track ids; known alternate ids of the same recording
  /// are excluded too. [seed] excludes itself and limits online discovery to
  /// its exact artist and artists returned by that artist's /related endpoint.
  /// Seeded local fallback uses the same artist boundary even when offline;
  /// without confirmed related artists, only the seed artist is eligible.
  /// [excludedArtists] applies to roots, local tracks and discovery, including
  /// known contributors. Names or [artistKey] values are accepted. These bans
  /// are snapshotted per call; clearing [exclude] to recycle tracks never
  /// clears artist bans. A banned seed still anchors related lookup.
  /// [exploration] rotates a window of up to three eligible related artists
  /// across the first ten confirmed results. Zero preserves the initial order.
  /// Callers can advance it after exhausting a window; this finite catalog
  /// does not promise unlimited unseen songs or use unverified top pagination.
  /// [discoveryBudget] bounds foreground waiting, not the HTTP request timeout.
  /// A short startup budget returns available personal tracks; a subsequent
  /// refill can benefit from public metadata cached by the bounded background
  /// requests. Zero skips discovery and all its network requests. No filesystem
  /// probes are made.
  Future<List<Track>> wave({
    required List<Track> library,
    required Map<String, int> listened,
    List<String> history = const [],
    Track? seed,
    Set<String> exclude = const {},
    Set<String> excludedArtists = const {},
    int exploration = 0,
    int limit = 30,
    Duration discoveryBudget = const Duration(seconds: 24),
  }) async {
    _checkOpen();
    if (limit <= 0) return const [];
    if (discoveryBudget.isNegative) {
      throw ArgumentError.value(
        discoveryBudget,
        'discoveryBudget',
        'must not be negative',
      );
    }
    if (exploration < 0) {
      throw ArgumentError.value(
        exploration,
        'exploration',
        'must not be negative',
      );
    }
    limit = limit.clamp(1, 100);
    // Snapshot caller-owned state before the first await (account/queue changes
    // must not mutate the meaning of a request already in flight).
    final personal = library.where(_usable).toList();
    final seconds = Map<String, int>.of(listened);
    final blockedIds = Set<String>.of(exclude);
    final blockedArtists = excludedArtists.map(artistKey).toSet();
    final blocked = <String>{
      for (final track in library)
        if (blockedIds.contains(track.id)) recordingKey(track),
      if (seed != null) recordingKey(seed),
    };
    final recent = <String, double>{};
    for (
      var i = history.length - 1;
      i >= math.max(0, history.length - 200);
      i--
    ) {
      recent.putIfAbsent(
        history[i],
        () => 20 / (1 + (history.length - 1 - i) / 5),
      );
    }
    double affinity(Track t) =>
        10 +
        (t.liked ? 40 : 0) +
        (seconds[t.id] ?? 0).clamp(0, 3600) / 90 +
        (recent[t.id] ?? 0);

    final roots = <String, _Taste>{};
    for (final t in personal) {
      final key = artistKey(t.artist);
      if (blockedArtists.contains(key)) continue;
      final taste = roots.putIfAbsent(key, () => _Taste(t.artist));
      taste.recordings.add(recordingKey(t));
      taste.weight = math.max(taste.weight, affinity(t));
    }
    for (final taste in roots.values) {
      taste.weight += math.log(1 + taste.recordings.length) * 3;
    }
    final selected = seed == null
        ? (roots.values.toList()..sort((a, b) => b.weight.compareTo(a.weight)))
              .take(3)
              .toList()
        : (_usable(seed) ? [_Taste(seed.artist)..weight = 100] : <_Taste>[]);
    if (selected.isEmpty) return const [];

    final batches = <_Batch>[];
    var acceptLateDiscovery = true;
    // A slow/offline catalog must not prevent returning the personal library.
    // Individual requests also have a total header+body deadline and a bound
    // on queued work. Late results only populate the public metadata cache.
    if (discoveryBudget > Duration.zero) {
      try {
        await Future.any<void>([
          Future.wait(
            selected.map((taste) async {
              final batch = await _discover(
                taste,
                excludedArtists: blockedArtists,
                exploration: exploration,
              );
              if (!_disposed && acceptLateDiscovery) {
                batches.add(batch);
              }
            }),
          ).then((_) {}),
          _closed.future,
        ]).timeout(discoveryBudget, onTimeout: () {});
      } finally {
        // The HTTP futures may finish later, but this wave must not be mutated
        // after its local ranking snapshot has been released.
        acceptLateDiscovery = false;
      }
    }
    _checkOpen();

    final discoveries = batches.expand((batch) => batch.tracks).toList();
    for (final candidate in discoveries) {
      if (blockedIds.contains(candidate.track.id)) {
        blocked.add(recordingKey(candidate.track));
      }
    }
    final allowedArtists = {
      for (final batch in batches) ...batch.artists,
      if (seed != null) _normal(seed.artist),
    };
    final candidates = <String, _Candidate>{};
    void add(Track track, double score) {
      if (blockedArtists.contains(artistKey(track.artist))) return;
      final key = recordingKey(track);
      if (blockedIds.contains(track.id) || blocked.contains(key)) return;
      final previous = candidates[key];
      // Library entries go first: keep their playable source and likes even
      // when a second provider assigns another id to the same recording.
      if (previous == null) {
        candidates[key] = _Candidate(track, score);
      } else {
        previous.score = math.max(previous.score, score);
      }
    }

    for (final t in personal) {
      final artist = _normal(t.artist);
      if (seed != null && !allowedArtists.contains(artist)) {
        continue;
      }
      add(
        t,
        25 +
            affinity(t) +
            (seed != null && artist == _normal(seed.artist) ? 50 : 0),
      );
    }
    // Async response arrival order must not affect ranking or tie breaking.
    discoveries.sort((a, b) => a.order.compareTo(b.order));
    for (final candidate in discoveries) {
      add(candidate.track, candidate.score);
    }
    final ranked = candidates.values.toList()
      ..sort((a, b) {
        final byScore = b.score.compareTo(a.score);
        return byScore != 0
            ? byScore
            : recordingKey(a.track).compareTo(recordingKey(b.track));
      });
    final result = <Track>[];
    String? lastArtist;
    var run = 0;
    while (ranked.isNotEmpty && result.length < limit) {
      var index = 0;
      if (run >= 2) {
        final other = ranked.indexWhere(
          (t) => _normal(t.track.artist) != lastArtist,
        );
        if (other >= 0) {
          index = other;
        } else if (run >= 3) {
          break;
        }
      }
      final track = ranked.removeAt(index).track;
      final artist = _normal(track.artist);
      run = artist == lastArtist ? run + 1 : 1;
      lastArtist = artist;
      result.add(track);
    }
    return List<Track>.unmodifiable(result);
  }

  Future<_Batch> _discover(
    _Taste taste, {
    Set<String> excludedArtists = const {},
    int exploration = 0,
  }) async {
    final rows = await _data('/search/artist', {
      'q': taste.name,
      'limit': '25',
    });
    _Artist? root;
    for (final row in rows.take(25)) {
      final artist = _artist(row);
      if (artist != null && _normal(artist.name) == _normal(taste.name)) {
        root = artist;
        break;
      }
    }
    final tracks = <_Candidate>[];
    final artists = <String>{_normal(taste.name)};
    final rootArtist = root;
    final ownTop = () async {
      if (excludedArtists.contains(artistKey(taste.name))) return;
      try {
        List<Track> top;
        if (_deezer != null) {
          top = await _inSlot(() => _deezer.songs(taste.name));
          // Injected metadata still cannot smuggle playable previews into wave.
          top = top
              .where(
                (t) =>
                    _id(t.id.replaceFirst(RegExp(r'^deezer:'), '')) != null &&
                    t.id.startsWith('deezer:') &&
                    !excludedArtists.contains(artistKey(t.artist)) &&
                    _usable(t),
              )
              .map(_metadataOnly)
              .take(25)
              .toList();
        } else {
          top = rootArtist == null
              ? []
              : await _top(rootArtist, excludedArtists: excludedArtists);
        }
        for (var i = 0; i < top.length; i++) {
          tracks.add(
            _Candidate(
              top[i],
              20 + taste.weight - i * .35,
              order: '${_normal(taste.name)}:0:${i.toString().padLeft(3, '0')}',
            ),
          );
        }
      } on Exception {
        // An unavailable injected top must not discard related or local tracks.
      }
    }();
    final related = rootArtist == null
        ? <dynamic>[]
        : await _data('/artist/${rootArtist.id}/related', {'limit': '10'});
    final seen = <String>{if (rootArtist != null) rootArtist.id};
    final seenNames = <String>{artistKey(taste.name)};
    final neighbors = <_Artist>[];
    for (final row in related.take(10)) {
      final artist = _artist(row);
      if (artist == null ||
          !seen.add(artist.id) ||
          !seenNames.add(artistKey(artist.name)) ||
          excludedArtists.contains(artistKey(artist.name))) {
        continue;
      }
      neighbors.add(artist);
    }
    final windowSize = math.min(3, neighbors.length);
    final start = neighbors.isEmpty ? 0 : (exploration * 3) % neighbors.length;
    final selected = List.generate(
      windowSize,
      (i) => neighbors[(start + i) % neighbors.length],
    );
    artists.addAll(selected.map((artist) => artistKey(artist.name)));
    await Future.wait([
      ownTop,
      ...selected.asMap().entries.map((entry) async {
        final top = await _top(entry.value, excludedArtists: excludedArtists);
        for (var i = 0; i < top.length; i++) {
          tracks.add(
            _Candidate(
              top[i],
              20 + taste.weight * .7 - entry.key * 2 - i * .35,
              order:
                  '${_normal(taste.name)}:${entry.key + 1}:${i.toString().padLeft(3, '0')}',
            ),
          );
        }
      }),
    ]);
    return _Batch(tracks, artists);
  }

  Future<List<Track>> _top(
    _Artist artist, {
    Set<String> excludedArtists = const {},
  }) async {
    final rows = await _data('/artist/${artist.id}/top', {'limit': '25'});
    final tracks = <Track>[];
    for (final row in rows.take(25)) {
      if (row is! Map<String, dynamic> || row['type'] != 'track') continue;
      final id = _id(row['id']);
      final title = _text(row['title']);
      final credit = row['artist'];
      if (id == null ||
          title.isEmpty ||
          credit is! Map<String, dynamic> ||
          _id(credit['id']) == null ||
          !_artistName(_text(credit['name']))) {
        continue;
      }
      final contributors = row['contributors'];
      if (excludedArtists.contains(artistKey(_text(credit['name']))) ||
          (contributors is List &&
              contributors.any(
                (c) =>
                    c is Map<String, dynamic> &&
                    excludedArtists.contains(artistKey(_text(c['name']))),
              ))) {
        continue;
      }
      final primary =
          _id(credit['id']) == artist.id &&
          _normal(_text(credit['name'])) == _normal(artist.name);
      final collaboration =
          contributors is List &&
          contributors.any(
            (c) =>
                c is Map<String, dynamic> &&
                _id(c['id']) == artist.id &&
                _normal(_text(c['name'])) == _normal(artist.name),
          );
      if (!primary && !collaboration) continue;
      final album = row['album'];
      final duration = row['duration'];
      tracks.add(
        Track(
          id: 'deezer:$id',
          title: title,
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
        ),
      );
    }
    return tracks;
  }

  Future<List<dynamic>> _data(String path, Map<String, String> query) async {
    if (_disposed) return const [];
    final uri = Uri.https('api.deezer.com', path, query);
    final cached = _cache.remove(uri);
    if (cached != null && cached.expires.isAfter(DateTime.now())) {
      _cache[uri] = cached;
      return cached.rows;
    }
    final pending = _inflight[uri];
    if (pending != null) return pending;
    if (_inflight.length >= 48) return const [];
    final future = _load(uri);
    _inflight[uri] = future;
    try {
      return await future;
    } finally {
      _inflight.remove(uri);
    }
  }

  Future<List<dynamic>> _load(Uri uri) async {
    var rows = <dynamic>[];
    try {
      rows = await _inSlot(() => _fetch(uri));
    } on Exception {
      // Network, malformed JSON and unavailable endpoints use a short negative
      // cache. There is deliberately no chart, empty search or genre fallback.
    }
    if (!_disposed) {
      _cache[uri] = _CachedRows(
        rows,
        DateTime.now().add(rows.isEmpty ? _negativeTtl : _positiveTtl),
      );
      while (_cache.length > 96) {
        _cache.remove(_cache.keys.first);
      }
    }
    return rows;
  }

  Future<T> _inSlot<T>(Future<T> Function() action) async {
    if (_disposed) throw const _Unavailable();
    if (_active >= 3) {
      if (_waiting.length >= 48) throw const _Unavailable();
      final ready = Completer<void>();
      _waiting.add(ready);
      await ready.future;
    } else {
      _active++;
    }
    try {
      if (_disposed) throw const _Unavailable();
      return await action().timeout(_timeout);
    } finally {
      _active--;
      if (!_disposed && _waiting.isNotEmpty) {
        _active++;
        _waiting.removeAt(0).complete();
      }
    }
  }

  Future<List<dynamic>> _fetch(Uri uri) async {
    final abort = Completer<void>();
    _aborts.add(abort);
    final timer = Timer(_timeout, () {
      if (!abort.isCompleted) abort.complete();
    });
    final request =
        http.AbortableRequest('GET', uri, abortTrigger: abort.future)
          ..followRedirects = false
          ..maxRedirects = 0
          ..headers.addAll(const {
            'Accept': 'application/json',
            'User-Agent': 'OleniyMusic/1.1',
          });
    var expired = false;
    StreamIterator<List<int>>? reader;
    try {
      final response = await Future.any<http.StreamedResponse>([
        _client.send(request).then((response) {
          if (expired || _disposed || abort.isCompleted) {
            unawaited(response.stream.listen(null).cancel());
            throw const _Unavailable();
          }
          return response;
        }),
        abort.future.then<http.StreamedResponse>(
          (_) => throw const _Unavailable(),
        ),
      ]);
      if (response.statusCode != 200 ||
          (response.contentLength ?? 0) > _maxBytes) {
        await response.stream.listen(null).cancel();
        throw const _Unavailable();
      }
      reader = StreamIterator(response.stream);
      final bytes = BytesBuilder(copy: false);
      while (await Future.any<bool>([
        reader.moveNext(),
        abort.future.then<bool>((_) => throw const _Unavailable()),
      ])) {
        if (_disposed || bytes.length + reader.current.length > _maxBytes) {
          throw const _Unavailable();
        }
        bytes.add(reader.current);
      }
      final decoded = jsonDecode(utf8.decode(bytes.takeBytes()));
      if (decoded is! Map<String, dynamic> ||
          decoded.containsKey('error') ||
          decoded['data'] is! List) {
        throw const _Unavailable();
      }
      // Ignore provider next/tracklist/preview URLs, including malicious hosts.
      return (decoded['data'] as List).take(100).toList();
    } finally {
      expired = true;
      timer.cancel();
      if (!abort.isCompleted) abort.complete();
      _aborts.remove(abort);
      await reader?.cancel();
    }
  }

  void _checkOpen() {
    if (_disposed) throw StateError('Recommendations disposed');
  }

  /// Injected HTTP clients and Deezer services remain owned by their caller.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _closed.complete();
    _cache.clear();
    for (final abort in _aborts) {
      if (!abort.isCompleted) abort.complete();
    }
    for (final ready in _waiting) {
      ready.completeError(const _Unavailable());
    }
    _waiting.clear();
    if (_ownsClient) _client.close();
  }

  static _Artist? _artist(Object? row) {
    if (row is! Map<String, dynamic> || row['type'] != 'artist') return null;
    final id = _id(row['id']);
    final name = _text(row['name']);
    return id != null && _artistName(name) ? _Artist(id, name) : null;
  }

  static bool _usable(Track t) =>
      t.kind != 'demo' &&
      t.status == 'ready' &&
      t.id.isNotEmpty &&
      _normal(t.title).isNotEmpty &&
      _artistName(t.artist);
  static bool _artistName(String name) =>
      name.length <= 200 &&
      !{
        '',
        'unknown',
        'unknown artist',
        'various artists',
        'неизвестный исполнитель',
      }.contains(_normal(name));
  static String _normal(String value) => value
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();
  // Remasters are the same recording; live/remix/acoustic versions stay distinct.
  static String recordingKey(Track track) {
    final title = track.title
        .toLowerCase()
        .replaceAll(
          RegExp(r'\s*[\(\[][^\)\]]*\bremaster(?:ed)?\b[^\)\]]*[\)\]]'),
          '',
        )
        .replaceAll(
          RegExp(
            r'\s*[-–—]\s*(?:\d{4}\s+)?(?:digital(?:ly)?\s+)?remaster(?:ed)?(?:\s+\d{4})?\s*$',
          ),
          '',
        );
    return '${_normal(track.artist)}|${_normal(title)}';
  }

  static String _text(Object? value) =>
      value is String &&
          value.length <= 300 &&
          !value.contains(RegExp(r'[\x00-\x1f\x7f]'))
      ? value.trim()
      : '';
  static String? _id(Object? value) {
    final text = value is int || value is String ? '$value' : '';
    return RegExp(r'^[1-9][0-9]{0,19}$').hasMatch(text) ? text : null;
  }

  static String? _artwork(Object? value) {
    if (value is! String ||
        value.length > 2048 ||
        value.contains(RegExp(r'[\x00-\x20\x7f\\]'))) {
      return null;
    }
    final uri = Uri.tryParse(value);
    return uri != null &&
            uri.scheme == 'https' &&
            uri.host == 'cdn-images.dzcdn.net' &&
            !uri.authority.contains('@') &&
            uri.port == 443 &&
            !uri.hasFragment
        ? uri.toString()
        : null;
  }

  static Track _metadataOnly(Track t) => Track(
    id: t.id,
    title: t.title,
    artist: t.artist,
    album: t.album,
    artwork: _artwork(t.artwork),
    durationMs: t.durationMs,
    source: '',
    kind: 'discovery',
  );
}

class _Taste {
  final String name;
  final recordings = <String>{};
  double weight = 0;
  _Taste(this.name);
}

class _Artist {
  final String id;
  final String name;
  _Artist(this.id, this.name);
}

class _Candidate {
  final Track track;
  double score;
  final String order;
  _Candidate(this.track, this.score, {this.order = ''});
}

class _Batch {
  final List<_Candidate> tracks;
  final Set<String> artists;
  _Batch(this.tracks, this.artists);
}

class _CachedRows {
  final List<dynamic> rows;
  final DateTime expires;
  _CachedRows(this.rows, this.expires);
}

class _Unavailable implements Exception {
  const _Unavailable();
}
