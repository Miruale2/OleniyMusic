import 'dart:async';
import 'dart:convert';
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

/// Public metadata only. Never share WaveSound credentials with providers.
class PublicCatalog {
  final http.Client _client;
  final bool _owns;
  PublicCatalog({http.Client? client})
    : _client = client ?? http.Client(),
      _owns = client == null;
  void dispose() {
    if (_owns) _client.close();
  }

  Future<Uri> resolve(Track track) async {
    final uri = Uri.parse(track.source);
    if (uri.scheme != 'https' || uri.host.isEmpty || uri.userInfo.isNotEmpty)
      throw const CatalogException('Некорректная ссылка');
    return uri;
  }

  Future<Map> _read(Future<http.Response> request) async {
    final response = await request.timeout(const Duration(seconds: 12));
    if (response.statusCode != 200)
      throw CatalogException('HTTP ${response.statusCode}');
    return jsonDecode(utf8.decode(response.bodyBytes)) as Map;
  }

  Future<CatalogPage> search({String query = '', int offset = 0}) async {
    if (query.trim().isEmpty) return CatalogPage(tracks: []);
    final data = await _read(
      _client.get(
        Uri.https('api.music.yandex.net', '/search', {
          'text': query.trim(),
          'type': 'track',
          'page': '$offset',
          'page-size': '20',
        }),
      ),
    );
    final page = data['result']?['tracks'];
    if (data['error'] != null)
      throw const CatalogException('Яндекс Музыка недоступна');
    final rows = page?['results'] as List? ?? [];
    final tracks = <Track>[];
    for (final row in rows.whereType<Map>()) {
      final id = row['id'].toString();
      if (!RegExp(r'^\d+$').hasMatch(id) || row['title'] is! String) continue;
      final album = (row['albums'] as List?)?.whereType<Map>().firstOrNull;
      final cover = row['coverUri'] ?? album?['coverUri'];
      tracks.add(
        Track(
          id: 'yandex:$id',
          kind: 'discovery',
          remoteId: id,
          title: row['title'],
          artist: (row['artists'] as List? ?? [])
              .whereType<Map>()
              .map((a) => a['name'])
              .whereType<String>()
              .join(', '),
          album: album?['title'] ?? '',
          durationMs: row['durationMs'] ?? 0,
          artwork: cover is String
              ? 'https://${cover.replaceAll("%%", "600x600")}'
              : null,
          source: 'https://music.yandex.ru/track/$id',
        ),
      );
    }
    final size = page?['perPage'] ?? 20;
    return CatalogPage(
      tracks: tracks,
      nextOffset: rows.isNotEmpty && (offset + 1) * size < (page?['total'] ?? 0)
          ? offset + 1
          : null,
    );
  }

  Iterable<Map> _rows(dynamic value) sync* {
    if (value is List) {
      for (final child in value) {
        yield* _rows(child);
      }
    }
    if (value is Map) {
      final row = value['musicResponsiveListItemRenderer'];
      if (row is Map) {
        yield row;
        return;
      }
      for (final child in value.values) {
        yield* _rows(child);
      }
    }
  }

  Future<List<Track>> youtube(String query) async {
    if (query.trim().isEmpty) return [];
    final pages = await Future.wait([
      _youtubePage(query, videos: false),
      _youtubePage(query, videos: true),
    ]);
    if (pages.every((page) => page == null)) {
      throw const CatalogException('YouTube Music недоступен');
    }
    // Preserve each category's order, preferring song metadata for shared IDs.
    final songs = pages.first ?? <Track>[];
    final seen = songs.map((t) => t.id).toSet();
    final videos = (pages.last ?? <Track>[])
        .where((t) => seen.add(t.id))
        .toList();
    final results = <String, Track>{};
    for (var i = 0; i < songs.length || i < videos.length; i++) {
      if (i < songs.length) results[songs[i].id] = songs[i];
      if (i < videos.length) results[videos[i].id] = videos[i];
    }
    return results.values.toList();
  }

  Future<List<Track>?> _youtubePage(
    String query, {
    required bool videos,
  }) async {
    try {
      return await _youtubeResults(query, videos: videos);
    } on Exception {
      return null;
    }
  }

  Future<List<Track>> _youtubeResults(
    String query, {
    required bool videos,
  }) async {
    final data = await _read(
      _client.post(
        Uri.https('music.youtube.com', '/youtubei/v1/search', {
          'prettyPrint': 'false',
        }),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'context': {
            'client': {
              'clientName': 'WEB_REMIX',
              'clientVersion': '1.20261221.01.00',
              'hl': 'en',
            },
          },
          'query': query.trim(),
          'params': videos
              ? 'EgWKAQIQAWoKEAkQBRAKEAMQBA%3D%3D'
              : 'EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D',
        }),
      ),
    );
    if (data['contents'] == null)
      throw const CatalogException('YouTube Music недоступен');
    final tracks = <Track>[];
    for (final row in _rows(data['contents'])) {
      final columns = row['flexColumns'];
      if (columns is! List || columns.isEmpty) continue;
      List runs(int i) => i >= columns.length
          ? []
          : columns[i]['musicResponsiveListItemFlexColumnRenderer']?['text']?['runs'] ??
                [];
      final title = runs(0).firstOrNull;
      final id =
          row['playlistItemData']?['videoId'] ??
          title?['navigationEndpoint']?['watchEndpoint']?['videoId'];
      if (id is! String ||
          !RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id) ||
          title?['text'] is! String)
        continue;
      final thumbs =
          row['thumbnail']?['musicThumbnailRenderer']?['thumbnail']?['thumbnails']
              as List?;
      final details = runs(
        1,
      ).map((run) => run['text'] ?? '').join().split(' • ');
      tracks.add(
        Track(
          id: 'youtube:$id',
          kind: 'discovery',
          remoteId: id,
          title: title['text'],
          artist: runs(1).firstOrNull?['text'] ?? '',
          album: !videos && details.length >= 3 ? details[1] : '',
          sourceProvider: videos ? 'youtube_video' : 'youtube',
          artwork: thumbs?.lastOrNull?['url'],
          source: 'https://music.youtube.com/watch?v=$id',
        ),
      );
    }
    return tracks;
  }

  Future<CatalogPage> artistPage(
    String name, {
    String id = '',
    int offset = 0,
  }) async {
    final pages = await Future.wait([
      search(
        query: name,
        offset: offset,
      ).catchError((Object _) => CatalogPage(tracks: [])),
      if (offset == 0)
        youtube(name)
            .then((t) => CatalogPage(tracks: t))
            .catchError((Object _) => CatalogPage(tracks: [])),
    ]);
    return CatalogPage(
      tracks: pages
          .expand((p) => p.tracks)
          .where(
            (t) =>
                t.artist.toLowerCase().split(', ').contains(name.toLowerCase()),
          )
          .toList(),
      nextOffset: pages.first.nextOffset,
    );
  }
}
