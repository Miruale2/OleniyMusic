import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_kit/media_kit.dart'
    show Player, PlayerState, PlayerStream;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/encrypted_audio.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/local_metadata.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:oleniy_music/services/provider_resolver.dart';
import 'package:path/path.dart' as p;

const _youtubeTrack = Track(
  id: 'youtube:aaaaaaaaaaa',
  title: 'First',
  artist: 'Artist',
  source: 'https://music.youtube.com/watch?v=aaaaaaaaaaa',
  sourceProvider: 'youtube',
  kind: 'discovery',
  remoteId: 'aaaaaaaaaaa',
);

const _secondTrack = Track(
  id: 'youtube:bbbbbbbbbbb',
  title: 'Second',
  artist: 'Artist',
  source: 'https://music.youtube.com/watch?v=bbbbbbbbbbb',
  sourceProvider: 'youtube',
  kind: 'discovery',
  remoteId: 'bbbbbbbbbbb',
);

class _Streams implements PlayerStream {
  @override
  Stream<Duration> get position => const Stream.empty();
  @override
  Stream<Duration> get duration => const Stream.empty();
  @override
  Stream<Duration> get buffer => const Stream.empty();
  @override
  Stream<bool> get buffering => const Stream.empty();
  @override
  Stream<bool> get playing => const Stream.empty();
  @override
  Stream<double> get volume => const Stream.empty();
  @override
  Stream<String> get error => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Player implements Player {
  @override
  final PlayerStream stream = _Streams();
  @override
  PlayerState get state => const PlayerState();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Playback implements Playback {
  @override
  final Player player = _Player();
  Track? openedTrack;
  String? openedSource;
  Map<String, String>? openedHeaders;

  @override
  Future<void> open(
    Track track,
    String source, {
    Map<String, String> headers = const {},
  }) async {
    openedTrack = track;
    openedSource = source;
    openedHeaders = Map.of(headers);
  }

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeResolver extends ProviderResolver {
  _FakeResolver({Map<String, List<int>>? audio, this.lookupResult})
    : _audio = audio ?? const {},
      super(client: MockClient((_) async => http.Response('{}', 200)));

  final Map<String, List<int>> _audio;
  final Future<Track> Function(String input)? lookupResult;
  final Map<String, int> resolves = {};
  final List<String> lookups = [];

  @override
  Future<Track> lookup(String input) {
    lookups.add(input);
    final result = lookupResult;
    if (result == null) {
      throw const ProviderException(
        'Поддерживаются ссылки YouTube Music, Яндекс Музыки и SoundCloud',
      );
    }
    return result(input);
  }

  @override
  Future<ProviderStream> resolve(Track track) async {
    resolves.update(track.id, (value) => value + 1, ifAbsent: () => 1);
    final bytes = _audio[track.id];
    if (bytes == null) throw const ProviderException('Нет источника');
    return ProviderStream(
      track: track.copyWith(
        album: 'Album',
        artwork: 'https://example.com/art.jpg',
        durationMs: 120000,
      ),
      url: Uri.parse('https://media.example/${track.remoteId}.m4a'),
      headers: const {},
      extension: '.m4a',
      contentLength: bytes.length,
      open: () => Stream.value(bytes),
    );
  }
}

void main() {
  late Directory root;
  late LibraryStore store;
  final key = List.generate(32, (i) => i);

  setUp(() async {
    root = await Directory.systemTemp.createTemp('provider-playback-test-');
    store = LibraryStore(Directory(p.join(root.path, 'library')));
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  MusicController controller(_Playback playback, ProviderResolver resolver) {
    final c = MusicController(
      store,
      playback,
      requireAccount: false,
      providerResolver: resolver,
    );
    c.localMetadata = LocalMetadata(store.directory);
    c.encryptedAudio = EncryptedAudio(store.directory, key);
    return c;
  }

  Future<void> disposeController(
    MusicController c,
    _Playback playback,
    ProviderResolver resolver,
  ) async {
    await c.close(persist: false);
    resolver.dispose();
  }

  test(
    'tapping a YouTube track downloads it into encrypted recent cache',
    () async {
      final playback = _Playback();
      final resolver = _FakeResolver(
        audio: {
          _youtubeTrack.id: [1, 2, 3, 4],
          _secondTrack.id: [5, 6, 7, 8],
        },
      );
      final c = controller(playback, resolver)..recentCacheLimit = 1;
      addTearDown(() => disposeController(c, playback, resolver));

      expect(await c.selectTrack(_youtubeTrack, [_youtubeTrack]), isTrue);

      final stored = c.tracks.singleWhere((t) => t.id == _youtubeTrack.id);
      expect(resolver.resolves[_youtubeTrack.id], 1);
      expect(stored.kind, 'discovery');
      expect(stored.cached, isTrue);
      expect(stored.album, 'Album');
      expect(stored.localPath, isNotNull);
      expect(p.extension(stored.localPath!), '.opv');
      expect(await File(stored.localPath!).exists(), isTrue);
      expect(c.offline.map((t) => t.id), contains(_youtubeTrack.id));
      expect(playback.openedSource, startsWith('http://127.0.0.1:'));
      expect(c.current?.id, _youtubeTrack.id);
      expect(c.current?.cached, isTrue);

      // A second tap resolves from the cached copy without a new download.
      expect(await c.resolveDiscovery(_youtubeTrack), isA<Track>());
      expect(resolver.resolves[_youtubeTrack.id], 1);

      // Playing the next track keeps only one recent cache entry.
      expect(
        await c.selectTrack(_secondTrack, [_youtubeTrack, _secondTrack]),
        isTrue,
      );
      await c.trimRecentCache();

      final first = c.tracks.singleWhere((t) => t.id == _youtubeTrack.id);
      expect(first.localPath, isNull);
      expect(first.cached, isFalse);
      expect(await File(stored.localPath!).exists(), isFalse);
      final second = c.tracks.singleWhere((t) => t.id == _secondTrack.id);
      expect(second.localPath, isNotNull);
      expect(second.cached, isTrue);
      expect(await File(second.localPath!).exists(), isTrue);
    },
  );

  test('download button stores a provider track permanently', () async {
    final playback = _Playback();
    final resolver = _FakeResolver(
      audio: {
        _youtubeTrack.id: [1, 2, 3],
      },
    );
    final c = controller(playback, resolver);
    addTearDown(() => disposeController(c, playback, resolver));

    await c.download(_youtubeTrack);

    final stored = c.tracks.singleWhere((t) => t.id == _youtubeTrack.id);
    expect(resolver.resolves[_youtubeTrack.id], 1);
    expect(stored.cached, isFalse);
    expect(stored.localPath, isNotNull);
    expect(await File(stored.localPath!).exists(), isTrue);
    expect(c.offline.map((t) => t.id), contains(_youtubeTrack.id));

    // Permanent tracks survive recent-cache trimming.
    await c.trimRecentCache();
    expect(
      c.tracks.singleWhere((t) => t.id == _youtubeTrack.id).localPath,
      isNotNull,
    );
  });

  test(
    'saving a cached provider track makes it permanent without reload',
    () async {
      final playback = _Playback();
      final resolver = _FakeResolver(
        audio: {
          _youtubeTrack.id: [1, 2, 3],
        },
      );
      final c = controller(playback, resolver);
      addTearDown(() => disposeController(c, playback, resolver));

      expect(await c.selectTrack(_youtubeTrack, [_youtubeTrack]), isTrue);
      expect(c.current?.cached, isTrue);
      await c.download(c.current!);

      final stored = c.tracks.singleWhere((t) => t.id == _youtubeTrack.id);
      expect(resolver.resolves[_youtubeTrack.id], 1);
      expect(stored.cached, isFalse);
      expect(await File(stored.localPath!).exists(), isTrue);
    },
  );

  test(
    'disabled recent cache keeps only the current provider track temporarily',
    () async {
      final playback = _Playback();
      final resolver = _FakeResolver(
        audio: {
          _youtubeTrack.id: [1, 2, 3],
          _secondTrack.id: [4, 5, 6],
        },
      );
      final c = controller(playback, resolver)..recentCacheLimit = 0;
      addTearDown(() => disposeController(c, playback, resolver));

      expect(await c.selectTrack(_youtubeTrack, [_youtubeTrack]), isTrue);

      expect(resolver.resolves[_youtubeTrack.id], 1);
      expect(playback.openedSource, startsWith('http://127.0.0.1:'));
      expect(c.current?.title, 'First');
      final first = c.tracks.singleWhere((t) => t.id == _youtubeTrack.id);
      expect(first.cached, isTrue);
      expect(first.localPath, isNotNull);
      expect(await File(first.localPath!).exists(), isTrue);

      expect(
        await c.selectTrack(_secondTrack, [_youtubeTrack, _secondTrack]),
        isTrue,
      );
      await c.trimRecentCache();

      expect(
        c.tracks.singleWhere((t) => t.id == _youtubeTrack.id).localPath,
        isNull,
      );
      expect(await File(first.localPath!).exists(), isFalse);
      expect(
        c.tracks.singleWhere((t) => t.id == _secondTrack.id).localPath,
        isNotNull,
      );
    },
  );

  test(
    'failed provider resolution reports an error without external launch',
    () async {
      final playback = _Playback();
      final resolver = _FakeResolver();
      final c = controller(playback, resolver);
      addTearDown(() => disposeController(c, playback, resolver));

      expect(await c.selectTrack(_youtubeTrack, [_youtubeTrack]), isFalse);

      expect(c.playbackError, contains('Нет источника'));
      expect(c.error, contains('Нет источника'));
      expect(playback.openedSource, isNull);
      expect(c.offline, isEmpty);
    },
  );

  test(
    'pasted provider link appears in search results and errors are shown',
    () async {
      final playback = _Playback();
      final resolver = _FakeResolver(
        lookupResult: (input) async {
          if (!input.contains('music.youtube.com')) {
            throw const ProviderException(
              'Поддерживаются ссылки YouTube Music, Яндекс Музыки и SoundCloud',
            );
          }
          return _youtubeTrack;
        },
      );
      final c = controller(playback, resolver);
      addTearDown(() => disposeController(c, playback, resolver));

      await c.searchCatalog('https://music.youtube.com/watch?v=aaaaaaaaaaa');

      expect(c.catalogBusy, isFalse);
      expect(c.linkTrack?.id, _youtubeTrack.id);
      expect(c.linkError, isNull);
      expect(resolver.lookups, [
        'https://music.youtube.com/watch?v=aaaaaaaaaaa',
      ]);
      expect(c.catalogTracks, isEmpty);
      expect(c.discovery.tracks, isEmpty);

      await c.searchCatalog('https://example.com/not-a-provider');

      expect(resolver.lookups.last, 'https://example.com/not-a-provider');
      expect(c.linkTrack, isNull);
      expect(c.linkError, contains('Поддерживаются ссылки'));

      await c.searchCatalog('');

      expect(c.linkTrack, isNull);
      expect(c.linkError, isNull);
      expect(resolver.lookups, hasLength(2));
    },
  );
}
