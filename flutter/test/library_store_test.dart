import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:path/path.dart' as p;

// Fixtures are generated per test; no Python, zip executable, or developer paths
// are required. Mutations deliberately create inconsistent ZIP headers that a
// normal encoder would refuse to produce.
Uint8List zipBytes({
  String name = 'folder/song.mp3',
  List<int>? bytes,
  bool compressed = false,
}) => ZipEncoder().encodeBytes(
  Archive()..add(
    ArchiveFile.bytes(name, bytes ?? utf8.encode('audio payload'))
      ..compression = compressed
          ? CompressionType.deflate
          : CompressionType.none,
  ),
  level: compressed ? 6 : 0,
);

int centralOffset(Uint8List bytes) {
  final view = ByteData.sublistView(bytes);
  for (var i = 0; i <= bytes.length - 4; i++) {
    if (view.getUint32(i, Endian.little) == 0x02014b50) return i;
  }
  throw StateError('Fixture has no central directory');
}

typedef ZipMutation = Uint8List Function();

void main() {
  late Directory root;
  late LibraryStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('library-store-test-');
    store = LibraryStore(Directory(p.join(root.path, 'app')));
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  test(
    'large model snapshots retain playlist order and animation setting',
    () async {
      final tracks = List.generate(
        2000,
        (i) => Track(
          id: '$i',
          title: 'Трек $i',
          artist: 'A',
          source: 'fixture:$i',
        ),
      );
      final playlist = Playlist(id: 'p', title: 'P', trackIds: ['17', '3']);
      await store.write({
        'tracks': tracks,
        'playlists': [playlist],
        'animationsEnabled': false,
      });
      final saved = (await store.read())!;
      expect(saved['tracks'].last, tracks.last.toJson());
      expect(saved['playlists'], [playlist.toJson()]);
      expect(saved['animationsEnabled'], false);
    },
  );

  Future<File> source(String name, String contents) =>
      File(p.join(root.path, name)).writeAsString(contents);

  Future<File> archive(Uint8List bytes) =>
      File(p.join(root.path, 'input.zip')).writeAsBytes(bytes);

  Future<void> expectNoStaging() async {
    if (await store.directory.exists()) {
      expect(
        await store.directory.list().any(
          (entry) => p.basename(entry.path).startsWith('.staging-'),
        ),
        isFalse,
      );
    }
  }

  test(
    'missing JSON returns null; Unicode and nested values round-trip',
    () async {
      expect(await store.read(), isNull);
      expect(await store.storedBytes(), 0);
      final value = <String, dynamic>{
        'title': 'Музыка',
        'nested': [
          1,
          true,
          null,
          {'album': ''},
        ],
      };
      await store.write(value);
      expect(await store.read(), value);
      expect(await store.storedBytes(), utf8.encode(jsonEncode(value)).length);
      await expectNoStaging();
    },
  );

  test(
    'snapshot replacement and concurrent writes preserve the last write',
    () async {
      await store.write({'version': -1});
      // Exercises replacing an existing file on every supported native platform,
      // including Windows. No delete-first replacement is used by the service.
      await Future.wait(
        List.generate(30, (index) => store.write({'version': index})),
      );
      expect(await store.read(), {'version': 29});
      await expectLater(
        () => store.write({'invalid': Object()}),
        throwsA(isA<JsonUnsupportedObjectError>()),
      );
      expect(await store.read(), {'version': 29});
      await store.write({'recovered': true});
      expect(await store.read(), {'recovered': true});
      await expectNoStaging();
    },
  );

  test('corrupt or non-object metadata throws and can be replaced', () async {
    await store.directory.create();
    final metadata = File(p.join(store.directory.path, 'library.json'));
    for (final contents in ['[]', 'null', '{bad json']) {
      await metadata.writeAsString(contents);
      await expectLater(store.read(), throwsFormatException);
    }
    await store.write({'ok': true});
    expect(await store.read(), {'ok': true});
  });

  test(
    'files use content IDs, dedup across extensions, and preserve sources',
    () async {
      final a = await source('one.MP3', 'same audio');
      final b = await source('two.flac', 'same audio');
      final ignored = await source('notes.txt', 'not audio');
      final updates = <List<int>>[];
      final tracks = await store.importFiles([
        a.path,
        b.uri.toString(),
        ignored.path,
      ], onProgress: (done, total) => updates.add([done, total]));
      expect(tracks, hasLength(1));
      final track = tracks.single;
      expect(
        track.id,
        'local:${crypto.sha256.convert(utf8.encode('same audio'))}',
      );
      expect(track.title, 'one');
      expect(track.kind, 'local');
      expect(track.scope, 'device');
      expect(track.source, track.localPath);
      expect(await File(track.localPath!).readAsString(), 'same audio');
      expect(await a.readAsString(), 'same audio');
      expect(await b.readAsString(), 'same audio');
      expect(updates.first, [0, 3]);
      expect(updates.last, [3, 3]);
      final repeated = await store.importFiles([b.path]);
      expect(repeated.single.localPath, track.localPath);
      expect(await store.storedBytes(), utf8.encode('same audio').length);
      await expectNoStaging();
    },
  );

  test(
    'missing and empty audio fail without publishing earlier files',
    () async {
      final valid = await source('valid.mp3', 'audio');
      final empty = await source('empty.mp3', '');
      await expectLater(
        store.importFiles([valid.path, empty.path]),
        throwsFormatException,
      );
      await expectLater(
        store.importFiles([p.join(root.path, 'missing.mp3')]),
        throwsA(isA<FileSystemException>()),
      );
      expect(await store.storedBytes(), 0);
      await expectNoStaging();
    },
  );

  test('concurrent imports share a single committed media file', () async {
    final file = await source('song.mp3', 'same audio');
    final results = await Future.wait(
      List.generate(8, (_) => store.importFiles([file.path])),
    );
    expect(
      results.map((tracks) => tracks.single.localPath).toSet(),
      hasLength(1),
    );
    expect(await store.storedBytes(), utf8.encode('same audio').length);
    await expectNoStaging();
  });

  test(
    'download streams preserve track identity, scope, and all metadata',
    () async {
      const track = Track(
        id: 'server:account:1',
        title: 'Song',
        artist: 'Artist',
        source: 'https://example.test/song.opus?token=x',
        kind: 'server',
        scope: 'account',
        remoteId: '1',
        album: 'Album',
        durationMs: 123,
        liked: true,
        artwork: 'cover',
      );
      final downloaded = await store.saveDownload(
        track,
        Stream.fromIterable([
          [1, 2],
          [3, 4],
        ]),
        contentLength: 4,
      );
      expect(downloaded.toJson(), {
        ...track.toJson(),
        'localPath': downloaded.localPath,
      });
      expect(downloaded.localPath, endsWith('.opus'));
      expect(await File(downloaded.localPath!).readAsBytes(), [1, 2, 3, 4]);
      final again = await store.saveDownload(track, Stream.value([1, 2, 3, 4]));
      expect(again.localPath, downloaded.localPath);
      expect(await store.storedBytes(), 4);
      await expectNoStaging();
    },
  );

  test(
    'short, long, empty, oversized and failed downloads leave no media',
    () async {
      const track = Track(
        id: '1',
        title: 'Song',
        artist: '',
        source: 'audio.mp3',
      );
      await expectLater(
        store.saveDownload(track, Stream.value([1]), contentLength: 2),
        throwsFormatException,
      );
      await expectLater(
        store.saveDownload(track, Stream.value([1, 2, 3]), contentLength: 2),
        throwsFormatException,
      );
      await expectLater(
        store.saveDownload(track, const Stream<List<int>>.empty()),
        throwsFormatException,
      );
      for (final length in [-1, 3 * 1024 * 1024 * 1024]) {
        await expectLater(
          store.saveDownload(track, Stream.value([1]), contentLength: length),
          throwsFormatException,
        );
      }
      await expectLater(
        store.saveDownload(
          track,
          Stream<List<int>>.error(StateError('network')),
        ),
        throwsStateError,
      );
      expect(await store.storedBytes(), 0);
      await expectNoStaging();
    },
  );

  test(
    'ZIP imports nested audio, dedupes content and reports progress',
    () async {
      final contents = utf8.encode('audio payload');
      final entries = Archive()
        ..add(ArchiveFile.bytes('folder/song.mp3', contents))
        ..add(ArchiveFile.bytes('other/copy.flac', contents))
        ..add(ArchiveFile.string('notes.txt', 'ignore'))
        ..add(ArchiveFile.bytes('__MACOSX/._song.mp3', contents));
      final zip = await archive(ZipEncoder().encodeBytes(entries));
      final updates = <List<int>>[];
      final tracks = await store.importZip(
        zip.path,
        onProgress: (done, total) => updates.add([done, total]),
      );
      expect(tracks, hasLength(1));
      expect(tracks.single.title, 'song');
      expect(await File(tracks.single.localPath!).readAsBytes(), contents);
      expect(updates.first, [0, 2]);
      expect(updates.last, [2, 2]);
      expect(await store.storedBytes(), contents.length);
      final original = await source('original.ogg', 'audio payload');
      expect(
        (await store.importFiles([original.path])).single.localPath,
        tracks.single.localPath,
      );
      await expectNoStaging();
    },
  );

  test('empty ZIP imports no tracks', () async {
    final zip = await archive(ZipEncoder().encodeBytes(Archive()));
    expect(await store.importZip(zip.uri.toString()), isEmpty);
    expect(await store.storedBytes(), 0);
    await expectNoStaging();
  });

  final invalidArchives = <String, ZipMutation>{
    for (final name in [
      '../escape.mp3',
      '/absolute.mp3',
      r'C:\escape.mp3',
      r'dir\..\escape.mp3',
    ])
      'traversal $name': () => zipBytes(name: name),
    'symlink': () {
      final bytes = zipBytes();
      final view = ByteData.sublistView(bytes);
      final central = centralOffset(bytes);
      view.setUint16(central + 4, (3 << 8) | 20, Endian.little);
      view.setUint32(central + 38, 0xa1ff << 16, Endian.little);
      return bytes;
    },
    'compression ratio bomb': () =>
        zipBytes(bytes: Uint8List(2 * 1024 * 1024), compressed: true),
    'oversized entry': () {
      final bytes = zipBytes();
      ByteData.sublistView(bytes).setUint32(
        centralOffset(bytes) + 24,
        3 * 1024 * 1024 * 1024,
        Endian.little,
      );
      return bytes;
    },
    'too many entries': () {
      final entries = Archive();
      for (var i = 0; i < 10001; i++) {
        entries.add(ArchiveFile.string('$i.txt', ''));
      }
      return ZipEncoder().encodeBytes(entries, level: 0);
    },
    'CRC mismatch': () {
      final bytes = zipBytes();
      final view = ByteData.sublistView(bytes);
      final nameLength = view.getUint16(26, Endian.little);
      final extraLength = view.getUint16(28, Endian.little);
      bytes[30 + nameLength + extraLength] ^= 1;
      return bytes;
    },
    'unsupported central codec': () {
      final bytes = zipBytes();
      ByteData.sublistView(
        bytes,
      ).setUint16(centralOffset(bytes) + 10, 12, Endian.little);
      return bytes;
    },
    'unsupported local codec': () {
      final bytes = zipBytes();
      ByteData.sublistView(bytes).setUint16(8, 14, Endian.little);
      return bytes;
    },
    'encrypted central header': () {
      final bytes = zipBytes();
      final view = ByteData.sublistView(bytes);
      final offset = centralOffset(bytes) + 8;
      view.setUint16(
        offset,
        view.getUint16(offset, Endian.little) | 1,
        Endian.little,
      );
      return bytes;
    },
    'encrypted local header': () {
      final bytes = zipBytes();
      final view = ByteData.sublistView(bytes);
      view.setUint16(6, view.getUint16(6, Endian.little) | 1, Endian.little);
      return bytes;
    },
    'forged expanded size': () {
      final bytes = zipBytes(compressed: true);
      ByteData.sublistView(
        bytes,
      ).setUint32(centralOffset(bytes) + 24, 1, Endian.little);
      return bytes;
    },
    'split archive': () {
      final bytes = zipBytes();
      ByteData.sublistView(
        bytes,
      ).setUint16(bytes.length - 22 + 4, 1, Endian.little);
      return bytes;
    },
    'truncated archive': () {
      final bytes = zipBytes();
      return Uint8List.fromList(bytes.sublist(0, bytes.length - 15));
    },
    'invalid archive': () => Uint8List.fromList(utf8.encode('not a zip')),
    'empty audio entry': () => zipBytes(bytes: []),
  };

  for (final entry in invalidArchives.entries) {
    test('rejects ${entry.key} and cleans staging', () async {
      final existing = await source('existing.mp3', 'keep this audio');
      final tracks = await store.importFiles([existing.path]);
      final before = await store.storedBytes();
      final zip = await archive(entry.value());
      await expectLater(
        store.importZip(zip.path),
        throwsA(isA<FormatException>()),
      );
      expect(await store.storedBytes(), before);
      expect(
        await File(tracks.single.localPath!).readAsString(),
        'keep this audio',
      );
      await expectNoStaging();
    });
  }

  test('file and ZIP progress callback failures clean staging', () async {
    final file = await source('song.mp3', 'audio');
    final zip = await archive(zipBytes());
    void callback(int done, int total) => throw StateError('UI failed');
    await expectLater(
      store.importFiles([file.path], onProgress: callback),
      throwsStateError,
    );
    await expectLater(
      store.importZip(zip.path, onProgress: callback),
      throwsStateError,
    );
    expect(await store.storedBytes(), 0);
    await expectNoStaging();
  });

  test(
    'rejects media directory symlinks',
    () async {
      final file = await source('song.mp3', 'audio');
      final external = await Directory(p.join(root.path, 'external')).create();
      await store.directory.create();
      await Link(p.join(store.directory.path, 'media')).create(external.path);
      await expectLater(
        store.importFiles([file.path]),
        throwsA(isA<FileSystemException>()),
      );
      expect(await external.list().isEmpty, isTrue);
      await expectNoStaging();
    },
    skip: Platform.isWindows
        ? 'Windows symlink creation may require privileges'
        : false,
  );

  test(
    'streams a 128 MiB ZIP fixture generated and consumed on disk',
    () async {
      const size = 128 * 1024 * 1024;
      final original = File(p.join(root.path, 'large.wav'));
      final output = await original.open(mode: FileMode.write);
      // One reused 1 MiB chunk. The fixture itself never occupies 128 MiB RAM.
      final chunk = Uint8List.fromList(
        List.generate(1024 * 1024, (i) => i % 251),
      );
      try {
        for (var i = 0; i < 128; i++) {
          await output.writeFrom(chunk);
        }
      } finally {
        await output.close();
      }
      final zip = File(p.join(root.path, 'large.zip'));
      final input = InputFileStream(original.path);
      final zipOutput = OutputFileStream(zip.path);
      try {
        ZipEncoder(streamed: true).encodeStream(
          Archive()..add(ArchiveFile.stream('folder/large.wav', input)),
          zipOutput,
          level: 0,
        );
      } finally {
        await zipOutput.close();
        await input.close();
      }
      final tracks = await store.importZip(zip.path);
      expect(await File(tracks.single.localPath!).length(), size);
      expect(await store.storedBytes(), size);
      final digest = await crypto.sha256.bind(original.openRead()).first;
      expect(tracks.single.id, 'local:$digest');
      expect(await original.length(), size);
      await expectNoStaging();
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
