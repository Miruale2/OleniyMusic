import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' hide RepeatMode;

import 'package:url_launcher/url_launcher.dart';

import '../controller.dart';
import '../models.dart';
import 'artwork.dart';
import 'track_swipe.dart';

/// Full mobile player. Navigation callbacks belong to the presenting route.
class MobilePlayer extends StatelessWidget {
  const MobilePlayer({
    required this.controller,
    required this.onArtist,
    required this.onAlbum,
    required this.onSimilar,
    this.scrollController,
    super.key,
  });

  final MusicController controller;
  final VoidCallback onArtist;
  final VoidCallback onAlbum;
  final Future<void> Function(Track)? onSimilar;
  final ScrollController? scrollController;

  Future<void> _run(FutureOr<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      controller.report(error);
    }
  }

  Widget _button({
    required String tooltip,
    required IconData icon,
    required VoidCallback onPressed,
    bool selected = false,
  }) => IconButton(
    tooltip: tooltip,
    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
    isSelected: selected,
    onPressed: onPressed,
    icon: Icon(icon),
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final current = controller.current;
      if (current == null) {
        return const SafeArea(
          child: Center(child: Text('Выберите трек для воспроизведения')),
        );
      }
      final track = controller.displayTrack(current);
      final theme = Theme.of(context);
      return SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = math.min(constraints.maxWidth, 560.0);
            final cover = math.min(width - 48, 360.0).clamp(48.0, 360.0);
            return TrackSwipe(
              moveChild: false,
              controller: controller,
              child: Align(
                alignment: Alignment.topCenter,
                child: SizedBox(
                  width: width,
                  child: SingleChildScrollView(
                    key: const ValueKey('mobile-player-scroll'),
                    padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                    controller: scrollController,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Center(
                          child: SwipeMotion(
                            child: Artwork(
                              track: track,
                              size: cover,
                              highQuality: true,
                            ),
                          ),
                        ),
                        const SizedBox(height: 24),
                        Semantics(
                          header: true,
                          child: Text(
                            track.title,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.headlineSmall,
                          ),
                        ),
                        TextButton(
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          onPressed: () => _run(onArtist),
                          child: Text(
                            track.artist,
                            textAlign: TextAlign.center,
                          ),
                        ),
                        if (track.album.isNotEmpty)
                          TextButton(
                            style: TextButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            onPressed: () => _run(onAlbum),
                            child: Text(
                              track.album,
                              textAlign: TextAlign.center,
                            ),
                          ),
                        const SizedBox(height: 8),
                        _timeline(),
                        const SizedBox(height: 8),
                        Wrap(
                          alignment: WrapAlignment.center,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 16,
                          runSpacing: 8,
                          children: [
                            _button(
                              tooltip: 'Предыдущий трек',
                              icon: Icons.skip_previous_rounded,
                              onPressed: () => _run(controller.previous),
                            ),
                            StreamBuilder<bool>(
                              stream: controller.playback.player.stream.playing,
                              initialData:
                                  controller.playback.player.state.playing,
                              builder: (context, snapshot) {
                                final playing = snapshot.data ?? false;
                                return IconButton.filled(
                                  tooltip: playing ? 'Пауза' : 'Воспроизвести',
                                  iconSize: 40,
                                  constraints: const BoxConstraints(
                                    minWidth: 80,
                                    minHeight: 80,
                                  ),
                                  onPressed: () =>
                                      _run(controller.playback.toggle),
                                  icon: Icon(
                                    playing
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                  ),
                                );
                              },
                            ),
                            _button(
                              tooltip: 'Следующий трек',
                              icon: Icons.skip_next_rounded,
                              onPressed: () => _run(controller.next),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 16,
                          runSpacing: 8,
                          children: [
                            _button(
                              tooltip: 'Перемешать',
                              icon: Icons.shuffle,
                              selected: controller.shuffle,
                              onPressed: () => _run(controller.toggleShuffle),
                            ),
                            _button(
                              tooltip: track.liked
                                  ? 'Убрать из избранного'
                                  : 'В избранное',
                              icon: track.liked
                                  ? Icons.favorite
                                  : Icons.favorite_outline,
                              selected: track.liked,
                              onPressed: () =>
                                  _run(() => controller.favorite(track)),
                            ),
                            _button(
                              tooltip: switch (controller.repeat) {
                                RepeatMode.off => 'Повтор выключен',
                                RepeatMode.all => 'Повтор очереди',
                                RepeatMode.one => 'Повтор трека',
                              },
                              icon: controller.repeat == RepeatMode.one
                                  ? Icons.repeat_one
                                  : Icons.repeat,
                              selected: controller.repeat != RepeatMode.off,
                              onPressed: () => _run(controller.toggleRepeat),
                            ),
                          ],
                        ),
                        if (kIsWeb ||
                            defaultTargetPlatform != TargetPlatform.android)
                          _volume(),
                        if (controller.playbackError case final String error)
                          Semantics(
                            liveRegion: true,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                error,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: theme.colorScheme.error,
                                ),
                              ),
                            ),
                          ),
                        if (controller.playbackError?.contains('HTTP 403') ==
                                true &&
                            track.providerName == 'YouTube Music' &&
                            track.providerLink != null)
                          OutlinedButton.icon(
                            icon: const Icon(Icons.open_in_new),
                            label: const Text('Открыть в YouTube Music'),
                            onPressed: () => _run(() async {
                              if (!await launchUrl(
                                track.providerLink!,
                                mode: LaunchMode.externalApplication,
                              )) {
                                throw StateError(
                                  'Не удалось открыть YouTube Music',
                                );
                              }
                            }),
                          ),
                        const SizedBox(height: 16),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          onPressed: () => _run(() => _showQueue(context)),
                          icon: const Icon(Icons.queue_music),
                          label: const Text('Очередь'),
                        ),
                        const SizedBox(height: 8),
                        if (controller.waveActive || controller.waveLoading)
                          Semantics(
                            liveRegion: true,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                controller.waveLoading
                                    ? 'Подбираем треки…'
                                    : controller.waveStatus ??
                                          controller.waveTitle,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodySmall,
                              ),
                            ),
                          ),
                        FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          onPressed: onSimilar == null || controller.waveLoading
                              ? null
                              : () => _run(() => onSimilar!(track)),
                          icon: const Icon(Icons.auto_awesome),
                          label: const Text(
                            'В духе трека',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );
    },
  );

  Widget _timeline() {
    final player = controller.playback.player;
    return StreamBuilder<Duration>(
      stream: player.stream.duration,
      initialData: player.state.duration,
      builder: (context, duration) => StreamBuilder<Duration>(
        stream: player.stream.position,
        initialData: player.state.position,
        builder: (context, position) => StreamBuilder<Duration>(
          stream: player.stream.buffer,
          initialData: player.state.buffer,
          builder: (context, buffer) {
            final max = math.max(
              0.0,
              (duration.data ?? Duration.zero).inMilliseconds.toDouble(),
            );
            final value = (position.data ?? Duration.zero).inMilliseconds
                .toDouble()
                .clamp(0.0, max);
            final buffered = (buffer.data ?? Duration.zero).inMilliseconds
                .toDouble()
                .clamp(value, max);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SeekSlider(
                  key: ValueKey(controller.current?.id),
                  semanticFormatterCallback: (value) =>
                      _time(Duration(milliseconds: value.round())),
                  label: _time(Duration(milliseconds: value.round())),
                  value: value,
                  secondaryTrackValue: max > 0 ? buffered : null,
                  max: max > 0 ? max : 1,
                  onChanged: max > 0
                      ? (value) => _run(
                          () => controller.playback.seek(
                            Duration(milliseconds: value.round()),
                          ),
                        )
                      : null,
                ),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 12,
                  children: [
                    Text(_time(Duration(milliseconds: value.round()))),
                    Text(_time(Duration(milliseconds: max.round()))),
                  ],
                ),
                StreamBuilder<bool>(
                  stream: player.stream.buffering,
                  initialData: player.state.buffering,
                  builder: (context, snapshot) => Semantics(
                    liveRegion: true,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        snapshot.data == true
                            ? 'Загрузка…'
                            : 'В буфере ${_time(Duration(milliseconds: buffered.round()))}',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _volume() {
    final player = controller.playback.player;
    return StreamBuilder<double>(
      stream: player.stream.volume,
      initialData: player.state.volume,
      builder: (context, snapshot) => Row(
        children: [
          const Icon(Icons.volume_down),
          Expanded(
            child: Slider(
              semanticFormatterCallback: (value) =>
                  'Громкость ${value.round()}%',
              value: (snapshot.data ?? 100).clamp(0, 100),
              max: 100,
              onChanged: (value) => _run(() => player.setVolume(value)),
            ),
          ),
          const Icon(Icons.volume_up),
        ],
      ),
    );
  }

  Future<void> _showQueue(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) => FractionallySizedBox(
      heightFactor: .75,
      child: SafeArea(
        top: false,
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final queue = List<Track>.of(controller.queue);
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            'Очередь · ${queue.length}',
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Закрыть очередь',
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 48,
                        ),
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: queue.isEmpty
                      ? const Center(child: Text('Очередь пуста'))
                      : ListView.builder(
                          key: const ValueKey('mobile-player-queue'),
                          itemCount: queue.length,
                          itemBuilder: (context, index) {
                            final item = controller.displayTrack(queue[index]);
                            final selected = item.id == controller.current?.id;
                            return ListTile(
                              minVerticalPadding: 12,
                              selected: selected,
                              leading: Icon(
                                selected ? Icons.graphic_eq : Icons.music_note,
                                semanticLabel: selected
                                    ? 'Сейчас играет'
                                    : null,
                              ),
                              title: Text(item.title),
                              subtitle: Text(item.artist),
                              onTap: () {
                                final snapshot = List<Track>.of(queue);
                                Navigator.pop(context);
                                unawaited(
                                  _run(() async {
                                    await controller.play(
                                      item,
                                      snapshot,
                                      keepWave: controller.waveActive,
                                    );
                                  }),
                                );
                              },
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

String _time(Duration duration) {
  final seconds = math.max(0, duration.inSeconds);
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}
