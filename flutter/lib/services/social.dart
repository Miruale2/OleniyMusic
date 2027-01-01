import 'dart:async';
import 'dart:convert';
import '../models.dart';
import 'api_client.dart';

const socialPath = '/api/catalog/social';
typedef SocialData = Map<String, dynamic>;

SocialData socialSnapshot(
  SocialData settings,
  String scope,
  Iterable<Track> history,
  Iterable<Playlist> lists,
  List<Track> Function(Playlist) tracks,
) {
  String clip(String value) => String.fromCharCodes(value.runes.take(200));
  Iterable<Track> owned(Iterable<Track> songs) =>
      songs.where((t) => t.scope == scope && t.title.trim().isNotEmpty);
  SocialData song(Track t) => {
    'title': clip(t.title),
    'artist': clip(t.artist),
  };
  // Keep the combined snapshot within the API request limit.
  var remaining = 900;
  List<SocialData> songs(Playlist list) {
    if (remaining == 0) return [];
    final items = owned(
      tracks(list),
    ).take(remaining.clamp(0, 200)).map(song).toList();
    remaining -= items.length;
    return items;
  }

  bool visible(String key) => const ['friends', 'all'].contains(settings[key]);
  return {
    'revision': settings['revision'],
    'nick': settings['nick'],
    'history_access': settings['history_access'],
    'playlists_access': settings['playlists_access'],
    if (visible('history_access'))
      'history': owned(history).take(200).map(song).toList(),
    if (visible('playlists_access'))
      'playlists': [
        for (final p
            in lists
                .where((p) => p.scope == scope && p.title.trim().isNotEmpty)
                .take(200))
          {'title': clip(p.title), 'songs': songs(p)},
      ],
  };
}

// Only the device which explicitly saved the policy publishes snapshots.
// A revision change on another device invalidates this permission.
class SocialSharing {
  SocialData? policy;
  Timer? _timer;
  bool _sending = false, _disposed = false;
  String? _last;
  void restore(Object? value) {
    if (value is Map && value['scope'] is String && value['revision'] is int) {
      policy = SocialData.from(value);
    }
  }

  void configure(String scope, SocialData body, int revision) {
    _timer?.cancel();
    _timer = null;
    policy =
        body['history_access'] == 'private' &&
            body['playlists_access'] == 'private'
        ? null
        : {
            'scope': scope,
            'revision': revision,
            'nick': body['nick'],
            'history_access': body['history_access'],
            'playlists_access': body['playlists_access'],
          };
    _last = jsonEncode({...body, 'revision': revision});
  }

  void schedule(ApiClient api, SocialData Function(SocialData) build) {
    final p = policy;
    if (_disposed ||
        p == null ||
        p['scope'] != api.session?.scope ||
        _timer != null) {
      return;
    }
    _timer = Timer(const Duration(seconds: 10), () async {
      _timer = null;
      if (_disposed ||
          p != policy ||
          p['scope'] != api.session?.scope ||
          api.session!.locked) {
        return;
      }
      if (_sending) {
        schedule(api, build);
        return;
      }
      _sending = true;
      try {
        final body = build(p);
        final encoded = jsonEncode(body);
        if (encoded == _last) return;
        await api.request(socialPath, method: 'PATCH', body: body);
        if (p == policy) _last = encoded;
      } on ApiException catch (e) {
        if (e.statusCode == 409 && p == policy) policy = null;
      } catch (_) {
        // Retry after the next local save.
      } finally {
        _sending = false;
      }
    });
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
  }
}
