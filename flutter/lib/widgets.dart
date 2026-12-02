import 'package:flutter/material.dart';

/// UI components intentionally depend on values/callbacks, not app models,
/// networking, persistence, or an audio plugin. The caller owns playback state.

String formatMusicTime(Duration duration) {
  final seconds = duration.inSeconds.clamp(0, 1 << 53);
  final minutes = seconds ~/ 60;
  return '$minutes:${(seconds % 60).toString().padLeft(2, '0')}';
}

OutlinedBorder _shape(BuildContext context) {
  final shape = Theme.of(context).cardTheme.shape;
  return shape is OutlinedBorder
      ? shape
      : RoundedRectangleBorder(borderRadius: BorderRadius.circular(20));
}

/// Pass [image] for authenticated network images or local/offline artwork.
/// Public artwork URLs can be provided directly via [imageUrl].
class TrackArtwork extends StatelessWidget {
  const TrackArtwork({
    super.key,
    this.imageUrl,
    this.image,
    this.size = 56,
    this.label = 'Обложка трека',
  });

  final String? imageUrl;
  final ImageProvider<Object>? image;
  final double size;
  final String label;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final provider =
        image ??
        (imageUrl?.trim().isNotEmpty == true
            ? NetworkImage(imageUrl!.trim())
            : null);
    final fallback = ColoredBox(
      color: colors.primaryContainer,
      child: Center(
        child: Icon(
          Icons.music_note_rounded,
          color: colors.onPrimaryContainer,
          size: size * .42,
        ),
      ),
    );
    return Semantics(
      image: true,
      label: label,
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: size,
          child: ClipPath(
            clipper: ShapeBorderClipper(shape: _shape(context)),
            child: provider == null
                ? fallback
                : Image(
                    image: provider,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => fallback,
                    loadingBuilder: (_, child, progress) =>
                        progress == null ? child : fallback,
                  ),
          ),
        ),
      ),
    );
  }
}

class TrackCard extends StatelessWidget {
  const TrackCard({
    super.key,
    required this.title,
    required this.artist,
    this.artworkUrl,
    this.artwork,
    this.duration = Duration.zero,
    this.isPlaying = false,
    this.isLiked = false,
    this.isOffline = false,
    this.status = 'ready',
    this.onTap,
    this.onLike,
    this.onArtistTap,
    this.onMore,
  });

  final String title;
  final String artist;
  final String? artworkUrl;
  final ImageProvider<Object>? artwork;
  final Duration duration;
  final bool isPlaying;
  final bool isLiked;
  final bool isOffline;

