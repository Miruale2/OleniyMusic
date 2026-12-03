import 'dart:async';
import 'dart:convert';
import 'dart:io' show Cookie, HttpException;
import 'dart:typed_data';

import 'package:html/dom.dart' show Element;
import 'package:html/parser.dart' as html;
import 'package:http/http.dart' as http;

import '../models.dart';

class CatalogArtist {
  final String id;
  final String name;
  final String? artwork;

  const CatalogArtist({required this.id, required this.name, this.artwork});
}

class CatalogPage {
  final List<Track> tracks;
  final List<CatalogArtist> artists;
  final int? nextOffset;

  CatalogPage({
    required List<Track> tracks,
    List<CatalogArtist> artists = const [],
    this.nextOffset,
  }) : tracks = List<Track>.unmodifiable(tracks),
       artists = List<CatalogArtist>.unmodifiable(artists);
}

class CatalogException implements Exception {
  final String message;
  final int? statusCode;

  const CatalogException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

/// Reads public HTML and published MP3 links; never evaluates JavaScript.
/// Use a dedicated client: backend authorization must not enter this session.
class PublicCatalog {
  static const origin = 'https://ru.hitmox.net';
  static const virtualOrigin = 'https://hitmox.oleniy.invalid';
  static const userAgent =
      'Mozilla/5.0 (Linux; Android 15; Mobile) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/140.0.0.0 Mobile Safari/537.36';
  static const _maxHtml = 4 * 1024 * 1024;
  static const _redirects = {301, 302, 303, 307, 308};
  static final _idPattern = RegExp(r'^[0-9]{1,20}$');

  final http.Client _client;
  final bool _ownsClient;
  final Duration connectTimeout;
  final Duration readTimeout;
  final Duration retryDelay;
  final Map<String, _SiteCookie> _cookies = {};
  final Map<String, ({Uri uri, DateTime expires})> _resolved = {};
  final Map<String, ({Uri uri, DateTime expires})> _candidates = {};
  final Map<String, Future<Uri>> _resolving = {};
  final Map<String, ({CatalogPage page, DateTime expires})> _searchCache = {};
  final Map<String, String> _searchAliases = {};
  Future<void>? _initializing;
  bool _disposed = false;

