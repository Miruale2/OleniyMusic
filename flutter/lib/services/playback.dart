import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:media_kit/media_kit.dart'
    show Player, Media, NativePlayer, PlayerConfiguration;

import '../models.dart';

/// Keeps the same player alive while mobile UI is in the background.
class Playback extends BaseAudioHandler with SeekHandler {
  Playback({Player? engine})
    : player =
          engine ??
          Player(
            configuration: const PlayerConfiguration(
              bufferSize: 4 * 1024 * 1024,
            ),
          ) {
    _subscriptions.add(
      player.stream.playlist.listen((value) {
        final prepared = _prepared;
        if (!_closed &&
            prepared != null &&
            value.index == 1 &&
            value.medias.length > 1 &&
            value.medias[1].uri == prepared.source) {
          final callback = onPreparedTransition;
          if (callback != null && !_announcedPrepared) {
            _announcedPrepared = true;
            unawaited(_consume(() => callback(prepared.track)));
          }
        }
      }, onError: _report),
    );
    _subscriptions.add(
      player.stream.playing.listen((_) => _publish(), onError: _report),
    );
    _subscriptions.add(
      player.stream.position.listen((_) => _publish(), onError: _report),
    );
    _subscriptions.add(
      player.stream.buffering.listen((_) => _publish(), onError: _report),
    );
    _subscriptions.add(
      player.stream.completed.listen((completed) {
        // mpv can report EOF for the current item before its playlist event.
        // With a queued successor the native engine owns that transition;
        // advancing the controller here would skip/reopen it.
        if (completed &&
            !_closed &&
            _prepared == null &&
            _trackGeneration == _generation) {
          unawaited(_consume(() async => onCompleted?.call()));
        }
      }, onError: _report),
    );
    _subscriptions.add(
      player.stream.duration.listen((duration) {
        if (!_closed && _track != null) {
          mediaItem.add(_item(_track!, duration));
        }
      }, onError: _report),
    );
  }

  final Player player;
  Future<void> Function(Track)? onPreparedTransition;
  _PreparedMedia? _prepared;
  bool _announcedPrepared = false;
  bool _configuredBuffer = false;

  Future<void> _configureBuffer() async {
    if (_configuredBuffer) return;
    _configuredBuffer = true;
    final native = player.platform;
    if (native is NativePlayer) {
      for (final entry in const {
        'cache-on-disk': 'no',
        'cache-secs': '10',
        'demuxer-readahead-secs': '10',
        'prefetch-playlist': 'yes',
        'gapless-audio': 'yes',
        'keep-open': 'no',
      }.entries) {
        try {
          await native.setProperty(entry.key, entry.value);
        } catch (_) {}
      }
    }
  }

  Future<void> prepareNext(
    Track track,
    String source, {
    Map<String, String> headers = const {},
  }) {
    final generation = _generation;
    return _serialize(() async {
      if (!_current(generation) || _track == null) return;
      if (_prepared?.track.id == track.id && _prepared?.source == source)
        return;
      _prepared = null;
      // Keep exactly the playing item plus one lookahead, no unbounded playlist.
      final index = player.state.playlist.index;
      for (var i = player.state.playlist.medias.length - 1; i >= 0; i--) {
        if (i != index) await player.remove(i);
      }
      if (!_current(generation)) return;
      final media = Media(source, httpHeaders: Map.of(headers));
      _prepared = _PreparedMedia(track, media.uri);
      _announcedPrepared = false;
      try {
        await player.add(media);
      } catch (_) {
        _prepared = null;
        _announcedPrepared = false;
        rethrow;
      }
    });
  }

  Future<void> clearPrepared() {
    _prepared = null;
    _announcedPrepared = false;
    return _serialize(() async {
      if (_closed) return;
      final index = player.state.playlist.index;
      for (var i = player.state.playlist.medias.length - 1; i >= 0; i--) {
        if (i != index) await player.remove(i);
      }
    });
  }

