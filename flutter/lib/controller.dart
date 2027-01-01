import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'models.dart';
import 'services/api_client.dart';
import 'services/artwork_cache.dart';
import 'services/deezer.dart';
import 'services/music_metadata.dart';
import 'services/recommendations.dart';
import 'services/wave_feedback.dart';
import 'services/wave_mix.dart';
import 'services/local_metadata.dart';
import 'services/encrypted_audio.dart';
import 'services/torrents.dart';
import 'services/library_store.dart';
import 'services/session_vault.dart';
import 'services/social.dart';
import 'services/private_history.dart';
import 'services/playback.dart';
import 'services/provider_resolver.dart';
import 'services/public_catalog.dart';

part 'controller/account.dart';
part 'controller/catalog_search.dart';
part 'controller/downloads.dart';
part 'controller/library.dart';
part 'controller/player_queue.dart';
part 'controller/wave.dart';

enum RepeatMode { off, all, one }

enum AccountConnection { signedOut, checking, online, offline }

/// Shared state of [MusicController], visible to every concern mixin.
abstract class _ControllerCore extends ChangeNotifier {
  _ControllerCore(
    this.store,
    this.playback, {
    PublicCatalog? catalog,
    MusicMetadata? metadata,
    Deezer? deezer,
    Recommendations? recommendations,
    ApiClient? api,
    FlutterSecureStorage? secureStorage,
    ProviderResolver? providerResolver,
    this.requireAccount = true,
  }) : api = api ?? ApiClient(),
       _injectedProviderResolver = providerResolver,
       _secure =
           secureStorage ??
           const FlutterSecureStorage(
             mOptions: MacOsOptions(useDataProtectionKeyChain: false),
           ),
       catalog = catalog ?? PublicCatalog(),
       metadata = metadata ?? MusicMetadata(),
       deezer = deezer ?? Deezer(),
       recommendations = recommendations ?? Recommendations();

  final LibraryStore store;
  final Playback playback;
  final ApiClient api;
  final bool requireAccount;
  AccountConnection connection = AccountConnection.signedOut;
  bool get signedIn => !requireAccount || (session != null && !session!.locked);
  bool get offlineOnly =>
      requireAccount && connection != AccountConnection.online;
  bool get online =>
      !requireAccount || (signedIn && connection == AccountConnection.online);
  Future<bool>? _connectionCheck;
  Timer? _connectionTimer;
  bool _foreground = true;
  final FlutterSecureStorage _secure;
  late final SessionVault _vault = SessionVault(_secure);
  Future<void> _stopSession() => playback.releaseSession();

  final PublicCatalog catalog;
  final ProviderResolver? _injectedProviderResolver;
  ProviderResolver? _providerResolver;
  ProviderResolver get providerResolver => _providerResolver ??=
      _injectedProviderResolver ?? ProviderResolver(catalog: catalog);
  final MusicMetadata metadata;
  final Deezer deezer;
  final Recommendations recommendations;
  bool waveLoading = false;
  bool waveActive = false;
  String waveTitle = 'Моя волна';
  Track? _waveSeed;
  WaveMode waveMode = WaveMode.balanced;
  final _quickSkips = <String, int>{};
  int _waveRevision = 0;
  final Set<String> _waveSeen = {};
  Future<void>? _waveRefill;
  final WaveFeedback waveFeedback = WaveFeedback();
  String? waveStatus;
  bool waveRefilling = false;
  int _waveExploration = 0;
  int _lastSkippedRevision = -1;
  Future<void>? _advanceOperation;
  int _advanceRevision = -1;
  int _advanceWaveRevision = -1;
  int _lastFailureRevision = -1;
  Future<_ReadyAudio?>? _nextPreparation;
  String? _nextPreparationId;
  int _preparationRevision = 0;
  int _preparationSession = -1;
  int _preparationWave = -1;
  int _preparedForPlayRevision = -1;
  DateTime? _nextPreparationAfter;
  bool _preparationEnabled = false;
  bool _transitioningPrepared = false;
  int? _openingRevision;
  Timer? _waveRetry;
  bool _waveWaiting = false;
  int _waveRetryAttempt = 0;
  ArtworkCache? _artworkCache;
  ArtworkCache get artworkCache => _artworkCache!;
  late final LocalMetadata localMetadata;
  final Map<String, Track> _metadataTracks = {};
  final TorrentService torrents = TorrentService();
  EncryptedAudio? encryptedAudio;
  List<TorrentResult> torrentResults = [];
  bool torrentSearching = false;
  int _torrentRevision = 0;
  final Set<String> _liking = {};
  final List<Track> _tracks = [];
  final Map<String, Track> _tracksById = {};
  final Map<String, int> _trackPositions = {};
  List<Track>? _visibleTracks;
  String? _visibleScope;
  Timer? _metadataSaveTimer;
  Timer? _playbackSaveTimer;

