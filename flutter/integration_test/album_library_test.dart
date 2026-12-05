import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/main.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/local_metadata.dart';
import 'package:oleniy_music/services/playback.dart';

List<int> be32(int value) =>
    (ByteData(4)..setUint32(0, value)).buffer.asUint8List();
List<int> frame(String name, List<int> value) => [
  ...ascii.encode(name),
  ...be32(value.length),
  0,
  0,
  ...value,
];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('embedded cover and album survive encryption and open in the library', (
    tester,
  ) async {
    MediaKit.ensureInitialized();
    // This fixture validates tags/images/UI; secure storage is covered by app_test.
    FlutterSecureStorage.setMockInitialValues({});
    final directory = await Directory.systemTemp.createTemp(
      'oleniy-album-native-',
    );
    final store = LibraryStore(directory);
    final playback = await Playback.create();
    final controller = MusicController(store, playback, requireAccount: false);
    try {
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4//8/AAX+Av4N70a4AAAAAElFTkSuQmCC',
      );
      final tags = <int>[
        ...frame('TIT2', [3, ...utf8.encode('Fixture Song')]),
        ...frame('TPE1', [3, ...utf8.encode('Fixture Artist')]),
        ...frame('TALB', [3, ...utf8.encode('Fixture Album')]),
        ...frame('APIC', [0, ...ascii.encode('image/png'), 0, 3, 0, ...png]),
      ];
      debugPrint('ALBUM-CHECK: final data');
      final data = await rootBundle.load('assets/audio/aurora.mp3');
      final mp3 = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      var start = 0;
      if (ascii.decode(mp3.sublist(0, 3)) == 'ID3') {
        start = 10 + (mp3[6] << 21) + (mp3[7] << 14) + (mp3[8] << 7) + mp3[9];
      }
      final source = File('${directory.path}/fixture.mp3');
      await source.writeAsBytes([
        ...ascii.encode('ID3'),
        3,
        0,
        0,
        (tags.length >> 21) & 127,
        (tags.length >> 14) & 127,
        (tags.length >> 7) & 127,
        tags.length & 127,
        ...tags,
        ...mp3.sublist(start),
      ]);
      debugPrint('ALBUM-CHECK: final imported');
      final imported = await store.importFiles([source.path]);
      debugPrint('ALBUM-CHECK: final tagged');
      final tagged = await LocalMetadata(directory).read(imported.single);
      expect(tagged.album, 'Fixture Album');
      expect(tagged.artwork, isNotNull);
      await store.write({
        'tracks': [tagged.toJson()],
      });
      debugPrint('ALBUM-CHECK: await controller.load();');
      await controller.load();
      debugPrint('ALBUM-CHECK: final encrypted');
      final encrypted = await controller.encryptedAudio!.seal(tagged);
      await store.write({
        'tracks': [encrypted.toJson()],
      });
      // Reload through a fresh read using exactly the persisted Track metadata.
      expect(
        Track.fromJson(
          (await store.read())!['tracks'].single as Map<String, dynamic>,
        ).artwork,
        tagged.artwork,
      );
      debugPrint('ALBUM-CHECK: await tester.pumpWidget(OleniyApp');
      await tester.pumpWidget(OleniyApp(controller: controller));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Библиотека').first);
      await tester.pump(const Duration(milliseconds: 500));
      debugPrint('ALBUM-CHECK: await tester.tap(find.text(Альбомы)');
      await tester.tap(find.text('Альбомы').first);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Fixture Album'), findsOneWidget);
      await tester.tap(find.text('Fixture Album'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Треки альбома'), findsOneWidget);
      expect(find.text('Fixture Song'), findsOneWidget);
      expect(find.byType(Image), findsWidgets);
      expect(tester.takeException(), isNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      debugPrint('ALBUM-CHECK: await controller.close(persist: false);');
      await controller.close(persist: false);
      await directory.delete(recursive: true);
    }
  });
}
