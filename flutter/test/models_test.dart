import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:oleniy_music/models.dart';

void main() {
  group('Track', () {
    const track = Track(
      id: 'server:https://music.example:user-1:track-1',
      title: 'Северное сияние',
      artist: 'Лесная станция',
      album: 'Ночь',
      artistId: '123',
      albumId: 'itunes:456',
      source: 'https://music.example/api/stream/track-1',
      kind: 'server',
      scope: 'https://music.example:user-1',
      remoteId: 'track-1',
      localPath: '/music/track.opus',
      artwork: 'https://images.example/cover.jpg',
      durationMs: 123456,
      liked: true,
      status: 'downloaded',
    );

    test('persists every field through JSON encoding and decoding', () {
      final restored = Track.fromJson(
        jsonDecode(jsonEncode(track.toJson())) as Map<String, dynamic>,
      );

      expect(restored.id, track.id);
      expect(restored.title, 'Северное сияние');
      expect(restored.artist, 'Лесная станция');
      expect(restored.album, 'Ночь');
      expect(restored.artistId, '123');
      expect(restored.albumId, 'itunes:456');
      expect(restored.source, track.source);
      expect(restored.kind, 'server');
      expect(restored.scope, track.scope);
      expect(restored.remoteId, 'track-1');
      expect(restored.localPath, '/music/track.opus');
      expect(restored.artwork, 'https://images.example/cover.jpg');
      expect(restored.durationMs, 123456);
      expect(restored.liked, isTrue);
      expect(restored.status, 'downloaded');
    });

    test('minimal saved track receives device defaults', () {
      final restored = Track.fromJson({
        'id': 'local-1',
        'title': 'Track',
        'artist': 'Artist',
        'source': 'file:///music/track.opus',
      });

      expect(restored.album, isEmpty);
      expect(restored.artistId, isEmpty);
      expect(restored.albumId, isEmpty);
      expect(restored.kind, 'local');
      expect(restored.scope, 'device');
      expect(restored.remoteId, isEmpty);
      expect(restored.localPath, isNull);
      expect(restored.artwork, isNull);
      expect(restored.durationMs, 0);
      expect(restored.liked, isFalse);
      expect(restored.status, 'ready');
    });

    test(
      'copyWith updates favorite and offline path without mutating original',
      () {
        final updated = track.copyWith(
          liked: false,
          localPath: '/new/track.opus',
        );

        expect(updated.liked, isFalse);
        expect(updated.localPath, '/new/track.opus');
        expect(track.liked, isTrue);
        expect(track.localPath, '/music/track.opus');
        expect(updated.toJson(), {
          ...track.toJson(),
          'liked': false,
          'localPath': '/new/track.opus',
        });
        expect(track.copyWith().toJson(), track.toJson());
      },
    );

    test(
      'favorite-only copy preserves downloaded file and remote identity',
      () {
        final updated = track.copyWith(liked: false);

        expect(updated.localPath, track.localPath);
        expect(updated.id, track.id);
        expect(updated.remoteId, track.remoteId);
        expect(updated.scope, track.scope);
        expect(updated.source, track.source);
      },
    );

    test('metadata copy preserves all playback and persistence fields', () {
      final updated = track.copyWith(
        title: 'New title',
        artist: 'New artist',
        album: 'New album',
        artwork: 'https://is1.mzstatic.com/new.jpg',
        artistId: '999',
        albumId: 'itunes:888',
        durationMs: 456000,
      );
      expect(updated.toJson(), {
        ...track.toJson(),
        'title': 'New title',
        'artist': 'New artist',
        'album': 'New album',
        'artwork': 'https://is1.mzstatic.com/new.jpg',
        'artistId': '999',
        'albumId': 'itunes:888',
        'durationMs': 456000,
      });
      expect(track.title, 'Северное сияние');
      expect(updated.status, 'downloaded');
      expect(
        track.copyWith(durationMs: 0, album: '', artistId: '').durationMs,
        0,
      );
      expect(track.copyWith(artistId: '').artistId, isEmpty);
    });
  });

  group('Playlist', () {
    test('owns its membership and exposes an unmodifiable list', () {
      final ids = ['one', 'two'];
      final playlist = Playlist(id: 'list', title: 'List', trackIds: ids);
      ids.add('three');

      expect(playlist.trackIds, ['one', 'two']);
      expect(() => playlist.trackIds.add('four'), throwsUnsupportedError);
      expect(() => playlist.trackIds[0] = 'changed', throwsUnsupportedError);
      expect(playlist.scope, 'device');
    });

    test(
      'copyWith preserves identity and independently owns new membership',
      () {
        final playlist = Playlist(
          id: 'server:scope:list',
          title: 'Список',
          scope: 'scope',
          trackIds: ['old'],
        );
        final ids = ['new'];
        final updated = playlist.copyWith(trackIds: ids);
        ids.clear();

        expect(updated.trackIds, ['new']);
        expect(playlist.trackIds, ['old']);
        expect(updated.id, playlist.id);
        expect(updated.title, playlist.title);
        expect(updated.scope, playlist.scope);
        expect(playlist.copyWith().trackIds, ['old']);
      },
    );

    test(
      'JSON preserves ordered scoped track IDs and isolates decoded list',
      () {
        final playlist = Playlist(
          id: 'server:scope:list',
          title: 'Избранное',
          scope: 'scope',
          trackIds: ['server:scope:b', 'server:scope:a'],
        );
        final json =
            jsonDecode(jsonEncode(playlist.toJson())) as Map<String, dynamic>;
        final restored = Playlist.fromJson(json);
        (json['trackIds'] as List<dynamic>).clear();

        expect(restored.id, playlist.id);
        expect(restored.title, playlist.title);
        expect(restored.scope, 'scope');
        expect(restored.trackIds, ['server:scope:b', 'server:scope:a']);
        expect(() => restored.trackIds.clear(), throwsUnsupportedError);
      },
    );

    test('minimal saved playlist defaults to empty device membership', () {
      final playlist = Playlist.fromJson({'id': 'list', 'title': 'List'});

      expect(playlist.trackIds, isEmpty);
      expect(playlist.scope, 'device');
    });
  });

  group('Session', () {
    const session = Session(
      base: 'https://music.example:8443',
      email: 'listener@example.com',
      displayName: 'Слушатель',
      userId: 'user-1',
      token: 'secret-token',
    );

    test('scope includes the whole server address and user ID', () {
      expect(session.scope, 'https://music.example:8443:user-1');
      final otherUser = Session.fromJson({
        ...session.toJson(),
        'userId': 'user-2',
      });
      final otherServer = Session.fromJson({
        ...session.toJson(),
        'base': 'https://other.example',
      });

      expect(otherUser.scope, isNot(session.scope));
      expect(otherServer.scope, isNot(session.scope));
    });

    test('JSON restores account details and authentication token', () {
      final restored = Session.fromJson(
        jsonDecode(jsonEncode(session.toJson())) as Map<String, dynamic>,
      );

      expect(restored.base, session.base);
      expect(restored.email, 'listener@example.com');
      expect(restored.displayName, 'Слушатель');
      expect(restored.userId, 'user-1');
      expect(restored.token, 'secret-token');
      expect(restored.scope, session.scope);
    });
  });
}
