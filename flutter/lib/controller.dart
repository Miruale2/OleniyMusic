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
import 'services/peer_sharing.dart';
import 'services/library_store.dart';
import 'services/playback.dart';
import 'services/public_catalog.dart';

enum RepeatMode { off, all, one }

class MusicController extends ChangeNotifier {
  MusicController(
    this.store,
    this.playback, {
    PublicCatalog? catalog,
    MusicMetadata? metadata,
    ArtistTop? artistTop,
    Recommendations? recommendations,
  }) : catalog = catalog ?? PublicCatalog(),
       metadata = metadata ?? MusicMetadata(),
       artistTop = artistTop ?? ArtistTop(),
       recommendations = recommendations ?? Recommendations();

  final LibraryStore store;
  final Playback playback;
  final ApiClient api = ApiClient();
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
  Track? pendingTrack;
  Timer? _playSaveTimer;
  int _advanceRevision = -1;
  int _advanceWaveRevision = -1;
  int _lastFailureRevision = -1;
  Timer? _waveRetry;
  bool _waveWaiting = false;
  int _waveRetryAttempt = 0;
  ArtworkCache? _artworkCache;
  ArtworkCache get artworkCache => _artworkCache!;
  late final LocalMetadata localMetadata;
  final Map<String, Track> _metadataTracks = {};
  final TorrentService torrents = TorrentService();
  final PeerSharing peerSharing = PeerSharing();
  EncryptedAudio? encryptedAudio;
  List<TorrentResult> torrentResults = [];
  bool torrentSearching = false;
  int _torrentRevision = 0;
  final Set<String> _liking = {};
  final FlutterSecureStorage _secure = const FlutterSecureStorage(
    mOptions: MacOsOptions(useDataProtectionKeyChain: false),
  );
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
  int _localSequence = 0;
  Future<void> _pendingSave = Future.value();
  StreamSubscription<String>? _playerErrors;

