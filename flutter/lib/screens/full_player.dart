part of 'music_shell.dart';

/// Full player sheet.
mixin _FullPlayer on _ShellState {
  void showPlayer() {
    final platform = Theme.of(context).platform;
    if (platform == TargetPlatform.android ||
        platform == TargetPlatform.macOS) {
      Widget player(
        BuildContext playerContext, {
        ScrollController? scrollController,
      }) => MobilePlayer(
        controller: c,
        scrollController: scrollController,
        onArtist: () {
          final track = c.current;
          Navigator.pop(playerContext);
          if (mounted && track != null) {
            openArtist(context, c, track.artist, id: track.artistId);
          }
        },
        onAlbum: () {
          final track = c.current;
          Navigator.pop(playerContext);
          if (mounted && track != null) unawaited(showTrackAlbum(track));
        },
        onSimilar: (track) => c.startWave(seed: track),
      );
      if (platform == TargetPlatform.macOS) {
        Navigator.of(context).push<void>(
          MaterialPageRoute(
            fullscreenDialog: true,
            builder: (playerContext) => Scaffold(
              appBar: AppBar(
                leading: IconButton(
                  tooltip: 'Закрыть плеер',
                  onPressed: () => Navigator.pop(playerContext),
                  icon: const Icon(Icons.keyboard_arrow_down),
                ),
                title: const Text('Сейчас играет'),
              ),
              body: player(playerContext),
            ),
          ),
        );
      } else {
        if (playerOpen) return;
        final reduceMotion =
            !c.animationsEnabled || MediaQuery.disableAnimationsOf(context);
        setState(() => playerOpen = true);
        showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          enableDrag: false,
          sheetAnimationStyle: reduceMotion
              ? AnimationStyle.noAnimation
              : const AnimationStyle(
                  duration: Duration(milliseconds: 210),
                  reverseDuration: Duration(milliseconds: 125),
                ),
          showDragHandle: false,
          builder: (_) => DraggableScrollableSheet(
            expand: false,
            initialChildSize: .96,
            minChildSize: .80,
            maxChildSize: .96,
            snap: true,
            snapAnimationDuration: Duration(
              milliseconds: reduceMotion ? 1 : 85,
            ),
            shouldCloseOnMinExtent: true,
            builder: (context, scrollController) =>
                player(context, scrollController: scrollController),
          ),
        ).whenComplete(() {
          if (mounted) setState(() => playerOpen = false);
        });
      }
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final track = c.current == null ? null : c.displayTrack(c.current!);
          if (track == null) return const SizedBox.shrink();
          return SafeArea(
            child: SizedBox(
              height: MediaQuery.sizeOf(context).height * 0.85,
              child: Column(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        children: [
                          Artwork(track: track, size: 280, highQuality: true),
                          const SizedBox(height: 24),
                          Text(
                            track.title,
                            style: Theme.of(context).textTheme.headlineSmall,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 6),
                          TextButton(
                            onPressed: () {
                              Navigator.pop(context);
                              openArtist(
                                this.context,
                                c,
                                track.artist,
                                id: track.artistId,
                              );
                            },
                            child: Text(track.artist),
                          ),
                          if (track.album.isNotEmpty)
                            TextButton(
                              onPressed: () {
                                Navigator.pop(context);
                                unawaited(showTrackAlbum(track));
                              },
                              child: Text(track.album),
                            ),
                          const SizedBox(height: 16),
                          FilledButton.tonalIcon(
                            onPressed: c.waveLoading
                                ? null
                                : () => c.startWave(seed: track),
                            icon: const Icon(Icons.waves),
                            label: const Text('В духе трека'),
                          ),
                          const SizedBox(height: 12),
                          PlayerBar(controller: c, expanded: true),
                          const SizedBox(height: 16),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              IconButton(
                                tooltip: 'Перемешать',
                                isSelected: c.shuffle,
                                onPressed: c.toggleShuffle,
                                icon: const Icon(Icons.shuffle),
                              ),
                              IconButton(
                                tooltip: 'Повтор: ${c.repeat.name}',
                                isSelected: c.repeat != RepeatMode.off,
                                onPressed: c.toggleRepeat,
                                icon: Icon(
                                  c.repeat == RepeatMode.one
                                      ? Icons.repeat_one
                                      : Icons.repeat,
                                ),
                              ),
                              IconButton(
                                tooltip: 'В избранное',
                                onPressed: () => c.favorite(track),
                                icon: Icon(
                                  (c.tracks
                                                  .where(
                                                    (t) => t.id == track.id,
                                                  )
                                                  .firstOrNull ??
                                              track)
                                          .liked
                                      ? Icons.favorite
                                      : Icons.favorite_outline,
                                ),
                              ),
                            ],
                          ),
                          StreamBuilder<double>(
                            stream: c.playback.player.stream.volume,
                            initialData: c.playback.player.state.volume,
                            builder: (context, snapshot) => Row(
                              children: [
                                const Icon(Icons.volume_down),
                                Expanded(
                                  child: Slider(
                                    value: snapshot.data!.clamp(0, 100),
                                    max: 100,
                                    label: '${snapshot.data!.round()}%',
                                    onChanged: c.playback.player.setVolume,
                                  ),
                                ),
                                const Icon(Icons.volume_up),
                              ],
                            ),
                          ),
                          const SizedBox(height: 16),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Text(
                              'Очередь · ${c.queue.length}',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                          ),
                          SizedBox(
                            height: 280,
                            child: ListView.builder(
                              itemCount: c.queue.length,
                              itemBuilder: (context, index) {
                                final item = c.queue[index];
                                return ListTile(
                                  selected: item.id == track.id,
                                  leading: Artwork(
                                    track: c.displayTrack(item),
                                    size: 40,
                                  ),
                                  title: Text(
                                    item.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(
                                    item.artist,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  onTap: () => c.play(
                                    item,
                                    List<Track>.from(c.queue),
                                    keepWave: c.waveActive,
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
