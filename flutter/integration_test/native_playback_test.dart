import 'dart:io';
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:oleniy_music/app_theme.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/encrypted_audio.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;

void main() => registerPlaybackTests(smokeOnly: false);

void registerPlaybackTests({required bool smokeOnly}) {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  Playback? mobileHandler;
  Future<Playback> createPlayback() async {
    if (Platform.isAndroid || Platform.isIOS) {
      // audio_service must be initialized only once per application process.
      return mobileHandler ??= await Playback.create();
    }
    return Playback.create();
  }

  Future<void> releasePlayback(Playback playback) async {
    if (identical(playback, mobileHandler)) {
      await playback.stop();
    } else {
      await playback.close();
    }
  }

  tearDownAll(() async {
    await mobileHandler?.close();
  });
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
      final playback = await createPlayback();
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
        await releasePlayback(playback);
        await encryption.close();
        await directory.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  if (smokeOnly) return;
  testWidgets(
    'native encrypted playlist preloads and transitions without reopen',
    (tester) async {
      MediaKit.ensureInitialized();
      final directory = await Directory.systemTemp.createTemp(
        'oleniy-gapless-',
      );
      final encryption = EncryptedAudio(directory, List.generate(32, (i) => i));
      final playback = await createPlayback();
      try {
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: Text('Gapless test'))),
        );
        Future<Track> tone(String id, double frequency) async {
          const samples = 48000 * 3;
          final data = ByteData(44 + samples * 2);
          final bytes = data.buffer.asUint8List();
          bytes.setRange(0, 4, 'RIFF'.codeUnits);
          data.setUint32(4, bytes.length - 8, Endian.little);
          bytes.setRange(8, 16, 'WAVEfmt '.codeUnits);
          data.setUint32(16, 16, Endian.little);
          data.setUint16(20, 1, Endian.little);
          data.setUint16(22, 1, Endian.little);
          data.setUint32(24, 48000, Endian.little);
          data.setUint32(28, 96000, Endian.little);
          data.setUint16(32, 2, Endian.little);
          data.setUint16(34, 16, Endian.little);
          bytes.setRange(36, 40, 'data'.codeUnits);
          data.setUint32(40, samples * 2, Endian.little);
          for (var i = 0; i < samples; i++) {
            data.setInt16(
              44 + i * 2,
              (sin(2 * pi * frequency * i / 48000) * 6000).round(),
              Endian.little,
            );
          }
          final file = File('${directory.path}/$id.wav');
          await file.writeAsBytes(bytes);
          final result = await encryption.seal(
            Track(
              id: id,
              title: id,
              artist: 'Fixture',
              source: file.path,
              localPath: file.path,
              durationMs: 3000,
            ),
          );
          await file.delete();
          return result;
        }

        final a = await tone('tone-a', 440), b = await tone('tone-b', 660);
        final first = await encryption.source(a),
            second = await encryption.source(b);
        final adopted = Completer<void>();
        var transitions = 0;
        playback.onPreparedTransition = (track) async {
          transitions++;
          await playback.open(track, second);
          if (!adopted.isCompleted) adopted.complete();
        };
        await playback.open(a, first);
        await encryption.prefetch(b);
        await playback.prepareNext(b, second);
        await adopted.future.timeout(const Duration(seconds: 15));
        expect(transitions, 1);
        expect(playback.mediaItem.value!.id, b.id);
        expect(playback.player.state.playing, isTrue);
        await playback.player.stream.position
            .firstWhere((p) => p.inMilliseconds > 100)
            .timeout(const Duration(seconds: 5));
        expect(playback.player.state.playlist.medias.length, 2);
        expect(playback.player.state.playlist.index, 1);
      } finally {
        await releasePlayback(playback);
        await encryption.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