  List<Track> get tracks {
    final scope = session?.scope;
    if (_visibleTracks == null || scope != _visibleScope) {
      _visibleScope = scope;
      _visibleTracks = List.unmodifiable(
        _tracks.where((t) => t.scope == 'device' || t.scope == scope),
      );
    }
    return _visibleTracks!;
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
    if (_closed) return null;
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
      try {
        torrents.localSeed = TorrentService.seedAddress(
          saved['p2pServer'] as String? ?? '',
        );
      } catch (_) {}
      history.addAll((saved['history'] as List? ?? []).cast<String>());
      listened.addAll(
        (saved['listened'] as Map? ?? {}).map(
          (k, v) => MapEntry(k.toString(), (v as num).toInt()),
        ),
      );
    }
    final rawSession = await _secure.read(key: 'oleniy.session');
    if (rawSession != null) {
      api.session = Session.fromJson(
        Map<String, dynamic>.from(jsonDecode(rawSession)),
      );
    }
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
    playback.onStop = () {
      ++_playRevision;
      pendingTrack = null;
      stopWave();
      current = null;
      queue.clear();
      notifyListeners();
    };
    playback.onPrevious = previous;
    playback.onPlayTrack = (id) async {
      final snapshot = List<Track>.of(queue);
      final match = snapshot.where((track) => track.id == id).firstOrNull;
      if (match != null) await play(match, snapshot, keepWave: waveActive);
    };
    _playerErrors = playback.player.stream.error.listen(_playbackFailed);
    playback.onError = _playbackFailed;
    playback.onSystemMediaError = (error) =>
        report(StateError('Не удалось обновить системный плеер: $error'));
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (playback.player.state.playing &&
          !playback.player.state.buffering &&
          current != null) {
        listened.update(current!.id, (value) => value + 1, ifAbsent: () => 1);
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
      'p2pServer': torrents.localSeed?.toString(),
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
      unawaited(peerSharing.stop().catchError((Object _) {}));
      unawaited(playback.stop().catchError((Object _) {}));
      unawaited(
        _secure.delete(key: 'oleniy.session').catchError((Object _) {}),
      );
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

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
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

  Future<void> setP2pServer(String value) async {
    final address = TorrentService.seedAddress(value);
    torrents.cancel();
    torrents.localSeed = address;
    torrentResults = [];
    await save();
    notifyListeners();
  }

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
      final authClient = ApiClient();
      late final Session newSession;
      try {
        newSession = await authClient.authenticate(
          base,
          email,
          password,
          name: name,
        );
        await _secure.write(
          key: 'oleniy.session',
          value: jsonEncode(newSession.toJson()),
        );
      } finally {
        authClient.close();
      }
      stopWave();
      _sessionRevision++;
      _playRevision++;
      await peerSharing.stop();
      await playback.stop();
      current = null;
      queue.clear();
      api.session = newSession;
      jobs = [];
      await sync();
      await refreshJobs();
    } finally {
      _accountChanging = false;
    }
  });

  Future<void> logout() => run(() async {
    _accountChanging = true;
    try {
      stopWave();
      _sessionRevision++;
      _playRevision++;
      await peerSharing.stop();
      await playback.stop();
      current = null;
      queue.clear();
      try {
        await api.logout();
      } catch (_) {
        /* Local sign out also works offline. */
      }
      api.session = null;
      jobs = [];
      await _secure.delete(key: 'oleniy.session');
      await save();
    } finally {
      _accountChanging = false;
    }
  });

  Future<void> sync() async {
    if (session == null) return;
    final revision = _sessionRevision;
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
      if (old.kind == 'server') await api.favorite(old, !old.liked);
      _upsert(old.copyWith(liked: !old.liked));
      await save();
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
      ),
    );
    await save();
    notifyListeners();
  }

  Future<void> addToPlaylist(Playlist playlist, Track track) async {
    if (playlist.scope != 'device') {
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
    if (playlist.scope != 'device') return;
    final index = _playlists.indexWhere((p) => p.id == playlist.id);
    _playlists[index] = playlist.copyWith(
      trackIds: playlist.trackIds.where((id) => id != track.id).toList(),
    );
    await save();
    notifyListeners();
  }

  Future<void> deletePlaylist(Playlist playlist) async {
    if (playlist.scope != 'device' || playlist.id == 'demo') return;
    _playlists.removeWhere((p) => p.id == playlist.id);
    await save();
    notifyListeners();
  }

  Future<void> searchCatalog(String query, {bool more = false}) async {
    if (more && (catalogBusy || catalogNextOffset == null)) return;
    final revision = ++_catalogRevision;
    catalogBusy = true;
    if (!more) {
      catalogQuery = query;
      catalogTracks = [];
      catalogArtists = [];
      catalogNextOffset = null;
    }
    notifyListeners();
    try {
      final page = await catalog
          .search(query: catalogQuery, offset: more ? catalogNextOffset! : 0)
          .timeout(
            const Duration(seconds: 12),
            onTimeout: () => throw const CatalogException(
              'Поиск Hitmox не ответил вовремя. Повторите запрос.',
            ),
          );
      if (revision != _catalogRevision) return;
      final unique = {
        for (final t in [...catalogTracks, ...page.tracks]) t.id: t,
      };
      catalogTracks = unique.values.toList();
      catalogNextOffset = page.nextOffset;
      catalogArtists = page.artists;
    } catch (e) {
      if (revision == _catalogRevision) report(e);
    } finally {
      if (revision == _catalogRevision) {
        catalogBusy = false;
        notifyListeners();
      }
    }
  }

  void stopWave() {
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
      final items = await recommendations.wave(
        library: tracks,
        listened: Map<String, int>.of(listened),
        history: List<String>.of(history),
        seed: seed,
        limit: 30,
        discoveryBudget: tracks.any((t) => t.localPath != null)
            ? const Duration(seconds: 2)
            : const Duration(seconds: 8),
      );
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
      Future<List<Track>> discover(Set<String> excluded) =>
          recommendations.wave(
            library: tracks,
            listened: Map<String, int>.of(listened),
            history: List<String>.of(history),
            seed: _waveSeed,
            exclude: excluded,
            excludedArtists: waveFeedback.excludedArtists,
            exploration: _waveExploration++,
            limit: 20,
            discoveryBudget: const Duration(seconds: 8),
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

  Future<bool> play(
    Track track,
    List<Track> items, {
    bool keepWave = false,
  }) async {
    if (_closed || _accountChanging) return false;
    if (!keepWave && (waveActive || waveLoading)) stopWave();
    playbackError = null;
    final queueSnapshot = List<Track>.from(items);
    final revision = ++_playRevision;
    try {
      var latest = displayTrack(track);
      if (latest.scope != 'device' && latest.scope != session?.scope) {
        throw StateError('Войдите в аккаунт владельца трека');
      }
      pendingTrack = latest;
      if (!keepWave || !waveActive) {
        queue
          ..clear()
          ..addAll(queueSnapshot);
      }
      notifyListeners();
      if (latest.kind == 'discovery') {
        latest = await resolveDiscovery(latest).timeout(
          const Duration(seconds: 10),
          onTimeout: () => throw const CatalogException(
            'Поиск полной записи не ответил вовремя. Повторите запрос.',
          ),
        );
        if (revision != _playRevision || _closed || _accountChanging) {
          return false;
        }
      }
      if (latest.status != 'ready' && latest.localPath == null) {
        throw StateError('Трек ещё обрабатывается на сервере');
      }
      String source;
      Map<String, String> headers = {};
      if (latest.localPath != null && await File(latest.localPath!).exists()) {
        source = await encryptedAudio!.source(latest);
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
        source =
            (await catalog
                    .resolve(latest)
                    .timeout(
                      const Duration(seconds: 10),
                      onTimeout: () => throw const CatalogException(
                        'Трек не ответил вовремя. Выберите другой или повторите.',
                      ),
                    ))
                .toString();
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
      pendingTrack = latest;
      current = latest;
      notifyListeners();
      await playback.open(latest, source, headers: headers);
      if (revision != _playRevision || _closed || _accountChanging) {
        return false;
      }
      pendingTrack = null;
      playback.publishQueue(List<Track>.of(queue));
      unawaited(_updatePlaybackArtwork(latest, revision));
      if (waveActive &&
          queue.length - queue.indexWhere((t) => t.id == latest.id) < 5) {
        unawaited(refillWave());
      }
      history
        ..remove(latest.id)
        ..add(latest.id);
      if (history.length > 200) history.removeAt(0);
      if (!_tracksById.containsKey(latest.id)) _upsert(latest);
      // Disk writes must not hold the transport button while the audio is ready.
      // Coalesce bursts; normal lifecycle/close still flushes the full snapshot.
      _playSaveTimer?.cancel();
      _playSaveTimer = Timer(const Duration(milliseconds: 400), () {
        _playSaveTimer = null;
        if (!_closed) unawaited(save().catchError(report));
      });
      notifyListeners();
      _prefetchNext(latest);
      return true;
    } catch (e) {
      if (revision == _playRevision) {
        pendingTrack = null;
        playbackError = e.toString();
        report(e);
      }
      return false;
    }
  }

  void _prefetchNext(Track track) {
    final index = queue.indexWhere((value) => value.id == track.id);
    if (index < 0 || index + 1 >= queue.length) return;
    final candidate = queue[index + 1];
    if (candidate.kind != 'hitmox' || candidate.localPath != null) return;
    unawaited(
      catalog
          .resolve(candidate)
          .timeout(const Duration(seconds: 8))
          .then<void>((_) {}, onError: (Object _) {}),
    );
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
      playback.updateMetadata(displayTrack(track), artworkPath: path);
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
    final track = current;
    if (track?.kind == 'hitmox') catalog.invalidate(track!);
    report(error);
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
    if (!manual &&
        existing != null &&
        _advanceRevision == _playRevision &&
        _advanceWaveRevision == _waveRevision) {
      return existing;
    }
    if (manual &&
        waveActive &&
        current != null &&
        _lastSkippedRevision != _playRevision) {
      _lastSkippedRevision = _playRevision;
      final rejected = waveFeedback.recordSkip(current!);
      if (rejected != null) {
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
    _advanceRevision = _playRevision;
    _advanceWaveRevision = _waveRevision;
    final operation = _advance(manual: manual);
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
    final started = Stopwatch()..start();
    var expectedPlayRevision = _playRevision;
    if (!manual &&
        repeat == RepeatMode.one &&
        !waveFeedback.excludes(current!) &&
        _lastFailureRevision != _playRevision) {
      await _replayCurrent(expectedPlayRevision, waveRevision);
      return;
    }
    for (var refillPass = 0; refillPass < 2; refillPass++) {
      final index = queue.indexWhere(
        (t) => t.id == (pendingTrack ?? current)!.id,
      );
      var nextIndex = index;
      final step = shuffle && queue.length > 1
          ? 1 + Random().nextInt(queue.length - 1)
          : 1;
      for (var attempt = 0; attempt < queue.length; attempt++) {
        // A failing provider must not serially try a 600-song library behind a
        // single transport press. Another manual press always supersedes this.
        if ((manual && attempt >= 3) ||
            started.elapsed > const Duration(seconds: 12))
          return;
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
    if (pendingTrack == null &&
        playback.player.state.position > const Duration(seconds: 3)) {
      await playback.seek(Duration.zero);
      return;
    }
    final index = queue.indexWhere(
      (t) => t.id == (pendingTrack ?? current)!.id,
    );
    await play(
      queue[(index - 1 + queue.length) % queue.length],
      List<Track>.from(queue),
      keepWave: waveActive,
    );
  }

  void toggleShuffle() {
    shuffle = !shuffle;
    notifyListeners();
  }

  void toggleRepeat() {
    repeat = RepeatMode.values[(repeat.index + 1) % RepeatMode.values.length];
    notifyListeners();
  }

  Future<Uri> shareTrack(Track track, InternetAddress address) async {
    final stored = _tracksById[track.id] ?? track;
    if (stored.scope != 'device' && stored.scope != session?.scope) {
      throw StateError('Войдите в аккаунт владельца трека');
    }
    if (stored.localPath == null || encryptedAudio == null) {
      throw StateError('Сначала скачайте трек для офлайн');
    }
    return peerSharing.start(
      track: stored,
      source: await encryptedAudio!.source(stored),
      address: address,
    );
  }

  Future<void> receivePeerTrack(String invitation) => run(() async {
    final received = await peerSharing.receive(
      invitation,
      Directory(p.join(store.directory.path, 'peer-staging')),
      onProgress: (done, total) {
        progress = 'Получение по P2P: ${(done * 100 / total).floor()}%';
        notifyListeners();
      },
    );
    try {
      final imported = await store.importFiles([received.file.path]);
      for (final track in imported) {
        await _commitOffline(
          track.copyWith(
            title: received.title,
            artist: received.artist,
            album: received.album,
          ),
        );
      }
      storageBytes = await _storedBytes();
      await save();
    } finally {
      await received.file.parent.delete(recursive: true);
    }
  });

  Future<void> importFiles({bool zip = false}) => run(() async {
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
      await _commitOffline(track);
    }
    if (zip && imported.isNotEmpty) {
      _playlists.add(
        Playlist(
          id: 'zip:${DateTime.now().microsecondsSinceEpoch}',
          title: p.basenameWithoutExtension(result.files.single.name),
          trackIds: imported.map((t) => t.id).toSet().toList(),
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

  Future<void> _commitOffline(Track track) async {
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
        await _commitOffline(track);
      }
      if (imported.isNotEmpty) {
        _playlists.removeWhere((p) => p.id == 'torrent:${torrent.infoHash}');
        _playlists.add(
          Playlist(
            id: 'torrent:${torrent.infoHash}',
            title: torrent.title,
            trackIds: imported.map((t) => t.id).toSet().toList(),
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
      await _commitOffline(saved);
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
    if (session == null) return;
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
    _playRevision++;
    _sessionRevision++;
    _catalogRevision++;
    _torrentRevision++;
    _waveRevision++;
    _waveRetry?.cancel();
    _metadataSaveTimer?.cancel();
    _playSaveTimer?.cancel();
    torrents.dispose();
    await peerSharing.close();
    _timer?.cancel();
    _poll?.cancel();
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
