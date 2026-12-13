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
import 'services/artist_top.dart';
import 'services/music_metadata.dart';
import 'services/recommendations.dart';
import 'services/wave_feedback.dart';
import 'services/local_metadata.dart';
import 'services/encrypted_audio.dart';
import 'services/torrents.dart';
import 'services/library_store.dart';
import 'services/session_vault.dart';
import 'services/playback.dart';
import 'services/public_catalog.dart';

enum RepeatMode { off, all, one }

enum AccountConnection { signedOut, checking, online, offline }

class MusicController extends ChangeNotifier {
  MusicController(
    this.store,
    this.playback, {
    PublicCatalog? catalog,
    MusicMetadata? metadata,
    ArtistTop? artistTop,
    Recommendations? recommendations,
    ApiClient? api,
    FlutterSecureStorage? secureStorage,
    this.requireAccount = true,
  }) : api = api ?? ApiClient(),
       _secure =
           secureStorage ??
           const FlutterSecureStorage(
             mOptions: MacOsOptions(useDataProtectionKeyChain: false),
           ),
       catalog = catalog ?? PublicCatalog(),
       metadata = metadata ?? MusicMetadata(),
       artistTop = artistTop ?? ArtistTop(),
       recommendations = recommendations ?? Recommendations();

  final LibraryStore store;
  final Playback playback;
  final ApiClient api;
  final bool requireAccount;
  AccountConnection connection = AccountConnection.signedOut;
  bool get signedIn => !requireAccount || session != null;
  bool get offlineOnly =>
      requireAccount && connection != AccountConnection.online;
  bool get online =>
      !requireAccount || (signedIn && connection == AccountConnection.online);
  Future<bool>? _connectionCheck;
  Timer? _connectionTimer;
  bool _foreground = true;
  void setForeground(bool value) {
    _foreground = value;
    if (value && session != null) unawaited(checkConnection());
  }

  final FlutterSecureStorage _secure;
  late final SessionVault _vault = SessionVault(_secure);
  final PublicCatalog catalog;
  final MusicMetadata metadata;
  final ArtistTop artistTop;
  final Recommendations recommendations;
  bool waveLoading = false;
  bool waveActive = false;
  String waveTitle = 'Моя волна';
  Track? _waveSeed;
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
  final List<Playlist> _playlists = [];
  final Map<String, int> listened = {};
  final List<String> history = [];
  final List<Track> queue = [];
  List<Track> catalogTracks = [];
  List<CatalogArtist> catalogArtists = [];
  DiscoverySearch discovery = const DiscoverySearch();
  String? discoveryError;
  String? catalogError;
  List<Map<String, dynamic>> jobs = [];
  Track? current;
  String? playbackError;
  Session? get session => api.session;
  String design = 'google';
  String profileName = 'Меломан';
  String? error;
  bool busy = false;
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
  int _sessionRevision = 0;
  Timer? _timer;
  Timer? _poll;
  int _saveTicks = 0;
  int _eventPlayRevision = -1;
  int _eventPlaySeconds = 0;
  int _localSequence = 0;
  Future<void> _pendingSave = Future.value();
  StreamSubscription<String>? _playerErrors;

