import 'dart:io';
import 'dart:typed_data';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/playback.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('native pause, prepared next, previous and stop/resume', () async {
    MediaKit.ensureInitialized();
    final dir = await Directory.systemTemp.createTemp('wavesound-controls-');
    addTearDown(() => dir.delete(recursive: true));
    // Four seconds of mono PCM silence, no remote media or assets.
    const size = 8000 * 2 * 4;
    final wav = ByteData(44 + size)
      ..setUint32(0, 0x52494646)
      ..setUint32(4, size + 36, Endian.little)
      ..setUint32(8, 0x57415645)
      ..setUint32(12, 0x666d7420)
      ..setUint32(16, 16, Endian.little)
      ..setUint16(20, 1, Endian.little)
      ..setUint16(22, 1, Endian.little)
      ..setUint32(24, 8000, Endian.little)
      ..setUint32(28, 16000, Endian.little)
      ..setUint16(32, 2, Endian.little)
      ..setUint16(34, 16, Endian.little)
      ..setUint32(36, 0x64617461)
      ..setUint32(40, size, Endian.little);
    Future<Track> make(String id) async {
      final file = await File(
        '${dir.path}/$id.wav',
      ).writeAsBytes(wav.buffer.asUint8List());
      return Track(id: id, title: id, artist: 'Test', source: file.path);
    }

    final a = await make('a'), b = await make('b');
    final p = Playback(retainOnStop: true);
    addTearDown(p.close);
    p.onNext = () => p.open(b, b.source);
    p.onPrevious = () => p.open(a, a.source);
    Future<void> advancing(String id) async {
      await p.player.stream.position
          .firstWhere((v) => v.inMilliseconds > 150)
          .timeout(const Duration(seconds: 5));
      expect(p.mediaItem.value?.id, id);
      expect(p.player.state.playing, isTrue);
      expect(p.playbackState.value.playing, isTrue);
    }

    await p.open(a, a.source);
    await advancing('a');
    await p.prepareNext(b, b.source);
    await p.click();
    expect(p.player.state.playing, isFalse);
    await p.click(MediaButton.next);
    await advancing('b');
    await p.pause();
    await p.click(MediaButton.previous);
    await advancing('a');
    await p.stop();
    expect(p.player.state.playing, isFalse);
    await p.click();
    await advancing('a');
    await Future.wait([p.click(), p.click()]);
    await advancing('a');
    p.onPreparedTransition = (track) => p.open(track, track.source);
    await p.prepareNext(b, b.source);
    await p.mediaItem
        .firstWhere((item) => item?.id == 'b')
        .timeout(const Duration(seconds: 7));
    await advancing('b');
    expect(p.player.state.playlist.index, 1);
  }, skip: Platform.environment['WAVESOUND_NATIVE_TEST'] != '1');
}
