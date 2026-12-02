import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:oleniy_music/app_theme.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/encrypted_audio.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native player decodes encrypted demo and seeks using HTTP ranges',
    (tester) async {
      MediaKit.ensureInitialized();
      final directory = await Directory.systemTemp.createTemp(
        'oleniy-native-test-',
      );
      final encryption = EncryptedAudio(
        directory,
        List<int>.generate(32, (i) => i),
      );
      final playback = await Playback.create();
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme('forest', Brightness.light),
            home: const Scaffold(body: Text('Проверка воспроизведения')),
          ),
        );
        final data = await rootBundle.load('assets/audio/aurora.mp3');
        final file = File('${directory.path}/demo.mp3');
        await file.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
        final track = await encryption.seal(
          Track(
            id: 'native-demo',
            title: 'Северное сияние',
            artist: 'Лесная станция',
            source: file.path,
            localPath: file.path,
          ),
        );
        await file.delete();
        final source = await encryption.source(track);
        await playback.open(track, source);
        await playback.player.stream.duration
            .firstWhere((d) => d.inSeconds >= 29)
            .timeout(const Duration(seconds: 30));
        await playback.player.stream.position
            .firstWhere((d) => d.inMilliseconds >= 300)
            .timeout(const Duration(seconds: 15));
        expect(playback.player.state.playing, isTrue);
        await playback.seek(const Duration(seconds: 12));
        await playback.player.stream.position
            .firstWhere((d) => d.inSeconds >= 11)
            .timeout(const Duration(seconds: 15));
        await playback.pause();
        expect(playback.player.state.playing, isFalse);
        await playback.toggle();
        expect(playback.player.state.playing, isTrue);
        await playback.stop();
      } finally {
        await playback.close();
        await encryption.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