  /// Backend statuses include ready/failed and intermediate processing states.
  final String status;
  final VoidCallback? onTap;
  final VoidCallback? onLike;
  final VoidCallback? onArtistTap;
  final VoidCallback? onMore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ready = status == 'ready';
    final subtitle = ready
        ? artist
        : status == 'failed'
        ? 'Ошибка обработки'
        : 'Обработка аудио';
    return Card(
      color: isPlaying ? colors.primaryContainer : null,
      child: InkWell(
        customBorder: _shape(context),
        onTap: ready ? onTap : null,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 360;
              return Row(
                children: [
                  TrackArtwork(
                    imageUrl: artworkUrl,
                    image: artwork,
                    label: 'Обложка: $title',
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            color: isPlaying
                                ? colors.onPrimaryContainer
                                : colors.onSurface,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (onArtistTap != null && ready)
                          TextButton(
                            onPressed: onArtistTap,
                            style: TextButton.styleFrom(
                              alignment: AlignmentDirectional.centerStart,
                              padding: EdgeInsets.zero,
                              minimumSize: const Size(48, 48),
                              foregroundColor: isPlaying
                                  ? colors.onPrimaryContainer
                                  : colors.onSurfaceVariant,
                            ),
                            child: Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          )
                        else
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: isPlaying
                                  ? colors.onPrimaryContainer
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                        if (isOffline)
                          Text(
                            'Доступен офлайн',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: isPlaying
                                  ? colors.onPrimaryContainer
                                  : colors.primary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (!compact && duration > Duration.zero) ...[
                    const SizedBox(width: 8),
                    Text(
                      formatMusicTime(duration),
                      style: theme.textTheme.labelMedium,
                    ),
                  ],
                  if (onLike != null)
                    IconButton(
                      tooltip: isLiked ? 'Убрать из избранного' : 'В избранное',
                      onPressed: onLike,
                      isSelected: isLiked,
                      selectedIcon: const Icon(Icons.favorite_rounded),
                      icon: const Icon(Icons.favorite_border_rounded),
                      color: isPlaying
                          ? colors.onPrimaryContainer
                          : colors.primary,
                    ),
                  if (onMore != null)
                    IconButton(
                      tooltip: 'Действия с треком',
                      onPressed: onMore,
                      icon: const Icon(Icons.more_vert),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Controlled seek bar; drag position remains local until the user releases it.
/// Parent playback ticks do not move the thumb while it is being dragged.
class PlaybackProgress extends StatefulWidget {
  const PlaybackProgress({
    super.key,
    required this.position,
    required this.duration,
    this.onSeek,
    this.trackKey,
  });

  final Duration position;
  final Duration duration;
  final ValueChanged<Duration>? onSeek;
  final Object? trackKey;

  @override
  State<PlaybackProgress> createState() => _PlaybackProgressState();
}

class _PlaybackProgressState extends State<PlaybackProgress> {
  double? _dragMs;

  @override
  void didUpdateWidget(covariant PlaybackProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trackKey != widget.trackKey ||
        oldWidget.duration != widget.duration ||
        widget.onSeek == null) {
      _dragMs = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final durationMs = widget.duration.inMilliseconds.clamp(0, 1 << 53);
    final max = durationMs > 0 ? durationMs.toDouble() : 1.0;
    final position = (_dragMs ?? widget.position.inMilliseconds.toDouble())
        .clamp(0.0, durationMs.toDouble())
        .toDouble();
    final canSeek = durationMs > 0 && widget.onSeek != null;
    final textStyle = Theme.of(context).textTheme.labelSmall;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Slider(
          value: position,
          max: max,
          label: formatMusicTime(Duration(milliseconds: position.round())),
          semanticFormatterCallback: (value) =>
              'Позиция ${formatMusicTime(Duration(milliseconds: value.round()))}',
          onChanged: canSeek
              ? (value) => setState(() => _dragMs = value)
              : null,
          onChangeEnd: canSeek
              ? (value) {
                  setState(() => _dragMs = null);
                  widget.onSeek!(Duration(milliseconds: value.round()));
                }
              : null,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                formatMusicTime(Duration(milliseconds: position.round())),
                style: textStyle,
              ),
              Text(formatMusicTime(widget.duration), style: textStyle),
            ],
          ),
        ),
      ],
    );
  }
}

class MiniPlayer extends StatelessWidget {
  const MiniPlayer({
    super.key,
    required this.title,
    required this.artist,
    required this.isPlaying,
    this.artworkUrl,
    this.artwork,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.isBuffering = false,
    this.onOpen,
    this.onToggle,
    this.onNext,
  });

  final String title;
  final String artist;
  final String? artworkUrl;
  final ImageProvider<Object>? artwork;
  final Duration position;
  final Duration duration;
  final bool isPlaying;
  final bool isBuffering;
  final VoidCallback? onOpen;
  final VoidCallback? onToggle;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final progress = duration.inMilliseconds > 0
        ? (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    return Card(
      child: InkWell(
        customBorder: _shape(context),
        onTap: onOpen,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  TrackArtwork(imageUrl: artworkUrl, image: artwork, size: 48),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall,
                        ),
                        Text(
                          artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  _PlayButton(
                    isPlaying: isPlaying,
                    isBuffering: isBuffering,
                    onPressed: onToggle,
                  ),
                  if (onNext != null)
                    IconButton(
                      tooltip: 'Следующий трек',
                      onPressed: onNext,
                      icon: const Icon(Icons.skip_next_rounded),
                    ),
                ],
              ),
            ),
            LinearProgressIndicator(
              value: progress,
              minHeight: 3,
              semanticsLabel: 'Воспроизведено',
              semanticsValue: '${(progress * 100).round()}%',
            ),
          ],
        ),
      ),
    );
  }
}

/// Full player content; put inside a Scaffold/SafeArea. Uses a two-column
/// layout above 650 logical pixels and scrolls on short screens.
class PlayerPanel extends StatelessWidget {
  const PlayerPanel({
    super.key,
    required this.title,
    required this.artist,
    required this.isPlaying,
    this.trackKey,
    this.artworkUrl,
    this.artwork,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.isBuffering = false,
    this.isLiked = false,
    this.shuffle = false,
    this.repeat = false,
    this.error,
    this.onToggle,
    this.onPrevious,
    this.onNext,
    this.onSeek,
    this.onLike,
    this.onShuffle,
    this.onRepeat,
    this.onQueue,
  });

