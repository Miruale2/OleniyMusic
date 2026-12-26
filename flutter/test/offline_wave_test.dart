import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:oleniy_music/services/recommendations.dart';

class _Playback implements Playback {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _OfflineController extends MusicController {
  _OfflineController(super.store, super.playback, Recommendations service)
    : super(recommendations: service, requireAccount: false);

  final saved = <Track>[];

  @override
  bool get offlineOnly => true;

  @override
  bool get online => false;

  @override
  List<Track> get tracks => saved;

  @override
  Future<bool> play(
    Track track,
    List<Track> items, {
    bool keepWave = false,
  }) async {
    current = track;
    queue
      ..clear()
      ..addAll(items);
    return true;
  }
}

void main() {
  test('zero discovery budget returns saved tracks without HTTP', () async {
    var requests = 0;
    final service = Recommendations(
      client: MockClient((_) async {
        requests++;
        throw StateError('Offline wave attempted HTTP');
      }),
    );
    const saved = Track(
      id: 'one',
      title: 'One',
      artist: 'First',
      source: 'one',
    );
    expect(
      await service.wave(
        library: [saved],
        listened: {},
        discoveryBudget: Duration.zero,
      ),
      [saved],
    );
    await Future<void>.delayed(Duration.zero);
    expect(requests, 0);
    service.dispose();
  });

  test('offline wave starts and refills without HTTP', () async {
    var requests = 0;
    final service = Recommendations(
      client: MockClient((_) async {
        requests++;
        throw StateError('Offline wave attempted HTTP');
      }),
    );
    final controller = _OfflineController(
      LibraryStore(Directory('/unused')),
      _Playback(),
      service,
    );
    controller.saved.addAll(const [
      Track(
        id: 'one',
        title: 'One',
        artist: 'First',
        source: 'one',
        localPath: '/one',
      ),
      Track(
        id: 'two',
        title: 'Two',
        artist: 'Second',
        source: 'two',
        localPath: '/two',
      ),
    ]);
    await controller.startWave();
    expect(controller.waveActive, isTrue);
    expect(controller.queue.length, 2);
    await controller.refillWave();
    expect(requests, 0);
    controller.stopWave();
    controller.api.close();
    controller.catalog.dispose();
    controller.metadata.dispose();
    controller.deezer.dispose();
    controller.torrents.dispose();
    service.dispose();
  });
}
