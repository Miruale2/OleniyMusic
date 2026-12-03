import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oleniy_music/services/app_updates.dart';

void main() {
  test('only newer release APK from the requested repository is offered', () async {
    final client = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'tag_name': 'android-v1.3.2',
          'html_url':
              'https://github.com/Miruale2/OleniyMusic/releases/tag/android-v1.3.2',
          'assets': [
            {
              'browser_download_url':
                  'https://github.com/Miruale2/OleniyMusic/releases/download/android-v1.3.2/app.apk',
            },
          ],
        }),
        200,
      ),
    );
    expect((await AppUpdates.check(client: client))?.tag, 'android-v1.3.2');
    client.close();
  });
  test('no release, old, prerelease and foreign APK are ignored', () async {
    for (final data in [
      {'tag_name': 'v1.3.0'},
      {'tag_name': 'v1.3.2', 'prerelease': true},
      {
        'tag_name': 'v1.3.2',
        'html_url': 'https://evil.example/release',
        'assets': [],
      },
    ]) {
      final client = MockClient(
        (_) async => http.Response(jsonEncode(data), 200),
      );
      expect(await AppUpdates.check(client: client), isNull);
      client.close();
    }
    final client = MockClient((_) async => http.Response('', 404));
    expect(await AppUpdates.check(client: client), isNull);
    client.close();
  });
}
