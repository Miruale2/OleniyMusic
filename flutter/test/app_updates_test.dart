import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oleniy_music/services/app_updates.dart';

const version = '1.4.3';
const build = 25;
const tag = 'android-v$version';
const prefix = 'Oleniy-Music-$version';
final bytes = List<int>.generate(2048, (i) => i % 256);
final digest = sha256.convert(bytes).toString();
String assetUrl(String name) => '${AppUpdates.releases}/download/$tag/$name';
Map<String, dynamic> asset(String name, {int size = 2048}) => {
  'name': name,
  'size': size,
  'digest': 'sha256:$digest',
  'browser_download_url': assetUrl(name),
};
Map<String, dynamic> manifest() => {
  'version': version,
  'build_number': build,
  'tag': tag,
  'source_commit': 'a' * 64,
  'application_id': 'dev.oleniy.music',
  'certificate_sha256': AppUpdates.certificateSha256,
  'apk': '$prefix.apk',
  'bytes': bytes.length,
  'sha256': digest,
};
Map<String, dynamic> release({List<Map<String, dynamic>>? assets}) => {
  'tag_name': tag,
  'html_url': '${AppUpdates.releases}/tag/$tag',
  'draft': false,
  'prerelease': false,
  'assets': assets ?? [asset('$prefix.json'), asset('$prefix.apk')],
};

