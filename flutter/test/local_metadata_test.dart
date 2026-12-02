import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/local_metadata.dart';
import 'package:path/path.dart' as p;

// Valid 1x1 PNG; fixtures are generated locally without platform codecs/tools.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aHTsAAAAASUVORK5CYII=',
);

void main() {
  late Directory root;
  late Directory privateDirectory;
  late LocalMetadata metadata;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('local-metadata-test-');
    privateDirectory = Directory(p.join(root.path, 'private'));
    metadata = LocalMetadata(privateDirectory);
  });

  tearDown(() async {
    await root.delete(recursive: true);
  });

  Future<File> fixture(String name, List<int> bytes) =>
      File(p.join(root.path, name)).writeAsBytes(bytes);

  Track trackFor(
    File file, {
    String id = 'local:fixture',
    String title = 'Artist from filename - Title from filename',
    String artist = '',
  }) => Track(
    id: id,
    title: title,
    artist: artist,
    source: 'https://example.test/remote.mp3',
    localPath: file.path,
    liked: true,
    scope: 'device',
  );

  test(
    'extracts ID3 tags and publishes embedded PNG before returning',
    () async {
      final original = _id3();
      final file = await fixture('Artist - Song.mp3', original);
      final track = trackFor(file, id: '../../untrusted/track:id');

      final result = await metadata.read(track);

      expect(result.title, 'Tagged title');
      expect(result.artist, 'Tagged artist');
      expect(result.album, 'Tagged album');
      expect(result.durationMs, greaterThan(0));
      expect(result.id, track.id);
      expect(result.source, track.source);
      expect(result.localPath, track.localPath);
      expect(result.scope, track.scope);
      expect(result.liked, isTrue);
      final expectedName = '${sha256.convert(utf8.encode(track.id))}.png';
      expect(p.basename(result.artwork!), expectedName);
      expect(
        p.dirname(result.artwork!),
        p.join(await privateDirectory.resolveSymbolicLinks(), 'artwork'),
      );
      expect(await File(result.artwork!).readAsBytes(), orderedEquals(_png));
      expect(await file.readAsBytes(), orderedEquals(original));
      expect(await Directory(p.dirname(result.artwork!)).list().length, 1);

      // Repeated reads atomically replace the deterministic cover, with no temp
      // files left behind and no changes to the original audio.
      final repeated = await metadata.read(track);
      expect(repeated.artwork, result.artwork);
      expect(await File(repeated.artwork!).readAsBytes(), orderedEquals(_png));
      expect(await Directory(p.dirname(result.artwork!)).list().length, 1);
      expect(await file.exists(), isTrue);
    },
  );

  test('reads ID3v2.4 sync-safe frame sizes too', () async {
    final file = await fixture('v4.mp3', _id3(version: 4));
    final result = await metadata.read(trackFor(file));
    expect(result.title, 'Tagged title');
    expect(result.artist, 'Tagged artist');
    expect(await File(result.artwork!).readAsBytes(), orderedEquals(_png));
  });

  test('reads FLAC duration and a bounded PICTURE metadata block', () async {
    final streamInfo = Uint8List(34);
    ByteData.sublistView(
      streamInfo,
    ).setUint64(10, (8000 << 44) | (15 << 36) | 8000);
    final mime = ascii.encode('image/png');
    final picture = [
      ..._bigEndian(3), // Front cover.
      ..._bigEndian(mime.length), ...mime,
      ..._bigEndian(0), // Empty description.
      ..._bigEndian(1), ..._bigEndian(1), // Dimensions.
      ..._bigEndian(8), ..._bigEndian(0), // Depth and indexed colours.
      ..._bigEndian(_png.length), ..._png,
    ];
    final file = await fixture('cover.flac', [
      ...ascii.encode('fLaC'),
      0,
      0,
      0,
      34,
      ...streamInfo,
      0x86,
      ...(_bigEndian(picture.length).sublist(1)),
      ...picture,
    ]);
    final result = await metadata.read(trackFor(file));
    expect(result.durationMs, 1000);
    expect(await File(result.artwork!).readAsBytes(), orderedEquals(_png));
    expect(await file.exists(), isTrue);
  });

  test(
    'untagged WAV retains fields and gets duration and filename fallback',
    () async {
      final bytes = _wav();
      final file = await fixture('hashed-audio.wav', bytes);
      final track = trackFor(file).copyWith(album: 'Existing album');

      final result = await metadata.read(track);

      expect(result.title, 'Title from filename');
      expect(result.artist, 'Artist from filename');
      expect(result.album, 'Existing album');
      expect(result.durationMs, 1000);
      expect(result.artwork, isNull);
      expect(await privateDirectory.exists(), isFalse);
      expect(await file.readAsBytes(), orderedEquals(bytes));
    },
  );

  test('filename fallback does not overwrite an existing artist', () async {
    final file = await fixture('Artist - Title.wav', _wav());
    final track = trackFor(file, artist: 'Known artist');
    final result = await metadata.read(track);
    expect(result.artist, 'Known artist');
    expect(result.title, track.title);
  });

  test('filename fallback does not overwrite a tagged artist', () async {
    final file = await fixture('Artist - Title.mp3', _id3(title: null));
    final track = trackFor(file);
    final result = await metadata.read(track);
    expect(result.artist, 'Tagged artist');
    expect(result.title, track.title);
  });

  test(
    'missing artist can fall back without replacing a tagged title',
    () async {
      final file = await fixture('song.mp3', _id3(artist: null));
      final result = await metadata.read(trackFor(file));
      expect(result.artist, 'Artist from filename');
      expect(result.title, 'Tagged title');
    },
  );

  test('reads actual local sources including file URIs', () async {
    final file = await fixture('local source.wav', _wav());
    for (final source in [file.path, file.uri.toString()]) {
      final track = Track(
        id: 'local:source',
        title: '',
        artist: '',
        source: source,
      );
      final result = await metadata.read(track);
      expect(result.durationMs, 1000);
      expect(result.source, source);
      expect(result.localPath, isNull);
    }
  });

  test('falls back to a real local source when localPath is missing', () async {
    final file = await fixture('source.wav', _wav());
    final track = Track(
      id: 'source',
      title: 'Source',
      artist: '',
      source: file.path,
      localPath: p.join(root.path, 'missing.wav'),
    );
    expect((await metadata.read(track)).durationMs, 1000);
  });

  test('remote URLs, nonexistent files, and directories are skipped', () async {
    for (final source in [
      'https://example.test/audio.mp3',
      'content://media/external/audio/1',
      p.join(root.path, 'missing.mp3'),
      root.path,
    ]) {
      final track = Track(
        id: 'skip',
        title: 'Keep',
        artist: '',
        source: source,
      );
      expect(await metadata.read(track), same(track));
    }
  });

  test(
    'skips encrypted .opv even if its bytes look like valid metadata',
    () async {
      final file = await fixture('protected.OPV', _id3());
      final track = trackFor(file);
      expect(await metadata.read(track), same(track));
      expect(await file.exists(), isTrue);
      expect(await privateDirectory.exists(), isFalse);
    },
  );

  test(
    'corrupt audio returns the original track without deleting it',
    () async {
      final bytes = utf8.encode('This is not audio');
      final file = await fixture('corrupt.mp3', bytes);
      final track = trackFor(file);
      expect(await metadata.read(track), same(track));
      expect(await file.readAsBytes(), orderedEquals(bytes));
      expect(await privateDirectory.exists(), isFalse);
    },
  );

  for (final invalid in <String, (String, List<int>)>{
    'SVG': ('image/svg+xml', utf8.encode('<svg></svg>')),
    'unknown MIME': ('application/octet-stream', _png),
    'false PNG signature': ('image/png', utf8.encode('not a PNG')),
    'MIME/signature mismatch': ('image/jpeg', _png),
    'empty image': ('image/png', []),
  }.entries) {
    test(
      'rejects ${invalid.key} without discarding tags or prior art',
      () async {
        final file = await fixture(
          'invalid-art.mp3',
          _id3(mime: invalid.value.$1, picture: invalid.value.$2),
        );
        final track = trackFor(
          file,
        ).copyWith(artwork: 'https://example.test/cover');
        final result = await metadata.read(track);
        expect(result.title, 'Tagged title');
        expect(result.artwork, track.artwork);
        expect(await privateDirectory.exists(), isFalse);
        expect(await file.exists(), isTrue);
      },
    );
  }

  test('does not publish artwork larger than 8 MiB', () async {
    final picture = Uint8List(8 * 1024 * 1024 + 1)
      ..setRange(0, _png.length, _png);
    final file = await fixture('oversized-art.mp3', _id3(picture: picture));
    final result = await metadata.read(trackFor(file));
    expect(result.title, 'Tagged title');
    expect(result.artwork, isNull);
    expect(await privateDirectory.exists(), isFalse);
    expect(await file.exists(), isTrue);
  });

  test('rejects a forged enormous ID3 frame before parser allocation', () async {
    final bytes = _id3();
    // First ID3v2.3 frame size declares 2 GiB despite the small enclosing tag.
    ByteData.sublistView(bytes).setUint32(14, 0x80000000);
    final file = await fixture('forged.mp3', bytes);
    final track = trackFor(file);
    expect(await metadata.read(track), same(track));
    expect(await file.readAsBytes(), orderedEquals(bytes));
  });

  test(
    'rejects a forged enormous FLAC picture before parser allocation',
    () async {
      final bytes = Uint8List.fromList([
        ...ascii.encode('fLaC'),
        0x86, 0, 0, 8, // Last metadata block, PICTURE, eight bytes.
        0, 0, 0, 3, // Front cover.
        0x80, 0, 0, 0, // Impossible 2 GiB MIME length.
      ]);
      final file = await fixture('forged.flac', bytes);
      final track = trackFor(file);
      expect(await metadata.read(track), same(track));
      expect(await file.exists(), isTrue);
    },
  );

  test('artwork cache failures keep successfully read metadata', () async {
    await File(privateDirectory.path).writeAsString('keep');
    final file = await fixture('tagged.mp3', _id3());
    final result = await metadata.read(trackFor(file));
    expect(result.title, 'Tagged title');
    expect(result.artist, 'Tagged artist');
    expect(result.artwork, isNull);
    expect(await File(privateDirectory.path).readAsString(), 'keep');
    expect(await file.exists(), isTrue);
  });

  test('rejects artwork directory and destination symlinks', () async {
    final file = await fixture('tagged.mp3', _id3());
    final track = trackFor(file);
    final outside = await Directory(p.join(root.path, 'outside')).create();
    await privateDirectory.create();
    final artworkLink = Link(p.join(privateDirectory.path, 'artwork'));
    await artworkLink.create(outside.path);
    expect((await metadata.read(track)).artwork, isNull);
    expect(await outside.list().isEmpty, isTrue);

    await artworkLink.delete();
    final art = await Directory(artworkLink.path).create();
    final victim = await fixture('outside.png', utf8.encode('keep'));
    final name = '${sha256.convert(utf8.encode(track.id))}.png';
    await Link(p.join(art.path, name)).create(victim.path);
    expect((await metadata.read(track)).artwork, isNull);
    expect(await victim.readAsString(), 'keep');
  }, skip: Platform.isWindows ? 'Symlinks require Windows privileges' : false);

  test('reads a sparse 3 GiB WAV without loading its audio payload', () async {
    const dataSize = 3 * 1024 * 1024 * 1024;
    final file = await fixture('large.wav', _wavHeader(dataSize));
    final handle = await file.open(mode: FileMode.append);
    try {
      await handle.truncate(44 + dataSize);
    } finally {
      await handle.close();
    }
    final result = await metadata.read(trackFor(file, title: 'Large WAV'));
    expect(result.durationMs, dataSize * 1000 ~/ 16000);
    expect(await file.length(), 44 + dataSize);
    expect(result.artwork, isNull);
  });
}

