part of '../controller.dart';

/// "Моя волна": start, refill and retry.
mixin _Wave on _ControllerCore, _Library {
  List<Track> get _playableLibrary => tracks
      .where(
        (t) =>
            (t.kind != 'discovery' || t.localPath != null) &&
            t.kind != 'demo' &&
            t.status == 'ready' &&
            (!offlineOnly || t.localPath != null) &&
            (t.kind != 'hitmox' || t.localPath != null),
      )
      .toList();

  @override
  void stopWave() {
    _searchRevision = null;
    _preparationRevision++;
    _nextPreparation = null;
    _nextPreparationId = null;
    encryptedAudio?.clearPrefetch();
    if (_preparationEnabled) unawaited(playback.clearPrepared());
    _waveRevision++;
    waveActive = false;
    waveLoading = false;
    _waveSeen.clear();
    _waveRefill = null;
    _advanceOperation = null;
    _waveRetry?.cancel();
    _waveWaiting = false;
    waveRefilling = false;
    waveStatus = null;
    waveFeedback.reset();
    notifyListeners();
  }

  Future<List<Track>> _mixWave(
    WaveMode mode,
    Track? seed,
    int limit, {
    Set<String> exclude = const {},
    List<Track> previous = const [],
  }) async {
    final library = _playableLibrary;
    final mix = WaveMix(library, listened, history, _quickSkips, mode);
    final banned = waveFeedback.excludedArtists;
    final account = _sessionRevision;
    final items = await recommendations.wave(
      library: mix.shortlist(library, exclude, banned, seed),
      listened: listened,
      history: history,
      seed: seed,
      limit: 100,
      exclude: exclude,
      excludedArtists: banned,
      exploration: _waveExploration++,
      discoveryBudget: Duration.zero,
    );
    if (_closed || account != _sessionRevision) return [];
    final ranked = offlineOnly ? items : await api.rankWave(items);
    return mix.sequence(ranked, limit, previous: previous);
  }

  @override
  Future<void> _startSearchWave(Track seed) =>
      startWave(seed: seed, afterSearch: true);

  Future<void> startWave({
    bool afterSearch = false,
    Track? seed,
    WaveMode mode = WaveMode.balanced,
  }) async {
    if (!signedIn) {
      report(StateError('Войдите в аккаунт, чтобы включить «Мою волну»'));
      return;
    }
    if (connection == AccountConnection.checking) {
      final intent = _playRevision;
      if (!await checkConnection() || _closed || intent != _playRevision)
        return;
    }
    final revision = ++_waveRevision;
    _waveRefill = null;
    final playIntent = _playRevision;
    _waveRetry?.cancel();
    _waveWaiting = false;
    _waveRetryAttempt = 0;
    _waveExploration = 0;
    waveFeedback.reset();
    waveStatus = null;
    waveLoading = true;

    notifyListeners();
    try {
      var ranked = await _mixWave(mode, seed, 30);
      if (afterSearch &&
          ranked.isEmpty &&
          seed != null &&
          !_closed &&
          revision == _waveRevision &&
          playIntent == _playRevision) {
        // Keep the station going even when the library has only one song by this artist.
        final recording = Recommendations.recordingKey(seed);
        ranked = (await _mixWave(
          mode,
          null,
          30,
          exclude: {seed.id},
        )).where((t) => Recommendations.recordingKey(t) != recording).toList();
        seed = null;
      }
      if (_closed ||
          revision != _waveRevision ||
          _accountChanging ||
          playIntent != _playRevision) {
        return;
      }
      if (ranked.isEmpty) {
        throw StateError(
          offlineOnly
              ? 'Нет скачанных треков для «Моей волны»'
              : 'Добавьте музыку в библиотеку или выберите «В духе трека» у песни',
        );
      }
      waveActive = false;
      var playing = false;
      for (final track in ranked.take(8)) {
        final before = _playRevision;
        playing = await play(track, ranked, keepWave: true);
        if (_closed ||
            revision != _waveRevision ||
            _playRevision > before + 1) {
          return;
        }
        if (playing) break;
      }
      if (!playing) {
        throw StateError('Для этой волны пока не найдены полные записи');
      }
      _waveSeed = seed;
      waveMode = mode;
      waveTitle = seed != null
          ? 'В духе «${seed.title}»'
          : mode == WaveMode.balanced
          ? 'Моя волна'
          : mode.label;
      _waveSeen
        ..clear()
        ..addAll(ranked.map((t) => t.id));
      waveActive = true;
      notifyListeners();
    } catch (e) {
      if (!_closed && revision == _waveRevision) report(e);
    } finally {
      if (revision == _waveRevision) {
        waveLoading = false;
        notifyListeners();
      }
    }
  }

  @override
  Future<void> refillWave() {
    if (!waveActive || _closed) return Future.value();
    final existing = _waveRefill;
    if (existing != null) return existing;
    final operation = _refillWave();
    _waveRefill = operation;
    unawaited(
      operation.whenComplete(() {
        if (identical(_waveRefill, operation)) _waveRefill = null;
      }),
    );
    return operation;
  }

  @override
  bool _waveEligible(Track track) =>
      (track.kind != 'hitmox' || track.localPath != null) &&
      !waveFeedback.excludes(track) &&
      (!offlineOnly || (track.localPath != null && track.kind != 'demo')) &&
      (track.scope == 'device' || track.scope == session?.scope);

  Future<void> _refillWave() async {
    final revision = _waveRevision;
    final anchor = current;
    waveRefilling = true;
    notifyListeners();
    try {
      Future<List<Track>> discover(Set<String> excluded) => _mixWave(
        waveMode,
        _waveSeed,
        20,
        exclude: excluded,
        previous: queue.reversed.take(2).toList().reversed.toList(),
      );

      var additions = await discover(Set<String>.of(_waveSeen));
      if (_closed || !waveActive || revision != _waveRevision) return;
      if (additions.where(_waveEligible).isEmpty) {
        // A catalog is finite. Keep playback continuous by rotating discovery
        // and relaxing track history, while retaining every artist rejection.
        final recentIds = queue.reversed.take(3).map((t) => t.id).toSet();
        additions = await discover(recentIds);
        if (_closed || !waveActive || revision != _waveRevision) return;
      }
      var currentIndex = queue.indexWhere((t) => t.id == current?.id);
      if (currentIndex > 10) {
        queue.removeRange(0, currentIndex - 10);
        currentIndex = 10;
      }
      final upcoming = currentIndex < 0
          ? <String>{}
          : queue.skip(currentIndex + 1).map((t) => t.id).toSet();
      var appended = 0;
      for (final track in additions) {
        if (!_waveEligible(track) ||
            track.id == current?.id ||
            !upcoming.add(track.id)) {
          continue;
        }
        queue.add(track);
        _waveSeen.add(track.id);
        appended++;
      }
      // Offline fallback recycles eligible known sources without requesting
      // previews or reintroducing a rejected artist.
      if (appended == 0) {
        final known = <String, Track>{
          for (final t in [...queue, ...tracks]) t.id: t,
        };
        final seed = _waveSeed;
        final recordings = queue
            .skip(max(0, currentIndex))
            .map(Recommendations.recordingKey)
            .toSet();
        if (seed != null) recordings.add(Recommendations.recordingKey(seed));
        for (final track in known.values) {
          if (seed != null &&
              Recommendations.artistKey(track.artist) !=
                  Recommendations.artistKey(seed.artist))
            continue;
          if (!_waveEligible(track) ||
              track.id == current?.id ||
              (track.kind == 'discovery' && track.localPath == null) ||
              track.kind == 'demo' ||
              track.status != 'ready' ||
              !recordings.add(Recommendations.recordingKey(track)) ||
              !upcoming.add(track.id)) {
            continue;
          }
          queue.add(track);
          _waveSeen.add(track.id);
          appended++;
          if (appended >= 20) break;
        }
      }

      // Transport controls find the playhead by ID. Retire old occurrences
      // when a small library wraps around to the same songs.
      if (appended > 0 && currentIndex > 0) {
        for (var i = currentIndex - 1; i >= 0; i--) {
          if (upcoming.contains(queue[i].id)) queue.removeAt(i);
        }
      }
      if (_waveSeen.length > 500) {
        _waveSeen.removeAll(_waveSeen.take(_waveSeen.length - 500).toList());
      }
      if (appended > 0) {
        _waveRetryAttempt = 0;
        if (waveStatus == 'Ищем следующие песни…') waveStatus = null;
      } else if (current == anchor && waveStatus == null) {
        waveStatus = 'Ищем следующие песни…';
      }
      notifyListeners();
    } catch (_) {
      if (!_closed && revision == _waveRevision) {
        waveStatus = offlineOnly
            ? 'Не удалось подобрать скачанные треки'
            : 'Нет связи. Продолжим подбор автоматически';
      }
    } finally {
      if (revision == _waveRevision) {
        waveRefilling = false;
        notifyListeners();
      }
    }
  }

  @override
  void _scheduleWaveRetry() {
    if (_closed || !waveActive || _waveRetry?.isActive == true) return;
    final revision = _waveRevision;
    final delay = [5, 10, 20, 40, 60][_waveRetryAttempt.clamp(0, 4)];
    _waveRetryAttempt++;
    _waveRetry = Timer(Duration(seconds: delay), () async {
      if (_closed ||
          !waveActive ||
          revision != _waveRevision ||
          !_waveWaiting) {
        return;
      }
      await completed();
    });
  }
}