  // Coalesce skip and history updates outside the gesture animation.
  void _savePlaybackSoon() {
    _playbackSaveTimer?.cancel();
    _playbackSaveTimer = Timer(const Duration(milliseconds: 400), () {
      if (!_closed) unawaited(save().catchError((Object e) => report(e)));
    });
  }

  @override
  void dispose() {
    _historyTimer?.cancel();
    _playbackSaveTimer?.cancel();
    super.dispose();
  }

  final List<Playlist> _playlists = [];
  final Map<String, int> listened = {};
  int _listeningRevision = 0;
  int get listeningRevision => _listeningRevision;
  final List<String> history = [];
  final _privateHistory = PrivateHistory();
  Timer? _historyTimer;
  int _historyGeneration = 0;
  bool _syncingHistory = false;
  void _scheduleHistory() {
    _historyGeneration++;
    _historyTimer?.cancel();
    if (session == null || !online || _closed) return;
    _historyTimer = Timer(
      const Duration(seconds: 2),
      () => unawaited(syncHistory()),
    );
  }

  Future<void> syncHistory() async {
    final scope = session?.scope;
    if (_closed || scope == null || !online || session!.locked) return;
    if (_syncingHistory) {
      _historyTimer?.cancel();
      _historyTimer = Timer(
        const Duration(seconds: 3),
        () => unawaited(syncHistory()),
      );
      return;
    }
    final revision = _sessionRevision;
    final generation = _historyGeneration;
    _syncingHistory = true;
    try {
      final entries = history
          .map((id) => _tracksById[id])
          .whereType<Track>()
          .where((t) => t.scope == scope)
          .toList();
      final response = await api.request(
        '/api/catalog/history/sync',
        method: 'POST',
        body: _privateHistory.request(scope, entries),
      );
      if (_closed ||
          revision != _sessionRevision ||
          scope != session?.scope ||
          generation != _historyGeneration ||
          response['unchanged'] == true) {
        return;
      }
      if (response['items'] is! List || response['revision'] is! int) return;
      final restored = _privateHistory.accept(scope, entries, response);
      history.removeWhere((id) => _tracksById[id]?.scope == scope);
      for (final track in restored) {
        final old = _tracksById[track.id];
        if (old != null && old.scope != scope) continue;
        if (old == null) _upsert(track);
        history.add(track.id);
      }
      await save();
      notifyListeners();
    } on Exception {
      // Offline or an older server. Keep local plays pending until the next sync.
    } finally {
      _syncingHistory = false;
    }
  }

  int recentCacheLimit = 50;
  final List<Track> queue = [];
  List<Track> catalogTracks = [];
  List<CatalogArtist> catalogArtists = [];
  DiscoverySearch discovery = const DiscoverySearch();
  String? discoveryError;
  String? catalogError;
  Track? linkTrack;
  String? linkError;
  String? loadingTrackId;
  List<Map<String, dynamic>> jobs = [];
  Track? current;
  String? playbackError;
  Session? get session => api.session;
  bool reactiveHalo = false;
  bool animationsEnabled = true;
  String design = 'google';
  String profileName = 'Меломан';
  String? error;
  bool busy = false;
  bool _backgroundSync = false;
  bool catalogBusy = false;
  bool shuffle = false;
  bool _accountChanging = false;
  bool _closed = false;
  RepeatMode repeat = RepeatMode.off;
  int? catalogNextOffset;
  String catalogQuery = '';
  String progress = '';
  int storageBytes = 0;
  int _catalogRevision = 0;
  int _playRevision = 0;
  int? _searchRevision;
  int _sessionRevision = 0;
  Timer? _timer;
  Timer? _poll;
  int _saveTicks = 0;
  int _eventPlayRevision = -1;
  int _eventPlaySeconds = 0;
  int _localSequence = 0;
  Future<void> _pendingSave = Future.value();
  StreamSubscription<String>? _playerErrors;

