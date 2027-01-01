// Same Material deprecation info as in main.dart; not repeated per split file.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'dart:async';
import 'dart:io';
import '../controller.dart';
import '../models.dart';
import 'artwork.dart';
import 'track_swipe.dart';

String time(Duration duration) {
  final seconds = duration.inSeconds.clamp(0, 999999);
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

class PlayerBar extends StatelessWidget {
  const PlayerBar({
    required this.controller,
    this.onExpand,
    this.onSwipe,
    this.expanded = false,
    super.key,
  });
  final MusicController controller;
  final VoidCallback? onExpand;
  final ValueChanged<bool>? onSwipe;
  final bool expanded;
  @override
  Widget build(BuildContext context) {
    final track = controller.current == null
        ? null
        : controller.displayTrack(controller.current!);
    if (track == null) return const SizedBox.shrink();
    final player = controller.playback.player;
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final controls = StreamBuilder<bool>(
      stream: player.stream.playing,
      initialData: player.state.playing,
      builder: (context, snapshot) => Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            tooltip: 'Предыдущий',
            onPressed: controller.previous,
            icon: const Icon(Icons.skip_previous),
          ),
          IconButton.filled(
            tooltip: snapshot.data! ? 'Пауза' : 'Воспроизвести',
            iconSize: expanded ? 40 : 26,
            onPressed: () => controller.playback.toggle().catchError(
              (Object e) => controller.report(e),
            ),
            icon: Icon(snapshot.data! ? Icons.pause : Icons.play_arrow),
          ),
          IconButton(
            tooltip: 'Следующий',
            onPressed: controller.next,
            icon: const Icon(Icons.skip_next),
          ),
        ],
      ),
    );
    final timeline = StreamBuilder<Duration>(
      stream: player.stream.duration,
      initialData: player.state.duration,
      builder: (context, duration) => StreamBuilder<Duration>(
        stream: player.stream.position,
        initialData: player.state.position,
        builder: (context, position) {
          final max = duration.data!.inMilliseconds.toDouble();
          return Row(
            children: [
              if (expanded || wide)
                Text(
                  time(position.data!),
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              Expanded(
                child: SeekSlider(
                  key: ValueKey(controller.current?.id),
                  value: max > 0
                      ? position.data!.inMilliseconds.toDouble().clamp(0, max)
                      : 0,
                  max: max > 0 ? max : 1,
                  onChanged: max > 0
                      ? (value) => controller.playback.seek(
                          Duration(milliseconds: value.round()),
                        )
                      : null,
                ),
              ),
              if (expanded || wide)
                Text(
                  time(duration.data!),
                  style: Theme.of(context).textTheme.labelSmall,
                ),
            ],
          );
        },
      ),
    );
    if (expanded) {
      return Column(children: [timeline, const SizedBox(height: 8), controls]);
    }
    // A Slider fills any bounded height, so the bar must not inherit one.
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [bar(context, track, wide, timeline, controls)],
    );
  }

  Widget bar(
    BuildContext context,
    Track track,
    bool wide,
    Widget timeline,
    Widget controls,
  ) {
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
        child: Row(
          children: [
            Expanded(
              flex: 3,
              child: TrackSwipe(
                onMotion: onSwipe,
                controller: controller,
                child: InkWell(
                  onTap: onExpand,
                  child: Row(
                    children: [
                      _MiniCover(controller, track),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              track.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (wide)
              Expanded(
                flex: 4,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: timeline,
                ),
              ),
            controls,
          ],
        ),
      ),
    );
  }
}

// Decode only one upcoming thumbnail and reuse the exact Image.file key.
// Hold off during fast skipping so obsolete covers do not fill the work queue.
class _MiniCover extends StatefulWidget {
  const _MiniCover(this.controller, this.track);
  final MusicController controller;
  final Track track;
  @override
  State<_MiniCover> createState() => _MiniCoverState();
}

class _MiniCoverState extends State<_MiniCover> {
  Timer? timer;
  Object? scheduled;
  Object? warmed;
  String? path;
  Object keyFor(Track t) =>
      (t.scope, t.id, t.artwork, t.yandexId, t.title, t.artist, t.album);

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cache = ArtworkScope.maybeOf(context);
    final c = widget.controller;
    final width = (42 * MediaQuery.devicePixelRatioOf(context)).ceil().clamp(
      48,
      1600,
    );
    Track? next;
    if (cache != null && !c.shuffle && c.queue.length > 1) {
      final index = c.queue.indexWhere((t) => t.id == widget.track.id);
      if (index >= 0 && index + 1 < c.queue.length) {
        next = c.displayTrack(c.queue[index + 1]);
      }
    }
    final target = next;
    final key = target == null ? null : (cache, width, keyFor(target));
    if (scheduled != key) {
      timer?.cancel();
      scheduled = key;
      if (cache != null && target != null) {
        timer = Timer(const Duration(milliseconds: 300), () async {
          try {
            final file = await cache.resolveThumbnail(target);
            if (!mounted || key != scheduled || file == null) return;
            var failed = false;
            await precacheImage(
              ResizeImage(FileImage(File(file)), width: width),
              context,
              onError: (_, _) => failed = true,
            );
            if (!mounted || key != scheduled || failed) return;
            warmed = key;
            path = file;
          } catch (_) {
            // Visible artwork has its own retry UI.
          }
        });
      }
    }
    return Artwork(
      track: widget.track,
      size: 42,
      preloadedPath: warmed == (cache, width, keyFor(widget.track))
          ? path
          : null,
    );
  }
}
