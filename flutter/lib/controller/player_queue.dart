part of '../controller.dart';

// Keep Unicode normalization of large libraries off the frame thread.
List<Track> _matchingTracks((List<Track>, Track) input) {
  final (library, target) = input;
  return library
      .where(
        (t) =>
            (t.localPath != null ||
                (t.status == 'ready' &&
                    (t.kind == 'demo' || t.kind == 'server'))) &&
            (t.id == target.id || MusicMetadata.sameRecording(t, target)),
      )
      .toList();
}

/// Source resolution, the play queue and next-track preparation.
mixin _PlayerQueue on _ControllerCore, _Library {
  Future<Track?> _findLibraryMatch(Track track) async {
    final input = (tracks, track);
    final matches = input.$1.length > 32
        ? await compute(_matchingTracks, input)
        : _matchingTracks(input);
    for (final candidate in matches) {
      if (candidate.id == track.id &&
          candidate.kind == 'discovery' &&
          candidate.localPath == null) {
        continue;
      }
      final local = candidate.localPath;
      if (local != null && await File(local).exists()) {
        return candidate.copyWith(
          album: track.album.isNotEmpty ? track.album : candidate.album,
          artwork: track.artwork ?? candidate.artwork,
          albumId: track.albumId.isNotEmpty ? track.albumId : candidate.albumId,
        );
      }
      if (candidate.id == track.id) continue;
      if (candidate.status == 'ready' &&
          (candidate.kind == 'demo' ||
              (candidate.kind == 'server' &&
                  candidate.scope == session?.scope))) {
        return candidate.copyWith(
          album: track.album.isNotEmpty ? track.album : candidate.album,
          artwork: track.artwork ?? candidate.artwork,
          albumId: track.albumId.isNotEmpty ? track.albumId : candidate.albumId,
        );
      }
    }
    return null;
  }

  @override
  Future<Track> resolveDiscovery(Track track) async {
    if (!online) throw StateError('Офлайн: доступны только скачанные треки');
    final match = await _findLibraryMatch(track);
    if (match != null) return match;
    if (track.providerLink != null) {
      return _downloadProvider(track, cached: true);
    }
    throw StateError('«${track.title}» нет в вашей библиотеке');
  }

  Future<_ReadyAudio> _resolveAudio(Track track) async {
    var latest = displayTrack(track);
    if (latest.scope != 'device' && latest.scope != session?.scope) {
      throw StateError('Войдите в аккаунт владельца трека');
    }
    final localPath = latest.localPath;
    final hasLocal = localPath != null && await File(localPath).exists();
    if (!hasLocal && latest.kind == 'discovery') {
      final match = online ? await _findLibraryMatch(latest) : null;
      if (match != null) {
        latest = match;
      } else if (!online) {
        throw StateError('Офлайн: доступны только скачанные треки');
      } else if (latest.providerLink != null) {
        latest = await _downloadProvider(latest, cached: true);
      } else {
        throw StateError('«${latest.title}» нет в вашей библиотеке');
      }
    }
    if (latest.kind == 'history') {
      throw StateError('Этот файл доступен только на исходном устройстве');
    }
    if (latest.status != 'ready' && latest.localPath == null) {
      throw StateError('Трек ещё обрабатывается на сервере');
    }
    String source;
    Map<String, String> headers = {};
    if (latest.localPath != null && await File(latest.localPath!).exists()) {
      source = await encryptedAudio!.source(latest);
    } else if (offlineOnly) {
      throw StateError('Скачанный файл не найден на устройстве');
    } else if (latest.kind == 'demo') {
      final asset = latest.source.replaceFirst('asset:///', '');
      final file = File(p.join(store.directory.path, p.basename(asset)));
      if (!await file.exists()) {
        await file.parent.create(recursive: true);
        final data = await rootBundle.load(asset);
        await file.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          flush: true,
        );
      }
      source = file.path;
    } else if (latest.kind == 'hitmox') {
      throw StateError('Запись из архива не сохранена на устройстве');
    } else if (latest.kind == 'server' || latest.kind == 'shared') {
      if (session?.scope != latest.scope) {
        throw StateError('Войдите в аккаунт этого трека');
      }
      source = api.streamUri(latest.remoteId).toString();
      headers = api.mediaHeaders;
    } else {
      source = latest.source.startsWith('https://')
          ? (await catalog.resolve(latest)).toString()
          : latest.source;
    }
    return _ReadyAudio(latest, source, headers);
  }

  /// Tapping a provider result plays it in-app and caches its audio.
  Future<bool> selectTrack(Track track, List<Track> items) async {
    return play(track, items);
  }

  Future<bool> playSearchResult(Track track, List<Track> items) =>
      _play(track, items, fromSearch: true);

  @override
  Future<bool> play(Track track, List<Track> items, {bool keepWave = false}) =>
      _play(track, items, keepWave: keepWave);

  Future<bool> _play(
    Track track,
    List<Track> items, {
    bool keepWave = false,
    bool fromSearch = false,
  }) async {
    if (_closed || _accountChanging) return false;
    if (!signedIn) {
      report(StateError('Войдите в аккаунт'));
      return false;
    }
    if (connection == AccountConnection.checking && track.localPath == null) {
      final revision = _playRevision;
      final account = _sessionRevision;
      if (!await checkConnection() ||
          revision != _playRevision ||
          account != _sessionRevision ||
          _closed ||
          _accountChanging)
        return false;
    }
    if (offlineOnly && (track.localPath == null || track.kind == 'demo')) {
      report(StateError('Офлайн: этот трек не скачан'));
      return false;
    }
    if (!keepWave && (waveActive || waveLoading)) stopWave();
    playbackError = null;
    // Advancing within the live queue needs no copy or clear/addAll cycle.
    // External lists and offline filtering still need a private snapshot.
    final reuseQueue =
        (keepWave && waveActive) || (identical(items, queue) && !offlineOnly);
    final queueSnapshot = reuseQueue
        ? null
        : List<Track>.from(
            offlineOnly
                ? items.where(
                    (item) => item.localPath != null && item.kind != 'demo',
                  )
                : items,
          );
    final revision = ++_playRevision;
    _searchRevision = fromSearch ? revision : null;
    _openingRevision = revision;
    try {
      final selected = displayTrack(track);
      if (selected.scope != 'device' && selected.scope != session?.scope) {
        throw StateError('Войдите в аккаунт владельца трека');
      }
      current = selected;
      if (queueSnapshot != null) {
        queue
          ..clear()
          ..addAll(queueSnapshot);
      }
      notifyListeners();
      final pending = _nextPreparation;
      if (_preparationEnabled &&
          (fromSearch || _nextPreparationId != track.id)) {
        _preparationRevision++;
        _nextPreparation = null;
        _nextPreparationId = null;
        encryptedAudio?.clearPrefetch();
        unawaited(playback.clearPrepared());
      }
      final prepared =
          _nextPreparationId == track.id &&
              pending != null &&
              _preparationSession == _sessionRevision &&
              _preparationWave == _waveRevision
          ? await pending.timeout(
              const Duration(seconds: 8),
              onTimeout: () => null,
            )
          : null;
      final ready = prepared ?? await _resolveAudio(track);
      final latest = ready.track;
      final source = ready.source;
      final headers = ready.headers;
      if (offlineOnly && latest.localPath == null ||
          latest.scope != 'device' && latest.scope != session?.scope) {
        throw StateError('Трек недоступен в текущем аккаунте или офлайн');
      }
      if (revision != _playRevision || _closed || _accountChanging) {
        return false;
      }
      if (queueSnapshot != null) {
        queue
          ..clear()
          ..addAll(queueSnapshot);
      }
      final queueIndex = queue.indexWhere((t) => t.id == track.id);
      if (queueIndex >= 0) {
        queue[queueIndex] = latest;
      } else {
        queue.add(latest);
      }
      current = latest;
      // Selection was already published before resolution.
      if (!identical(selected, latest) || queueIndex < 0) notifyListeners();
      await playback.open(
        offlineOnly ? latest.copyWith(artwork: '') : latest,
        source,
        headers: headers,
      );
      unawaited(_updatePlaybackArtwork(latest, revision));
      if (revision != _playRevision || _closed || _accountChanging) {
        return false;
      }
      if (waveActive &&
          queue.length - queue.indexWhere((t) => t.id == latest.id) < 5) {
        unawaited(refillWave());
      }
      history
        ..remove(latest.id)
        ..add(latest.id);
      if (latest.scope == session?.scope) {
        _privateHistory.played(latest);
        _scheduleHistory();
      }
      if (history.length > 200) {
        final ids = history.where(
          (id) => id == latest.id || _tracksById[id]?.scope == latest.scope,
        );
        if (ids.length > 200) history.remove(ids.first);
      }
      if (!_tracksById.containsKey(latest.id)) _upsert(latest);
      _savePlaybackSoon();
      unawaited(trimRecentCache());
      unawaited(cacheRecentlyPlayed(latest));
      notifyListeners();
      return true;
    } catch (e) {
      if (revision == _playRevision) {
        _searchRevision = null;
        playbackError = e.toString();
        report(e);
      }
      return false;
    } finally {
      if (_openingRevision == revision) {
        _openingRevision = null;
        if (_preparationEnabled && !_closed) unawaited(_prepareFollowing());
      }
    }
  }

  Future<void> _adoptPrepared(Track track) async {
    if (_transitioningPrepared ||
        _closed ||
        _accountChanging ||
        current?.id == track.id)
      return;
    final index = queue.indexWhere(
      (item) => item.id == _nextPreparationId || item.id == track.id,
    );
    if (index < 0 ||
        _preparedForPlayRevision != _playRevision ||
        _preparationSession != _sessionRevision ||
        _preparationWave != _waveRevision ||
        !signedIn ||
        offlineOnly && track.localPath == null)
      return;
    _transitioningPrepared = true;
    try {
      // Discovery candidates can resolve to a different source ID. Reuse the
      // original queue key so play() consumes the already-resolved lookahead.
      await play(queue[index], queue, keepWave: waveActive);
    } finally {
      _transitioningPrepared = false;
    }
  }

  Future<void> _prepareFollowing() async {
    if (_searchRevision == _playRevision ||
        !_preparationEnabled ||
        _openingRevision != null ||
        playbackError != null ||
        _closed ||
        _accountChanging ||
        current == null ||
        !signedIn)
      return;
    if (_nextPreparationAfter != null &&
        DateTime.now().isBefore(_nextPreparationAfter!))
      return;
    if (shuffle || repeat == RepeatMode.one || queue.length < 2) {
      if (_nextPreparationId != null) {
        _nextPreparationId = null;
        _nextPreparation = null;
        _preparationRevision++;
        encryptedAudio?.clearPrefetch();
        await playback.clearPrepared();
      }
      return;
    }
    final index = queue.indexWhere((item) => item.id == current!.id);
    var next = index + 1;
    if (next >= queue.length) {
      if (repeat == RepeatMode.all && !waveActive) {
        next = 0;
      } else {
        return;
      }
    }
    final candidate = queue[next];
    if (candidate.kind == 'discovery' &&
        (_tracksById[candidate.id]?.localPath == null)) {
      return;
    }
    if (offlineOnly && candidate.localPath == null ||
        candidate.status != 'ready' && candidate.localPath == null ||
        waveActive && !_waveEligible(candidate))
      return;
    if (_nextPreparationId == candidate.id &&
        _nextPreparation != null &&
        _preparationSession == _sessionRevision &&
        _preparationWave == _waveRevision)
      return;
    final revision = ++_preparationRevision;
    final playRevision = _playRevision;
    final waveRevision = _waveRevision;
    _nextPreparationId = candidate.id;
    _preparationSession = _sessionRevision;
    _preparationWave = waveRevision;
    _preparedForPlayRevision = playRevision;
    final operation = () async {
      try {
        final ready = await _resolveAudio(candidate);
        if (_closed ||
            _accountChanging ||
            revision != _preparationRevision ||
            waveRevision != _waveRevision ||
            offlineOnly && ready.track.localPath == null)
          return null;
        // A manual tap may be waiting on this SAME resolver. Return the ready
        // source, but never append it speculatively to a changed playback.
        if (playRevision != _playRevision) return ready;
        if (ready.track.localPath != null)
          await encryptedAudio?.prefetch(ready.track);
        if (_closed ||
            revision != _preparationRevision ||
            playRevision != _playRevision)
          return null;
        if (Platform.isAndroid) {
          unawaited(_artworkCache?.resolve(ready.track));
        }
        await playback.prepareNext(
          ready.track,
          ready.source,
          headers: ready.headers,
        );
        return ready;
      } catch (_) {
        // A failed lookahead never interrupts the playing track; demand retries.
        return null;
      }
    }();
    _nextPreparation = operation;
    final result = await operation;
    if (result == null && revision == _preparationRevision) {
      _nextPreparationId = null;
      _nextPreparation = null;
      _nextPreparationAfter = DateTime.now().add(const Duration(seconds: 15));
    } else if (result != null) {
      _nextPreparationAfter = null;
    }
  }

  Future<void> _updatePlaybackArtwork(Track track, int revision) async {
    try {
      final item = displayTrack(track);
      final thumbnail = await artworkCache.resolve(item);
      if (_closed || _playRevision != revision || current?.id != track.id)
        return;
      if (thumbnail != null) {
        playback.updateMetadata(item, artworkPath: thumbnail);
      }
      final path = await artworkCache.resolve(item, highQuality: true);
      if (path == null || path == thumbnail) return;
      if (_closed || _playRevision != revision || current?.id != track.id) {
        return;
      }
      final metadataTrack = displayTrack(track);
      playback.updateMetadata(
        offlineOnly ? metadataTrack.copyWith(artwork: '') : metadataTrack,
        artworkPath: path,
      );
    } catch (_) {
      /* Optional artwork never interrupts playback. */
    }
  }

  Future<void> _replayCurrent(int playRevision, int waveRevision) async {
    await playback.seek(Duration.zero);
    if (_closed ||
        playRevision != _playRevision ||
        waveRevision != _waveRevision) {
      return;
    }
    ++_playRevision;
    await playback.play();
  }

  void _playbackFailed(Object error) {
    report(error);
    if (requireAccount && current?.localPath == null) {
      unawaited(checkConnection());
    }
    if (_closed ||
        !waveActive ||
        current == null ||
        _lastFailureRevision == _playRevision) {
      return;
    }
    _lastFailureRevision = _playRevision;
    unawaited(_requestAdvance(manual: false));
  }

  Future<void> next({bool fromSwipe = false}) =>
      _requestAdvance(manual: true, fromSwipe: fromSwipe);

  /// Native completion never contributes to artist dislikes.
  @override
  Future<void> completed() => _requestAdvance(manual: false);

  Future<void> _requestAdvance({required bool manual, bool fromSwipe = false}) {
    final existing = _advanceOperation;
    // A completed swipe on a newly selected track is a distinct command.
    // Keep deduplicating transport callbacks and pending wave refills.
    if (existing != null &&
        !(fromSwipe &&
            _openingRevision == _playRevision &&
            queue.indexWhere((t) => t.id == current?.id) < queue.length - 1) &&
        _advanceRevision == _playRevision &&
        _advanceWaveRevision == _waveRevision) {
      return existing;
    }
    if (manual &&
        waveActive &&
        current != null &&
        _lastSkippedRevision != _playRevision) {
      _lastSkippedRevision = _playRevision;
      if (online) unawaited(api.recordWaveEvent(current!, 'skip'));
      if (_eventPlayRevision != _playRevision || _eventPlaySeconds < 15) {
        final id = current!.id;
        _quickSkips[id] = min(3, (_quickSkips[id] ?? 0) + 1);
        _savePlaybackSoon();
      }
      final rejected = waveFeedback.recordSkip(current!);
      if (rejected != null) {
        _preparationRevision++;
        _nextPreparation = null;
        _nextPreparationId = null;
        encryptedAudio?.clearPrefetch();
        if (_preparationEnabled) unawaited(playback.clearPrepared());
        waveStatus = 'Меняем исполнителя: $rejected';
        final index = queue.indexWhere((t) => t.id == current!.id);
        if (index >= 0) {
          final tail = queue.skip(index + 1).where(_waveEligible).toList();
          queue.removeRange(index + 1, queue.length);
          queue.addAll(tail);
        }
        notifyListeners();
      }
    }
    final operation = _advance(manual: manual);
    // _advance synchronously calls play(), which increments _playRevision.
    // Store AFTER starting so identical pending taps coalesce correctly.
    _advanceRevision = _playRevision;
    _advanceWaveRevision = _waveRevision;
    _advanceOperation = operation;
    unawaited(
      operation.whenComplete(() {
        if (identical(_advanceOperation, operation)) _advanceOperation = null;
      }),
    );
    return operation;
  }

  Future<void> _advance({required bool manual}) async {
    if (queue.isEmpty || current == null || _closed) return;
    final waveRevision = _waveRevision;
    var expectedPlayRevision = _playRevision;
    if (!manual &&
        repeat == RepeatMode.one &&
        !waveFeedback.excludes(current!) &&
        _lastFailureRevision != _playRevision) {
      await _replayCurrent(expectedPlayRevision, waveRevision);
      return;
    }
    if (!manual && _searchRevision == _playRevision) {
      if (_openingRevision != null || waveLoading) return;
      await _startSearchWave(current!);
      return;
    }
    for (var refillPass = 0; refillPass < 2; refillPass++) {
      final index = queue.indexWhere((t) => t.id == current!.id);
      var nextIndex = index;
      final step = shuffle && queue.length > 1
          ? 1 + Random().nextInt(queue.length - 1)
          : 1;
      for (var attempt = 0; attempt < queue.length; attempt++) {
        nextIndex += attempt == 0 ? step : 1;
        if (nextIndex >= queue.length) {
          if (!waveActive && (repeat == RepeatMode.all || shuffle)) {
            nextIndex %= queue.length;
          } else {
            break;
          }
        }
        final candidate = _tracksById[queue[nextIndex].id] ?? queue[nextIndex];
        if (waveActive && !_waveEligible(candidate)) continue;
        if (candidate.status != 'ready' && candidate.localPath == null) {
          continue;
        }
        final before = _playRevision;
        final success = _searchRevision == _playRevision
            ? await playSearchResult(candidate, queue)
            : await play(candidate, queue, keepWave: waveActive);
        if (_closed ||
            _accountChanging ||
            _waveRevision != waveRevision ||
            _playRevision > before + 1) {
          return;
        }
        expectedPlayRevision = _playRevision;
        if (!success) _lastFailureRevision = _playRevision;
        if (success) {
          _waveWaiting = false;
          _waveRetry?.cancel();
          if (waveActive &&
              queue.length - queue.indexWhere((t) => t.id == current?.id) < 5) {
            unawaited(refillWave());
          }
          return;
        }
      }
      if (!waveActive) break;
      await refillWave();
      if (_closed ||
          !waveActive ||
          current == null ||
          queue.isEmpty ||
          waveRevision != _waveRevision ||
          expectedPlayRevision != _playRevision) {
        return;
      }
    }
    if (waveActive &&
        current != null &&
        _waveEligible(current!) &&
        current!.kind != 'discovery' &&
        _lastFailureRevision != _playRevision) {
      await _replayCurrent(expectedPlayRevision, waveRevision);
      _waveWaiting = false;
      return;
    }

    await playback.pause();
    if (waveActive) {
      _waveWaiting = true;
      waveStatus = 'Ищем следующие песни…';
      notifyListeners();
      _scheduleWaveRetry();
    }
  }

  Future<void> previous() async {
    if (queue.isEmpty || current == null) return;
    if (queue.length == 1 &&
        playback.player.state.playing &&
        playback.player.state.position > const Duration(seconds: 3)) {
      await playback.seek(Duration.zero);
      return;
    }
    final index = queue.indexWhere((t) => t.id == current!.id);
    final previous = queue[(index - 1 + queue.length) % queue.length];
    if (_searchRevision == _playRevision) {
      await playSearchResult(previous, queue);
      return;
    }
    await play(previous, queue, keepWave: waveActive);
  }

  void toggleShuffle() {
    shuffle = !shuffle;
    if (_preparationEnabled) unawaited(_prepareFollowing());
    notifyListeners();
  }

  void toggleRepeat() {
    repeat = RepeatMode.values[(repeat.index + 1) % RepeatMode.values.length];
    if (_preparationEnabled) unawaited(_prepareFollowing());
    notifyListeners();
  }
}
