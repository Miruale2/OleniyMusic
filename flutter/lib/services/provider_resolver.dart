import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' show md5;
import 'package:http/http.dart' as http;

import '../models.dart';
import 'music_metadata.dart';
import 'public_catalog.dart';

/// A user-facing failure while resolving a provider link or audio stream.
class ProviderException implements Exception {
  final String message;
  const ProviderException(this.message);

  @override
  String toString() => message;
}

/// Resolved provider audio. [url] is directly playable; [open] streams the
/// same audio for local caching (HLS playlists are fetched as one file).
class ProviderStream {
  const ProviderStream({
    required this.track,
    required this.url,
    required this.headers,
    required this.extension,
    required this.open,
    this.contentLength,
  });

  final Track track;
  final Uri url;
  final Map<String, String> headers;
  final String extension;
  final int? contentLength;
  final Stream<List<int>> Function() open;
}

enum _Provider { youtube, yandex, soundcloud }

class _ProviderLink {
  const _ProviderLink(
    this.provider,
    this.uri, {
    this.videoId = '',
    this.trackId = '',
  });

  final _Provider provider;
  final Uri uri;
  final String videoId;
  final String trackId;
}

/// Resolves public metadata and audio for YouTube Music, Yandex Music and
/// SoundCloud links without sending WaveSound credentials to providers.
class ProviderResolver {
  ProviderResolver({
    http.Client? client,
    PublicCatalog? catalog,
    this.timeout = const Duration(seconds: 20),
    this.youtubeChunkSize = 1 << 20,
  }) : assert(youtubeChunkSize > 0),
       _client = client ?? http.Client(),
       _ownsClient = client == null,
       _catalog = catalog;

  // YouTube now enforces bounded Range requests for `rqh=1` media URLs and
  // limits most non-PO-token clients to the first ~60 seconds of a track.
  // IOS_PRODUCER and VISIONOS (the clients current yt-dlp prefers) still
  // return plain full-length audio URLs. The other clients remain as fallbacks.
  static const _youtubeClients = [
    (
      clientVersion: '0.147.945',
      headerName: '92',
      userAgent:
          'com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU '
          'iOS 18_3_2 like Mac OS X;)',
      context: {
        'clientName': 'IOS_PRODUCER',
        'clientVersion': '0.147.945',
        'deviceMake': 'Apple',
        'deviceModel': 'iPhone16,2',
        'osName': 'iPhone',
        'osVersion': '18.3.2.22D82',
        'hl': 'en',
        'gl': 'US',
      },
    ),
    (
      clientVersion: '1.02',
      headerName: '101',
      userAgent:
          'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) '
          'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 '
          'Safari/605.1.15',
      context: {
        'clientName': 'VISIONOS',
        'clientVersion': '1.02',
        'deviceMake': 'Apple',
        'deviceModel': 'RealityDevice17,1',
        'osName': 'visionOS',
        'osVersion': '26.5.23O471',
        'hl': 'en',
        'gl': 'US',
      },
    ),
    (
      clientVersion: '21.02.3',
      headerName: '5',
      userAgent:
          'com.google.ios.youtube/21.02.3 (iPhone16,2; U; CPU iOS 18_3_2 '
          'like Mac OS X;)',
      context: {
        'clientName': 'IOS',
        'clientVersion': '21.02.3',
        'deviceMake': 'Apple',
        'deviceModel': 'iPhone16,2',
        'osName': 'iPhone',
        'osVersion': '18.3.2.22D82',
        'hl': 'en',
        'gl': 'US',
      },
    ),
    (
      clientVersion: '20.10.38',
      headerName: '3',
      userAgent:
          'com.google.android.youtube/20.10.38 (Linux; U; Android 14; en_US) '
          'gzip',
      context: {
        'clientName': 'ANDROID',
        'clientVersion': '20.10.38',
        'androidSdkVersion': 34,
        'osName': 'Android',
        'osVersion': '14',
        'hl': 'en',
        'gl': 'US',
      },
    ),
    (
      clientVersion: '1.65.10',
      headerName: '28',
      userAgent:
          'com.google.android.apps.youtube.vr.oculus/1.65.10 '
          '(Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) '
          'gzip',
      context: {
        'clientName': 'ANDROID_VR',
        'clientVersion': '1.65.10',
        'deviceMake': 'Oculus',
        'deviceModel': 'Quest 3',
        'androidSdkVersion': 32,
        'osName': 'Android',
        'osVersion': '12L',
        'hl': 'en',
        'gl': 'US',
      },
    ),
  ];
  static const _maxResponseBytes = 8 * 1024 * 1024;
  static const _maxSegmentBytes = 32 * 1024 * 1024;
  static const _maxTrackBytes = 512 * 1024 * 1024;
  static const _minYoutubeChunkSize = 64 * 1024;

