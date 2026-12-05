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
import 'package:oleniy_music/services/api_client.dart';
import 'package:oleniy_music/services/library_store.dart';
import 'package:oleniy_music/services/playback.dart';
import 'package:oleniy_music/widgets/account_boundary.dart';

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
  Future<void> stop() async {}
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
  testWidgets(
    'mandatory gate replaces main UI; offline screen has no catalog',
    (tester) async {
      final c = (await tester.runAsync(() => load(remembered: false)))!;
      await tester.pumpWidget(
        MaterialApp(
          home: AccountBoundary(
            controller: c,
            child: const Text('SECRET ONLINE CATALOG'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Войти или зарегистрироваться'), findsOneWidget);
      expect(find.text('SECRET ONLINE CATALOG'), findsNothing);
      c.api.session = account;
      c.connection = AccountConnection.offline;
      c.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('Скачанная музыка'), findsOneWidget);
      expect(find.text('SECRET ONLINE CATALOG'), findsNothing);
      expect(find.text('Онлайн'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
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
        MaterialApp(home: OfflineLibrary(controller: large)),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ListTile).evaluate().length, lessThan(40));
      for (var i = 0; i < 20; i++) {
        await tester.drag(find.byType(ListView), const Offset(0, -350));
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