  PublicCatalog({
    http.Client? client,
    this.connectTimeout = const Duration(seconds: 6),
    this.readTimeout = const Duration(seconds: 10),
    this.retryDelay = const Duration(milliseconds: 300),
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null;

  /// Headers for the player, with no backend credentials or session cookies.
  /// Resolution probes use the more specific `/song/<id>` referer.
  Map<String, String> get mediaHeaders => {
    'User-Agent': userAgent,
    'Accept': '*/*',
    'Accept-Language': 'ru-RU,ru;q=0.9',
    'Referer': '$origin/',
  };

  void refreshSearch() {
    _searchCache.clear();
    _searchAliases.clear();
  }

  Future<CatalogPage> search({String query = '', int offset = 0}) async {
    _checkOpen();
    if (offset < 0 || offset > 1000000) {
      throw const CatalogException('Недопустимая страница');
    }
    // Dart core has no Unicode NFKC normalizer; retain Unicode search terms.
    query = query.replaceAll(RegExp(r'[\s\u00a0]+'), ' ').trim();
    query = _truncate(query, 200);
    final key = '$query/$offset';
    final cached = _searchCache[key];
    if (cached != null && cached.expires.isAfter(DateTime.now())) {
      return cached.page;
    }
    final path =
        (query.isEmpty ? '/songs/top-today' : '/search') +
        (offset > 0 ? '/start/$offset' : '');
    final effectiveQuery = offset > 0
        ? (_searchAliases[query] ?? query)
        : query;
    final uri = Uri.parse('$origin$path').replace(
      queryParameters: effectiveQuery.isEmpty ? null : {'q': effectiveQuery},
    );
    if (offset == 0) _searchAliases.remove(query);
    // The home page can fail while /search works (VPN/CDN routing). Do not
    // permanently gate search on an unrelated home page initialization.
    try {
      await _initialize();
    } on CatalogException catch (error) {
      final status = error.statusCode ?? 0;
      final recoverable =
          status == 403 ||
          status == 429 ||
          status >= 500 ||
          error.message == 'Не удалось подключиться к Hitmox' ||
          error.message == 'Hitmox не ответил вовремя. Повторите запрос';
      if (!recoverable) rethrow;
      _checkOpen();
    }
    var page = _parse(await _html(uri), uri, offset: offset);
    if (page.tracks.isEmpty &&
        page.artists.isEmpty &&
        query.isNotEmpty &&
        offset == 0) {
      final simplified = query
          .toLowerCase()
          .replaceAll('ё', 'е')
          .replaceAll(RegExp(r'[^\p{L}\p{N}\s]+', unicode: true), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (simplified.isNotEmpty && simplified != query.toLowerCase()) {
        final alternative = Uri.parse(
          '$origin/search',
        ).replace(queryParameters: {'q': simplified});
        page = _parse(await _html(alternative), alternative);
        if (page.tracks.isNotEmpty || page.artists.isNotEmpty) {
          _searchAliases[query] = simplified;
          while (_searchAliases.length > 40) {
            _searchAliases.remove(_searchAliases.keys.first);
          }
        }
      }
    }
    _rememberAudio(page.audio);
    if (page.tracks.isEmpty && query.isEmpty) {
      throw const CatalogException(
        'Не удалось прочитать треки Hitmox: возможно, сайт изменил разметку',
      );
    }
    final result = CatalogPage(
      tracks: page.tracks,
      artists: page.artists,
      nextOffset: page.nextOffset,
    );
    // Only cache real results. A temporary empty response must be retryable.
    if (result.tracks.isNotEmpty || result.artists.isNotEmpty) {
      _searchCache.remove(key);
      _searchCache[key] = (
        page: result,
        expires: DateTime.now().add(const Duration(seconds: 45)),
      );
      while (_searchCache.length > 40) {
        _searchCache.remove(_searchCache.keys.first);
      }
    }
    return result;
  }

  /// Uses the artist listing's native HTML order and its published pagination.
  /// Live HTML exposes no explicit popularity sort or ranking metric. Search is
  /// used only to find an artist id; its relevance order is never sold as top.
  Future<CatalogPage> artistPage(
    String name, {
    String id = '',
    int offset = 0,
  }) async {
    _checkOpen();
    name = _truncate(name.replaceAll(RegExp(r'[\s\u00a0]+'), ' ').trim(), 200);
    if (_artistKey(name).isEmpty || offset < 0 || offset > 1000000) {
      throw const CatalogException('Недопустимый исполнитель или страница');
    }
    if (id.isNotEmpty && !_idPattern.hasMatch(id)) {
      throw const CatalogException('Неверный идентификатор исполнителя');
    }
    CatalogArtist? artist;
    if (id.isEmpty) {
      final results = await search(query: name);
      // Prefer a full name over a collaboration that contains the same name.
      for (final candidate in results.artists) {
        if (_artistKey(candidate.name) == _artistKey(name)) {
          artist = candidate;
          break;
        }
      }
      if (artist == null) {
        for (final candidate in results.artists) {
          if (_artistMatches(candidate.name, name)) {
            artist = candidate;
            break;
          }
        }
      }
      // No verified artist page: do not substitute search tracks for a top.
      if (artist == null) return CatalogPage(tracks: const []);
      id = artist.id;
    }
    artist ??= CatalogArtist(id: id, name: name);
    final uri = Uri.parse(
      '$origin/artist/$id${offset > 0 ? '/start/$offset' : ''}',
    );
    await _initialize();
    final parsed = _parse(
      await _html(uri),
      uri,
      offset: offset,
      listingArtist: artist,
    );
    _rememberAudio(parsed.audio);
    return CatalogPage(
      tracks: parsed.tracks,
      artists: [artist],
      nextOffset: parsed.nextOffset,
    );
  }

  void _rememberAudio(Map<String, Uri> audio) {
    for (final entry in audio.entries) {
      _candidates.remove(entry.key);
      _candidates[entry.key] = (
        uri: entry.value,
        expires: DateTime.now().add(const Duration(minutes: 5)),
      );
    }
    while (_candidates.length > 300) {
      _candidates.remove(_candidates.keys.first);
    }
  }

  Future<Uri> resolve(Track track) {
    _checkOpen();
    // Validation remains in the uncached path, including the complete virtual URL.
    if (track.kind != 'hitmox' ||
        !RegExp(
          '^${RegExp.escape(virtualOrigin)}/track/[0-9]{1,20}\$',
        ).hasMatch(track.source)) {
      return Future.error(
        const CatalogException('Неверный источник трека Hitmox'),
      );
    }
    final cached = _resolved[track.source];
    if (cached != null && cached.expires.isAfter(DateTime.now())) {
      return Future.value(cached.uri);
    }
    final pending = _resolving[track.source];
    if (pending != null) return pending;
    late final Future<Uri> operation;
    operation = _resolveUncached(track)
        .then((uri) {
          if (!_disposed) {
            _resolved.remove(track.source);
            _resolved[track.source] = (
              uri: uri,
              expires: DateTime.now().add(const Duration(minutes: 3)),
            );
            while (_resolved.length > 100) {
              _resolved.remove(_resolved.keys.first);
            }
          }
          return uri;
        })
        .whenComplete(() {
          if (identical(_resolving[track.source], operation)) {
            _resolving.remove(track.source);
          }
        });
    _resolving[track.source] = operation;
    return operation;
  }

  void invalidate(Track track) {
    _resolved.remove(track.source);
    _candidates.remove(Uri.tryParse(track.source)?.pathSegments.lastOrNull);
  }

  Future<Uri> _resolveUncached(Track track) async {
    _checkOpen();
    final source = _https(track.source);
    final id = source?.path.startsWith('/track/') == true
        ? source!.path.substring('/track/'.length)
        : '';
    // Validate the virtual source itself, never a remoteId supplied separately.
    // The string comparison also rejects explicit :443, as Kotlin sourceId does.
    if (track.kind != 'hitmox' ||
        !_idPattern.hasMatch(id) ||
        track.source != '$virtualOrigin/track/$id') {
      throw const CatalogException('Неверный источник трека Hitmox');
    }
    final detail = Uri.parse('$origin/song/$id');
    final candidate = _candidates[id];
    Uri? uri = candidate != null && candidate.expires.isAfter(DateTime.now())
        ? candidate.uri
        : null;
    if (uri == null) {
      await _initialize();
      final page = _parse(await _html(detail), detail);
      _rememberAudio(page.audio);
      uri = page.audio[id];
    }
    if (uri == null) throw const CatalogException('Трек не найден на Hitmox');
    for (var attempt = 0; attempt < 6; attempt++) {
      if (!_safeMedia(uri!)) {
        throw const CatalogException('Неподдерживаемый аудиосервер Hitmox');
      }
      final response = await _request(uri, {
        ...mediaHeaders,
        'Referer': detail.toString(),
        'Range': 'bytes=0-511',
      });
      if (_redirects.contains(response.statusCode)) {
        await _discard(response);
        uri = _redirect(uri, response, 'Нет аудиоссылки');
        continue;
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await _discard(response);
        if (candidate != null) {
          _candidates.remove(id);
          return _resolveUncached(track);
        }
        throw CatalogException(
          'Аудиосервер Hitmox вернул HTTP ${response.statusCode}',
          statusCode: response.statusCode,
        );
      }
      final type = response.headers['content-type']?.split(';').first ?? '';
      if (!type.startsWith('audio/')) {
        await _discard(response);
        if (candidate != null) {
          _candidates.remove(id);
          return _resolveUncached(track);
        }
        throw const CatalogException('Ссылка Hitmox вернула не аудио');
      }
      final sample = await _body(response, limit: 3, prefixOnly: true);
      if (sample.length < 3 ||
          !((sample[0] == 0x49 && sample[1] == 0x44 && sample[2] == 0x33) ||
              (sample[0] == 0xff && (sample[1] & 0xe0) == 0xe0))) {
        if (candidate != null) {
          _candidates.remove(id);
          return _resolveUncached(track);
        }
        throw const CatalogException('Получен некорректный MP3');
      }
      return uri;
    }
    throw const CatalogException('Слишком много перенаправлений аудио');
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cookies.clear();
    _resolved.clear();
    _candidates.clear();
    _searchCache.clear();
    _searchAliases.clear();
    if (_ownsClient) _client.close();
  }

  void _checkOpen() {
    if (_disposed) throw StateError('PublicCatalog уже закрыт');
  }

  Future<void> _initialize() async {
    _checkOpen();
    final pending = _initializing ??= _html(Uri.parse('$origin/')).then((_) {});
    try {
      await pending;
    } catch (_) {
      if (identical(_initializing, pending)) _initializing = null;
      rethrow;
    }
  }

  Future<String> _html(Uri page) async {
    var uri = page;
    for (var attempt = 0; attempt < 4; attempt++) {
      if (_https(uri.toString()) == null ||
          !{'ru.hitmox.net', 'hitmox.net'}.contains(uri.host)) {
        throw const CatalogException('Сайт вернул неподдерживаемый адрес');
      }
      final response = await _request(uri, {
        ...mediaHeaders,
        'Accept': 'text/html,application/xhtml+xml',
      });
      if (_redirects.contains(response.statusCode)) {
        await _discard(response);
        uri = _redirect(uri, response, 'Не указан адрес страницы');
        continue;
      }
      final status = response.statusCode;
      if (status < 200 || status >= 300) {
        await _discard(response);
        if (attempt == 0 && const {408, 500, 502, 503, 504}.contains(status)) {
          await Future<void>.delayed(retryDelay);
          continue;
        }
        throw CatalogException(
          status == 403 || status == 429
              ? 'Hitmox ограничил доступ (HTTP $status). Попробуйте позже.'
              : 'Hitmox недоступен (HTTP $status)',
          statusCode: status,
        );
      }
      return utf8.decode(
        await _body(response, limit: _maxHtml),
        allowMalformed: true,
      );
    }
    throw const CatalogException('Слишком много перенаправлений Hitmox');
  }

  Future<http.StreamedResponse> _request(
    Uri uri,
    Map<String, String> headers,
  ) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      _checkOpen();
      final abort = Completer<void>();
      final request =
          http.AbortableRequest('GET', uri, abortTrigger: abort.future)
            ..followRedirects = false
            ..maxRedirects = 0
            ..headers.addAll(headers);
      _cookies.removeWhere((_, cookie) => cookie.expired);
      final cookies = _cookies.values.where((cookie) => cookie.matches(uri));
      if (cookies.isNotEmpty) {
        request.headers['Cookie'] = cookies.map((c) => c.value).join('; ');
      }
      var expired = false;
      try {
        final response = await _client
            .send(request)
            .then((response) {
              if (expired || _disposed) {
                unawaited(_discard(response));
                throw const CatalogException('Запрос Hitmox отменён');
              }
              return response;
            })
            .timeout(
              connectTimeout,
              onTimeout: () {
                expired = true;
                if (!abort.isCompleted) abort.complete();
                throw TimeoutException('Hitmox');
              },
            );
        _saveCookies(uri, response.headers['set-cookie']);
        return response;
      } on TimeoutException {
        if (attempt == 1) {
          throw const CatalogException(
            'Hitmox не ответил вовремя. Повторите запрос',
          );
        }
      } on http.ClientException {
        if (attempt == 1) {
          throw const CatalogException('Не удалось подключиться к Hitmox');
        }
      }
      await Future<void>.delayed(retryDelay);
    }
    throw const CatalogException('Нет соединения с Hitmox');
  }

  Future<Uint8List> _body(
    http.StreamedResponse response, {
    required int limit,
    bool prefixOnly = false,
  }) async {
    final reader = StreamIterator<List<int>>(response.stream);
    final bytes = BytesBuilder(copy: false);
    // Allow a slow but progressing VPN connection; cap the complete response too.
    final clock = Stopwatch()..start();
    final totalBudget = readTimeout * 4;
    try {
      while (true) {
        final remainingTotal = totalBudget - clock.elapsed;
        final remainingTime = remainingTotal < readTimeout
            ? remainingTotal
            : readTimeout;
        if (remainingTime <= Duration.zero) {
          throw TimeoutException('Hitmox body', readTimeout);
        }
        final hasChunk = await reader.moveNext().timeout(remainingTime);
        if (!hasChunk) break;
        _checkOpen();
        final chunk = reader.current;
        final remaining = limit - bytes.length;
        if (chunk.length > remaining && !prefixOnly) {
          throw const CatalogException('Страница Hitmox слишком большая');
        }
        bytes.add(
          chunk.length > remaining ? chunk.sublist(0, remaining) : chunk,
        );
        if (prefixOnly && bytes.length >= limit) break;
      }
      return bytes.takeBytes();
    } on TimeoutException {
      throw const CatalogException('Hitmox не передал данные вовремя');
    } on http.ClientException {
      throw const CatalogException('Соединение с Hitmox прервано');
    } finally {
      await reader.cancel();
    }
  }

  static Future<void> _discard(http.StreamedResponse response) =>
      response.stream.listen((_) {}).cancel();

  static Uri _redirect(
    Uri current,
    http.StreamedResponse response,
    String error,
  ) {
    final location = response.headers['location'];
    if (location == null ||
        location.trim().isEmpty ||
        _unsafeReference(location)) {
      throw CatalogException(error);
    }
    try {
      return current.resolve(location);
    } on FormatException {
      throw CatalogException(error);
    }
  }

  static Uri? _https(String value) {
    // Reject parser-normalized control characters/backslashes and empty userinfo.
    if (_unsafeReference(value)) return null;
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.authority.contains('@') ||
        uri.port != 443) {
      return null;
    }
    return uri;
  }

