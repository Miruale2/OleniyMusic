part of '../controller.dart';

/// Account session, connectivity, library sync and server imports.
mixin _Account on _ControllerCore, _Library {
  void setForeground(bool value) {
    _foreground = value;
    if (value && session != null) unawaited(refreshConnection());
  }

  Future<void> _syncInBackground() async {
    if (_closed || busy || _accountChanging || _backgroundSync) return;
    final revision = _sessionRevision;
    _backgroundSync = true;
    try {
      await sync();
      if (!_closed && revision == _sessionRevision) await refreshJobs();
    } catch (error) {
      if (!_closed && revision == _sessionRevision) report(error);
    } finally {
      _backgroundSync = false;
      notifyListeners();
    }
  }

  Future<void> refreshConnection() async {
    if (connection == AccountConnection.offline) {
      await _syncInBackground();
    } else {
      if (await checkConnection()) unawaited(syncHistory());
    }
  }

  int? _failedCheckRevision;

  void _connectionFailed() {
    if (!requireAccount ||
        session == null ||
        connection == AccountConnection.offline)
      return;
    // A single missed heartbeat must not interrupt an established session.
    if (connection == AccountConnection.online &&
        _failedCheckRevision != _sessionRevision) {
      _failedCheckRevision = _sessionRevision;
      return;
    }
    connection = AccountConnection.offline;
    _visibleTracks = null;
    _catalogRevision++;
    catalogBusy = false;
    catalogQuery = '';
    catalogTracks = [];
    catalogArtists = [];
    discovery = const DiscoverySearch();
    // Existing playback can finish from its buffer. The queue checks the
    // connection before opening each subsequent track.
    notifyListeners();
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
        _failedCheckRevision = null;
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
            _connectionFailed();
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

  Future<void> editProfile(Map<String, String> changes) async {
    final revision = _sessionRevision;
    final updated = await api.editProfile(changes);
    if (_closed || revision != _sessionRevision) return;
    await _vault.write(updated);
    notifyListeners();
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
      await _stopSession();
      current = null;
      queue.clear();
      api.session = newSession;
      _claimLegacyLocalLibrary();
      connection = AccountConnection.online;
      _visibleTracks = null;
      jobs = [];
      if (newSession.locked) return;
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
      await _stopSession();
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

  Future<void>? _pendingSync;
  int? _syncRevision;

  Future<void> sync() {
    final pending = _pendingSync;
    if (pending != null && _syncRevision == _sessionRevision) return pending;
    _syncRevision = _sessionRevision;
    late final Future<void> task;
    task = _syncLibrary().whenComplete(() {
      if (identical(_pendingSync, task)) _pendingSync = null;
    });
    return _pendingSync = task;
  }

  Future<void> _syncLibrary() async {
    if (session == null) return;
    final revision = _sessionRevision;
    if (!await checkConnection()) return;
    if (revision != _sessionRevision) return;
    if (session?.locked ?? true) return;
    unawaited(syncHistory());
    final remote = await api.tracks();
    final lists = await api.playlists();
    if (revision != _sessionRevision) return;
    final ids = remote.map((t) => t.id).toSet();
    _tracks.removeWhere(
      (t) =>
          t.scope == session!.scope &&
          t.kind == 'server' &&
          !ids.contains(t.id) &&
          t.localPath == null,
    );
    _reindexTracks();
    for (final track in remote) {
      final old = _tracksById[track.id];
      _upsert(
        track.copyWith(
          localPath: old?.localPath,
          cached: old?.cached ?? false,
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
    // Account scope also includes playlists created locally on this device.
    final remoteListIds = lists.map((list) => list.id).toSet();
    _playlists.removeWhere(
      (p) =>
          p.scope == session!.scope &&
          p.id.startsWith('server:') &&
          !remoteListIds.contains(p.id),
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
    if (session == null || !online || session!.locked) return;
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
