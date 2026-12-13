part of 'music_shell.dart';

/// Library and favorites pages.
mixin _LibraryPage on _ShellState {
  Widget libraryPage(double inset) {
    if (page == 2 && showAlbums) {
      final albums = c.libraryAlbums
          .where(
            (a) => '${a.title} ${a.artist}'.toLowerCase().contains(
              filter.toLowerCase(),
            ),
          )
          .toList();
      return ListView(
        padding: EdgeInsets.all(inset),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => showAlbums = false),
              icon: const Icon(Icons.arrow_back),
              label: const Text('Все треки'),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'Альбомы библиотеки',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 16),
          if (albums.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Text(
                'Альбомы появятся из тегов импортированных файлов и найденных метаданных песен.',
              ),
            )
          else
            AlbumGrid(albums: albums, controller: c),
        ],
      );
    }
    final playlist = selectedPlaylist == null
        ? null
        : c.playlists.where((p) => p.id == selectedPlaylist!.id).firstOrNull;
    final items = filtered(
      page == 3
          ? c.favorites
          : playlist != null
          ? c.playlistTracks(playlist)
          : c.tracks,
    );
    return CustomScrollView(
      slivers: [
        if (page == 2)
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: inset, vertical: 8),
            sliver: SliverToBoxAdapter(
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilterChip(
                    label: const Text('Альбомы'),
                    selected: showAlbums,
                    onSelected: (value) => setState(() {
                      showAlbums = value;
                      selectedPlaylist = null;
                    }),
                  ),
                  FilterChip(
                    label: const Text('Все треки'),
                    selected: selectedPlaylist == null && !showAlbums,
                    onSelected: (_) => setState(() {
                      selectedPlaylist = null;
                      showAlbums = false;
                    }),
                  ),
                  for (final p in c.playlists)
                    InputChip(
                      label: Text(p.title),
                      selected: playlist?.id == p.id,
                      onPressed: () => setState(() {
                        selectedPlaylist = p;
                        showAlbums = false;
                      }),
                      onDeleted: c.canEditPlaylist(p)
                          ? () => c.deletePlaylist(p)
                          : null,
                    ),
                  ActionChip(
                    avatar: const Icon(Icons.add, size: 18),
                    label: const Text('Плейлист'),
                    onPressed: newPlaylist,
                  ),
                ],
              ),
            ),
          ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(inset, 12, inset, 16),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${items.length} треков',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
                FilledButton.icon(
                  onPressed: items.isEmpty
                      ? null
                      : () => c.play(items.first, items),
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Слушать'),
                ),
              ],
            ),
          ),
        ),
        if (items.isEmpty)
          SliverFillRemaining(
            child: empty(
              page == 3 ? Icons.favorite_outline : Icons.library_music_outlined,
              page == 3 ? 'Любимая музыка — здесь' : 'Добавьте музыку',
              page == 3
                  ? 'Нажмите сердечко рядом с треком'
                  : 'Импортируйте файлы, ZIP или откройте онлайн-каталог',
            ),
          )
        else
          trackSliver(items, inset, playlist: playlist),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }

  List<Track> filtered(List<Track> items) {
    final query = filter.trim().toLowerCase();
    return query.isEmpty
        ? items
        : items
              .where(
                (t) => '${t.title} ${t.artist} ${t.album}'
                    .toLowerCase()
                    .contains(query),
              )
              .toList();
  }
}