  // Implemented by the concern mixins or MusicController.
  Future<void> save();
  Future<void> cacheRecentlyPlayed(Track track);
  Future<void> trimRecentCache();
  void report(Object value);
  Future<void> run(Future<void> Function() action);
  Future<bool> checkConnection();
  void stopWave();
  Future<void> _startSearchWave(Track seed);
  Future<void> refillWave();
  bool _waveEligible(Track track);
  Future<void> completed();
  void _upsert(Track track);
  void _scheduleWaveRetry();
  Future<Track> resolveDiscovery(Track track);
  Future<Track> _downloadProvider(Track track, {required bool cached});
  Future<bool> play(Track track, List<Track> items, {bool keepWave});
}

class MusicController extends _ControllerCore
    with _Library, _Account, _CatalogSearch, _Wave, _PlayerQueue, _Downloads {
  MusicController(
    super.store,
    super.playback, {
    super.catalog,
    super.metadata,
    super.deezer,
    super.recommendations,
    super.api,
    super.secureStorage,
    super.providerResolver,
    super.requireAccount,
  });

  static Future<MusicController> create() async {
    final directory = await getApplicationSupportDirectory();
    final controller = MusicController(
      LibraryStore(Directory(p.join(directory.path, 'library-v1'))),
      await Playback.create(),
    );
    try {
      await controller.load();
      return controller;
    } catch (_) {
      await controller.close(persist: false);
      rethrow;
    }
  }

  void _removeBundledDemos() {
    const ids = {'demo-aurora', 'demo-pulse', 'demo-dawn'};
    _tracks.removeWhere((t) => t.kind == 'demo' && ids.contains(t.id));
    _playlists.removeWhere(
      (list) => list.id == 'demo' && list.scope == 'device',
    );
    for (var i = 0; i < _playlists.length; i++) {
      final list = _playlists[i];
      if (list.trackIds.any(ids.contains)) {
        _playlists[i] = list.copyWith(
          trackIds: list.trackIds.where((id) => !ids.contains(id)).toList(),
        );
      }
    }
    history.removeWhere(ids.contains);
    listened.removeWhere((id, _) => ids.contains(id));
  }

  final sharing = SocialSharing();

  Map<String, dynamic> socialData(Map<String, dynamic> settings) =>
      socialSnapshot(
        settings,
        session!.scope,
        listeningHistory,
        playlists,
        playlistTracks,
      );

  Future<void> load() async {
    final saved = await store.read();
    localMetadata = LocalMetadata(store.directory);
    _artworkCache = ArtworkCache(
      store.directory,
      enrich: metadata.enrich,
      metadata: metadata,
      allowNetwork: () => online,
    );
    final storedKey = await _secure.read(key: 'oleniy.audio-key');
    final List<int> key;
    if (storedKey == null) {
      if (await Directory(p.join(store.directory.path, 'encrypted')).exists()) {
        throw StateError(
          'Ключ офлайн-музыки недоступен. Восстановите Keychain/хранилище ключей.',
        );
      }
      key = List<int>.generate(32, (_) => Random.secure().nextInt(256));
      await _secure.write(key: 'oleniy.audio-key', value: base64Encode(key));
    } else {
      key = base64Decode(storedKey);
    }
    encryptedAudio = EncryptedAudio(store.directory, key);
    if (saved != null) {
      _tracks.addAll(
        (saved['tracks'] as List? ?? []).map(
          (t) => Track.fromJson(Map<String, dynamic>.from(t)),
        ),
      );
      _playlists.addAll(
        (saved['playlists'] as List? ?? []).map(
          (t) => Playlist.fromJson(Map<String, dynamic>.from(t)),
        ),
      );
      _privateHistory.restore(saved['privateHistory']);
      sharing.restore(saved['sharing']);
      reactiveHalo = saved['reactiveHalo'] == true;
      animationsEnabled = saved['animationsEnabled'] != false;
      design = saved['design'] as String? ?? 'google';
      profileName = saved['profileName'] as String? ?? 'Меломан';
      history.addAll((saved['history'] as List? ?? []).cast<String>());
      recentCacheLimit = ((saved['recentCacheLimit'] as num?)?.toInt() ?? 50)
          .clamp(0, 100);
      for (final entry in (saved['quickSkips'] as Map? ?? {}).entries) {
        if (entry.key is String && entry.value is int) {
          _quickSkips[entry.key] = (entry.value as int).clamp(0, 3);
        }
      }
      listened.addAll(
        (saved['listened'] as Map? ?? {}).map(
          (k, v) => MapEntry(k.toString(), (v as num).toInt()),
        ),
      );
    }
    _removeBundledDemos();
    api.session = await _vault.read();
    if (session != null) {
      try {
        ApiClient.normalizeBase(session!.base);
        connection = AccountConnection.checking;
      } catch (_) {
        api.session = null;
        await _vault.write(null);
      }
    }
    api.persistSession = (value) => _vault.write(value);
    _claimLegacyLocalLibrary();
    unawaited(
      _vault
          .flushRevocations(revoke: api.revokeSession)
          .catchError((Object _) {}),
    );
    _reindexTracks();
    playback.onNext = next;
    playback.onCompleted = completed;
    playback.onStop = stopWave;
    playback.onPrevious = previous;
    _preparationEnabled = playback.runtimeType == Playback;
    if (_preparationEnabled) {
      playback.onPreparedTransition = _adoptPrepared;
      if (Platform.isAndroid) {
        playback.resolveArtwork = (track) =>
            artworkCache.resolve(displayTrack(track));
      }
    }
    _playerErrors = playback.player.stream.error.listen(_playbackFailed);
    playback.onError = _playbackFailed;
    var locked = false;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (session?.locked == true) {
        if (!locked || current != null) {
          locked = true;
          _playRevision++;
          stopWave();
          queue.clear();
          current = null;
          unawaited(_stopSession().catchError((Object _) {}));
          notifyListeners();
        }
        return;
      }
      locked = false;
      if (_preparationEnabled && current != null)
        unawaited(_prepareFollowing());
      if (playback.player.state.playing &&
          !playback.player.state.buffering &&
          current != null) {
        _listeningRevision++;
        listened.update(current!.id, (value) => value + 1, ifAbsent: () => 1);
        if (_eventPlayRevision != _playRevision) {
          _eventPlayRevision = _playRevision;
          _eventPlaySeconds = 0;
        }
        if (++_eventPlaySeconds == 30 && online) {
          unawaited(api.recordWaveEvent(current!, 'listen', seconds: 30));
        }
        if (_eventPlaySeconds == 60) _quickSkips.remove(current!.id);
        if (++_saveTicks >= 15) {
          _saveTicks = 0;
          unawaited(save().catchError((Object e) => report(e)));
        }
      }
    });
    _poll = Timer.periodic(const Duration(seconds: 8), (_) {
      if (session != null && !busy && !_backgroundSync) {
        final pendingTracks = tracks.any(
          (t) =>
              t.kind == 'server' && ['queued', 'processing'].contains(t.status),
        );
        if (pendingTracks) {
          unawaited(_syncInBackground());
        } else if (jobs.any(
          (j) => ['queued', 'running', 'waiting'].contains(j['status']),
        )) {
          unawaited(refreshJobs());
        }
      }
    });
    storageBytes = await _storedBytes();
    await save();
    unawaited(trimRecentCache());
    if (session != null) {
      unawaited(_syncInBackground());
    }
    if (requireAccount) {
      _connectionTimer = Timer.periodic(const Duration(seconds: 30), (_) {
        if (!_closed &&
            _foreground &&
            session != null &&
            !busy &&
            !_backgroundSync) {
          unawaited(refreshConnection());
        }
      });
    }
  }

  @override
  void notifyListeners() {
    if (!_closed) super.notifyListeners();
  }

  @override
  Future<void> save() {
    _playbackSaveTimer?.cancel();
    if (!_closed && online) sharing.schedule(api, socialData);
    final snapshot = <String, dynamic>{
      if (sharing.policy != null) 'sharing': sharing.policy,
      'version': 1,
      'tracks': List<Track>.of(_tracks),
      'playlists': List<Playlist>.of(_playlists),
      'design': design,
      'reactiveHalo': reactiveHalo,
      'animationsEnabled': animationsEnabled,
      'profileName': profileName,
      'history': List<String>.from(history),
      if (_privateHistory.state.isNotEmpty)
        'privateHistory': _privateHistory.snapshot(),
      'recentCacheLimit': recentCacheLimit,
      'quickSkips': Map<String, int>.of(_quickSkips),
      'listened': Map<String, int>.from(listened),
    };
    final write = _pendingSave.then((_) => store.write(snapshot));
    _pendingSave = write.catchError((Object _) {});
    return write;
  }

  @override
  void report(Object value) {
    if (value is ApiException && value.statusCode == 401 && session == null) {
      stopWave();
      _sessionRevision++;
      _playRevision++;
      queue.clear();
      current = null;
      jobs = [];
      unawaited(_stopSession().catchError((Object _) {}));
      unawaited(_vault.write(null).catchError((Object _) {}));
      connection = AccountConnection.signedOut;
      _visibleTracks = null;
    } else if (value is ApiException &&
        (value.statusCode == 0 || value.statusCode >= 500)) {
      // An individual API error does not establish that the account is offline.
      if (requireAccount && session != null && online)
        unawaited(checkConnection());
    }
    error = value.toString().replaceFirst(
      RegExp(r'^(Exception|StateError|Bad state): '),
      '',
    );
    notifyListeners();
  }

  void clearError() {
    error = null;
  }

  @override
  Future<void> run(Future<void> Function() action) async {
    if (busy || _accountChanging) return;
    busy = true;
    progress = '';
    notifyListeners();
    try {
      await action();
    } catch (e) {
      report(e);
    } finally {
      busy = false;
      progress = '';
      notifyListeners();
    }
  }

  Future<void> setReactiveHalo(bool enabled) async {
    reactiveHalo = enabled;
    notifyListeners();
    await save();
  }

  Future<void> setAnimationsEnabled(bool enabled) async {
    animationsEnabled = enabled;
    notifyListeners();
    await save();
  }

  Future<void> setDesign(String value) async {
    design = value;
    notifyListeners();
    await save();
  }

  Future<void> rename(String name) async {
    if (name.trim().isEmpty) return;
    profileName = name.trim();
    await save();
    notifyListeners();
  }

  Future<void> close({bool persist = true}) async {
    if (_closed) return;
    _closed = true;
    _preparationRevision++;
    _nextPreparation = null;
    _nextPreparationId = null;
    _playRevision++;
    _sessionRevision++;
    _catalogRevision++;
    _torrentRevision++;
    _waveRevision++;
    _waveRetry?.cancel();
    _metadataSaveTimer?.cancel();
    _playbackSaveTimer?.cancel();
    _historyTimer?.cancel();
    sharing.dispose();
    torrents.dispose();
    _timer?.cancel();
    _poll?.cancel();
    _connectionTimer?.cancel();
    try {
      await _playerErrors?.cancel();
      if (persist) await save();
      await _pendingSave;
    } finally {
      api.close();
      catalog.dispose();
      metadata.dispose();
      deezer.dispose();
      recommendations.dispose();
      _providerResolver?.dispose();
      _artworkCache?.dispose();
      try {
        await playback.close();
      } finally {
        await encryptedAudio?.close();
      }
    }
    super.dispose();
  }
}

class _ReadyAudio {
  const _ReadyAudio(this.track, this.source, this.headers);
  final Track track;
  final String source;
  final Map<String, String> headers;
}
