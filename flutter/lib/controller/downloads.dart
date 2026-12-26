part of '../controller.dart';

/// File import, offline downloads and torrents.
mixin _Downloads on _ControllerCore, _Library {
  Future<void> importFiles({bool zip = false}) => run(() async {
    if (!signedIn) throw StateError('Войдите в аккаунт');
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: !zip,
      type: FileType.custom,
      allowedExtensions: zip
          ? ['zip']
          : ['mp3', 'm4a', 'aac', 'opus', 'ogg', 'flac', 'wav'],
    );
    if (result == null) return;
    void update(int done, int total) {
      progress = 'Импорт: $done из $total';
      notifyListeners();
    }

    final imported = zip
        ? await store.importZip(result.files.single.path!, onProgress: update)
        : await store.importFiles(
            result.paths.whereType<String>().toList(),
            onProgress: update,
          );
    for (final track in imported) {
      await commitOffline(track);
    }
    if (zip && imported.isNotEmpty) {
      _playlists.add(
        Playlist(
          id: 'zip:${DateTime.now().microsecondsSinceEpoch}',
          title: p.basenameWithoutExtension(result.files.single.name),
          trackIds: imported.map((t) => t.id).toSet().toList(),
          scope: session?.scope ?? 'device',
        ),
      );
    }
    storageBytes = await _storedBytes();
    await save();
  });

  Future<int> _storedBytes() async {
    var bytes = await store.storedBytes();
    final encrypted = Directory(p.join(store.directory.path, 'encrypted'));
    if (await encrypted.exists()) {
      await for (final file in encrypted.list(followLinks: false)) {
        if (file is File && file.path.endsWith('.opv')) {
          bytes += await file.length();
        }
      }
    }
    return bytes;
  }

  @visibleForTesting
  Future<void> commitOffline(Track track) async {
    if (requireAccount && session != null && track.scope == 'device') {
      track = track.copyWith(scope: session!.scope);
    }
    track = await localMetadata.read(track);
    final originalPath = track.localPath;
    final existing = _tracksById[track.id];
    final protected =
        existing != null &&
            encryptedAudio!.isEncrypted(existing) &&
            await File(existing.localPath!).exists()
        ? existing
        : await encryptedAudio!.seal(track);
    final fresh = _tracksById[track.id];
    _upsert(
      track.copyWith(
        localPath: protected.localPath,
        cached: track.cached,
        liked: fresh?.liked,
        artwork: track.artwork ?? fresh?.artwork,
        album: track.album.isNotEmpty ? track.album : fresh?.album,
      ),
    );
    await save();
    // Never delete picker sources; only LibraryStore's own published copy.
    if (originalPath != null &&
        originalPath != protected.localPath &&
        p.isWithin(p.join(store.directory.path, 'media'), originalPath)) {
      final original = File(originalPath);
      if (await original.exists()) await original.delete();
    }
  }

  Future<void> searchTorrents(String query) async {
    if (!online) {
      report(StateError('Офлайн: поиск торрентов недоступен'));
      return;
    }
    final revision = ++_torrentRevision;
    torrentSearching = true;
    notifyListeners();
    try {
      final results = await torrents.search(query);
      if (revision == _torrentRevision && !_closed) torrentResults = results;
    } catch (e) {
      if (revision == _torrentRevision && !_closed) report(e);
    } finally {
      if (revision == _torrentRevision) {
        torrentSearching = false;
        notifyListeners();
      }
    }
  }

  Future<void> downloadTorrent(TorrentResult torrent) => run(() async {
    if (!online) throw StateError('Офлайн: скачивание недоступно');
    final folder = Directory(p.join(store.directory.path, 'torrent-staging'));
    await folder.create(recursive: true);
    final staging = await folder.createTemp();
    try {
      final files = await torrents.download(
        torrent,
        staging,
        onProgress: (message) {
          progress = message;
          notifyListeners();
        },
      );
      final imported = await store.importFiles(files);
      for (final track in imported) {
        await commitOffline(track);
      }
      if (imported.isNotEmpty) {
        _playlists.removeWhere((p) => p.id == 'torrent:${torrent.infoHash}');
        _playlists.add(
          Playlist(
            id: 'torrent:${torrent.infoHash}',
            title: torrent.title,
            trackIds: imported.map((t) => t.id).toSet().toList(),
            scope: session?.scope ?? 'device',
          ),
        );
      }
      await save();
      storageBytes = await _storedBytes();
    } finally {
      if (await staging.exists()) await staging.delete(recursive: true);
    }
  });

  void cancelTorrent() {
    torrents.cancel();
  }

  final Set<String> _recentCacheTasks = {};
  Future<void> _cacheTrimPending = Future<void>.value();

  Future<void> setRecentCacheLimit(int value) async {
    if (![0, 10, 25, 50, 100].contains(value)) {
      throw ArgumentError.value(value, 'value');
    }
    recentCacheLimit = value;
    await save();
    await trimRecentCache();
    notifyListeners();
  }

  @override
  Future<void> trimRecentCache() {
    final operation = _cacheTrimPending.then((_) => _trimRecentCache());
    _cacheTrimPending = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> _trimRecentCache() async {
    final keep = <String>{};
    if (recentCacheLimit > 0) {
      for (final id in history.reversed) {
        final track = _tracksById[id];
        if (track == null || track.kind != 'server' || !track.cached) continue;
        keep.add(id);
        if (keep.length >= recentCacheLimit) break;
      }
    }
    var changed = false;
    for (final track in _tracks.where(
      (t) => t.cached && !keep.contains(t.id),
    )) {
      if (track.id == current?.id) continue;
      final path = track.localPath;
      final encryptedRoot = p.join(store.directory.path, 'encrypted');
      if (path != null &&
          encryptedAudio!.isEncrypted(track) &&
          p.isWithin(encryptedRoot, path)) {
        final file = File(path);
        if (await file.exists()) await file.delete();
      }
      _upsert(track.copyWith(removeLocalPath: true, cached: false));
      changed = true;
    }
    if (changed) {
      await save();
      storageBytes = await _storedBytes();
    }
  }

  @override
  Future<void> cacheRecentlyPlayed(Track track) async {
    final limit = recentCacheLimit;
    if (limit == 0 ||
        !online ||
        track.kind != 'server' ||
        track.scope != session?.scope ||
        track.localPath != null ||
        !_recentCacheTasks.add(track.id))
      return;
    final revision = _sessionRevision;
    final client = http.Client();
    try {
      final request = http.Request('GET', api.streamUri(track.remoteId))
        ..headers.addAll(api.mediaHeaders)
        ..followRedirects = false;
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        unawaited(response.stream.listen(null).cancel());
        return;
      }
      final cached = await store.saveDownload(
        track.copyWith(cached: true),
        response.stream.timeout(const Duration(seconds: 60)),
        contentLength: response.contentLength,
      );
      if (_closed ||
          revision != _sessionRevision ||
          !online ||
          recentCacheLimit == 0) {
        final path = cached.localPath;
        if (path != null && await File(path).exists())
          await File(path).delete();
        return;
      }
      await commitOffline(cached.copyWith(cached: true));
      storageBytes = await _storedBytes();
      await trimRecentCache();
    } catch (_) {
      // Cache is opportunistic. A playback that succeeded stays successful.
    } finally {
      client.close();
      _recentCacheTasks.remove(track.id);
    }
  }

  Future<void> download(Track track) => run(() async {
    if (!online) throw StateError('Офлайн: скачивание недоступно');
    if (track.kind == 'discovery') track = await resolveDiscovery(track);
    if (track.kind == 'demo' || track.localPath != null) return;
    if (track.status != 'ready') {
      throw StateError('Трек ещё обрабатывается на сервере');
    }
    final revision = _sessionRevision;
    final Uri uri;
    final Map<String, String> headers;
    if (track.kind == 'server') {
      if (track.scope != session?.scope) {
        throw StateError('Войдите в аккаунт этого трека');
      }
      uri = api.streamUri(track.remoteId);
      headers = api.mediaHeaders;
    } else {
      throw StateError('Этот трек нельзя скачать');
    }
    final client = http.Client();
    try {
      final request = http.Request('GET', uri)
        ..headers.addAll(headers)
        ..followRedirects = false;
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        throw StateError('Скачивание: HTTP ${response.statusCode}');
      }
      final saved = await store.saveDownload(
        track,
        response.stream.timeout(const Duration(seconds: 60)),
        contentLength: response.contentLength,
      );
      if (track.kind == 'server' && revision != _sessionRevision) return;
      await commitOffline(saved);
      storageBytes = await _storedBytes();
      await save();
    } finally {
      client.close();
    }
  });
}