List<int> _syncSafe(int value) => [
  (value >> 21) & 127,
  (value >> 14) & 127,
  (value >> 7) & 127,
  value & 127,
];

List<int> _bigEndian(int value) =>
    (ByteData(4)..setUint32(0, value)).buffer.asUint8List();

Uint8List _id3({
  int version = 3,
  String? title = 'Tagged title',
  String? artist = 'Tagged artist',
  String mime = 'image/png',
  List<int>? picture,
}) {
  List<int> frame(String id, List<int> payload) => [
    ...ascii.encode(id),
    ...(version == 4 ? _syncSafe(payload.length) : _bigEndian(payload.length)),
    0, 0, // Frame flags.
    ...payload,
  ];
  List<int> text(String id, String value) =>
      frame(id, [0, ...latin1.encode(value)]);
  final tag = [
    if (title != null) ...text('TIT2', title),
    if (artist != null) ...text('TPE1', artist),
    ...text('TALB', 'Tagged album'),
    ...frame('APIC', [0, ...ascii.encode(mime), 0, 3, 0, ...picture ?? _png]),
    ...List.filled(10, 0), // Tag padding.
  ];
  // MPEG-1 Layer III, 128 kbit/s, 44.1 kHz: 417-byte frames. No external
  // encoder is needed to exercise metadata and frame-derived duration.
  final audioFrame = Uint8List(417)..setRange(0, 4, [0xff, 0xfb, 0x90, 0]);
  return Uint8List.fromList([
    ...ascii.encode('ID3'),
    version,
    0,
    0,
    ..._syncSafe(tag.length),
    ...tag,
    for (var i = 0; i < 10; i++) ...audioFrame,
  ]);
}

Uint8List _wavHeader(int dataSize) {
  final bytes = Uint8List(44);
  final view = ByteData.sublistView(bytes);
  bytes.setRange(0, 4, ascii.encode('RIFF'));
  view.setUint32(4, 36 + dataSize, Endian.little);
  bytes.setRange(8, 12, ascii.encode('WAVE'));
  bytes.setRange(12, 16, ascii.encode('fmt '));
  view.setUint32(16, 16, Endian.little);
  view.setUint16(20, 1, Endian.little); // PCM.
  view.setUint16(22, 1, Endian.little); // Mono.
  view.setUint32(24, 8000, Endian.little);
  view.setUint32(28, 16000, Endian.little);
  view.setUint16(32, 2, Endian.little);
  view.setUint16(34, 16, Endian.little);
  bytes.setRange(36, 40, ascii.encode('data'));
  view.setUint32(40, dataSize, Endian.little);
  return bytes;
}

Uint8List _wav() =>
    Uint8List.fromList([..._wavHeader(16000), ...Uint8List(16000)]);
