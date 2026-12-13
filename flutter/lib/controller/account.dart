part of '../controller.dart';

/// Account session, connectivity, library sync and server imports.
mixin _Account on _ControllerCore, _Library {
  void setForeground(bool value) {
    _foreground = value;
    if (value && session != null) unawaited(checkConnection());
  }

  void _setOffline() {
    if (!requireAccount || session == null) return;
    final changed = connection != AccountConnection.offline;
    connection = AccountConnection.offline;
    _visibleTracks = null;
    if (changed) {
      stopWave();
      if (current != null && current!.localPath == null) {
        _playRevision++;
        current = null;
        queue.clear();
        unawaited(playback.stop().catchError((Object _) {}));
      }
      notifyListeners();
    }
  }

  @override
  Future<bool> checkConnection() {
    final pending = _connectionCheck;
    if (pending != null) return pending;
    if (session == null) return Future.value(false);
    final revision = _sessionRevision;
    late final Future<bool> operation;
    operation = (() async {
      try {
        final value = await api.refreshSession().timeout(
          const Duration(seconds: 8),
        );
        if (_closed ||
            revision != _sessionRevision ||
            session?.scope != value.scope) {
          return false;
        }
        await _vault.write(value);
        if (_closed || revision != _sessionRevision) return false;
        connection = AccountConnection.online;
        _visibleTracks = null;
        notifyListeners();
        return true;
      } catch (error) {
        if (!_closed && revision == _sessionRevision) {
          if (error is ApiException && error.statusCode == 401) {
            report(error);
            await _vault.write(null);
          } else {
            _setOffline();
          }
        }
        return false;
      } finally {
        if (identical(_connectionCheck, operation)) _connectionCheck = null;
      }
    })();
    _connectionCheck = operation;
    return operation;
  }

  Future<void> setRecommendationsConsent(bool enabled) => run(() async {
    await api.setRecommendationsConsent(enabled);
    final currentSession = session;
    if (currentSession != null) {
      await _vault.write(currentSession);
    }
  });

  Future<void> authenticate(
    String base,
    String email,
    String password,
    String? name,
  ) => run(() async {
    _accountChanging = true;
    try {
      final authClient = ApiClient(timeout: const Duration(seconds: 15));
      unawaited(
        _vault
            .flushRevocations(revoke: api.revokeSession)
            .catchError((Object _) {}),
      );
      late final Session newSession;
      try {
        newSession = await authClient.authenticate(
          base,
          email,
          password,
          name: name,
        );
        await _vault.write(newSession);
      } finally {
        authClient.close();
      }
      stopWave();
      _sessionRevision++;
      _playRevision++;
      await playback.stop();
      current = null;
      queue.clear();
      api.session = newSession;
      _claimLegacyLocalLibrary();
      connection = AccountConnection.online;
      _visibleTracks = null;
      jobs = [];
      await sync();
      await refreshJobs();
    } finally {
      _accountChanging = false;
    }
  });

  Future<void> logout() async {
    if (_accountChanging) return;
    _accountChanging = true;
    busy = true;
    try {
      stopWave();
      _sessionRevision++;
      _playRevision++;
      final previous = session;
      if (previous != null) await _vault.deferRevocation(previous);
      final remoteLogout = api
          .logout()
          .timeout(const Duration(seconds: 5))
          .catchError((Object _) {});
      connection = AccountConnection.signedOut;
      _visibleTracks = null;
      await _vault.write(null);
      notifyListeners();
      await playback.stop();
      current = null;
      queue.clear();
      try {
        await remoteLogout.timeout(const Duration(seconds: 5));
        unawaited(
          _vault
              .flushRevocations(revoke: api.revokeSession)
              .catchError((Object _) {}),
        );
      } catch (_) {
        /* Local sign out also works offline. */
      }
      api.session = null;
      jobs = [];
      await _vault.write(null);
      connection = AccountConnection.signedOut;
      _visibleTracks = null;
      await save();
    } finally {
      _accountChanging = false;
      busy = false;
      notifyListeners();
    }
  }

  Future<void> sync() async {
    if (session == null) return;
    final revision = _sessionRevision;
    if (!await checkConnection()) return;
    if (revision != _sessionRevision) return;
    final remote = await api.tracks();
    final lists = await api.playlists();
    if (revision != _sessionRevision) return;
    final ids = remote.map((t) => t.id).toSet();
    _tracks.removeWhere(
      (t) =>
          t.scope == session!.scope &&
          !ids.contains(t.id) &&
          t.localPath == null,
    );
    _reindexTracks();
    for (final track in remote) {
      final old = _tracksById[track.id];
      _upsert(
        track.copyWith(
          localPath: old?.localPath,
          artwork: old?.artwork,
          album: track.album.isNotEmpty ? track.album : old?.album,
          albumId: old?.albumId,
          artistId: old?.artistId,
        ),
      );
    }
    for (final list in lists) {
      final items = await api.playlistTracks(list.id);
      if (revision != _sessionRevision) return;
      for (final track in items) {
        final old = _tracksById[track.id];
        _upsert(
          track.copyWith(
            localPath: old?.localPath,
            artwork: old?.artwork,
            album: track.album.isNotEmpty ? track.album : old?.album,
            albumId: old?.albumId,
            artistId: old?.artistId,
          ),
        );
      }
      _playlists.removeWhere((p) => p.id == list.id && p.scope == list.scope);
      _playlists.add(list.copyWith(trackIds: items.map((t) => t.id).toList()));
    }
    _playlists.removeWhere(
      (p) => p.scope == session!.scope && !lists.any((l) => l.id == p.id),
    );
    await save();
    notifyListeners();
  }

  Future<void> startYandex() => run(() async {
    await api.request(
      '/api/upload/yandex',
      method: 'POST',
      body: {'include_playlists': true},
    );
    await refreshJobs();
  });

  Future<void> refreshJobs() async {
    if (session == null || !online) return;
    final revision = _sessionRevision;
    try {
      final updated = await api.importJobs();
      if (revision != _sessionRevision) return;
      final previouslyActive = jobs.any(
        (j) => ['waiting', 'queued', 'running'].contains(j['status']),
      );
      jobs = updated;
      if (previouslyActive &&
          !jobs.any(
            (j) => ['waiting', 'queued', 'running'].contains(j['status']),
          )) {
        await sync();
      }
      notifyListeners();
    } catch (e) {
      report(e);
    }
  }

  Future<void> cancelJob(String id) => run(() async {
    await api.request(
      '/api/upload/imports/${Uri.encodeComponent(id)}/cancel',
      method: 'POST',
    );
    await refreshJobs();
  });
}