  static bool _domain(String host, String root) =>
      host == root || host.endsWith('.$root');

  static bool _unsafeReference(String value) =>
      value.contains(RegExp(r'[\x00-\x20\x7f\\]')) ||
      RegExp(r'^(?:[a-zA-Z][a-zA-Z0-9+.-]*:)?//[^/?#]*@').hasMatch(value);

  static bool _safeMedia(Uri uri) =>
      _https(uri.toString()) != null &&
      [
        'hitmox.net',
        'deliciousoranges.com',
        'deliciouspeaches.com',
        'hitmcdn.com',
      ].any((root) => _domain(uri.host, root));

  static Uri? _mediaReference(Object? value, Uri base) {
    if (value is! String || value.trim().isEmpty) return null;
    if (_unsafeReference(value)) return null;
    try {
      final uri = base.resolve(value);
      return _safeMedia(uri) ? uri : null;
    } on FormatException {
      return null;
    }
  }

  static String? _image(Object? value, Uri base) {
    final uri = _imageReference(value, base);
    return uri != null &&
            (_domain(uri.host, 'hitmcdn.com') ||
                _domain(uri.host, 'hitmox.net') ||
                uri.host == 'avatars.yandex.net' ||
                uri.host == 'cdn-images.dzcdn.net')
        ? uri.toString()
        : null;
  }

