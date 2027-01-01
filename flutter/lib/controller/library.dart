part of '../controller.dart';

/// Library tracks, metadata, favorites, playlists and statistics.
mixin _Library on _ControllerCore {
  _VisibleIndex? _cachedIndex;
  bool _localOnly = false;
  _VisibleIndex get _index {
    final visible = tracks;
    final cached = _cachedIndex;
    if (cached != null && identical(cached.tracks, visible)) return cached;
    return _cachedIndex = _VisibleIndex(visible);
  }

  List<Track> get tracks {
    final scope = session?.scope;
    final localOnly = connection != AccountConnection.checking && offlineOnly;
    if (_visibleTracks == null ||
        scope != _visibleScope ||
        localOnly != _localOnly) {
      _localOnly = localOnly;
      _cachedIndex = null;
      _visibleScope = scope;
      _visibleTracks = List.unmodifiable(
        _tracks.where(
          (t) =>
              (t.scope == 'device' || t.scope == scope) &&
              (!localOnly || (t.localPath != null && t.kind != 'demo')),
        ),
      );
    }
    return _visibleTracks!;
  }

  void _claimLegacyLocalLibrary() {
    if (!requireAccount || session == null) return;
    final scope = session!.scope;
    for (var i = 0; i < _tracks.length; i++) {
      final t = _tracks[i];
      if (t.scope == 'device' && t.kind != 'demo' && t.localPath != null) {
        _tracks[i] = t.copyWith(scope: scope);
      }
    }
    for (var i = 0; i < _playlists.length; i++) {
      final list = _playlists[i];
      if (list.scope == 'device' && list.id != 'demo') {
        _playlists[i] = list.copyWith(scope: scope);
      }
    }
    _reindexTracks();
  }

  void _reindexTracks() {
    _tracksById.clear();
    _trackPositions.clear();
    for (var i = 0; i < _tracks.length; i++) {
      _tracksById[_tracks[i].id] = _tracks[i];
      _trackPositions[_tracks[i].id] = i;
    }
    _visibleTracks = null;
  }

  @override
  void _upsert(Track track) {
    final index = _trackPositions[track.id];
    if (index == null) {
      _trackPositions[track.id] = _tracks.length;
      _tracks.add(track);
    } else {
      _tracks[index] = track;
    }
    _tracksById[track.id] = track;
    _visibleTracks = null;
  }

  List<Playlist> get playlists => _playlists
      .where((t) => t.scope == 'device' || t.scope == session?.scope)
      .toList();
  List<Track> get favorites => _index.favorites;
  List<Track> get offline => _index.offline;
  List<Track> get recent => listeningHistory.take(50).toList();

  Iterable<Track> get listeningHistory {
    return history.reversed
        .map((id) => _tracksById[id])
        .whereType<Track>()
        .where((t) => t.scope == 'device' || t.scope == session?.scope)
        .where(
          (t) => connection != AccountConnection.offline || t.localPath != null,
        );
  }

  Track displayTrack(Track track) {
    final stored = _tracksById[track.id] ?? _metadataTracks[track.id];
    if (stored != null &&
        (stored.scope == 'device' || stored.scope == session?.scope)) {
      if (stored.artwork == null &&
          track.artwork != null &&
          stored.scope == track.scope) {
        return stored.copyWith(artwork: track.artwork);
      }
      return stored;
    }
    return track;
  }

  Future<Track?> enrichMetadata(Track track) async {
    if (_closed || !online) return null;
    final original = displayTrack(track);
    if (original.scope != 'device' && original.scope != session?.scope) {
      return null;
    }
    final enriched = await metadata.enrich(original);
    if (enriched == null ||
        _closed ||
        (original.scope != 'device' && original.scope != session?.scope)) {
      return null;
    }
    final fresh = displayTrack(track);
    final updated = fresh.copyWith(
      album: fresh.album.isEmpty ? enriched.album : fresh.album,
      artwork: enriched.artwork ?? fresh.artwork,
      albumId: enriched.albumId.isEmpty ? fresh.albumId : enriched.albumId,
      durationMs: fresh.durationMs == 0
          ? enriched.durationMs
          : fresh.durationMs,
    );
    if (fresh.album == updated.album &&
        fresh.artwork == updated.artwork &&
        fresh.albumId == updated.albumId &&
        fresh.durationMs == updated.durationMs) {
      return fresh;
    }
    if (_tracksById.containsKey(track.id)) {
      _upsert(updated);
      _metadataSaveTimer ??= Timer(const Duration(seconds: 15), () {
        _metadataSaveTimer = null;
        unawaited(save().catchError(report));
      });
    } else {
      _metadataTracks[track.id] = updated;
      if (_metadataTracks.length > 1000) {
        _metadataTracks.remove(_metadataTracks.keys.first);
      }
    }
    notifyListeners();
    return updated;
  }

  List<Album> get libraryAlbums => _index.albums;

  List<Track> localAlbumTracks(Album album) => tracks
      .where(
        (t) =>
            t.album.trim().toLowerCase() == album.title.trim().toLowerCase() &&
            t.artist.trim().toLowerCase() == album.artist.trim().toLowerCase(),
      )
      .toList();

  List<Track> playlistTracks(Playlist playlist) {
    final byId = _index.byId;
    return playlist.trackIds.map((id) => byId[id]).whereType<Track>().toList();
  }

  Future<void> favorite(Track track) async {
    if (!_liking.add(track.id)) return;
    try {
      var old = displayTrack(track);
      if (old.kind == 'discovery' && old.providerLink == null)
        old = await resolveDiscovery(old);
      if (old.kind == 'server' && connection == AccountConnection.checking) {
        if (!await checkConnection() || _closed || old.scope != session?.scope)
          return;
      }
      if (old.kind == 'server' && online) await api.favorite(old, !old.liked);
      if (old.providerLink != null && session != null)
        old = old.copyWith(scope: session!.scope);
      if (!old.liked) _quickSkips.remove(old.id);
      _upsert(old.copyWith(liked: !old.liked));
      await save();
      if (online) {
        unawaited(api.recordWaveEvent(old, old.liked ? 'unlike' : 'like'));
      }
      notifyListeners();
    } catch (e) {
      report(e);
    } finally {
      _liking.remove(track.id);
    }
  }

  Future<void> createPlaylist(String title) async {
    if (title.trim().isEmpty) return;
    _playlists.add(
      Playlist(
        id: 'local:${DateTime.now().microsecondsSinceEpoch}:${_localSequence++}',
        title: title.trim(),
        scope: session?.scope ?? 'device',
      ),
    );
    await save();
    notifyListeners();
  }

  bool canEditPlaylist(Playlist playlist) =>
      playlist.id != 'demo' &&
      !playlist.id.startsWith('server:') &&
      (playlist.scope == 'device' || playlist.scope == session?.scope);

  int _playlistIndex(Playlist playlist) => _playlists.indexWhere(
    (p) => p.id == playlist.id && p.scope == playlist.scope,
  );

  Future<void> addToPlaylist(Playlist playlist, Track track) async {
    if (!canEditPlaylist(playlist)) {
      throw StateError('Серверные плейлисты доступны только для чтения');
    }
    final index = _playlistIndex(playlist);
    if (index < 0) return;
    _upsert(track);
    final current = _playlists[index];
    _playlists[index] = current.copyWith(
      trackIds: {...current.trackIds, track.id}.toList(),
    );
    await save();
    notifyListeners();
  }

  Future<void> removeFromPlaylist(Playlist playlist, Track track) async {
    if (!canEditPlaylist(playlist)) return;
    final index = _playlistIndex(playlist);
    if (index < 0) return;
    final current = _playlists[index];
    _playlists[index] = current.copyWith(
      trackIds: current.trackIds.where((id) => id != track.id).toList(),
    );
    await save();
    notifyListeners();
  }

  Future<void> deletePlaylist(Playlist playlist) async {
    if (!canEditPlaylist(playlist)) return;
    final index = _playlistIndex(playlist);
    if (index < 0) return;
    _playlists.removeAt(index);
    await save();
    notifyListeners();
  }

  Future<void> clearStatistics() async {
    final visibleIds = tracks.map((t) => t.id).toSet();
    _listeningRevision++;
    listened.removeWhere((id, _) => visibleIds.contains(id));
    history.removeWhere(
      (id) =>
          visibleIds.contains(id) ||
          (session != null && _tracksById[id]?.scope == session?.scope),
    );
    if (session != null) {
      _privateHistory.clear(session!.scope);
      _scheduleHistory();
    }
    _quickSkips.removeWhere((id, _) => visibleIds.contains(id));
    await save();
    notifyListeners();
  }
}

// Each index belongs to one immutable account/visibility snapshot.
// Build only the projections the user opens.
class _VisibleIndex {
  _VisibleIndex(this.tracks);
  final List<Track> tracks;
  late final byId = {for (final t in tracks) t.id: t};
  late final favorites = List<Track>.unmodifiable(tracks.where((t) => t.liked));
  late final offline = List<Track>.unmodifiable(
    tracks.where((t) => t.localPath != null && t.kind != 'demo'),
  );
  late final albums = List<Album>.unmodifiable(_groupAlbums());

  List<Album> _groupAlbums() {
    final groups = <String, Album>{};
    for (final track in tracks) {
      if (track.album.trim().isEmpty) continue;
      final key =
          '${track.artist.trim().toLowerCase()}|${track.album.trim().toLowerCase()}';
      final existing = groups[key];
      if (existing == null ||
          (existing.artwork == null && track.artwork != null)) {
        groups[key] = Album(
          id: 'library:$key',
          title: track.album,
          artist: track.artist,
          artwork: track.artwork,
          artistId: track.artistId,
        );
      }
    }
    return groups.values.toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
  }
}