  final String title;
  final String artist;
  final Object? trackKey;
  final String? artworkUrl;
  final ImageProvider<Object>? artwork;
  final Duration position;
  final Duration duration;
  final bool isPlaying;
  final bool isBuffering;
  final bool isLiked;
  final bool shuffle;
  final bool repeat;
  final String? error;
  final VoidCallback? onToggle;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final ValueChanged<Duration>? onSeek;
  final VoidCallback? onLike;
  final VoidCallback? onShuffle;
  final VoidCallback? onRepeat;
  final VoidCallback? onQueue;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final controls = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: theme.textTheme.headlineSmall),
        const SizedBox(height: 8),
        Text(artist, style: theme.textTheme.titleMedium),
        const SizedBox(height: 24),
        PlaybackProgress(
          trackKey: trackKey ?? (title, artist),
          position: position,
          duration: duration,
          onSeek: onSeek,
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: 'Предыдущий трек',
              onPressed: onPrevious,
              icon: const Icon(Icons.skip_previous_rounded, size: 32),
            ),
            const SizedBox(width: 20),
            _PlayButton(
              isPlaying: isPlaying,
              isBuffering: isBuffering,
              onPressed: onToggle,
              large: true,
            ),
            const SizedBox(width: 20),
            IconButton(
              tooltip: 'Следующий трек',
              onPressed: onNext,
              icon: const Icon(Icons.skip_next_rounded, size: 32),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 12,
          children: [
            if (onLike != null)
              IconButton(
                tooltip: isLiked ? 'Убрать из избранного' : 'В избранное',
                isSelected: isLiked,
                onPressed: onLike,
                selectedIcon: const Icon(Icons.favorite_rounded),
                icon: const Icon(Icons.favorite_border_rounded),
              ),
            if (onShuffle != null)
              IconButton(
                tooltip: shuffle ? 'Выключить перемешивание' : 'Перемешать',
                isSelected: shuffle,
                onPressed: onShuffle,
                icon: const Icon(Icons.shuffle_rounded),
              ),
            if (onRepeat != null)
              IconButton(
                tooltip: repeat ? 'Выключить повтор очереди' : 'Повтор очереди',
                isSelected: repeat,
                onPressed: onRepeat,
                icon: const Icon(Icons.repeat_rounded),
              ),
            if (onQueue != null)
              IconButton(
                tooltip: 'Очередь воспроизведения',
                onPressed: onQueue,
                icon: const Icon(Icons.queue_music_rounded),
              ),
          ],
        ),
        if (error?.isNotEmpty == true)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Semantics(
              liveRegion: true,
              child: Text(
                error!,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth > 650;
        final coverWidth =
            (wide ? (constraints.maxWidth - 80) / 2 : constraints.maxWidth - 40)
                .clamp(0.0, 420.0)
                .toDouble();
        final cover = TrackArtwork(
          imageUrl: artworkUrl,
          image: artwork,
          size: coverWidth,
          label: 'Обложка: $title',
        );
        return SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(child: Center(child: cover)),
                    const SizedBox(width: 40),
                    Expanded(child: controls),
                  ],
                )
              : Column(
                  children: [
                    Center(child: cover),
                    const SizedBox(height: 28),
                    controls,
                  ],
                ),
        );
      },
    );
  }
}

class _PlayButton extends StatelessWidget {
  const _PlayButton({
    required this.isPlaying,
    required this.isBuffering,
    required this.onPressed,
    this.large = false,
  });

  final bool isPlaying;
  final bool isBuffering;
  final VoidCallback? onPressed;
  final bool large;

  @override
  Widget build(BuildContext context) {
    return IconButton.filled(
      tooltip: isBuffering
          ? 'Загрузка аудио'
          : (isPlaying ? 'Пауза' : 'Слушать'),
      onPressed: onPressed,
      iconSize: large ? 36 : 24,
      style: IconButton.styleFrom(
        minimumSize: Size.square(large ? 72 : 48),
        shape: _shape(context),
      ),
      icon: isBuffering
          ? SizedBox.square(
              dimension: large ? 30 : 22,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: onPressed == null
                    ? Theme.of(context).colorScheme.onSurfaceVariant
                    : Theme.of(context).colorScheme.onPrimary,
                semanticsLabel: 'Загрузка аудио',
              ),
            )
          : Icon(isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded),
    );
  }
}

/// Shared empty/error state for library, search, playlists, or imports.
class MusicEmptyState extends StatelessWidget {
  const MusicEmptyState({
    super.key,
    required this.title,
    required this.message,
    this.icon = Icons.library_music_rounded,
    this.actionLabel,
    this.onAction,
  });

  final String title;
  final String message;
  final IconData icon;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: theme.colorScheme.primary),
            const SizedBox(height: 16),
            Text(
              title,
              style: theme.textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(message, textAlign: TextAlign.center),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 20),
              FilledButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}
