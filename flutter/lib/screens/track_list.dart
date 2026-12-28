part of 'music_shell.dart';

/// Track rows and the empty-state placeholder.
mixin _TrackList on _ShellState {
  @override
  Widget empty(IconData icon, String title, String subtitle) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 56, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 20),
          Text(
            title,
            style: Theme.of(context).textTheme.titleLarge,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(subtitle, textAlign: TextAlign.center),
        ],
      ),
    ),
  );

  @override
  Widget trackSliver(
    List<Track> items,
    double inset, {
    Playlist? playlist,
  }) => SliverPadding(
    padding: EdgeInsets.symmetric(horizontal: inset - 8),
    sliver: SliverList.builder(
      itemCount: items.length,
      itemBuilder: (context, index) {
        final original = items[index];
        final track = c.displayTrack(original);
        return ListTile(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          selected: c.current?.id == track.id,
          selectedTileColor: Theme.of(
            context,
          ).colorScheme.primaryContainer.withValues(alpha: 0.4),
          leading: Artwork(track: track, size: 46),
          title: Text(
            track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: track.artist.isEmpty
                    ? null
                    : () => openArtist(
                        context,
                        c,
                        track.artist,
                        id: track.artistId,
                      ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Text(
                    track.status == 'ready'
                        ? track.artist
                        : '${track.artist} · ${track.status}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ),
              ),
              if (track.sourceLabel.isNotEmpty)
                Text(
                  track.sourceLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall,
                ),
            ],
          ),
          onTap: () => page == 1
              ? c.playSearchResult(track, items)
              : c.selectTrack(track, items),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (c.loadingTrackId == track.id)
                const Padding(
                  padding: EdgeInsets.only(right: 6),
                  child: SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              if (track.localPath != null)
                const Padding(
                  padding: EdgeInsets.only(right: 6),
                  child: Icon(Icons.offline_pin_outlined, size: 16),
                ),
              if (MediaQuery.sizeOf(context).width > 600 &&
                  track.durationMs > 0)
                Text(time(Duration(milliseconds: track.durationMs))),
              IconButton(
                tooltip: track.liked ? 'Убрать из избранного' : 'В избранное',
                onPressed: () => c.favorite(track),
                icon: Icon(
                  track.liked ? Icons.favorite : Icons.favorite_border,
                  color: track.liked
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
              ),
              PopupMenuButton<String>(
                tooltip: 'Действия с треком',
                onSelected: (action) {
                  if (action == 'provider')
                    unawaited(
                      launchUrl(
                        track.providerLink!,
                        mode: LaunchMode.externalApplication,
                      ),
                    );
                  if (action == 'similar') unawaited(c.startWave(seed: track));
                  if (action == 'artist') {
                    openArtist(context, c, track.artist, id: track.artistId);
                  }
                  if (action == 'album') unawaited(showTrackAlbum(track));
                  if (action == 'playlist') unawaited(addToPlaylist(track));
                  if (action == 'download') unawaited(c.download(track));
                  if (action == 'remove' && playlist != null) {
                    unawaited(c.removeFromPlaylist(playlist, track));
                  }
                },
                itemBuilder: (_) => [
                  if (track.providerLink != null)
                    PopupMenuItem(
                      value: 'provider',
                      child: Text('Открыть в ${track.providerName}'),
                    ),
                  const PopupMenuItem(
                    value: 'similar',
                    child: Text('В духе трека'),
                  ),
                  if (track.artist.isNotEmpty)
                    const PopupMenuItem(
                      value: 'artist',
                      child: Text('Перейти к исполнителю'),
                    ),
                  const PopupMenuItem(
                    value: 'album',
                    child: Text('Открыть альбом'),
                  ),
                  const PopupMenuItem(
                    value: 'playlist',
                    child: Text('Добавить в плейлист'),
                  ),
                  if ((track.kind == 'server' || track.providerLink != null) &&
                      (track.localPath == null || track.cached))
                    PopupMenuItem(
                      value: 'download',
                      child: Text(
                        track.cached
                            ? 'Сохранить для офлайн'
                            : 'Скачать для офлайн',
                      ),
                    ),
                  if (playlist != null && c.canEditPlaylist(playlist))
                    const PopupMenuItem(
                      value: 'remove',
                      child: Text('Убрать из плейлиста'),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    ),
  );
}