  final List<StreamSubscription<dynamic>> _subscriptions = [];
  void Function(Object)? onError;
  Future<void> _pending = Future<void>.value();
  Future<void>? _closing;
  int _generation = 0;
  int? _trackGeneration;
  bool _closed = false;

  Future<void> Function()? onNext;
  Future<void> Function()? onCompleted;
  void Function()? onStop;
  Future<void> Function()? onPrevious;
  Track? _track;
  String? _artworkPath;
  AudioSession? _session;

  static Future<Playback> create() async {
    final handler = Platform.isAndroid || Platform.isIOS
        ? await AudioService.init<Playback>(
            builder: Playback.new,
            config: const AudioServiceConfig(
              androidNotificationChannelId: 'dev.oleniy.music.playback',
              androidNotificationChannelName: 'Воспроизведение музыки',
              androidNotificationIcon: 'drawable/ic_stat_music',
              androidNotificationOngoing: true,
              androidStopForegroundOnPause: true,
            ),
          )
        : Playback();
    try {
      if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
        handler._session = await AudioSession.instance;
        await handler._session!.configure(
          const AudioSessionConfiguration.music(),
        );
        handler._subscriptions.add(
          handler._session!.interruptionEventStream.listen((event) {
            if (event.begin) unawaited(handler.pause());
          }, onError: handler._report),
        );
        handler._subscriptions.add(
          handler._session!.becomingNoisyEventStream.listen((_) {
            unawaited(handler.pause());
          }, onError: handler._report),
        );
      }
    } catch (_) {
      try {
        await handler.close();
      } catch (_) {
        // Preserve the initialization error after attempting all cleanup.
      }
      rethrow;
    }
    return handler;
  }

  MediaItem _item(Track track, Duration duration) => MediaItem(
    id: track.id,
    title: track.title,
    artist: track.artist,
    album: track.album,
    duration: duration,
    artUri: _artworkPath == null
        ? _artUri(track.artwork)
        : Uri.file(_artworkPath!),
  );

  Uri? _artUri(String? value) {
    final uri = Uri.tryParse(value ?? '');
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return null;
    }
    return uri;
  }

  Future<void> open(
    Track track,
    String source, {
    Map<String, String> headers = const {},
  }) {
    final generation = ++_generation;
    final media = Media(source, httpHeaders: Map<String, String>.of(headers));
    return _serialize(() async {
      if (!_current(generation)) return;
      try {
        final active = await _session?.setActive(true) ?? true;
        // stop/close/new open can arrive while audio focus is being acquired.
        if (!_current(generation)) {
          await _reset();
          return;
        }
        if (!active) throw StateError('Аудиовыход занят другим приложением');
        await _configureBuffer();
        final prepared = _prepared;
        final usePrepared =
            prepared?.track.id == track.id &&
            prepared?.source == media.uri &&
            player.state.playlist.medias.length > 1;
        _track = track;
        _artworkPath = null;
        mediaItem.add(_item(track, Duration(milliseconds: track.durationMs)));
        _prepared = null;
        if (usePrepared) {
          if (player.state.playlist.index != 1) await player.jump(1);
          if (!player.state.playing) await player.play();
        } else {
          await player.open(media);
        }
        if (!_current(generation)) {
          await _reset();
          return;
        }
        _trackGeneration = generation;
        _publish();
      } catch (_) {
        // Do not let cleanup hide the error returned to the controller.
        await _consume(_reset);
        rethrow;
      }
    });
  }

  /// Use the same verified local image as the UI for lock-screen controls.
  void updateMetadata(Track track, {String? artworkPath}) {
    if (_closed || _track?.id != track.id) return;
    _track = track;
    _artworkPath = artworkPath ?? _artworkPath;
    mediaItem.add(_item(track, player.state.duration));
  }

  void _publish() {
    if (_closed) return;
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          player.state.playing ? MediaControl.pause : MediaControl.play,
          MediaControl.skipToNext,
          MediaControl.stop,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: player.state.buffering
            ? AudioProcessingState.buffering
            : _track == null
            ? AudioProcessingState.idle
            : AudioProcessingState.ready,
        playing: player.state.playing,
        updatePosition: player.state.position,
        bufferedPosition: player.state.buffer,
        speed: player.state.rate,
      ),
    );
  }

  bool _current(int generation) => !_closed && generation == _generation;

  Future<void> _serialize(Future<void> Function() action) {
    final result = _pending.then((_) => action());
    // A failed operation must not poison the remaining queue.
    _pending = result.catchError((Object _) {});
    return result;
  }

  void _report(Object error, [StackTrace? stackTrace]) {
    try {
      onError?.call(error);
    } catch (_) {
      // Reporting must not produce another unhandled asynchronous error.
    }
  }

  Future<void> _consume(Future<void> Function() action) async {
    try {
      await action();
    } catch (error, stackTrace) {
      _report(error, stackTrace);
    }
  }

  Future<void> _resume(int generation) async {
    if (!_current(generation) || _track == null) return;
    try {
      final active = await _session?.setActive(true) ?? true;
      if (!_current(generation)) {
        await _reset();
        return;
      }
      if (!active) throw StateError('Аудиовыход занят другим приложением');
      await player.play();
      if (!_current(generation)) await _reset();
    } catch (_) {
      await _consume(_reset);
      rethrow;
    }
  }

  @override
  Future<void> play() {
    final generation = _generation;
    return _consume(() => _serialize(() => _resume(generation)));
  }

  Future<void> toggle() {
    final generation = _generation;
    return _consume(
      () => _serialize(() async {
        if (!_current(generation)) return;
        if (player.state.playing) {
          await player.pause();
        } else {
          await _resume(generation);
        }
      }),
    );
  }

  @override
  Future<void> pause() {
    return _consume(
      () => _serialize(() async {
        if (!_closed) await player.pause();
      }),
    );
  }

  @override
  Future<void> seek(Duration position) {
    return _consume(
      () => _serialize(() async {
        if (!_closed) await player.seek(position);
      }),
    );
  }

  @override
  Future<void> skipToNext() => _consume(() async {
    if (!_closed) await onNext?.call();
  });

  @override
  Future<void> skipToPrevious() => _consume(() async {
    if (!_closed) await onPrevious?.call();
  });

  // Always attempt every cleanup step, retaining the first error for callers.
  Future<void> _cleanup(List<Future<void> Function()> actions) async {
    Object? failure;
    StackTrace? trace;
    for (final action in actions) {
      try {
        await action();
      } catch (error, stackTrace) {
        failure ??= error;
        trace ??= stackTrace;
      }
    }
    if (failure != null) Error.throwWithStackTrace(failure, trace!);
  }

  Future<void> _reset() => _cleanup([
    () async {
      _prepared = null;
      _announcedPrepared = false;
    },
    player.stop,
    () async {
      _track = null;
      _artworkPath = null;
      _trackGeneration = null;
      mediaItem.add(null);
      playbackState.add(
        PlaybackState(
          processingState: AudioProcessingState.idle,
          playing: false,
        ),
      );
    },
    () async {
      await _session?.setActive(false);
    },
    () => super.stop(),
  ]);

  @override
  Future<void> stop() {
    onStop?.call();
    ++_generation;
    if (_closed) return _closing ?? Future<void>.value();
    return _consume(() => _serialize(_reset));
  }

  Future<void> close() {
    if (_closing != null) return _closing!;
    _closed = true;
    ++_generation;
    onNext = null;
    onCompleted = null;
    onStop = null;
    onPrevious = null;
    onPreparedTransition = null;
    return _closing = _serialize(() async {
      try {
        await _cleanup([
          // Stop SeekHandler's continuous seek loop as well as native streams.
          () => super.seekForward(false),
          () => super.seekBackward(false),
          for (final subscription in _subscriptions) subscription.cancel,
          _reset,
          player.dispose,
        ]);
      } finally {
        _subscriptions.clear();
        _session = null;
        onError = null;
      }
    });
  }
}

class _PreparedMedia {
  const _PreparedMedia(this.track, this.source);
  final Track track;
  final String source;
}