  static Uri? _imageReference(Object? value, Uri base) {
    if (value is! String || value.isEmpty || _unsafeReference(value)) {
      return null;
    }
    try {
      return _https(base.resolve(value).toString());
    } on FormatException {
      return null;
    }
  }

  static String? _elementImage(Element element, Uri base) {
    // The live artist cards use CSS background-image; track meta uses absolute
    // hitmcdn URLs. Also accept lazy img attributes without executing any code.
    for (final image in [
      element,
      ...element.querySelectorAll('img, [style]'),
    ]) {
      for (final key in ['data-src', 'data-original', 'data-lazy-src', 'src']) {
        final url = _image(image.attributes[key], base);
        if (url != null) return url;
      }
      final style = image.attributes['style'] ?? '';
      final match = RegExp(
        r'''background-image\s*:\s*url\(\s*['"]?([^'"()\s]+)['"]?\s*\)''',
        caseSensitive: false,
      ).firstMatch(style);
      final url = _image(match?.group(1), base);
      if (url != null) return url;
    }
    return null;
  }

  static String _artistKey(String name) => name
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();

  static bool _artistMatches(String artist, String wanted) {
    final key = _artistKey(wanted);
    return key.isNotEmpty &&
        (_artistKey(artist) == key ||
            artist
                .split(RegExp(r',|\s+feat\.?\s+|\s+&\s+', caseSensitive: false))
                .any((part) => _artistKey(part) == key));
  }

