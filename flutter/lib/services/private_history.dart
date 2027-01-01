import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../models.dart';

/// The wire format excludes paths, credentials, streaming URLs and artwork.
/// Provider URLs are reconstructed locally from validated identifiers.
class PrivateHistory {
  final Map<String, dynamic> state = {};
  Map<String, dynamic> snapshot() => {
    for (final entry in state.entries)
      entry.key: {
        ...entry.value as Map<String, dynamic>,
        if (entry.value['pending'] != null)
          'pending': Map<String, dynamic>.from(entry.value['pending']),
      },
  };
  void restore(dynamic saved) {
    if (saved is Map<String, dynamic>) state.addAll(saved);
  }

  Map<String, dynamic> _account(String scope) =>
      state.putIfAbsent(scope, () => <String, dynamic>{});
  Map<String, dynamic> _pending(String scope) =>
      _account(scope).putIfAbsent('pending', () => <String, dynamic>{});
  void played(Track track) {
    final pending = _pending(track.scope);
    pending.remove(track.id);
    pending[track.id] = DateTime.now().millisecondsSinceEpoch;
    if (pending.length > 200) pending.remove(pending.keys.first);
  }

  void clear(String scope) {
    _pending(scope).clear();
    _account(scope)['cleared'] = DateTime.now().millisecondsSinceEpoch;
  }

  static String key(Track t) {
    if ((t.kind == 'server' || t.kind == 'shared') &&
        RegExp(r'^[a-zA-Z0-9_-]{1,64}$').hasMatch(t.remoteId)) {
      return '${t.kind}:${t.remoteId}';
    }
    if (t.kind == 'history') return t.remoteId;
    if (t.kind == 'discovery' &&
        RegExp(
          r'^(youtube:[a-zA-Z0-9_-]{11}|yandex:[0-9]{1,24})$',
        ).hasMatch(t.id)) {
      return t.id;
    }
    return 'local:${sha256.convert(utf8.encode(t.id))}';
  }

  Map<String, dynamic> request(String scope, List<Track> entries) {
    final data = _account(scope);
    final pending = _pending(scope);
    String clip(String text) => String.fromCharCodes(
      text.replaceAll('\u0000', '').trim().runes.take(200),
    );
    return {
      'revision': data['revision'] ?? -1,
      'cleared': data['cleared'] ?? 0,
      'items': [
        for (final (i, t) in entries.indexed)
          if (t.scope == scope &&
              t.kind != 'demo' &&
              (data['revision'] == null || pending.containsKey(t.id)) &&
              clip(t.title).isNotEmpty)
            {
              'key': key(t),
              'time': pending[t.id] ?? i + 1,
              'title': clip(t.title),
              'artist': clip(t.artist),
              'album': clip(t.album),
              'duration': t.durationMs.clamp(0, 2147483647),
            },
      ],
    };
  }

  List<Track> accept(
    String scope,
    List<Track> entries,
    Map<String, dynamic> result,
  ) {
    final known = {for (final t in entries) key(t): t};
    final restored = <Track>[];
    for (final raw in result['items'] as List) {
      final id = raw['key'] as String;
      final existing = known[id];
      if (existing != null) {
        restored.add(existing);
        continue;
      }
      final split = id.indexOf(':');
      if (split < 1) continue;
      final kind = id.substring(0, split), remote = id.substring(split + 1);
      final provider = kind == 'yandex' || kind == 'youtube';
      final local = kind == 'local';
      if (!RegExp(
        r'^(youtube:[a-zA-Z0-9_-]{11}|yandex:[0-9]{1,24}|(server|shared):[a-zA-Z0-9_-]{1,64}|local:[a-f0-9]{64})$',
      ).hasMatch(id)) {
        continue;
      }
      restored.add(
        Track(
          id: provider ? id : '${local ? "history" : kind}:$scope:$remote',
          scope: scope,
          kind: provider
              ? 'discovery'
              : local
              ? 'history'
              : kind,
          remoteId: local ? id : remote,
          source: switch (kind) {
            'youtube' => 'https://music.youtube.com/watch?v=$remote',
            'yandex' => 'https://music.yandex.ru/track/$remote',
            _ => '',
          },
          title: raw['title'],
          artist: raw['artist'] ?? '',
          album: raw['album'] ?? '',
          durationMs: raw['duration'] ?? 0,
        ),
      );
    }
    state[scope] = <String, dynamic>{
      'revision': result['revision'],
      'cleared': result['cleared'],
    };
    return restored;
  }
}
