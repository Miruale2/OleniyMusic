import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../controller.dart';
import '../models.dart';
import 'artwork.dart';
import 'discovery_page.dart';
import 'mobile_player.dart';

/// Above the Navigator: every route, including artist/album/settings, shares it.
class PlayerNavigationObserver extends NavigatorObserver with ChangeNotifier {
  bool atRoot = true;
  bool inPlayer = false;
  bool _scheduled = false;
  void _changed(Route<dynamic>? route) {
    // Dialogs/popups sit over the existing page, not below another mini-player.
    if (route != null && route is! PageRoute) return;
    atRoot = route?.isFirst ?? true;
    inPlayer = route?.settings.name == '/player';
    if (_scheduled) return;
    _scheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      notifyListeners();
    });
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _changed(route);
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      _changed(previousRoute);
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) =>
      _changed(newRoute);
}

class PersistentPlayerHost extends StatefulWidget {
  const PersistentPlayerHost({
    required this.controller,
    required this.navigator,
    required this.child,
    required this.observer,
    super.key,
  });
  final MusicController controller;
  final GlobalKey<NavigatorState> navigator;
  final Widget child;
  final PlayerNavigationObserver observer;
  @override
  State<PersistentPlayerHost> createState() => _PersistentPlayerHostState();
}

class _PersistentPlayerHostState extends State<PersistentPlayerHost> {
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.controller, widget.observer]),
    builder: (context, _) {
      final c = widget.controller;
      final current = c.current;
      return Column(
        children: [
          Expanded(child: widget.child),
          // Root shell owns mini-player ABOVE its menu; pushed routes share this one.
          if (current != null &&
              !widget.observer.atRoot &&
              !widget.observer.inPlayer)
            SafeArea(
              top: false,
              child: MiniPlayerBar(
                controller: c,
                onExpand: () {
                  final target =
                      widget.navigator.currentState?.overlay?.context;
                  if (target != null) openFullPlayer(target, c);
                },
              ),
            ),
        ],
      );
    },
  );
}

class MiniPlayerBar extends StatelessWidget {
  const MiniPlayerBar({
    required this.controller,
    required this.onExpand,
    super.key,
  });
  final MusicController controller;
  final VoidCallback onExpand;
  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      controller.report(error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final current = c.pendingTrack ?? c.current;
    if (current == null) return const SizedBox.shrink();
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: Padding(
        key: const ValueKey('persistent-mini-player'),
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                onTap: onExpand,
                child: Row(
                  children: [
                    Artwork(track: c.displayTrack(current), size: 40),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            current.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            current.artist,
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
            Semantics(
              label: 'Предыдущий трек',
              button: true,
              child: IconButton(
                key: const ValueKey('mini-previous'),
                onPressed: () => unawaited(_run(c.previous)),
                icon: const Icon(Icons.skip_previous),
              ),
            ),
            StreamBuilder<bool>(
              stream: c.playback.player.stream.playing,
              initialData: c.playback.player.state.playing,
              builder: (_, state) => Semantics(
                label: state.data == true ? 'Пауза' : 'Продолжить',
                button: true,
                child: IconButton(
                  key: const ValueKey('mini-toggle'),
                  // This bar is outside the route Overlay; use semantics rather
                  // than a Tooltip that requires an ancestor Overlay.
                  onPressed: () => unawaited(_run(c.playback.toggle)),
                  icon: Icon(
                    state.data == true ? Icons.pause : Icons.play_arrow,
                  ),
                ),
              ),
            ),
            Semantics(
              label: 'Следующий трек',
              button: true,
              child: IconButton(
                key: const ValueKey('mini-next'),
                onPressed: () => unawaited(_run(c.next)),
                icon: const Icon(Icons.skip_next),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

bool _presenting = false;
void openFullPlayer(BuildContext context, MusicController controller) {
  if (_presenting || controller.current == null) return;
  _presenting = true;
  final navigator = Navigator.of(context);
  navigator
      .push<void>(
        PageRouteBuilder<void>(
          settings: const RouteSettings(name: '/player'),
          transitionDuration: const Duration(milliseconds: 320),
          reverseTransitionDuration: const Duration(milliseconds: 260),
          transitionsBuilder: (_, animation, secondaryAnimation, child) =>
              SlideTransition(
                key: const ValueKey('player-vertical-transition'),
                position:
                    Tween<Offset>(
                      begin: const Offset(0, 1),
                      end: Offset.zero,
                    ).animate(
                      CurvedAnimation(
                        parent: animation,
                        curve: Curves.easeOutCubic,
                        reverseCurve: Curves.easeInCubic,
                      ),
                    ),
                child: child,
              ),
          pageBuilder: (pageContext, animation, secondaryAnimation) => Scaffold(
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