  static Element? _ancestor(Element element, Set<String> classes) {
    for (Element? node = element; node != null; node = node.parent) {
      if (node.classes.any(classes.contains)) return node;
    }
    return null;
  }

  static String? _linkedId(Object? value, Uri base, String kind) {
    final uri = _imageReference(value, base);
    if (uri == null ||
        !{'ru.hitmox.net', 'hitmox.net'}.contains(uri.host) ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }
    return RegExp('^/$kind/([0-9]{1,20})\$').firstMatch(uri.path)?.group(1);
  }

  static int _duration(String text) {
    final parts = text.trim().split(':');
    if (parts.length < 2 || parts.length > 3) return 0;
    var total = 0;
    for (var i = 0; i < parts.length; i++) {
      final part = int.tryParse(parts[i]);
      if (part == null || part < 0 || (i > 0 && part > 59)) return 0;
      // Saturate while folding to avoid integer overflow on untrusted HTML.
      total = (total * 60 + part.clamp(0, 7 * 24 * 3600)).clamp(
        0,
        7 * 24 * 3600,
      );
    }
    return total * 1000;
  }

  static String _truncate(String text, int length) =>
      text.length <= length ? text : text.substring(0, length);

  static _ParsedPage _parse(
    String text,
    Uri base, {
    int offset = 0,
    CatalogArtist? listingArtist,
  }) {
    final document = html.parse(text);
    final tracks = <String, Track>{};
    final audio = <String, Uri>{};
    final artists = <String, CatalogArtist>{};
    // Deliberately excludes the unrelated artists in the sidebar.
    for (final link in document.querySelectorAll(
      '.album-link[href], .p-track a[href]',
    )) {
      final id = _linkedId(link.attributes['href'], base, 'artist');
      final name = (link.querySelector('.album-title')?.text ?? link.text)
          .trim();
      if (id == null || name.isEmpty) continue;
      artists.putIfAbsent(
        id,
        () => CatalogArtist(
          id: id,
          name: _truncate(name, 200),
          artwork: _elementImage(link, base),
        ),
      );
    }
    for (final element in document.querySelectorAll('[data-musmeta]')) {
      Object? meta;
      try {
        meta = jsonDecode(element.attributes['data-musmeta']!);
      } on FormatException {
        continue;
      }
      if (meta is! Map<String, dynamic>) continue;
      final rawId = meta['id'];
      if (rawId is! String) continue;
      final id = rawId.startsWith('track-id-') ? rawId.substring(9) : rawId;
      if (!_idPattern.hasMatch(id)) continue;
      final title = meta['title'];
      final stream = _mediaReference(meta['url'], base);
      if (title is! String || title.trim().isEmpty || stream == null) continue;
      final artist = meta['artist'];
      final artistName = artist is String ? artist.trim() : '';
      final container =
          _ancestor(element, {'track', 'tracks__item'}) ?? element;
      final artwork =
          _image(meta['img'], base) ?? _elementImage(container, base);
      var artistId = '';
      var albumId = '';
      var album = meta['album'] is String
          ? (meta['album'] as String).trim()
          : '';
      final metaAlbumId = meta['albumId'] ?? meta['album_id'];
      if (metaAlbumId is String && _idPattern.hasMatch(metaAlbumId)) {
        albumId = metaAlbumId;
      }
      final links = container.querySelectorAll('a[href]');
      // Credits on a song page sit next to its primary track. Never attach
      // these to recommendations or to another track in the same document.
      final detail = _ancestor(element, {'p-track'});
      if (detail != null &&
          detail.querySelector('[data-musmeta]') == element &&
          base.path == '/song/$id') {
        links.addAll(detail.querySelectorAll('a[href]'));
        links.addAll(
          document.querySelectorAll('.content-inner > .breadcrumb a[href]'),
        );
      }
      for (final link in links) {
        final linkedArtist = _linkedId(link.attributes['href'], base, 'artist');
        if (artistId.isEmpty &&
            linkedArtist != null &&
            _artistMatches(artistName, link.text.trim())) {
          artistId = linkedArtist;
        }
        final linkedAlbum = _linkedId(link.attributes['href'], base, 'album');
        if (albumId.isEmpty && linkedAlbum != null) {
          albumId = linkedAlbum;
          if (album.isEmpty) album = link.text.trim();
        }
      }
      if (artistId.isEmpty &&
          listingArtist != null &&
          _artistMatches(artistName, listingArtist.name)) {
        artistId = listingArtist.id;
      }
      tracks.putIfAbsent(
        id,
        () => Track(
          id: 'hitmox:$id',
          title: _truncate(title.trim(), 300),
          artist: artist is String && artist.trim().isNotEmpty
              ? _truncate(artist.trim(), 200)
              : 'Неизвестный исполнитель',
          artistId: artistId,
          albumId: albumId,
          album: _truncate(album, 300),
          source: '$virtualOrigin/track/$id',
          kind: 'hitmox',
          scope: 'device',
          remoteId: id,
          durationMs: _duration(
            element.querySelector('.track__fulltime')?.text ?? '',
          ),
          artwork: artwork,
        ),
      );
      audio.putIfAbsent(id, () => stream);
    }
    final currentPath = base.path.replaceFirst(RegExp(r'/start/[0-9]+$'), '');
    final pathPattern = RegExp(
      '^${RegExp.escape(currentPath)}/start/([0-9]+)\$',
    );
    int? next;
    for (final link in document.querySelectorAll('.pagination a[href]')) {
      final uri = _mediaReference(link.attributes['href'], base);
      if (uri == null ||
          uri.host != base.host ||
          uri.hasFragment ||
          uri.query != base.query) {
        continue;
      }
      final match = pathPattern.firstMatch(uri.path);
      final value = match == null ? null : int.tryParse(match.group(1)!);
      if (value != null &&
          value > offset &&
          value <= 1000000 &&
          (next == null || value < next)) {
        next = value;
      }
    }
    return _ParsedPage(
      tracks.values.toList(),
      audio,
      next,
      artists.values.toList(),
    );
  }

