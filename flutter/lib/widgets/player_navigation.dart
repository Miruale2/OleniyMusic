import 'dart:async';

import 'package:flutter/material.dart';

import '../controller.dart';
import '../models.dart';
import 'artwork.dart';
import 'discovery_page.dart';
import 'mobile_player.dart';

/// Above the Navigator: every route, including artist/album/settings, shares it.
class PersistentPlayerHost extends StatefulWidget {
  const PersistentPlayerHost({
    required this.controller,
    required this.navigator,
    required this.child,
    super.key,
  });
  final MusicController controller;
  final GlobalKey<NavigatorState> navigator;
  final Widget child;
  @override
  State<PersistentPlayerHost> createState() => _PersistentPlayerHostState();
}

class _PersistentPlayerHostState extends State<PersistentPlayerHost> {
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final c = widget.controller;
      final current = c.current;
      return Column(
        children: [
          Expanded(child: widget.child),
          if (current != null)
            SafeArea(
              top: false,
              child: Material(
                color: Theme.of(context).colorScheme.surfaceContainerHigh,
                child: ListTile(
                  key: const ValueKey('persistent-mini-player'),
                  leading: Artwork(track: c.displayTrack(current), size: 42),
                  title: Text(
                    current.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    current.artist,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () {
                    final target =
                        widget.navigator.currentState?.overlay?.context;
                    if (target != null) openFullPlayer(target, c);
                  },
                  trailing: StreamBuilder<bool>(
                    stream: c.playback.player.stream.playing,
                    initialData: c.playback.player.state.playing,
                    builder: (_, state) => IconButton(
                      // This bar is outside the route Overlay; use semantics rather
                      // than a Tooltip that requires an ancestor Overlay.
                      onPressed: () => unawaited(c.playback.toggle()),
                      icon: Icon(
                        state.data == true ? Icons.pause : Icons.play_arrow,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}

bool _presenting = false;
void openFullPlayer(BuildContext context, MusicController controller) {
  if (_presenting || controller.current == null) return;
  _presenting = true;
  final navigator = Navigator.of(context);
  navigator
      .push<void>(
        MaterialPageRoute(
          settings: const RouteSettings(name: '/player'),
          fullscreenDialog: true,
          builder: (pageContext) => Scaffold(
            appBar: AppBar(
              leading: IconButton(
                tooltip: 'Закрыть плеер',
                onPressed: () => Navigator.pop(pageContext),
                icon: const Icon(Icons.keyboard_arrow_down),
              ),
              title: const Text('Сейчас играет'),
            ),
            body: MobilePlayer(
              controller: controller,
              onArtist: () {
                final track = controller.current;
                navigator.pop();
                if (track != null) {
                  openArtist(
                    navigator.overlay!.context,
                    controller,
                    track.artist,
                    id: track.artistId,
                  );
                }
              },
              onAlbum: () async {
                final track = controller.current;
                if (track == null) return;
                navigator.pop();
                final enriched =
                    await controller.enrichMetadata(track) ??
                    controller.displayTrack(track);
                if (!navigator.mounted || enriched.album.isEmpty) return;
                openAlbum(
                  navigator.overlay!.context,
                  controller,
                  Album(
                    id: enriched.albumId.isEmpty
                        ? 'local:${enriched.artist}|${enriched.album}'
                        : enriched.albumId,
                    title: enriched.album,
                    artist: enriched.artist,
                    artwork: enriched.artwork,
                    artistId: enriched.artistId,
                  ),
                );
              },
              onSimilar: (track) => controller.startWave(seed: track),
            ),
          ),
        ),
      )
      .whenComplete(() => _presenting = false);
}
