import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oleniy_music/services/public_catalog.dart';

void main() {
  test('search URL query encoding and page offset', () async {
    final catalog = PublicCatalog(
      client: MockClient((request) async {
        expect(request.url.host, 'api.music.yandex.net');
        expect(request.url.queryParameters['text'], 'A & Б');
        expect(request.url.queryParameters['page'], '1');
        expect(request.headers.containsKey('Authorization'), isFalse);
        return http.Response(
          jsonEncode({
            'result': {
              'tracks': {
                'total': 41,
                'perPage': 20,
                'results': [
                  {
                    'id': 12,
                    'title': 'Song',
                    'artists': [
                      {'name': 'Artist'},
                    ],
                    'coverUri': 'avatars.yandex.net/cover/%%',
                  },
                ],
              },
            },
          }),
          200,
        );
      }),
    );
    final page = await catalog.search(query: 'A & Б', offset: 1);
    expect(page.nextOffset, 2);
    expect(
      page.tracks.single.providerLink.toString(),
      'https://music.yandex.ru/track/12',
    );
    expect(
      page.tracks.single.artwork,
      'https://avatars.yandex.net/cover/600x600',
    );
  });
  test('song rows retain provider identity and ignore invalid IDs', () async {
    Map row(String id) => {
      'musicResponsiveListItemRenderer': {
        'playlistItemData': {'videoId': id},
        'flexColumns': [
          for (final value in ['Title', 'Artist'])
            {
              'musicResponsiveListItemFlexColumnRenderer': {
                'text': {
                  'runs': [
                    {'text': value},
                  ],
                },
              },
            },
        ],
      },
    };
    final catalog = PublicCatalog(
      client: MockClient((request) async {
        expect(request.url.host, 'music.youtube.com');
        expect(request.headers.containsKey('Authorization'), isFalse);
        return http.Response(
          jsonEncode({
            'contents': [row('../unsafe'), row('abcdefghijk')],
          }),
          200,
        );
      }),
    );
    final videoCatalog = PublicCatalog(
      client: MockClient((request) async {
        final videos =
            jsonDecode(request.body)['params'] ==
            'EgWKAQIQAWoKEAkQBRAKEAMQBA%3D%3D';
        return http.Response(
          jsonEncode({
            'contents': [row('abcdefghijk'), if (videos) row('12345678901')],
          }),
          200,
        );
      }),
    );
    final merged = await videoCatalog.youtube('Title');
    expect(merged.map((t) => t.remoteId), ['abcdefghijk', '12345678901']);
    expect(merged.last.sourceLabel, contains('Видео'));
    final result = await catalog.youtube('Title');
    expect(result.single.artist, 'Artist');
    expect(
      result.single.providerLink.toString(),
      'https://music.youtube.com/watch?v=abcdefghijk',
    );
  });
}
