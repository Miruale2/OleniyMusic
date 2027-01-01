import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:media_kit/media_kit.dart'
    show Player, Media, NativePlayer, PlayerConfiguration;

import '../models.dart';

/// Keeps the same player alive while mobile UI is in the background.
class Playback extends BaseAudioHandler with SeekHandler {
  Playback({Player? engine, bool? retainOnStop})
    : _retainOnStop = retainOnStop ?? Platform.isAndroid,
      player =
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
      player.stream.position.listen(_positionChanged, onError: _report),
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

  final bool _retainOnStop;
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
  Future<String?> Function(Track)? resolveArtwork;

  Future<String?> _initialArtwork(Track track) async {
    try {
      // Some Bluetooth receivers only read metadata on the track change.
      // Bound the wait to a local cache hit. Slow artwork is published later.
      return await resolveArtwork
          ?.call(track)
          .timeout(const Duration(milliseconds: 45), onTimeout: () => null);
    } catch (_) {
      return null;
    }
  }

  AudioSession? _session;
  int? _interrupted;

  static Future<Playback> create() async {
    final handler = Platform.isAndroid || Platform.isIOS
        ? await AudioService.init<Playback>(
            builder: Playback.new,
            config: const AudioServiceConfig(
              androidNotificationChannelId: 'dev.oleniy.music.playback',
              androidNotificationChannelName: 'Воспроизведение музыки',
              androidNotificationIcon: 'drawable/ic_stat_music',
              artDownscaleWidth: 512,
              artDownscaleHeight: 512,
              androidStopForegroundOnPause: false,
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
            if (event.begin) {
              if (handler.player.state.playing) {
                unawaited(handler.pause());
                if (event.type != AudioInterruptionType.unknown) {
                  handler._interrupted = handler._generation;
                }
              }
            } else {
              final resume = handler._interrupted == handler._generation;
              handler._interrupted = null;
              if (resume && event.type != AudioInterruptionType.unknown) {
                unawaited(handler.play());
              }
            }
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
    artUri: _artworkPath == null ? null : Uri.file(_artworkPath!),
  );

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
        final initialArtwork = _initialArtwork(track);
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
        final artworkPath = await initialArtwork;
        if (!_current(generation)) {
          await _reset();
          return;
        }
        _track = track;
        _artworkPath = artworkPath;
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

  // audio_service extrapolates position between state changes. The in-app
  // timeline still consumes every tick directly from the player.
  void _positionChanged(Duration position) {
    if (_closed || _track == null) return;
    final published = playbackState.value;
    if (published.playing != player.state.playing ||
        published.speed != player.state.rate ||
        (published.position - position).abs() >=
            const Duration(milliseconds: 500)) {
      _publish();
    }
  }

  void _publish() {
    if (_closed || _track == null) return;
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          player.state.playing ? MediaControl.pause : MediaControl.play,
          MediaControl.skipToNext,
          if (!Platform.isAndroid) MediaControl.stop,
        ],
        systemActions: const {
          MediaAction.playPause,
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
      _publish();
      if (!_current(generation)) await _reset();
    } catch (_) {
      // A temporary focus refusal must leave the paused item resumable.
      _publish();
      rethrow;
    }
  }

  @override
  Future<void> play() {
    final generation = _generation;
    return _consume(() => _serialize(() => _resume(generation)));
  }

  @override
  Future<void> click([MediaButton button = MediaButton.media]) =>
      switch (button) {
        MediaButton.media => toggle(),
        MediaButton.previous => skipToPrevious(),
        MediaButton.next => skipToNext(),
      };

  Future<void> toggle() {
    _interrupted = null;
    final generation = _generation;
    return _consume(
      () => _serialize(() async {
        if (!_current(generation)) return;
        if (player.state.playing) {
          await player.pause();
          _publish();
        } else {
          await _resume(generation);
        }
      }),
    );
  }

  @override
  Future<void> pause() {
    _interrupted = null;
    return _consume(
      () => _serialize(() async {
        if (!_closed && _track != null) {
          await player.pause();
          _publish();
        }
      }),
    );
  }

  @override
  Future<void> seek(Duration position) {
    return _consume(
      () => _serialize(() async {
        if (_closed) return;
        await player.seek(position);
        _publish();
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
    if (_retainOnStop && _track != null && !_closed) return pause();
    return releaseSession();
  }

  @override
  Future<void> onNotificationDeleted() => releaseSession();

  Future<void> releaseSession() {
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
    resolveArtwork = null;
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