  List<Track> get tracks {
    final scope = session?.scope;
    if (_visibleTracks == null || scope != _visibleScope) {
      _visibleScope = scope;
      _visibleTracks = List.unmodifiable(
        _tracks.where(
          (t) =>
              (t.scope == 'device' || t.scope == scope) &&
              (!offlineOnly || (t.localPath != null && t.kind != 'demo')),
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

  List<Playlist> get playlists => _playlists
      .where((t) => t.scope == 'device' || t.scope == session?.scope)
      .toList();
  List<Track> get favorites => tracks.where((t) => t.liked).toList();
  List<Track> get offline =>
      tracks.where((t) => t.localPath != null || t.kind == 'demo').toList();
  List<Track> get recent {
    return history.reversed
        .map((id) => _tracksById[id])
        .whereType<Track>()
        .where((t) => t.scope == 'device' || t.scope == session?.scope)
        .take(50)
        .toList();
  }

  Track displayTrack(Track track) {
    final stored = _tracksById[track.id] ?? _metadataTracks[track.id];
    if (stored != null &&
        (stored.scope == 'device' || stored.scope == session?.scope)) {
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

  List<Album> get libraryAlbums {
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

  List<Track> localAlbumTracks(Album album) => tracks
      .where(
        (t) =>
            t.album.trim().toLowerCase() == album.title.trim().toLowerCase() &&
            t.artist.trim().toLowerCase() == album.artist.trim().toLowerCase(),
      )
      .toList();

  List<Track> playlistTracks(Playlist playlist) {
    final byId = {for (final t in tracks) t.id: t};
    return playlist.trackIds.map((id) => byId[id]).whereType<Track>().toList();
  }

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
      design = saved['design'] as String? ?? 'google';
      profileName = saved['profileName'] as String? ?? 'Меломан';
      history.addAll((saved['history'] as List? ?? []).cast<String>());
      listened.addAll(
        (saved['listened'] as Map? ?? {}).map(
          (k, v) => MapEntry(k.toString(), (v as num).toInt()),
        ),
      );
    }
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
    if (!_tracks.any((t) => t.id == 'demo-aurora')) {
      for (final demo in const [
        ['aurora', 'Северное сияние', 'Лесная станция'],
        ['pulse', 'Пульс леса', 'Олений оркестр'],
        ['dawn', 'Утро над озером', 'Тихая сторона'],
      ]) {
        _tracks.add(
          Track(
            id: 'demo-${demo[0]}',
            title: demo[1],
            artist: demo[2],
            source: 'asset:///assets/audio/${demo[0]}.mp3',
            kind: 'demo',
            durationMs: 30000,
          ),
        );
      }
      _playlists.add(
        Playlist(
          id: 'demo',
          title: 'Знакомство с плеером',
          trackIds: ['demo-aurora', 'demo-pulse', 'demo-dawn'],
        ),
      );
    }
    _reindexTracks();
    playback.onNext = next;
    playback.onCompleted = completed;
    playback.onStop = stopWave;
    playback.onPrevious = previous;
    _preparationEnabled = playback.runtimeType == Playback;
    if (_preparationEnabled) {
      playback.onPreparedTransition = _adoptPrepared;
    }
    _playerErrors = playback.player.stream.error.listen(_playbackFailed);
    playback.onError = _playbackFailed;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_preparationEnabled && current != null)
        unawaited(_prepareFollowing());
      if (playback.player.state.playing &&
          !playback.player.state.buffering &&
          current != null) {
        listened.update(current!.id, (value) => value + 1, ifAbsent: () => 1);
        if (_eventPlayRevision != _playRevision) {
          _eventPlayRevision = _playRevision;
          _eventPlaySeconds = 0;
        }
        if (++_eventPlaySeconds == 30 && online) {
          unawaited(api.recordWaveEvent(current!, 'listen', seconds: 30));
        }
        if (++_saveTicks >= 15) {
          _saveTicks = 0;
          unawaited(save().catchError((Object e) => report(e)));
        }
      }
    });
    _poll = Timer.periodic(const Duration(seconds: 8), (_) {
      if (session != null && !busy) {
        final pendingTracks = tracks.any(
          (t) =>
              t.kind == 'server' && ['queued', 'processing'].contains(t.status),
        );
        if (pendingTracks) {
          unawaited(
            run(() async {
              await sync();
              await refreshJobs();
            }),
          );
        } else if (jobs.any(
          (j) => ['queued', 'running', 'waiting'].contains(j['status']),
        )) {
          unawaited(refreshJobs());
        }
      }
    });
    storageBytes = await _storedBytes();
    await save();
    if (session != null) {
      unawaited(
        run(() async {
          await sync();
          await refreshJobs();
        }),
      );
    }
    if (requireAccount) {
      _connectionTimer = Timer.periodic(const Duration(seconds: 30), (_) {
        if (!_closed && _foreground && session != null && !busy) {
          unawaited(checkConnection());
        }
      });
    }
  }

  @override
  void notifyListeners() {
    if (!_closed) super.notifyListeners();
  }

  Future<void> save() {
    final snapshot = <String, dynamic>{
      'version': 1,
      'tracks': _tracks.map((t) => t.toJson()).toList(),
      'playlists': _playlists.map((t) => t.toJson()).toList(),
      'design': design,
      'profileName': profileName,
      'history': List<String>.from(history),
      'listened': Map<String, int>.from(listened),
    };
    final write = _pendingSave.then((_) => store.write(snapshot));
    _pendingSave = write.catchError((Object _) {});
    return write;
  }

  void report(Object value) {
    if (value is ApiException && value.statusCode == 401 && session == null) {
      stopWave();
      _sessionRevision++;
      _playRevision++;
      queue.clear();
      current = null;
      jobs = [];
      unawaited(playback.stop().catchError((Object _) {}));
      unawaited(_vault.write(null).catchError((Object _) {}));
      connection = AccountConnection.signedOut;
      _visibleTracks = null;
    } else if (value is ApiException &&
        (value.statusCode == 0 || value.statusCode >= 500)) {
      _setOffline();
    }
    error = value.toString().replaceFirst(
      RegExp(r'^(Exception|StateError|Bad state): '),
      '',
    );
    notifyListeners();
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

  void clearError() {
    error = null;
  }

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

  Future<void> setDesign(String value) async {
    design = value;
    notifyListeners();
    await save();
  }

  Future<void> setRecommendationsConsent(bool enabled) => run(() async {
    await api.setRecommendationsConsent(enabled);
    final currentSession = session;
    if (currentSession != null) {
      await _vault.write(currentSession);
    }
  });

  Future<void> rename(String name) async {
    if (name.trim().isEmpty) return;
    profileName = name.trim();
    await save();
    notifyListeners();
  }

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

  Future<void> favorite(Track track) async {
    if (!_liking.add(track.id)) return;
    try {
      var old = displayTrack(track);
      if (old.kind == 'discovery') old = await resolveDiscovery(old);
      if (old.kind == 'server' && online) await api.favorite(old, !old.liked);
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

  Future<void> addToPlaylist(Playlist playlist, Track track) async {
    if (!canEditPlaylist(playlist)) {
      throw StateError('Серверные плейлисты доступны только для чтения');
    }
    _upsert(track);
    final index = _playlists.indexWhere((p) => p.id == playlist.id);
    _playlists[index] = playlist.copyWith(
      trackIds: {...playlist.trackIds, track.id}.toList(),
    );
    await save();
    notifyListeners();
  }

  Future<void> removeFromPlaylist(Playlist playlist, Track track) async {
    if (!canEditPlaylist(playlist)) return;
    final index = _playlists.indexWhere((p) => p.id == playlist.id);
    _playlists[index] = playlist.copyWith(
      trackIds: playlist.trackIds.where((id) => id != track.id).toList(),
    );
    await save();
    notifyListeners();
  }

  Future<void> deletePlaylist(Playlist playlist) async {
    if (!canEditPlaylist(playlist)) return;
    _playlists.removeWhere((p) => p.id == playlist.id);
    await save();
    notifyListeners();
  }

  Future<void> _searchDiscovery(String query, int revision) async {
    try {
      final found = await artistTop.search(query);
      if (revision != _catalogRevision) return;
      discovery = found;
    } catch (e) {
      if (revision != _catalogRevision) return;
      discoveryError = e.toString();
    }
    notifyListeners();
  }

  Future<void> searchCatalog(String query, {bool more = false}) async {
    if (!online) {
      report(StateError('Офлайн: доступны только скачанные треки'));
      return;
    }
    if (more && (catalogBusy || catalogNextOffset == null)) return;
    final revision = ++_catalogRevision;
    catalogBusy = true;
    catalogError = null;
    if (!more) {
      catalogQuery = query;
      catalogTracks = [];
      catalogArtists = [];
      catalogNextOffset = null;
      discovery = const DiscoverySearch();
      discoveryError = null;
    }
    notifyListeners();
    final cards = !more && query.trim().isNotEmpty
        ? _searchDiscovery(query, revision)
        : null;
    try {
      final page = await catalog.search(
        query: catalogQuery,
        offset: more ? catalogNextOffset! : 0,
      );
      if (revision != _catalogRevision) return;
      final unique = {
        for (final t in [...catalogTracks, ...page.tracks]) t.id: t,
      };
      catalogTracks = unique.values.toList();
      catalogNextOffset = page.nextOffset;
      catalogArtists = page.artists;
    } catch (e) {
      if (revision == _catalogRevision) {
        catalogError = e.toString();
        report(e);
        if (requireAccount) unawaited(checkConnection());
      }
    } finally {
      if (revision == _catalogRevision) notifyListeners();
      await cards;
      if (revision == _catalogRevision) {
        catalogBusy = false;
        notifyListeners();
      }
    }
  }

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

  Future<Track> resolveDiscovery(Track track) async {
    if (!online) throw StateError('Офлайн: доступны только скачанные треки');
    for (final candidate in tracks.where(
      (t) => t.kind != 'discovery' && MusicMetadata.sameRecording(t, track),
    )) {
      final local = candidate.localPath;
      if (local != null && await File(local).exists()) {
        return candidate.copyWith(
          album: track.album,
          artwork: track.artwork ?? candidate.artwork,
          albumId: track.albumId,
        );
      }
      if (candidate.status == 'ready' &&
          (candidate.kind == 'hitmox' ||
              candidate.kind == 'demo' ||
              (candidate.kind == 'server' &&
                  candidate.scope == session?.scope))) {
        return candidate.copyWith(
          album: track.album,
          artwork: track.artwork ?? candidate.artwork,
          albumId: track.albumId,
        );
      }
    }
    final page = await catalog.search(query: '${track.artist} ${track.title}');
    final match = page.tracks
        .where((t) => MusicMetadata.sameRecording(t, track))
        .firstOrNull;
    if (match == null) {
      throw StateError('«${track.title}»: полная версия не найдена в каталоге');
    }
    final updated = match.copyWith(
      album: track.album,
      artwork: track.artwork ?? match.artwork,
      albumId: track.albumId,
    );
    _metadataTracks[updated.id] = updated;
    return updated;
  }

  Future<_ReadyAudio> _resolveAudio(Track track) async {
    var latest = displayTrack(track);
    if (latest.scope != 'device' && latest.scope != session?.scope) {
      throw StateError('Войдите в аккаунт владельца трека');
    }
    if (latest.kind == 'discovery') {
      latest = await resolveDiscovery(latest);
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
      source = (await catalog.resolve(latest)).toString();
      headers = catalog.mediaHeaders;
    } else if (latest.kind == 'server') {
      if (session?.scope != latest.scope) {
        throw StateError('Войдите в аккаунт этого трека');
      }
      source = api.streamUri(latest.remoteId).toString();
      headers = api.mediaHeaders;
    } else {
      source = latest.source;
    }
    return _ReadyAudio(latest, source, headers);
  }

  Future<bool> play(
    Track track,
    List<Track> items, {
    bool keepWave = false,
  }) async {
    if (_closed || _accountChanging) return false;
    if (!signedIn) {
      report(StateError('Войдите в аккаунт'));
      return false;
    }
    if (offlineOnly && (track.localPath == null || track.kind == 'demo')) {
      report(StateError('Офлайн: этот трек не скачан'));
      return false;
    }
    if (!keepWave && (waveActive || waveLoading)) stopWave();
    playbackError = null;
    final queueSnapshot = List<Track>.from(
      offlineOnly
          ? items.where((item) => item.localPath != null && item.kind != 'demo')
          : items,
    );
    final revision = ++_playRevision;
    _openingRevision = revision;
    try {
      final selected = displayTrack(track);
      if (selected.scope != 'device' && selected.scope != session?.scope) {
        throw StateError('Войдите в аккаунт владельца трека');
      }
      current = selected;
      if (!keepWave || !waveActive) {
        queue
          ..clear()
          ..addAll(queueSnapshot);
      }
      notifyListeners();
      final pending = _nextPreparation;
      if (_preparationEnabled && _nextPreparationId != track.id) {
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
      if (!keepWave || !waveActive) {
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
      // UI must not wait for network/player initialization or JSON persistence.
      notifyListeners();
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
      if (history.length > 200) history.removeAt(0);
      if (!_tracksById.containsKey(latest.id)) _upsert(latest);
      unawaited(save().catchError((Object e) => report(e)));
      notifyListeners();
      return true;
    } catch (e) {
      if (revision == _playRevision) {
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
      await play(queue[index], List.of(queue), keepWave: waveActive);
    } finally {
      _transitioningPrepared = false;
    }
  }

  Future<void> _prepareFollowing() async {
    if (!_preparationEnabled ||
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
      final path = await artworkCache.resolve(
        displayTrack(track),
        highQuality: true,
      );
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

  Future<void> next() => _requestAdvance(manual: true);

  /// Native completion never contributes to artist dislikes.
  Future<void> completed() => _requestAdvance(manual: false);

  Future<void> _requestAdvance({required bool manual}) {
    final existing = _advanceOperation;
    if (existing != null &&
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
        final success = await play(
          candidate,
          List<Track>.from(queue),
          keepWave: waveActive,
        );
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
    if (playback.player.state.position > const Duration(seconds: 3)) {
      await playback.seek(Duration.zero);
      return;
    }
    final index = queue.indexWhere((t) => t.id == current!.id);
    await play(
      queue[(index - 1 + queue.length) % queue.length],
      List<Track>.from(queue),
      keepWave: waveActive,
    );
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
    } else if (track.kind == 'hitmox') {
      uri = await catalog.resolve(track);
      headers = catalog.mediaHeaders;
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

  Future<void> clearStatistics() async {
    final visibleIds = tracks.map((t) => t.id).toSet();
    listened.removeWhere((id, _) => visibleIds.contains(id));
    history.removeWhere(visibleIds.contains);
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
    torrents.dispose();
    _timer?.cancel();
    _poll?.cancel();
    _connectionTimer?.cancel();
    try {
      await _playerErrors?.cancel();
      if (persist) await save();
    } finally {
      api.close();
      catalog.dispose();
      metadata.dispose();
      artistTop.dispose();
      recommendations.dispose();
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
