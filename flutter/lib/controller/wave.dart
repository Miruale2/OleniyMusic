part of '../controller.dart';

/// "Моя волна": start, refill and retry.
mixin _Wave on _ControllerCore, _Library {
  @override
  void stopWave() {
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

  Future<void> startWave({Track? seed}) async {
    if (!online) {
      report(StateError('Для «Моей волны» нужен интернет и вход в аккаунт'));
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
    waveTitle = seed == null ? 'Моя волна' : 'В духе «${seed.title}»';
    notifyListeners();
    try {
      final items = await recommendations
          .wave(
            library: tracks,
            listened: Map<String, int>.of(listened),
            history: List<String>.of(history),
            seed: seed,
            limit: 30,
            discoveryBudget: tracks.any((t) => t.localPath != null)
                ? const Duration(seconds: 2)
                : const Duration(seconds: 8),
          )
          .then(api.rankWave);
      if (_closed ||
          revision != _waveRevision ||
          _accountChanging ||
          playIntent != _playRevision) {
        return;
      }
      if (items.isEmpty) {
        throw StateError(
          'Добавьте музыку в библиотеку или выберите «В духе трека» у песни',
        );
      }
      waveActive = false;
      var playing = false;
      for (final track in items.take(8)) {
        final before = _playRevision;
        playing = await play(track, items, keepWave: true);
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
      _waveSeen
        ..clear()
        ..addAll(items.map((t) => t.id));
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
      !waveFeedback.excludes(track) &&
      (track.scope == 'device' || track.scope == session?.scope);

  Future<void> _refillWave() async {
    final revision = _waveRevision;
    final anchor = current;
    waveRefilling = true;
    notifyListeners();
    try {
      Future<List<Track>> discover(Set<String> excluded) => recommendations
          .wave(
            library: tracks,
            listened: Map<String, int>.of(listened),
            history: List<String>.of(history),
            seed: _waveSeed,
            exclude: excluded,
            excludedArtists: waveFeedback.excludedArtists,
            exploration: _waveExploration++,
            limit: 20,
            discoveryBudget: const Duration(seconds: 8),
          )
          .then(api.rankWave);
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
      if (currentIndex > 0) {
        queue.removeRange(0, currentIndex);
        currentIndex = 0;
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
        for (final track in known.values) {
          if (!_waveEligible(track) ||
              track.id == current?.id ||
              !upcoming.add(track.id)) {
            continue;
          }
          if (track.kind == 'discovery' || track.status != 'ready') continue;
          queue.add(track);
          appended++;
          if (appended >= 20) break;
        }
      }
      if (currentIndex > 50) queue.removeRange(0, currentIndex - 10);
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
        waveStatus = 'Нет связи. Продолжим подбор автоматически';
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