  final http.Client _client;
  final bool _ownsClient;
  final Duration timeout;
  final int youtubeChunkSize;
  PublicCatalog? _catalog;
  String? _soundcloudClientId;
  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_ownsClient) _client.close();
  }

  /// True when the query looks like an HTTP(S) link to paste into search.
  static bool looksLikeUrl(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty || trimmed.contains(RegExp(r'\s'))) return false;
    final normalized = _withScheme(trimmed);
    if (normalized == null) return false;
    final uri = Uri.tryParse(normalized);
    return uri != null &&
        uri.hasAuthority &&
        (uri.scheme == 'https' || uri.scheme == 'http');
  }

  static String? _withScheme(String value) {
    if (RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(value)) return value;
    const hosts = [
      'music.youtube.com/',
      'www.youtube.com/',
      'm.youtube.com/',
      'youtube.com/',
      'youtu.be/',
      'www.youtu.be/',
      'music.yandex.ru/',
      'music.yandex.com/',
      'music.yandex.kz/',
      'music.yandex.ua/',
      'music.yandex.by/',
      'soundcloud.com/',
      'www.soundcloud.com/',
      'm.soundcloud.com/',
      'on.soundcloud.com/',
      'api.soundcloud.com/',
      'api-v2.soundcloud.com/',
    ];
    final lower = value.toLowerCase();
    for (final host in hosts) {
      if (lower.startsWith(host)) return 'https://$value';
    }
    return null;
  }

  static _ProviderLink? _parseLink(String input) {
    final normalized = _withScheme(input.trim());
    if (normalized == null) return null;
    final parsed = Uri.tryParse(normalized);
    if (parsed == null ||
        !parsed.hasAuthority ||
        parsed.userInfo.isNotEmpty ||
        (parsed.scheme != 'https' && parsed.scheme != 'http')) {
      return null;
    }
    final uri = parsed.scheme == 'https'
        ? parsed
        : parsed.replace(scheme: 'https');
    final host = uri.host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();

    if (host == 'youtube.com' ||
        host == 'music.youtube.com' ||
        host == 'm.youtube.com' ||
        host == 'youtu.be') {
      String? id;
      if (host == 'youtu.be') {
        id = segments.firstOrNull;
      } else if (segments.isNotEmpty && segments[0] == 'watch') {
        id = uri.queryParameters['v'];
      } else if (segments.length >= 2 &&
          const {'shorts', 'embed', 'live', 'v'}.contains(segments[0])) {
        id = segments[1];
      }
      if (id == null || !RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id)) {
        throw const ProviderException(
          'Ссылка должна вести на трек YouTube Music',
        );
      }
      return _ProviderLink(_Provider.youtube, uri, videoId: id);
    }

    if (host == 'music.yandex.ru' ||
        host == 'music.yandex.com' ||
        host == 'music.yandex.kz' ||
        host == 'music.yandex.ua' ||
        host == 'music.yandex.by') {
      String? trackId;
      if (segments.length >= 4 &&
          segments[0] == 'album' &&
          segments[2] == 'track') {
        trackId = segments[3];
      } else if (segments.length >= 2 &&
          (segments[0] == 'track' || segments[0] == 'tracks')) {
        trackId = segments[1];
      }
      if (trackId == null || !RegExp(r'^\d{1,20}$').hasMatch(trackId)) {
        throw const ProviderException(
          'Ссылка должна вести на трек Яндекс Музыки',
        );
      }
      return _ProviderLink(_Provider.yandex, uri, trackId: trackId);
    }

    if (host == 'soundcloud.com' ||
        host == 'm.soundcloud.com' ||
        host == 'on.soundcloud.com' ||
        host == 'api.soundcloud.com' ||
        host == 'api-v2.soundcloud.com') {
      if (host == 'on.soundcloud.com') {
        if (segments.isEmpty) {
          throw const ProviderException(
            'Ссылка должна вести на трек SoundCloud',
          );
        }
        return _ProviderLink(_Provider.soundcloud, uri);
      }
      if (host == 'api.soundcloud.com' || host == 'api-v2.soundcloud.com') {
        if (segments.length >= 2 && segments[0] == 'tracks') {
          final match = RegExp(r'(\d+)$').firstMatch(segments[1]);
          if (match != null) {
            return _ProviderLink(
              _Provider.soundcloud,
              uri,
              trackId: match.group(1)!,
            );
          }
        }
        throw const ProviderException('Ссылка должна вести на трек SoundCloud');
      }
      if (segments.length == 2 && segments[0] == 'tracks') {
        final match = RegExp(r'(\d+)$').firstMatch(segments[1]);
        if (match != null) {
          return _ProviderLink(
            _Provider.soundcloud,
            uri,
            trackId: match.group(1)!,
          );
        }
      }
      const reserved = {
        'tracks',
        'albums',
        'sets',
        'reposts',
        'likes',
        'spotlight',
        'comments',
        'stations',
        'tags',
        'people',
        'discover',
        'stream',
        'charts',
        'pages',
        'search',
        'recommended',
      };
      final valid =
          (segments.length == 2 &&
              !reserved.contains(segments[0].toLowerCase()) &&
              !const {
                'albums',
                'sets',
                'tracks',
                'reposts',
                'likes',
                'spotlight',
                'comments',
                'recommended',
              }.contains(segments[1].toLowerCase())) ||
          (segments.length == 3 &&
              !reserved.contains(segments[0].toLowerCase()) &&
              segments[2].startsWith('s-'));
      if (!valid) {
        throw const ProviderException('Ссылка должна вести на трек SoundCloud');
      }
      return _ProviderLink(
        _Provider.soundcloud,
        Uri.https('soundcloud.com', '/${segments.join('/')}'),
      );
    }
    return null;
  }

  /// Resolve pasted provider link to a playable discovery card.
  Future<Track> lookup(String input) async {
    if (_disposed) throw const ProviderException('Сервис закрыт');
    final link = _parseLink(input);
    if (link == null) {
      throw const ProviderException(
        'Поддерживаются ссылки YouTube Music, Яндекс Музыки и SoundCloud',
      );
    }
    switch (link.provider) {
      case _Provider.youtube:
        final result = await _youtubePlayer(link.videoId);
        return _youtubeTrack(link.videoId, result.data);
      case _Provider.yandex:
        return _yandexTrack(link.trackId);
      case _Provider.soundcloud:
        return _soundcloudTrack(link);
    }
  }

  /// Resolve audio for a discovery track from one of the supported providers.
  Future<ProviderStream> resolve(Track track) async {
    if (_disposed) throw const ProviderException('Сервис закрыт');
    if (track.id.startsWith('youtube:')) return _resolveYoutube(track);
    if (track.id.startsWith('yandex:')) return _resolveYandex(track);
    if (track.id.startsWith('soundcloud:')) return _resolveSoundcloud(track);
    throw const ProviderException('Источник трека не поддерживается');
  }

  // ---------------------------------------------------------------- YouTube

  Future<({int status, Map<String, dynamic>? data})> _youtubeRequest(
    ({
      String clientVersion,
      String headerName,
      String userAgent,
      Map<String, Object> context,
    })
    client,
    String videoId, {
    String? visitorData,
  }) async {
    final context = Map<String, Object>.from(client.context);
    if (visitorData != null && visitorData.isNotEmpty) {
      context['visitorData'] = visitorData;
    }
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'User-Agent': client.userAgent,
      'X-YouTube-Client-Name': client.headerName,
      'X-YouTube-Client-Version': client.clientVersion,
      'X-Goog-Api-Format-Version': '2',
      if (visitorData != null && visitorData.isNotEmpty)
        'X-Goog-Visitor-Id': visitorData,
    };
    final response = await _guard(
      'YouTube Music',
      () => _client
          .post(
            Uri.https('music.youtube.com', '/youtubei/v1/player', {
              'prettyPrint': 'false',
            }),
            headers: headers,
            body: jsonEncode({
              'context': {'client': context},
              'videoId': videoId,
              'contentCheckOk': true,
              'racyCheckOk': true,
              'playbackContext': {
                'contentPlaybackContext': {
                  'html5Preference': 'HTML5_PREF_WANTS',
                },
              },
            }),
          )
          .timeout(timeout),
    );
    if (response.statusCode != 200) {
      return (status: response.statusCode, data: null);
    }
    return (status: 200, data: _decodeMap(response.bodyBytes, 'YouTube Music'));
  }

  ProviderException _youtubeStatusError(Map status) {
    final reason = status['reason'];
    return ProviderException(
      reason is String && reason.isNotEmpty
          ? 'YouTube Music: $reason'
          : 'Видео недоступно в YouTube Music',
    );
  }

  String? _youtubeVisitorData(Map<String, dynamic> data) {
    final context = data['responseContext'];
    if (context is! Map) return null;
    final visitor = context['visitorData'];
    if (visitor is! String) return null;
    final trimmed = visitor.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<({Map<String, dynamic> data, String userAgent})> _youtubePlayer(
    String videoId, {
    bool requireAudio = false,
  }) async {
    Object? lastError;
    for (final client in _youtubeClients) {
      try {
        var response = await _youtubeRequest(client, videoId);
        if (response.status == 403) {
          throw const ProviderException(
            'YouTube Music отклонил запрос данных трека (HTTP 403).',
          );
        }
        if (response.status != 200 || response.data == null) {
          lastError = const ProviderException(
            'YouTube Music временно недоступен',
          );
          continue;
        }
        var data = response.data!;
        var status = data['playabilityStatus'];
        if (status is Map && status['status'] != 'OK') {
          final visitor = _youtubeVisitorData(data);
          if (visitor != null) {
            final retry = await _youtubeRequest(
              client,
              videoId,
              visitorData: visitor,
            );
            if (retry.status == 403) {
              throw const ProviderException(
                'YouTube Music отклонил запрос данных трека (HTTP 403).',
              );
            }
            if (retry.status == 200 && retry.data != null) {
              final retryData = retry.data!;
              final retryStatus = retryData['playabilityStatus'];
              if (retryStatus is Map && retryStatus['status'] != 'OK') {
                lastError = _youtubeStatusError(retryStatus);
              } else {
                data = retryData;
                status = retryStatus;
              }
            }
          }
        }
        if (status is Map && status['status'] != 'OK') {
          lastError = _youtubeStatusError(status);
          continue;
        }
        if (requireAudio && _youtubeFormats(data, client.userAgent).isEmpty) {
          lastError = const ProviderException(
            'YouTube Music не отдал аудиопоток',
          );
          continue;
        }
        return (data: data, userAgent: client.userAgent);
      } on ProviderException catch (error) {
        lastError = error;
        if (error.message.contains('HTTP 403')) rethrow;
      }
    }
    throw lastError is ProviderException
        ? lastError
        : const ProviderException('YouTube Music временно недоступен');
  }

  Track _youtubeTrack(String videoId, Map<String, dynamic> data) {
    final details = data['videoDetails'] is Map
        ? Map<String, dynamic>.from(data['videoDetails'] as Map)
        : const <String, dynamic>{};
    final title = _clean(details['title']);
    final author = _cleanYoutubeAuthor(details['author']);
    var displayTitle = title;
    if (displayTitle != null &&
        author != null &&
        displayTitle.toLowerCase().startsWith('${author.toLowerCase()} - ')) {
      final stripped = displayTitle.substring(author.length + 3).trim();
      if (stripped.isNotEmpty) displayTitle = stripped;
    }
    final seconds = int.tryParse('${details['lengthSeconds'] ?? ''}') ?? 0;
    String? artwork;
    final thumb = details['thumbnail'];
    if (thumb is Map && thumb['thumbnails'] is List) {
      for (final item in (thumb['thumbnails'] as List).reversed) {
        if (item is Map) {
          final url = _clean(item['url']);
          if (url != null && url.startsWith('https://')) {
            artwork = url;
            break;
          }
        }
      }
    }
    artwork ??= 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg';
    return Track(
      id: 'youtube:$videoId',
      kind: 'discovery',
      remoteId: videoId,
      sourceProvider: 'youtube',
      source: 'https://music.youtube.com/watch?v=$videoId',
      title: displayTitle ?? 'YouTube Music',
      artist: author ?? '',
      artwork: artwork,
      durationMs: seconds > 0 ? seconds * 1000 : 0,
    );
  }

  Track _mergeYoutubeMetadata(Track input, Map<String, dynamic> data) {
    final details = data['videoDetails'] is Map
        ? Map<String, dynamic>.from(data['videoDetails'] as Map)
        : const <String, dynamic>{};
    final seconds = int.tryParse('${details['lengthSeconds'] ?? ''}') ?? 0;
    String? artwork;
    final thumb = details['thumbnail'];
    if (thumb is Map && thumb['thumbnails'] is List) {
      for (final item in (thumb['thumbnails'] as List).reversed) {
        if (item is Map) {
          final url = _clean(item['url']);
          if (url != null && url.startsWith('https://')) {
            artwork = url;
            break;
          }
        }
      }
    }
    return input.copyWith(
      title: input.title.trim().isEmpty ? _clean(details['title']) : null,
      artist: input.artist.trim().isEmpty
          ? _cleanYoutubeAuthor(details['author'])
          : null,
      artwork: input.artwork ?? artwork,
      durationMs: input.durationMs > 0
          ? null
          : (seconds > 0 ? seconds * 1000 : null),
    );
  }

  Future<ProviderStream> _resolveYoutube(Track track) async {
    final link = _youtubeId(track);
    if (link == null) {
      throw const ProviderException('Некорректная ссылка YouTube Music');
    }
    final player = await _youtubePlayer(link, requireAudio: true);
    final data = player.data;
    final merged = _mergeYoutubeMetadata(track, data);
    final formats = _youtubeFormats(data, player.userAgent);
    if (formats.isEmpty) {
      throw const ProviderException('YouTube Music не отдал аудиопоток');
    }
    final chosen = formats.first;
    if (chosen.contentLength != null &&
        chosen.contentLength! > _maxTrackBytes) {
      throw const ProviderException('Аудиофайл слишком большой');
    }
    Future<_YoutubeFormat?> refresh() async {
      try {
        final fresh = await _youtubePlayer(link, requireAudio: true);
        for (final candidate in _youtubeFormats(fresh.data, fresh.userAgent)) {
          if (candidate.itag != chosen.itag ||
              candidate.mimeType != chosen.mimeType) {
            continue;
          }
          if (chosen.contentLength != null &&
              candidate.contentLength != chosen.contentLength) {
            continue;
          }
          if (chosen.lastModified.isNotEmpty &&
              candidate.lastModified != chosen.lastModified) {
            continue;
          }
          if (chosen.audioTrack.isNotEmpty &&
              candidate.audioTrack != chosen.audioTrack) {
            continue;
          }
          return candidate;
        }
      } on ProviderException {
        // The original media 403 is reported if refreshing fails too.
      }
      return null;
    }

    return ProviderStream(
      track: merged,
      url: chosen.url,
      headers: chosen.headers,
      extension: chosen.extension,
      contentLength: chosen.contentLength,
      open: () => _openYoutubeRangeStream(format: chosen, refresh: refresh),
    );
  }

  List<_YoutubeFormat> _youtubeFormats(
    Map<String, dynamic> data,
    String userAgent,
  ) {
    final streaming = data['streamingData'];
    if (streaming is! Map) return const [];
    final formats = <_YoutubeFormat>[];
    for (final list in [streaming['adaptiveFormats'], streaming['formats']]) {
      if (list is! List) continue;
      for (final item in list.whereType<Map>()) {
        final mime = item['mimeType'];
        final url = item['url'];
        if (mime is! String ||
            !mime.startsWith('audio/') ||
            url is! String ||
            url.isEmpty) {
          continue;
        }
        final parsed = Uri.tryParse(url);
        if (parsed == null ||
            parsed.scheme != 'https' ||
            !_isYoutubeMediaHost(parsed.host)) {
          continue;
        }
        final itag = '${item['itag'] ?? ''}';
        final bitrate = item['bitrate'] is num
            ? (item['bitrate'] as num).toInt()
            : 0;
        final audioTrack = item['audioTrack'] is Map
            ? '${(item['audioTrack'] as Map)['id'] ?? ''}'
            : '';
        formats.add(
          _YoutubeFormat(
            url: parsed,
            headers: {'User-Agent': userAgent},
            mimeType: mime,
            extension: mime.contains('mp4') ? '.m4a' : '.webm',
            itag: itag,
            contentLength: int.tryParse('${item['contentLength'] ?? ''}'),
            lastModified: '${item['lastModified'] ?? ''}',
            audioTrack: audioTrack,
            score: _youtubeScore(itag: itag, mimeType: mime, bitrate: bitrate),
          ),
        );
      }
    }
    formats.sort((a, b) => b.score.compareTo(a.score));
    return formats;
  }

  static int _youtubeScore({
    required String itag,
    required String mimeType,
    required int bitrate,
  }) {
    if (itag == '140') return 1000000 + bitrate;
    if (itag == '251') return 900000 + bitrate;
    if (mimeType.startsWith('audio/mp4')) return 800000 + bitrate;
    return bitrate;
  }

  String? _youtubeId(Track track) {
    if (RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(track.remoteId)) {
      return track.remoteId;
    }
    final link = _parseLink(track.providerLink?.toString() ?? track.source);
    return link?.videoId;
  }

  static bool _isYoutubeMediaHost(String host) =>
      host == 'googlevideo.com' || host.endsWith('.googlevideo.com');

  /// googlevideo URLs with `rqh=1` only serve bounded byte ranges and may
  /// reject ranges tied to one visitor/session. Fetch them in chunks, renewing
  /// the player URL on 403 and shrinking the range if the edge limits it.
  Stream<List<int>> _openYoutubeRangeStream({
    required _YoutubeFormat format,
    required Future<_YoutubeFormat?> Function() refresh,
  }) async* {
    var current = format;
    var chunkSize = youtubeChunkSize;
    final minChunk = youtubeChunkSize < _minYoutubeChunkSize
        ? 1
        : _minYoutubeChunkSize;
    var offset = 0;
    var total = current.contentLength;
    if (total != null && total > _maxTrackBytes) {
      throw const ProviderException('Аудиофайл слишком большой');
    }
    var refreshedForChunk = false;
    var received = 0;
    while (total == null || offset < total) {
      final end = total != null
          ? math.min(offset + chunkSize - 1, total - 1)
          : offset + chunkSize - 1;
      final request = http.Request('GET', current.url)
        ..headers.addAll(current.headers)
        ..headers['Range'] = 'bytes=$offset-$end';
      final response = await _guard(
        'YouTube Music',
        () => _client.send(request).timeout(timeout),
      );
      if (response.statusCode == 403) {
        unawaited(response.stream.listen(null).cancel());
        if (!refreshedForChunk) {
          refreshedForChunk = true;
          final fresh = await refresh();
          if (fresh != null) {
            current = fresh;
            continue;
          }
        }
        if (chunkSize > minChunk) {
          chunkSize = math.max(minChunk, chunkSize ~/ 2);
          refreshedForChunk = false;
          continue;
        }
        final expires = int.tryParse(
          current.url.queryParameters['expire'] ?? '',
        );
        final expired =
            expires != null &&
            expires > 0 &&
            expires <= DateTime.now().millisecondsSinceEpoch ~/ 1000;
        throw ProviderException(
          'YouTube Music отказал в доступе к аудио (HTTP 403). '
          '${expired ? "Срок ссылки истёк по часам устройства." : "Проверьте доступность трека на сайте сервиса."}',
        );
      }
      if (response.statusCode != 206 &&
          !(response.statusCode == 200 && offset == 0)) {
        unawaited(response.stream.listen(null).cancel());
        throw ProviderException('YouTube Music: HTTP ${response.statusCode}');
      }
      ({int start, int end, int? total})? range;
      if (response.statusCode == 206) {
        range = _parseContentRange(response.headers['content-range']);
        if (range == null || range.start != offset) {
          unawaited(response.stream.listen(null).cancel());
          throw const ProviderException(
            'YouTube Music вернул некорректный диапазон аудио',
          );
        }
        if (total == null) {
          total = range.total;
          if (total != null && total > _maxTrackBytes) {
            unawaited(response.stream.listen(null).cancel());
            throw const ProviderException('Аудиофайл слишком большой');
          }
        } else if (range.total != null && range.total != total) {
          unawaited(response.stream.listen(null).cancel());
          throw const ProviderException(
            'YouTube Music вернул неполный диапазон аудио',
          );
        }
      }
      final expected = range != null ? range.end - range.start + 1 : null;
      var chunkBytes = 0;
      await for (final chunk in response.stream) {
        chunkBytes += chunk.length;
        received += chunk.length;
        if (received > _maxTrackBytes) {
          throw const ProviderException('Аудиофайл слишком большой');
        }
        yield chunk;
      }
      if (chunkBytes == 0) {
        throw const ProviderException('YouTube Music вернул пустой аудиопоток');
      }
      if (expected != null && chunkBytes != expected) {
        throw const ProviderException('YouTube Music: аудиопоток оборван');
      }
      if (response.statusCode == 200) {
        if (total == null) total = received;
        break;
      }
      offset += chunkBytes;
      refreshedForChunk = false;
    }
    if (received == 0) {
      throw const ProviderException('YouTube Music вернул пустой аудиопоток');
    }
  }

  static ({int start, int end, int? total})? _parseContentRange(
    String? header,
  ) {
    final match = RegExp(
      r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$',
    ).firstMatch((header ?? '').trim());
    if (match == null) return null;
    final start = int.tryParse(match.group(1)!);
    final end = int.tryParse(match.group(2)!);
    if (start == null || end == null || end < start) return null;
    final total = match.group(3) == '*' ? null : int.tryParse(match.group(3)!);
    if (match.group(3) != '*' && total == null) return null;
    return (start: start, end: end, total: total);
  }

  // ----------------------------------------------------------------- Yandex

  Future<Track> _yandexTrack(String id) async {
    final data = await _getJson(
      Uri.https('api.music.yandex.net', '/tracks/$id'),
      service: 'Яндекс Музыка',
    );
    final rows = data['result'];
    Map<String, dynamic>? row;
    if (rows is List) {
      for (final item in rows.whereType<Map>()) {
        if ('${item['id']}' == id) {
          row = Map<String, dynamic>.from(item);
          break;
        }
      }
      if (row == null && rows.whereType<Map>().isNotEmpty) {
        row = Map<String, dynamic>.from(rows.whereType<Map>().first);
      }
    }
    if (row == null || row['title'] is! String) {
      throw const ProviderException('Трек не найден в Яндекс Музыке');
    }
    final album = (row['albums'] as List?)?.whereType<Map>().firstOrNull;
    final cover = row['coverUri'] ?? album?['coverUri'];
    final artists = (row['artists'] as List? ?? [])
        .whereType<Map>()
        .map((a) => a['name'])
        .whereType<String>()
        .join(', ');
    return Track(
      id: 'yandex:$id',
      kind: 'discovery',
      remoteId: id,
      sourceProvider: 'yandex',
      source: 'https://music.yandex.ru/track/$id',
      title: row['title'] as String,
      artist: artists,
      album: album?['title'] is String ? album!['title'] as String : '',
      artwork: cover is String
          ? 'https://${cover.replaceAll("%%", "600x600")}'
          : null,
      durationMs: row['durationMs'] is num
          ? (row['durationMs'] as num).toInt()
          : 0,
    );
  }

  Future<ProviderStream> _resolveYandex(Track track) async {
    final id = RegExp(r'^\d{1,20}$').hasMatch(track.remoteId)
        ? track.remoteId
        : _parseLink(track.providerLink?.toString() ?? track.source)?.trackId;
    if (id == null || id.isEmpty) {
      throw const ProviderException('Некорректная ссылка Яндекс Музыки');
    }
    try {
      final data = await _getJson(
        Uri.https('api.music.yandex.net', '/tracks/$id/download-info'),
        service: 'Яндекс Музыка',
      );
      final rows = data['result'];
      if (rows is List) {
        for (final item in rows.whereType<Map>()) {
          if (item['preview'] == true) continue;
          final infoUrl = item['downloadInfoUrl'];
          if (infoUrl is! String || infoUrl.isEmpty) continue;
          final direct = await _yandexDirectUrl(infoUrl);
          return ProviderStream(
            track: track,
            url: direct,
            headers: const {},
            extension: '.mp3',
            contentLength: null,
            open: () => _openHttpStream(direct),
          );
        }
      }
    } on ProviderException {
      // Public downloads are often preview-only or blocked; try YouTube.
    }
    // Public Yandex downloads are previews only. Reuse an exact recording
    // from YouTube Music so the requested track still plays in full.
    final catalog = _catalog ??= PublicCatalog(client: _client);
    List<Track> candidates;
    try {
      candidates = await catalog
          .youtube('${track.artist} ${track.title}'.trim())
          .timeout(timeout);
    } catch (_) {
      candidates = const [];
    }
    final match = candidates
        .where(
          (candidate) =>
              candidate.providerLink != null &&
              !candidate.id.startsWith('yandex:') &&
              MusicMetadata.sameRecording(candidate, track),
        )
        .firstOrNull;
    if (match == null) {
      throw const ProviderException(
        'Не удалось найти полную версию трека Яндекс Музыки',
      );
    }
    final youtube = await _resolveYoutube(match);
    return ProviderStream(
      track: track.copyWith(
        album: track.album.isNotEmpty ? track.album : youtube.track.album,
        artwork: track.artwork ?? youtube.track.artwork,
        durationMs: track.durationMs > 0
            ? track.durationMs
            : youtube.track.durationMs,
      ),
      url: youtube.url,
      headers: youtube.headers,
      extension: youtube.extension,
      contentLength: youtube.contentLength,
      open: youtube.open,
    );
  }

  Future<Uri> _yandexDirectUrl(String infoUrl) async {
    final parsed = Uri.tryParse(infoUrl);
    if (parsed == null ||
        parsed.scheme != 'https' ||
        !_isYandexHost(parsed.host)) {
      throw const ProviderException('Некорректная ссылка Яндекс Музыки');
    }
    final query = Map<String, String>.from(parsed.queryParameters)
      ..['format'] = 'json';
    final data = await _getJson(
      parsed.replace(queryParameters: query),
      service: 'Яндекс Музыка',
    );
    final host = data['host'];
    final path = data['path'];
    final ts = data['ts'];
    final signature = data['s'];
    if (host is! String ||
        path is! String ||
        ts is! String ||
        signature is! String ||
        !_isYandexHost(host) ||
        !path.startsWith('/')) {
      throw const ProviderException('Яндекс Музыка вернула некорректный ответ');
    }
    final key = md5
        .convert(
          utf8.encode('XGRlBW9FXlekgbPrRHuSiA${path.substring(1)}$signature'),
        )
        .toString();
    return Uri.parse('https://$host/get-mp3/$key/$ts$path');
  }

  static bool _isYandexHost(String host) =>
      host.endsWith('.yandex.net') ||
      host.endsWith('.yandex.ru') ||
      host.endsWith('.yandex.com');

  // ------------------------------------------------------------- SoundCloud

  Future<Track> _soundcloudTrack(_ProviderLink link) async {
    var url = link.uri.toString();
    if (link.uri.host == 'on.soundcloud.com') {
      url = await _resolveSoundcloudShort(link.uri);
    }
    Map<String, dynamic> data;
    if (link.trackId.isNotEmpty) {
      data = await _soundcloudApi(
        (clientId) => Uri.https(
          'api-v2.soundcloud.com',
          '/tracks/${link.trackId}',
          {'client_id': clientId},
        ),
      );
    } else {
      data = await _soundcloudApi(
        (clientId) => Uri.https('api-v2.soundcloud.com', '/resolve', {
          'url': url,
          'client_id': clientId,
        }),
      );
    }
    return _soundcloudFromJson(data);
  }

  Future<String> _resolveSoundcloudShort(Uri uri) async {
    var current = uri;
    for (var hop = 0; hop < 4; hop++) {
      final response = await _guard('SoundCloud', () async {
        final request = http.Request('GET', current)
          ..followRedirects = false
          ..headers['User-Agent'] = 'Mozilla/5.0';
        return http.Response.fromStream(
          await _client.send(request).timeout(timeout),
        );
      });
      if (response.statusCode >= 300 && response.statusCode < 400) {
        final location = response.headers['location'];
        if (location == null) break;
        final next = current.resolve(location);
        if (next.scheme != 'https' ||
            !(next.host == 'on.soundcloud.com' ||
                next.host == 'soundcloud.com' ||
                next.host.endsWith('.soundcloud.com'))) {
          throw const ProviderException('Недоверенная ссылка SoundCloud');
        }
        current = next;
        if (current.host != 'on.soundcloud.com') return current.toString();
      } else if (response.statusCode == 200) {
        return current.toString();
      } else {
        break;
      }
    }
    throw const ProviderException('Не удалось открыть ссылку SoundCloud');
  }

  Future<Map<String, dynamic>> _soundcloudApi(
    Uri Function(String clientId) build,
  ) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final clientId = await _soundcloudClient();
      final response = await _guard(
        'SoundCloud',
        () => _client
            .get(build(clientId), headers: const {'User-Agent': 'Mozilla/5.0'})
            .timeout(timeout),
      );
      if (attempt == 0 &&
          (response.statusCode == 401 || response.statusCode == 403)) {
        _soundcloudClientId = null;
        continue;
      }
      if (response.statusCode != 200) {
        throw const ProviderException('SoundCloud временно недоступен');
      }
      if (response.bodyBytes.length > _maxResponseBytes) {
        throw const ProviderException('Слишком большой ответ SoundCloud');
      }
      return _decodeMap(response.bodyBytes, 'SoundCloud');
    }
    throw const ProviderException('SoundCloud временно недоступен');
  }

  Future<String> _soundcloudClient() async {
    final existing = _soundcloudClientId;
    if (existing != null) return existing;
    final page = await _guard(
      'SoundCloud',
      () => _client
          .get(
            Uri.https('soundcloud.com', '/'),
            headers: const {'User-Agent': 'Mozilla/5.0'},
          )
          .timeout(timeout),
    );
    if (page.statusCode != 200 || page.bodyBytes.length > _maxResponseBytes) {
      throw const ProviderException('SoundCloud временно недоступен');
    }
    final html = utf8.decode(page.bodyBytes);
    final scripts = RegExp(
      r'<script[^>]+src="([^"]+)"',
    ).allMatches(html).map((m) => m.group(1)!).toList().reversed;
    for (final source in scripts) {
      final scriptUri = Uri.tryParse(source);
      if (scriptUri == null ||
          scriptUri.scheme != 'https' ||
          !(scriptUri.host == 'sndcdn.com' ||
              scriptUri.host.endsWith('.sndcdn.com'))) {
        continue;
      }
      final script = await _guard(
        'SoundCloud',
        () => _client
            .get(scriptUri, headers: const {'User-Agent': 'Mozilla/5.0'})
            .timeout(timeout),
      );
      if (script.statusCode != 200 ||
          script.bodyBytes.length > _maxResponseBytes) {
        continue;
      }
      final match = RegExp(
        r'client_id\s*:\s*"([0-9a-zA-Z]{32})"',
      ).firstMatch(utf8.decode(script.bodyBytes));
      if (match != null) {
        _soundcloudClientId = match.group(1);
        return _soundcloudClientId!;
      }
    }
    throw const ProviderException('Не удалось получить доступ к SoundCloud');
  }

  Track _soundcloudFromJson(Map<String, dynamic> data) {
    if (data['kind'] != null && data['kind'] != 'track') {
      throw const ProviderException('Ссылка должна вести на трек SoundCloud');
    }
    final rawId = data['id'];
    if (rawId is! num && rawId is! String) {
      throw const ProviderException('SoundCloud вернул некорректный трек');
    }
    final remoteId = rawId.toString();
    if (!RegExp(r'^\d+$').hasMatch(remoteId)) {
      throw const ProviderException('SoundCloud вернул некорректный трек');
    }
    final title = _clean(data['title']) ?? 'SoundCloud';
    final user = data['user'];
    final artist = user is Map ? _clean(user['username']) ?? '' : '';
    var permalink = data['permalink_url'];
    if (permalink is! String || !_validSoundcloudPage(permalink)) {
      permalink = 'https://soundcloud.com/tracks/$remoteId';
    }
    final artworkRaw = data['artwork_url'];
    var artwork = artworkRaw is String ? artworkRaw : null;
    if (artwork == null && user is Map) {
      final avatar = user['avatar_url'];
      if (avatar is String) artwork = avatar;
    }
    if (artwork != null &&
        !artwork.startsWith('https://') &&
        artwork.startsWith('http://')) {
      artwork = artwork.replaceFirst('http://', 'https://');
    }
    if (artwork != null) {
      artwork = artwork.replaceFirst(
        RegExp(r'-(?:large|t300x300|crop)\.'),
        '-t500x500.',
      );
    }
    final duration = data['duration'];
    return Track(
      id: 'soundcloud:$remoteId',
      kind: 'discovery',
      remoteId: remoteId,
      sourceProvider: 'soundcloud',
      source: permalink,
      title: title,
      artist: artist,
      album: '',
      artwork: artwork,
      durationMs: duration is num ? duration.toInt() : 0,
    );
  }

  Future<ProviderStream> _resolveSoundcloud(Track track) async {
    final parsed = _parseLink(track.providerLink?.toString() ?? track.source);
    final _ProviderLink link;
    if (parsed != null && parsed.provider == _Provider.soundcloud) {
      link = parsed;
    } else if (RegExp(r'^\d+$').hasMatch(track.remoteId)) {
      link = _ProviderLink(
        _Provider.soundcloud,
        Uri.https('api-v2.soundcloud.com', '/tracks/${track.remoteId}'),
        trackId: track.remoteId,
      );
    } else {
      throw const ProviderException('Некорректная ссылка SoundCloud');
    }
    Map<String, dynamic> data;
    if (link.trackId.isNotEmpty) {
      data = await _soundcloudApi(
        (clientId) => Uri.https(
          'api-v2.soundcloud.com',
          '/tracks/${link.trackId}',
          {'client_id': clientId},
        ),
      );
    } else {
      final url = link.uri.host == 'on.soundcloud.com'
          ? await _resolveSoundcloudShort(link.uri)
          : link.uri.toString();
      data = await _soundcloudApi(
        (clientId) => Uri.https('api-v2.soundcloud.com', '/resolve', {
          'url': url,
          'client_id': clientId,
        }),
      );
    }
    final resolved = _soundcloudFromJson(data);
    final merged = track.copyWith(
      title: track.title.trim().isEmpty ? resolved.title : null,
      artist: track.artist.trim().isEmpty ? resolved.artist : null,
      artwork: track.artwork ?? resolved.artwork,
      durationMs: track.durationMs > 0 ? null : resolved.durationMs,
    );
    final media = data['media'];
    final transcodings = media is Map ? media['transcodings'] : null;
    final candidates = <Map<String, dynamic>>[];
    if (transcodings is List) {
      for (final item in transcodings.whereType<Map>()) {
        final row = Map<String, dynamic>.from(item);
        if (row['snipped'] == true) continue;
        final url = row['url'];
        if (url is! String || url.isEmpty) continue;
        final parsedUrl = Uri.tryParse(url);
        if (parsedUrl == null || parsedUrl.scheme != 'https') continue;
        candidates.add(row);
      }
    }
    if (candidates.isEmpty) {
      throw const ProviderException('SoundCloud не отдал аудиопоток');
    }
    candidates.sort(
      (a, b) => _soundcloudScore(b).compareTo(_soundcloudScore(a)),
    );
    final chosen = candidates.first;
    final format = chosen['format'] is Map
        ? Map<String, dynamic>.from(chosen['format'] as Map)
        : const <String, dynamic>{};
    final protocol = '${format['protocol'] ?? ''}';
    final chosenUrl = chosen['url'] as String;
    final isHls =
        protocol == 'hls' ||
        protocol == 'encrypted-hls' ||
        chosenUrl.contains('/hls');
    final auth = data['track_authorization'];
    final streamUrl = await _soundcloudStreamUrl(
      Uri.parse(chosenUrl),
      trackAuthorization: auth is String ? auth : null,
    );
    if (isHls) {
      final hls = await _soundcloudHls(streamUrl);
      return ProviderStream(
        track: merged,
        url: hls,
        headers: const {},
        extension: '.m4a',
        contentLength: null,
        open: () => _hlsStream(hls),
      );
    }
    final mime = chosen['format'] is Map
        ? '${(chosen['format'] as Map)['mime_type'] ?? ''}'
        : '';
    final extension = mime.contains('mpeg')
        ? '.mp3'
        : mime.contains('opus')
        ? '.opus'
        : '.m4a';
    return ProviderStream(
      track: merged,
      url: streamUrl,
      headers: const {},
      extension: extension,
      contentLength: null,
      open: () => _openHttpStream(streamUrl),
    );
  }

  static int _soundcloudScore(Map<String, dynamic> transcoding) {
    final preset = '${transcoding['preset'] ?? ''}';
    final protocol = transcoding['format'] is Map
        ? '${(transcoding['format'] as Map)['protocol'] ?? ''}'
        : '';
    final progressive = protocol == 'progressive' || protocol == 'http';
    final base = preset.startsWith('aac_160k')
        ? 300
        : preset.startsWith('aac_96k')
        ? 200
        : preset.startsWith('mp3_160k')
        ? 180
        : preset.startsWith('opus_160k')
        ? 170
        : 100;
    return (progressive ? 1000 : 0) + base;
  }

  Future<Uri> _soundcloudStreamUrl(
    Uri transcoding, {
    String? trackAuthorization,
  }) async {
    Map<String, dynamic> data;
    for (var attempt = 0; attempt < 2; attempt++) {
      final clientId = await _soundcloudClient();
      final query = Map<String, String>.from(transcoding.queryParameters)
        ..['client_id'] = clientId;
      if (trackAuthorization != null) {
        query['track_authorization'] = trackAuthorization;
      }
      final response = await _guard(
        'SoundCloud',
        () => _client
            .get(
              transcoding.replace(queryParameters: query),
              headers: const {'User-Agent': 'Mozilla/5.0'},
            )
            .timeout(timeout),
      );
      if (attempt == 0 &&
          (response.statusCode == 401 || response.statusCode == 403)) {
        _soundcloudClientId = null;
        continue;
      }
      if (response.statusCode != 200) {
        throw const ProviderException('SoundCloud временно недоступен');
      }
      if (response.bodyBytes.length > _maxResponseBytes) {
        throw const ProviderException('Слишком большой ответ SoundCloud');
      }
      data = _decodeMap(response.bodyBytes, 'SoundCloud');
      final url = data['url'];
      if (url is! String) {
        throw const ProviderException('SoundCloud не отдал аудиопоток');
      }
      final parsed = Uri.tryParse(url);
      if (parsed == null ||
          parsed.scheme != 'https' ||
          !_isSoundcloudMediaHost(parsed.host)) {
        throw const ProviderException('Недоверенная ссылка SoundCloud');
      }
      return parsed;
    }
    throw const ProviderException('SoundCloud временно недоступен');
  }

  Future<Uri> _soundcloudHls(Uri playlist) async {
    var current = playlist;
    for (var depth = 0; depth < 2; depth++) {
      final text = utf8.decode(
        await _getBytes(
          current,
          maxBytes: _maxResponseBytes,
          hostCheck: _isSoundcloudMediaHost,
          service: 'SoundCloud',
        ),
      );
      final lines = text.split('\n').map((line) => line.trim()).toList();
      if (lines.any((line) => line.startsWith('#EXT-X-KEY'))) {
        final encrypted = lines.any(
          (line) =>
              line.startsWith('#EXT-X-KEY') && !line.contains('METHOD=NONE'),
        );
        if (encrypted) {
          throw const ProviderException(
            'SoundCloud: зашифрованный поток не поддерживается',
          );
        }
      }
      final variant = <String>[];
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].startsWith('#EXT-X-STREAM-INF')) {
          for (var j = i + 1; j < lines.length; j++) {
            if (lines[j].isNotEmpty && !lines[j].startsWith('#')) {
              variant.add(lines[j]);
              break;
            }
          }
        }
      }
      if (variant.isNotEmpty) {
        current = current.resolve(variant.first);
        if (current.scheme != 'https' ||
            !_isSoundcloudMediaHost(current.host)) {
          throw const ProviderException('Недоверенная ссылка SoundCloud');
        }
        continue;
      }
      return current;
    }
    throw const ProviderException('SoundCloud вернул некорректный плейлист');
  }

  Stream<List<int>> _hlsStream(Uri playlist) async* {
    final text = utf8.decode(
      await _getBytes(
        playlist,
        maxBytes: _maxResponseBytes,
        hostCheck: _isSoundcloudMediaHost,
        service: 'SoundCloud',
      ),
    );
    Uri? init;
    final segments = <Uri>[];
    for (final raw in text.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXT-X-MAP')) {
        final match = RegExp(r'URI="([^"]+)"').firstMatch(line);
        if (match != null) {
          final uri = playlist.resolve(match.group(1)!);
          if (uri.scheme != 'https' || !_isSoundcloudMediaHost(uri.host)) {
            throw const ProviderException('Недоверенная ссылка SoundCloud');
          }
          init = uri;
        }
      } else if (!line.startsWith('#')) {
        final uri = playlist.resolve(line);
        if (uri.scheme != 'https' || !_isSoundcloudMediaHost(uri.host)) {
          throw const ProviderException('Недоверенная ссылка SoundCloud');
        }
        segments.add(uri);
      }
    }
    if (segments.isEmpty) {
      throw const ProviderException('SoundCloud вернул пустой плейлист');
    }
    final uris = <Uri>[?init, ...segments];
    final window = <Future<Object>>[];
    var next = 0;
    Future<void> fill() async {
      while (next < uris.length && window.length < 3) {
        final uri = uris[next++];
        window.add(() async {
          try {
            return await _getBytes(
              uri,
              maxBytes: _maxSegmentBytes,
              hostCheck: _isSoundcloudMediaHost,
              service: 'SoundCloud',
            );
          } catch (error, stack) {
            return _FetchFailure(error, stack);
          }
        }());
      }
    }

    await fill();
    var total = 0;
    while (window.isNotEmpty) {
      final result = await window.removeAt(0);
      await fill();
      if (result is _FetchFailure) {
        for (final pending in window) {
          await pending;
        }
        Error.throwWithStackTrace(result.error, result.stack);
      }
      final bytes = result as List<int>;
      total += bytes.length;
      if (total > _maxTrackBytes) {
        throw const ProviderException('Аудиофайл слишком большой');
      }
      yield bytes;
    }
  }

  static bool _validSoundcloudPage(String value) {
    final uri = Uri.tryParse(value);
    if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty) {
      return false;
    }
    final host = uri.host.toLowerCase();
    return host == 'soundcloud.com' || host.endsWith('.soundcloud.com');
  }

  static bool _isSoundcloudMediaHost(String host) {
    final lower = host.toLowerCase();
    return lower == 'sndcdn.com' ||
        lower.endsWith('.sndcdn.com') ||
        lower == 'soundcloud.com' ||
        lower.endsWith('.soundcloud.com') ||
        lower == 'soundcloud.cloud' ||
        lower.endsWith('.soundcloud.cloud');
  }

  // ----------------------------------------------------------------- helpers

  Future<T> _guard<T>(String service, Future<T> Function() action) async {
    try {
      return await action();
    } on ProviderException {
      rethrow;
    } on TimeoutException {
      throw ProviderException('$service не отвечает. Повторите позже');
    } on http.ClientException {
      throw ProviderException('Нет соединения с $service');
    } on FormatException {
      throw ProviderException('$service вернул некорректный ответ');
    } catch (_) {
      throw ProviderException('Не удалось получить данные из $service');
    }
  }

  Future<Map<String, dynamic>> _getJson(
    Uri uri, {
    required String service,
    Map<String, String> headers = const {},
  }) async {
    final response = await _guard(
      service,
      () => _client.get(uri, headers: headers).timeout(timeout),
    );
    if (response.statusCode != 200) {
      throw ProviderException('$service временно недоступен');
    }
    if (response.bodyBytes.length > _maxResponseBytes) {
      throw ProviderException('Слишком большой ответ $service');
    }
    return _decodeMap(response.bodyBytes, service);
  }

  Map<String, dynamic> _decodeMap(List<int> bytes, String service) {
    try {
      final value = jsonDecode(utf8.decode(bytes));
      if (value is Map<String, dynamic>) return value;
    } on FormatException {
      // Fall through to the user-facing error below.
    }
    throw ProviderException('$service вернул некорректный ответ');
  }

  Future<List<int>> _getBytes(
    Uri uri, {
    required int maxBytes,
    required bool Function(String host) hostCheck,
    String service = 'Провайдер',
  }) async {
    if (uri.scheme != 'https' || !hostCheck(uri.host.toLowerCase())) {
      throw const ProviderException('Недоверенная ссылка');
    }
    final response = await _guard(
      service,
      () => _client
          .get(uri, headers: const {'User-Agent': 'Mozilla/5.0'})
          .timeout(timeout),
    );
    if (response.statusCode != 200) {
      throw ProviderException('HTTP ${response.statusCode}');
    }
    if (response.bodyBytes.length > maxBytes) {
      throw const ProviderException('Ответ превышает допустимый размер');
    }
    return response.bodyBytes;
  }

  Stream<List<int>> _openHttpStream(
    Uri uri, {
    Map<String, String> headers = const {},
  }) async* {
    if (uri.scheme != 'https') {
      throw const ProviderException('Недоверенная ссылка');
    }
    final request = http.Request('GET', uri)..headers.addAll(headers);
    final response = await _guard(
      'Провайдер',
      () => _client.send(request).timeout(timeout),
    );
    if (response.statusCode != 200 && response.statusCode != 206) {
      unawaited(response.stream.listen(null).cancel());
      if (response.statusCode == 403) {
        final service =
            uri.host == 'googlevideo.com' ||
                uri.host.endsWith('.googlevideo.com')
            ? 'YouTube Music'
            : 'Сервис';
        final expires = int.tryParse(uri.queryParameters['expire'] ?? '');
        final expired =
            expires != null &&
            expires > 0 &&
            expires <= DateTime.now().millisecondsSinceEpoch ~/ 1000;
        throw ProviderException(
          '$service отказал в доступе к аудио (HTTP 403). '
          '${expired ? "Срок ссылки истёк по часам устройства." : "Проверьте доступность трека на сайте сервиса."}',
        );
      }
      throw ProviderException('HTTP ${response.statusCode}');
    }
    var total = 0;
    await for (final chunk in response.stream) {
      total += chunk.length;
      if (total > _maxTrackBytes) {
        await response.stream.listen(null).cancel();
        throw const ProviderException('Аудиофайл слишком большой');
      }
      yield chunk;
    }
    if (total == 0) {
      throw const ProviderException('Сервер вернул пустой аудиопоток');
    }
  }

  static String? _clean(Object? value) {
    if (value is! String) return null;
    final text = value.replaceAll('\u0000', '').trim();
    return text.isEmpty ? null : text;
  }

  static String? _cleanYoutubeAuthor(Object? value) {
    final text = _clean(value);
    if (text == null) return null;
    final cleaned = text
        .replaceFirst(RegExp(r'\s+-\s+Topic$', caseSensitive: false), '')
        .trim();
    return cleaned.isEmpty ? text : cleaned;
  }
}

class _FetchFailure {
  const _FetchFailure(this.error, this.stack);
  final Object error;
  final StackTrace stack;
}

class _YoutubeFormat {
  const _YoutubeFormat({
    required this.url,
    required this.headers,
    required this.mimeType,
    required this.extension,
    required this.itag,
    required this.contentLength,
    required this.lastModified,
    required this.audioTrack,
    required this.score,
  });

  final Uri url;
  final Map<String, String> headers;
  final String mimeType;
  final String extension;
  final String itag;
  final int? contentLength;
  final String lastModified;
  final String audioTrack;
  final int score;
}
