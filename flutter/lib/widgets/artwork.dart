import 'dart:io';

import 'package:flutter/material.dart';

import '../models.dart';
import '../services/artwork_cache.dart';

class ArtworkScope extends InheritedWidget {
  const ArtworkScope({required this.cache, required super.child, super.key});
  final ArtworkCache cache;

  static ArtworkCache? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ArtworkScope>()?.cache;

  @override
  bool updateShouldNotify(ArtworkScope oldWidget) => oldWidget.cache != cache;
}

/// The same disk-backed image is used by track rows, album cards and the player.
/// Requests start only when a visible widget needs the image.
class Artwork extends StatefulWidget {
  const Artwork({
    required this.track,
    this.size = 48,
    this.highQuality = false,
    this.preloadedPath,
    super.key,
  });
  final Track track;
  final double size;
  final bool highQuality;
  final String? preloadedPath;

  @override
  State<Artwork> createState() => _ArtworkState();
}

class _ArtworkState extends State<Artwork> {
  ArtworkCache? _cache;
  Future<String?>? _loading;
  String? _initial;
  Future<String?>? _preview;
  String get _identity =>
      '${widget.track.id}|${widget.track.yandexId}|${widget.track.artwork}|${widget.track.artist}|${widget.track.title}|${widget.highQuality}';
  String? _lastIdentity;
  bool _wasOffline = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cache = ArtworkScope.maybeOf(context);
    if (!identical(cache, _cache) || _identity != _lastIdentity) {
      _cache = cache;
      _load();
    }
  }

  @override
  void didUpdateWidget(Artwork oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_identity != _lastIdentity ||
        (_wasOffline && _cache?.networkAvailable == true))
      _load();
  }

  void _load({bool refresh = false}) {
    _lastIdentity = _identity;
    _wasOffline = _cache?.networkAvailable == false;
    _initial = refresh ? null : widget.preloadedPath;
    _preview = widget.highQuality
        ? _cache?.resolve(widget.track, refresh: refresh)
        : null;
    _loading = _cache?.resolve(
      widget.track,
      refresh: refresh,
      highQuality: widget.highQuality,
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fallback = ColoredBox(
      color: colors.secondaryContainer,
      child: Center(
        child: Icon(
          widget.track.kind == 'demo' ? Icons.forest : Icons.music_note,
          size: widget.size * .45,
          color: colors.onSecondaryContainer,
        ),
      ),
    );
    return Semantics(
      label: 'Обложка: ${widget.track.title}',
      image: true,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(widget.size * .18),
        child: SizedBox.square(
          dimension: widget.size,
          child: FutureBuilder<String?>(
            key: ValueKey(_identity),
            initialData: _initial,
            future: _loading,
            builder: (context, snapshot) {
              if (snapshot.data != null) {
                return _image(snapshot.data!, fallback);
              }
              if (_preview != null) {
                return FutureBuilder<String?>(
                  future: _preview,
                  builder: (context, preview) {
                    if (preview.data != null) {
                      return _image(preview.data!, fallback);
                    }
                    return preview.connectionState == ConnectionState.done &&
                            snapshot.connectionState == ConnectionState.done
                        ? _retry(fallback)
                        : fallback;
                  },
                );
              }
              if (snapshot.connectionState == ConnectionState.waiting) {
                return fallback;
              }
              return _retry(fallback);
            },
          ),
        ),
      ),
    );
  }

  Widget _image(String path, Widget fallback) => Image.file(
    File(path),
    fit: BoxFit.cover,
    cacheWidth: (widget.size * MediaQuery.devicePixelRatioOf(context))
        .ceil()
        .clamp(48, 1600),
    gaplessPlayback: true,
    errorBuilder: (_, _, _) => _retry(fallback),
  );

  Widget _retry(Widget fallback) {
    if (_cache == null || widget.track.kind == 'demo') return fallback;
    return Tooltip(
      message: 'Загрузить обложку повторно',
      child: InkWell(
        onTap: () => setState(() => _load(refresh: true)),
        child: fallback,
      ),
    );
  }
}
