part of 'music_shell.dart';

enum _LibraryView { tracks, albums, history, downloads }

/// Library and favorites pages.
mixin _LibraryPage on _ShellState {
  Future<void> _confirmDeletePlaylist(Playlist playlist) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Удалить плейлист?'),
        content: Text(
          'Плейлист «${playlist.title}» будет удалён с устройства. Треки останутся в библиотеке.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await c.deletePlaylist(playlist);
    if (mounted && selectedPlaylist?.id == playlist.id) {
      setState(() => selectedPlaylist = null);
    }
  }

  Widget libraryPage(double inset) {
    final downloads = page == 2 && libraryView == _LibraryView.downloads;
    final history = page == 2 && libraryView == _LibraryView.history;
    if (page == 2 && libraryView == _LibraryView.albums) {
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
              onPressed: () =>
                  setState(() => libraryView = _LibraryView.tracks),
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
          : downloads
          ? c.offline
          : history
          ? c.listeningHistory.toList()
          : playlist != null
          ? c.playlistTracks(playlist)
          : c.tracks,
    );
    final count = items.length;
    final noun = switch (count % 100) {
      >= 11 && <= 14 => 'треков',
      _ when count % 10 == 1 => 'трек',
      _ when count % 10 >= 2 && count % 10 <= 4 => 'трека',
      _ => 'треков',
    };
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
                    selected: false,
                    onSelected: (value) => setState(() {
                      libraryView = _LibraryView.albums;
                      selectedPlaylist = null;
                    }),
                  ),
                  FilterChip(
                    label: const Text('Все треки'),
                    selected: playlist == null && !history && !downloads,
                    onSelected: (_) => setState(() {
                      selectedPlaylist = null;
                      libraryView = _LibraryView.tracks;
                    }),
                  ),
                  FilterChip(
                    avatar: const Icon(Icons.history_rounded, size: 18),
                    label: const Text('История'),
                    selected: history,
                    onSelected: (value) => setState(() {
                      selectedPlaylist = null;
                      libraryView = value
                          ? _LibraryView.history
                          : _LibraryView.tracks;
                    }),
                  ),
                  FilterChip(
                    avatar: const Icon(Icons.offline_pin_outlined, size: 18),
                    label: const Text('Скачанные'),
                    selected: downloads,
                    onSelected: (value) => setState(() {
                      selectedPlaylist = null;
                      libraryView = value
                          ? _LibraryView.downloads
                          : _LibraryView.tracks;
                    }),
                  ),
                  for (final p in c.playlists)
                    InputChip(
                      label: Text(p.title),
                      selected: playlist?.id == p.id,
                      onPressed: () => setState(() {
                        selectedPlaylist = p;
                        libraryView = _LibraryView.tracks;
                      }),
                      onDeleted: c.canEditPlaylist(p)
                          ? () => _confirmDeletePlaylist(p)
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
                    '$count $noun',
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
            hasScrollBody: false,
            child: downloads
                ? empty(
                    Icons.offline_pin_outlined,
                    filter.trim().isEmpty
                        ? 'Скачанных треков пока нет'
                        : 'Ничего не найдено',
                    filter.trim().isEmpty
                        ? 'В меню трека из серверной библиотеки выбери «Скачать для офлайн»'
                        : 'Попробуйте другой запрос',
                  )
                : history
                ? empty(
                    Icons.history_rounded,
                    filter.trim().isEmpty
                        ? 'История пока пуста'
                        : 'Ничего не найдено',
                    filter.trim().isEmpty
                        ? 'Здесь появятся прослушанные треки'
                        : 'Попробуйте другой запрос',
                  )
                : empty(
                    page == 3
                        ? Icons.favorite_outline
                        : Icons.library_music_outlined,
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
}