void main() {
  test('currentVersion matches pubspec.yaml', () {
    final declared = RegExp(
      r'^version:\s*([^+\s]+)',
      multiLine: true,
    ).firstMatch(File('pubspec.yaml').readAsStringSync())!.group(1);
    expect(AppUpdates.currentVersion, declared);
  });

  test(
    'offers exact signed Android manifest and sends no account credentials',
    () async {
      var calls = 0;
      final service = AppUpdates(
        platform: 'android',
        client: MockClient((request) async {
          calls++;
          expect(request.headers.containsKey('Authorization'), isFalse);
          return http.Response(
            jsonEncode(
              request.url.toString() == AppUpdates.endpoint
                  ? release()
                  : manifest(),
            ),
            200,
          );
        }),
      );
      final futures = [service.check(), service.check()];
      final results = await Future.wait(futures);
      expect(calls, 2);
      expect(results.first!.version, version);
      expect(results.first!.sha256, digest);
      expect(results.first!.download.toString(), assetUrl('$prefix.apk'));
      service.close();
    },
  );

  test(
    'ignores current/older/prerelease and incomplete platform publication',
    () async {
      for (final data in [
        {...release(), 'tag_name': 'android-v1.4.1'},
        {...release(), 'tag_name': 'android-v1.3.9'},
        {...release(), 'prerelease': true},
        {...release(), 'draft': true},
        release(assets: [asset('$prefix.apk')]),
      ]) {
        final service = AppUpdates(
          platform: 'android',
          client: MockClient((_) async => http.Response(jsonEncode(data), 200)),
        );
        expect(await service.check(), isNull);
        service.close();
      }
    },
  );

  test(
    'rejects wrong signer, package, commit, build, checksum, asset domain',
    () async {
      for (final data in [
        {...manifest(), 'certificate_sha256': 'b' * 64},
        {...manifest(), 'application_id': 'other.app'},
        {...manifest(), 'source_commit': '../untrusted'},
        {...manifest(), 'build_number': 22},
        {...manifest(), 'sha256': 'b' * 64},
      ]) {
        final service = AppUpdates(
          platform: 'android',
          client: MockClient(
            (r) async => http.Response(
              jsonEncode(
                r.url.toString() == AppUpdates.endpoint ? release() : data,
              ),
              200,
            ),
          ),
        );
        await expectLater(service.check(), throwsA(isA<FormatException>()));
        service.close();
      }
      final data = release(
        assets: [
          {
            ...asset('$prefix.json'),
            'browser_download_url': 'https://evil.test/manifest',
          },
          asset('$prefix.apk'),
        ],
      );
      final service = AppUpdates(
        platform: 'android',
        client: MockClient((_) async => http.Response(jsonEncode(data), 200)),
      );
      await expectLater(service.check(), throwsA(isA<FormatException>()));
      service.close();
    },
  );

  test('selects only native platform artifact and matching checksum', () async {
    for (final platform in ['windows-x64', 'linux-x64', 'macos', 'ios']) {
      final suffix = {
        'windows-x64': 'Setup.exe',
        'linux-x64': 'tar.gz',
        'macos': 'dmg',
        'ios': 'unsigned.ipa',
      }[platform]!;
      final filename =
          '$prefix-$platform${platform == 'windows-x64' || platform == 'ios' ? '-' : '.'}$suffix';
      final doc = {
        'version': version,
        'build_number': build,
        'source_commit': 'a' * 64,
        'platform': platform,
        'assets': [
          {'name': filename, 'bytes': bytes.length, 'sha256': digest},
        ],
      };
      final data = release(
        assets: [asset('$prefix-$platform.json'), asset(filename)],
      );
      final service = AppUpdates(
        platform: platform,
        client: MockClient(
          (r) async => http.Response(
            jsonEncode(r.url.toString() == AppUpdates.endpoint ? data : doc),
            200,
          ),
        ),
      );
      expect((await service.check())!.fileName, filename);
      service.close();
    }
  });

  test(
    'streams verifies reuses valid download, cleans corrupt partials',
    () async {
      final directory = await Directory.systemTemp.createTemp('updates-test-');
      addTearDown(() => directory.delete(recursive: true));
      var requests = 0;
      final service = AppUpdates(
        client: MockClient((_) async {
          requests++;
          return http.Response.bytes(bytes, 200);
        }),
      );
      final offer = AppUpdate(
        version: version,
        build: build,
        platform: 'android',
        page: Uri.parse(AppUpdates.releases),
        download: Uri.parse(assetUrl('$prefix.apk')),
        fileName: '$prefix.apk',
        bytes: bytes.length,
        sha256: digest,
      );
      final file = await service.download(offer, directory);
      expect(await file.readAsBytes(), bytes);
      await service.download(offer, directory);
      expect(requests, 1);
      await file.delete();
      final corrupt = AppUpdates(
        client: MockClient(
          (_) async =>
              http.Response.bytes(List<int>.filled(bytes.length, 0), 200),
        ),
      );
      await expectLater(
        corrupt.download(offer, directory),
        throwsA(isA<FormatException>()),
      );
      expect(await directory.list().toList(), isEmpty);
      corrupt.close();
      service.close();
    },
  );

  test(
    'cancelled download deletes partial and never publishes package',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'updates-cancel-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final service = AppUpdates(
        client: MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            Stream<List<int>>.fromIterable(bytes.map((byte) => [byte])),
            200,
            contentLength: bytes.length,
          ),
        ),
      );
      final offer = AppUpdate(
        version: version,
        build: build,
        platform: 'android',
        page: Uri.parse(AppUpdates.releases),
        download: Uri.parse(assetUrl('$prefix.apk')),
        fileName: '$prefix.apk',
        bytes: bytes.length,
        sha256: digest,
      );
      await expectLater(
        service.download(offer, directory, cancelled: () => true),
        throwsStateError,
      );
      expect(await directory.list().toList(), isEmpty);
      service.close();
    },
  );

  test(
    'stream progress is throttled rather than rebuilding UI for every byte chunk',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'updates-progress-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final service = AppUpdates(
        client: MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            Stream<List<int>>.fromIterable(bytes.map((byte) => [byte])),
            200,
            contentLength: bytes.length,
          ),
        ),
      );
      final offer = AppUpdate(
        version: version,
        build: build,
        platform: 'android',
        page: Uri.parse(AppUpdates.releases),
        download: Uri.parse(assetUrl('$prefix.apk')),
        fileName: '$prefix.apk',
        bytes: bytes.length,
        sha256: digest,
      );
      var updates = 0, last = 0;
      final clock = Stopwatch()..start();
      await service.download(
        offer,
        directory,
        onProgress: (received, total) {
          updates++;
          last = received;
          expect(total, bytes.length);
        },
      );
      expect(last, bytes.length);
      expect(updates, lessThanOrEqualTo(clock.elapsedMilliseconds ~/ 100 + 2));
      service.close();
    },
  );
}
