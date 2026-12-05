import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/encrypted_audio.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/local_metadata.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:path/path.dart' as p;

class FakePlayback implements Playback {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FailingSeal extends EncryptedAudio {
  FailingSeal(super.directory, super.key);
  @override
  Future<Track> seal(Track track) async =>
      throw const FileSystemException('disk full');
}

void main() {
  late Directory root;
  late LibraryStore store;
  late MusicController c;
  final key = List.generate(32, (i) => i);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('commit-offline-test-');
    store = LibraryStore(Directory(p.join(root.path, 'library')));
    c = MusicController(store, FakePlayback(), requireAccount: false);
    c.localMetadata = LocalMetadata(store.directory);
    c.encryptedAudio = EncryptedAudio(store.directory, key);
  });

  tearDown(() async {
    await c.encryptedAudio?.close();
    c.api.close();
    c.catalog.dispose();
    c.metadata.dispose();
    c.artistTop.dispose();
    c.torrents.dispose();
    c.recommendations.dispose();
    await root.delete(recursive: true);
  });

  Future<File> picked(String name) async {
    final file = File(p.join(root.path, 'picked', name));
    await file.create(recursive: true);
    await file.writeAsBytes(List.generate(5000, (i) => i % 251));
    return file;
  }

  test('store copy is replaced by ciphertext; picked file is kept', () async {
    final source = await picked('song.mp3');
    final [imported] = await store.importFiles([source.path]);
    final copy = File(imported.localPath!);
    expect(
      p.isWithin(p.join(store.directory.path, 'media'), copy.path),
      isTrue,
    );
    expect(await copy.exists(), isTrue);

    await c.commitOffline(imported);

    final saved = c.tracks.singleWhere((t) => t.id == imported.id);
    expect(p.extension(saved.localPath!), '.opv');
    expect(await File(saved.localPath!).exists(), isTrue);
    expect(await copy.exists(), isFalse, reason: 'cleartext store copy');
    expect(await source.exists(), isTrue, reason: 'user file is never deleted');
    expect((await store.read())!['tracks'], hasLength(1));
  });

  test('a file outside the store is sealed but never deleted', () async {
    final source = await picked('outside.mp3');
    final track = Track(
      id: 'local:outside',
      title: 'Outside',
      artist: 'Artist',
      source: source.path,
      localPath: source.path,
    );

    await c.commitOffline(track);

    expect(p.extension(c.tracks.single.localPath!), '.opv');
    expect(await source.exists(), isTrue);
  });

  test('failed encryption keeps the store copy and adds no track', () async {
    await c.encryptedAudio!.close();
    c.encryptedAudio = FailingSeal(store.directory, key);
    final source = await picked('song.mp3');
    final [imported] = await store.importFiles([source.path]);

    await expectLater(
      c.commitOffline(imported),
      throwsA(isA<FileSystemException>()),
    );

    expect(await File(imported.localPath!).exists(), isTrue);
    expect(c.tracks, isEmpty);
  });
}
