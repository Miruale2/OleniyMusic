import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_kit/media_kit.dart'
    show Player, PlayerState, PlayerStream;
import 'package:oleniy_music/controller.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/screens/music_shell.dart';
import 'package:oleniy_music/services/api_client.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:oleniy_music/widgets/account_boundary.dart';

class _MemoryStore extends LibraryStore {
  _MemoryStore(super.directory);
  @override
  Future<void> write(Map<String, dynamic> value) async {}
}

class Streams implements PlayerStream {
  @override
  Stream<String> get error => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class FakePlayer implements Player {
  @override
  PlayerState get state => const PlayerState();
  @override
  PlayerStream get stream => Streams();
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class FakePlayback implements Playback {
  final opened = <String>[];
  @override
  Player get player => FakePlayer();
  @override
  Future<void> open(
    Track t,
    String source, {
    Map<String, String> headers = const {},
  }) async {
    opened.add(source);
  }

  @override
  Future<void> releaseSession() async {}
  @override
  Future<void> close() async {}
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

const account = Session(
  base: 'https://music.example',
  email: 'user@example.com',
  displayName: 'User',
  userId: 'one',
  token: 'access',
  refreshToken: 'refresh-secret-long',
  expiresAt: 9999999999999,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  final controllers = <MusicController>[];
  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('oleniy-offline-');
  });
  tearDown(() async {
    for (final c in controllers) {
      await c.close(persist: false);
    }
    controllers.clear();
    await root.delete(recursive: true);
  });
  Future<MusicController> load({
    bool remembered = true,
    bool revoked = false,
  }) async {
    if (remembered) {
      await const FlutterSecureStorage().write(
        key: 'oleniy.session',
        value: jsonEncode(account.toJson()),
      );
    }
    final local = File('${root.path}/download.mp3');
    await local.writeAsBytes([1, 2, 3]);
    final store = LibraryStore(Directory('${root.path}/library'));
    await store.write({
      'tracks': [
        Track(
          id: 'local',
          title: 'Скачанный',
          artist: 'Artist',
          source: '',
          localPath: local.path,
        ).toJson(),
        const Track(
          id: 'remote',
          title: 'Онлайн',
          artist: 'Artist',
          source: 'https://example.com/song',
          kind: 'hitmox',
        ).toJson(),
        Track(
          id: 'foreign',
          title: 'Чужой',
          artist: 'Artist',
          source: '',
          scope: 'another:account',
          localPath: local.path,
        ).toJson(),
      ],
    });
    final transport = MockClient((_) async {
      if (revoked) {
        return http.Response(
          '{"detail":"revoked"}',
          401,
          headers: {'content-type': 'application/json'},
        );
      }
      throw http.ClientException('offline');
    });
    addTearDown(transport.close);
    final c = MusicController(
      store,
      FakePlayback(),
      api: ApiClient(
        client: transport,
        timeout: const Duration(milliseconds: 50),
      ),
    );
    controllers.add(c);
    await c.load();
    await c.checkConnection();
    return c;
  }

  test(
    'library indexes follow account visibility and retain playlist order',
    () async {
      final c = await load();
      final list = Playlist(
        id: 'test',
        title: 'Test',
        trackIds: ['remote', 'foreign', 'local'],
      );
      expect(c.offline, same(c.offline));
      expect(c.libraryAlbums, same(c.libraryAlbums));
      expect(c.favorites, same(c.favorites));
      expect(c.playlistTracks(list).map((t) => t.id), ['local']);
      c.connection = AccountConnection.online;
      expect(c.playlistTracks(list).map((t) => t.id), ['remote', 'local']);
      c.connection = AccountConnection.offline;
      expect(c.playlistTracks(list).map((t) => t.id), ['local']);
    },
  );

  test('create, edit twice, synchronize and reload a local playlist', () async {
    final api = ApiClient(
      client: MockClient(
        (request) async => http.Response(
          jsonEncode(
            request.url.path.endsWith('/me')
                ? {'id': 'one', 'display_name': 'User', 'email': account.email}
                : {'items': [], 'total': 0},
          ),
          200,
          headers: {'content-type': 'application/json'},
        ),
      ),
    )..session = account;
    final store = LibraryStore(root);
    final c = MusicController(store, FakePlayback(), api: api);
    controllers.add(c);
    await c.createPlaylist('Mix');
    final p = c.playlists.single;
    for (final id in ['a', 'b']) {
      await c.addToPlaylist(
        p,
        Track(id: id, title: id, artist: 'Artist', source: ''),
      );
    }
    await c.sync();
    expect(c.online, isTrue);
    expect(c.playlists.single.trackIds, ['a', 'b']);
    final saved = await store.read();
    expect(Playlist.fromJson((saved!['playlists'] as List).single).trackIds, [
      'a',
      'b',
    ]);
  });

  testWidgets('locked user checks a grant then loses access on revocation', (
    tester,
  ) async {
    var until = 0;
    final api =
        ApiClient(
            client: MockClient(
              (request) async => http.Response(
                jsonEncode(
                  request.url.path.endsWith('/me')
                      ? {
                          'id': 'one',
                          'display_name': 'User',
                          'email': account.email,
                          'subscription_required': true,
                          'settings': {'subscription_until': until},
                        }
                      : {'items': [], 'total': 0},
                ),
                200,
                headers: {'content-type': 'application/json'},
              ),
            ),
          )
          ..session = Session.fromJson({
            ...account.toJson(),
            'subscriptionRequired': true,
          });
    final c = MusicController(_MemoryStore(root), FakePlayback(), api: api);
    controllers.add(c);
    await tester.pumpWidget(
      MaterialApp(
        home: AccountBoundary(
          controller: c,
          child: const Scaffold(body: Text('Каталог')),
        ),
      ),
    );
    expect(find.text('Каталог'), findsNothing);
    until = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    await tester.tap(find.text('Проверить подписку'));
    await tester.pumpAndSettle();
    expect(find.text('Каталог'), findsOneWidget);
    until = 0;
    await c.checkConnection();
    await tester.pumpAndSettle();
    expect(find.text('Нужна подписка'), findsOneWidget);
    expect(find.text('Каталог'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await c.close(persist: false);
  });

  test('slow startup sync leaves foreground controls available', () async {
    await const FlutterSecureStorage().write(
      key: 'oleniy.session',
      value: jsonEncode(account.toJson()),
    );
    final gate = Completer<http.Response>();
    final transport = MockClient((_) => gate.future);
    addTearDown(transport.close);
    final c = MusicController(
      LibraryStore(root),
      FakePlayback(),
      api: ApiClient(client: transport),
    );
    controllers.add(c);
    await c.load();
    expect(c.connection, AccountConnection.checking);
    expect(c.busy, isFalse);
    final check = c.checkConnection();
    gate.complete(http.Response('offline', 503));
    await check;
    expect(c.connection, AccountConnection.offline);
  });

  test(
    'upgrade removes bundled tracks from saved library and keeps user tracks',
    () async {
      final store = LibraryStore(root);
      final controller = MusicController(
        store,
        FakePlayback(),
        requireAccount: false,
      );
      controllers.add(controller);
      await store.write({
        'tracks': [
          const Track(
            id: 'demo-aurora',
            kind: 'demo',
            source: '',
            artist: 'Artist',
            title: 'Demo',
          ).toJson(),
          const Track(
            id: 'own',
            source: '',
            artist: 'Artist',
            title: 'Demo',
          ).toJson(),
        ],
        'playlists': [
          Playlist(id: 'demo', title: 'Demo').toJson(),
          Playlist(
            id: 'own-list',
            title: 'My list',
            trackIds: ['demo-aurora', 'own'],
          ).toJson(),
        ],
        'history': ['own', 'demo-aurora'],
        'listened': {'own': 3, 'demo-aurora': 10},
      });
      await controller.load();
      expect(controller.tracks.single.id, 'own');
      expect(controller.playlists.single.trackIds, ['own']);
      expect(controller.history, ['own']);
      expect(controller.listened, {'own': 3});
      expect((await store.read())!['tracks'], hasLength(1));
    },
  );

  test(
    'first launch requires an account even if old local files exist',
    () async {
      final c = await load(remembered: false);
      expect(c.signedIn, isFalse);
      expect(await c.play(c.tracks.first, c.tracks), isFalse);
      expect((c.playback as FakePlayback).opened, isEmpty);
    },
  );
  test(
    'restart without internet retains session and exposes only local own files',
    () async {
      final c = await load();
      expect(c.session!.userId, 'one');
      expect(c.connection, AccountConnection.offline);
      expect(c.tracks.map((t) => t.id), ['local']);
      expect(await c.play(c.tracks.single, c.tracks), isTrue);
      expect(
        (c.playback as FakePlayback).opened.single,
        '${root.path}/download.mp3',
      );
      final restarted = MusicController(
        c.store,
        FakePlayback(),
        api: ApiClient(
          client: MockClient(
            (_) async => throw http.ClientException('offline'),
          ),
          timeout: const Duration(milliseconds: 50),
        ),
      );
      controllers.add(restarted);
      await restarted.load();
      await restarted.checkConnection();
      expect(restarted.session!.refreshToken, account.refreshToken);
      expect(restarted.tracks.map((t) => t.id), ['local']);
      final library = await c.store.read();
      expect(jsonEncode(library), isNot(contains('refresh-secret-long')));
      expect(jsonEncode(library), isNot(contains('"token"')));
    },
  );
  test(
    'offline guard refuses remote tracks and missing downloaded files',
    () async {
      final c = await load();
      const remote = Track(
        id: 'remote',
        title: 'Online',
        artist: 'A',
        source: 'https://example.com/a',
      );
      expect(await c.play(remote, [remote]), isFalse);
      await File('${root.path}/download.mp3').delete();
      expect(await c.play(c.tracks.single, c.tracks), isFalse);
      expect((c.playback as FakePlayback).opened, isEmpty);
    },
  );
  test(
    'offline wave plays only downloaded tracks in the current account',
    () async {
      final c = await load();
      await c.startWave();
      expect(c.waveActive, isTrue);
      expect(c.current?.id, 'local');
      expect(c.queue.map((track) => track.id), ['local']);
      await c.refillWave();
      expect(c.queue.map((track) => track.id), ['local']);
    },
  );
  test('manual offline logout removes the remembered account', () async {
    final c = await load();
    await c.logout();
    expect(c.session, isNull);
    expect(c.signedIn, isFalse);
    expect(
      await const FlutterSecureStorage().read(key: 'oleniy.session'),
      isNull,
    );
    expect(c.current, isNull);
  });
  test(
    'another account on the same device cannot see prior private downloads',
    () async {
      final c = await load();
      expect(c.tracks.single.scope, account.scope);
      c.api.session = const Session(
        base: 'https://music.example',
        email: 'other@example.com',
        displayName: 'Other',
        userId: 'two',
        token: 'other',
      );
      c.connection = AccountConnection.offline;
      expect(c.tracks, isEmpty);
    },
  );
  test(
    'server revocation returns to login rather than silently granting offline rights',
    () async {
      final c = await load(revoked: true);
      expect(c.session, isNull);
      expect(c.signedIn, isFalse);
      expect(
        await const FlutterSecureStorage().read(key: 'oleniy.session'),
        isNull,
      );
    },
  );
  test('two failed checks keep the current track and session intact', () async {
    final c = await load();
    c.connection = AccountConnection.online;
    c.current = const Track(
      id: 'stream',
      artist: 'A',
      title: 'Playing',
      source: 'fixture',
    );
    c.waveActive = true;
    expect(await c.checkConnection(), isFalse);
    expect(c.connection, AccountConnection.online);
    expect(await c.checkConnection(), isFalse);
    expect(c.connection, AccountConnection.offline);
    expect(c.current?.id, 'stream');
    expect(c.waveActive, isTrue);
    expect(c.signedIn, isTrue);
  });

  testWidgets('connectivity preserves the current route, logout closes it', (
    tester,
  ) async {
    final c = (await tester.runAsync(() => load(remembered: false)))!;
    await tester.pumpWidget(
      MaterialApp(
        home: AccountBoundary(
          controller: c,
          child: GestureDetector(
            onTap: () {},
            child: const Text('SECRET ONLINE CATALOG'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Войти или зарегистрироваться'), findsOneWidget);
    expect(find.text('SECRET ONLINE CATALOG'), findsNothing);
    c.api.session = account;
    c.connection = AccountConnection.checking;
    c.notifyListeners();
    await tester.pump();
    expect(find.text('Скачанная музыка'), findsNothing);
    expect(find.text('SECRET ONLINE CATALOG').hitTestable(), findsOneWidget);
    final nav = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Плеер')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final state in [
      AccountConnection.online,
      AccountConnection.offline,
      AccountConnection.online,
    ]) {
      c.connection = state;
      c.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('Плеер'), findsOneWidget);
      expect(find.text('Скачанная музыка'), findsNothing);
    }
    c.api.session = null;
    c.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('Войти или зарегистрироваться'), findsOneWidget);
    expect(find.text('Плеер'), findsNothing);
    expect(find.text('SECRET ONLINE CATALOG'), findsNothing);
    expect(find.text('Онлайн'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
  testWidgets(
    'downloads filter survives a disconnect and excludes remote tracks',
    (tester) async {
      final c = (await tester.runAsync(() => load()))!;
      c.connection = AccountConnection.online;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: AccountBoundary(
                controller: c,
                child: MusicShell(controller: c),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Библиотека').last);
      await tester.pumpAndSettle();
      expect(find.text('Онлайн'), findsOneWidget);
      await tester.tap(find.text('Скачанные'));
      await tester.pumpAndSettle();
      expect(find.text('Онлайн'), findsNothing);
      expect(find.text('Скачанный'), findsOneWidget);
      expect(find.text('Чужой'), findsNothing);
      await tester.runAsync(() async {
        await c.checkConnection();
        await c.checkConnection();
      });
      await tester.pumpAndSettle();
      expect(c.connection, AccountConnection.offline);
      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, 'Скачанные'))
            .selected,
        isTrue,
      );
      expect(find.text('Скачанный'), findsOneWidget);
      await tester.tap(find.byTooltip('Поиск'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'скач');
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Скачанный'), findsOneWidget);
      expect(find.text('Онлайн'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'offline library virtualizes 1000 rows and scrolls without overflow',
    (tester) async {
      final c = (await tester.runAsync(() => load()))!;
      // Use the real offline screen with a synthetic visible account library.
      final tracks = [
        for (var i = 0; i < 1000; i++)
          Track(
            id: 'download-$i',
            title: 'Local $i',
            artist: 'Artist',
            source: '',
            localPath: '${root.path}/$i.mp3',
          ),
      ];
      final large = (await tester.runAsync(() async {
        final store = LibraryStore(Directory('${root.path}/large-library'));
        await store.write({'tracks': tracks.map((t) => t.toJson()).toList()});
        final large = MusicController(
          store,
          FakePlayback(),
          api: ApiClient(
            client: MockClient(
              (_) async => throw http.ClientException('offline'),
            ),
          ),
        );
        controllers.add(large);
        await large.load();
        await large.checkConnection();
        return large;
      }))!;
      final watch = Stopwatch()..start();
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: true),
              child: AccountBoundary(
                controller: large,
                child: MusicShell(controller: large),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Моя волна'), findsOneWidget);
      await tester.tap(find.text('Библиотека').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Скачанные'));
      await tester.pumpAndSettle();
      expect(find.text('Local 0'), findsOneWidget);
      expect(find.text('1000 треков'), findsOneWidget);
      expect(find.byType(ListTile).evaluate().length, lessThan(40));
      for (var i = 0; i < 20; i++) {
        await tester.drag(
          find.byType(CustomScrollView).first,
          const Offset(0, -350),
        );
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull);
      }
      watch.stop();
      // Host widget-test elapsed time is evidence of bounded work, NOT hardware FPS.
      // ignore: avoid_print
      print(
        'PERF offline1000: ${watch.elapsedMilliseconds}ms host widget-test, visible rows ${find.byType(ListTile).evaluate().length}',
      );
      expect(c.offlineOnly, isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
}
