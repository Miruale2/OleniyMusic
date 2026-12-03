import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/painting.dart' show Color;
import 'package:media_kit/media_kit.dart' show Player, Media;

import '../models.dart';
import 'android_widget.dart';

/// Keeps the same player alive while mobile UI is in the background.
class Playback extends BaseAudioHandler with SeekHandler {
  Playback({Player? player, this.idleTimeout = const Duration(minutes: 10)})
    : player = player ?? Player() {
    _subscriptions.add(
      this.player.stream.playing.listen((playing) {
        _publish();
        _syncWidget();
        _idleTimer?.cancel();
        if (!playing && _track != null) {
          _idleTimer = Timer(idleTimeout, () {
            if (!this.player.state.playing) unawaited(stop());
          });
        }
      }, onError: _report),
    );
    _subscriptions.add(
      this.player.stream.position.listen((_) => _publish(), onError: _report),
    );
    _subscriptions.add(
      this.player.stream.buffering.listen((_) => _publish(), onError: _report),
    );
    _subscriptions.add(
      this.player.stream.completed.listen((completed) {
        if (completed && !_closed && _trackGeneration == _generation) {
          unawaited(_consume(() async => onCompleted?.call()));
        }
      }, onError: _report),
    );
    _subscriptions.add(
      this.player.stream.duration.listen((duration) {
        if (!_closed && _track != null) {
          mediaItem.add(_item(_track!, duration));
        }
      }, onError: _report),
    );
  }

  final Player player;
  final Duration idleTimeout;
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
  Timer? _idleTimer;
  void _syncWidget() => unawaited(
    AndroidWidget.publish(
      title: _track?.title ?? '',
      artist: _track?.artist ?? '',
      playing: player.state.playing && _track != null,
      artwork: _artworkPath,
    ),
  );

  static Future<Playback> create() async {
    final handler = Platform.isAndroid || Platform.isIOS
        ? await AudioService.init<Playback>(
            builder: Playback.new,
            config: const AudioServiceConfig(
              androidNotificationChannelId: 'dev.oleniy.music.playback',
              androidNotificationChannelName: 'Воспроизведение музыки',
              androidNotificationOngoing: false,
              androidStopForegroundOnPause: true,
              androidNotificationIcon: 'drawable/ic_stat_music',
              notificationColor: Color(0xff698456),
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
    handler._syncWidget();
    handler._subscriptions.add(
      AudioService.notificationClicked.listen((clicked) {
        if (clicked) AndroidWidget.onOpenPlayer?.call();
      }),
    );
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
        _track = track;
        _idleTimer?.cancel();
        _artworkPath = null;
        mediaItem.add(_item(track, Duration(milliseconds: track.durationMs)));
        await player.open(media);
        if (!_current(generation)) {
          await _reset();
          return;
        }
        _trackGeneration = generation;
        _publish();
        _syncWidget();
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
    _syncWidget();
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
        processingState: _track == null
            ? AudioProcessingState.idle
            : player.state.completed
            ? AudioProcessingState.completed
            : player.state.buffering
            ? AudioProcessingState.buffering
            : AudioProcessingState.ready,
        playing: _track != null && player.state.playing,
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
    player.stop,
    () async {
      _idleTimer?.cancel();
      _track = null;
      _artworkPath = null;
      _trackGeneration = null;
      mediaItem.add(null);
      _syncWidget();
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
    _idleTimer?.cancel();
    onStop?.call();
    ++_generation;
    if (_closed) return _closing ?? Future<void>.value();
    return _consume(() => _serialize(_reset));
  }

  @override
  Future<void> onNotificationDeleted() => stop();

  @override
  Future<void> onTaskRemoved() async {
    if (!player.state.playing) await stop();
  }

  Future<void> close() {
    if (_closing != null) return _closing!;
    _closed = true;
    _idleTimer?.cancel();
    ++_generation;
    onNext = null;
    onCompleted = null;
    onStop = null;
    onPrevious = null;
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
