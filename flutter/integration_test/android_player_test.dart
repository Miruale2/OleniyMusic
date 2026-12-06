import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/main.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:oleniy_music/services/recommendations.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/widgets/mobile_player.dart';

class FixtureWave extends Recommendations {
  @override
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
  }) async => library
      .where((t) => t.id != seed?.id && !exclude.contains(t.id))
      .toList();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'mobile player hides queue and opens it separately on Android/macOS',
    (tester) async {
      MediaKit.ensureInitialized();
      FlutterSecureStorage.setMockInitialValues({});
      final directory = await Directory.systemTemp.createTemp(
        'oleniy-android-player-',
      );
      final controller = MusicController(
        LibraryStore(directory),
        await Playback.create(),
        recommendations: FixtureWave(),
        requireAccount: false,
      );
      try {
        await controller.load();
        if (Platform.isAndroid) {
          const updates = MethodChannel('dev.oleniy.music/updates');
          expect(await updates.invokeMethod<bool>('unmetered'), isA<bool>());
          // Verify the real native channel without launching any installer:
          // an arbitrary external APK must fail before archive inspection.
          await expectLater(
            updates.invokeMethod<String>('install', {
              'path': '/sdcard/untrusted-update.apk',
              'build': 999999,
            }),
            throwsA(
              isA<PlatformException>().having(
                (error) => error.code,
                'code',
                'UPDATE_REJECTED',
              ),
            ),
          );
        }
        await tester.pumpWidget(OleniyApp(controller: controller));
        await tester.pump(const Duration(milliseconds: 600));
        final demos = controller.tracks.where((t) => t.kind == 'demo').toList();
        await controller.startWave();
        expect(controller.waveActive, isTrue);
        expect(controller.current?.id, demos.first.id);
        await tester.pump(const Duration(seconds: 1));
        await controller.playback.player.stream.position
            .firstWhere((d) => d.inMilliseconds > 100)
            .timeout(const Duration(seconds: 20));
        // The mini-player is independent of lazy Home slivers.
        await tester.tap(find.byType(PlayerBar).last);
        await tester.pump(const Duration(milliseconds: 700));
        if (Platform.isAndroid || Platform.isMacOS) {
          expect(find.byType(MobilePlayer), findsOneWidget);
          expect(find.text('Пульс леса'), findsNothing);
          final queue = find.text('Очередь');
          await tester.ensureVisible(queue);
          await tester.tap(queue);
          await tester.pump(const Duration(milliseconds: 500));
          expect(find.text('Пульс леса'), findsOneWidget);
          await tester.tap(find.text('Пульс леса'));
          await tester.pump(const Duration(milliseconds: 600));
          expect(controller.current?.id, demos[1].id);
          expect(controller.waveActive, isTrue);
          expect(find.text('Пульс леса'), findsWidgets);
          await controller.completed();
          expect(controller.waveFeedback.skips, isEmpty);
          await controller.next();
          expect(controller.waveFeedback.skips, isNotEmpty);
          await controller.playback.stop();
          expect(controller.waveActive, isFalse);
        }
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await controller.close(persist: false);
        await directory.delete(recursive: true);
      }
    },
  );
}