  void _saveCookies(Uri uri, String? header) {
    if (header == null || !_domain(uri.host, 'hitmox.net')) return;
    // package:http joins repeated Set-Cookie fields with commas. Do not split
    // the comma inside Expires=Wed, 09 Jun ... .
    for (final part in header.split(RegExp(r',(?=\s*[^\s;,=]+\s*=)'))) {
      try {
        final cookie = Cookie.fromSetCookieValue(part.trim());
        final domain = cookie.domain
            ?.replaceFirst(RegExp(r'^\.'), '')
            .toLowerCase();
        if (domain != null &&
            (!_domain(domain, 'hitmox.net') || !_domain(uri.host, domain))) {
          continue;
        }
        final slash = uri.path.lastIndexOf('/');
        final path = cookie.path?.startsWith('/') == true
            ? cookie.path!
            : slash <= 0
            ? '/'
            : uri.path.substring(0, slash);
        final stored = _SiteCookie(
          '${cookie.name}=${cookie.value}',
          domain ?? uri.host,
          path.isEmpty ? '/' : path,
          domain == null,
          cookie.maxAge != null
              ? DateTime.now().add(Duration(seconds: cookie.maxAge!))
              : cookie.expires,
        );
        _cookies['${stored.domain}|${stored.path}|${cookie.name}'] = stored;
      } on FormatException {
        // A malformed site cookie must not invalidate otherwise usable HTML.
      } on HttpException {
        // Cookie parser errors are not transport errors.
      }
    }
  }
}

class _ParsedPage {
  final List<Track> tracks;
  final Map<String, Uri> audio;
  final int? nextOffset;
  final List<CatalogArtist> artists;

  _ParsedPage(this.tracks, this.audio, this.nextOffset, this.artists);
}

class _SiteCookie {
  final String value;
  final String domain;
  final String path;
  final bool hostOnly;
  final DateTime? expires;

  _SiteCookie(this.value, this.domain, this.path, this.hostOnly, this.expires);

  bool get expired => expires != null && !expires!.isAfter(DateTime.now());

  bool matches(Uri uri) =>
      !expired &&
      uri.scheme == 'https' &&
      (uri.host == domain || (!hostOnly && uri.host.endsWith('.$domain'))) &&
      (uri.path == path ||
          (uri.path.startsWith(path) &&
              (path.endsWith('/') ||
                  uri.path.substring(path.length).startsWith('/'))));
}
