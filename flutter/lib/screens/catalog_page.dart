part of 'music_shell.dart';

/// Online catalog page.
mixin _CatalogPage on _ShellState {
  Widget catalogPage(double inset) {
    final searching = c.catalogQuery.trim().isNotEmpty;
    final found = c.discovery;
    // The chips are hidden without a query, so the chosen one must not apply.
    final selected = searching ? searchKind : 0;
    bool show(int kind) => selected == 0 || selected == kind;
    Widget section(Widget child) => SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: inset, vertical: 8),
      sliver: SliverToBoxAdapter(child: child),
    );
    Widget heading(String text) =>
        section(Text(text, style: Theme.of(context).textTheme.titleLarge));
    final nothingFound =
        !c.catalogBusy &&
        c.catalogError == null &&
        c.discoveryError == null &&
        (!show(1) || found.tracks.isEmpty && c.catalogTracks.isEmpty) &&
        (!show(2) || found.artists.isEmpty) &&
        (!show(3) || found.albums.isEmpty);
    return CustomScrollView(
      slivers: [
        section(
          Row(
            children: [
              Expanded(
                child: Text(
                  searching ? 'Результаты поиска' : 'Онлайн-каталог · Hitmox',
                ),
              ),
              IconButton(
                tooltip: 'Обновить',
                onPressed: c.catalogBusy ? null : () => c.searchCatalog(filter),
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
        ),
        if (searching)
          section(
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (kind, label) in const [
                  'Всё',
                  'Треки',
                  'Исполнители',
                  'Альбомы',
                ].indexed)
                  ChoiceChip(
                    label: Text(label),
                    selected: searchKind == kind,
                    onSelected: (_) => setState(() => searchKind = kind),
                  ),
              ],
            ),
          ),
        if (c.catalogBusy) section(const LinearProgressIndicator()),
        if (c.discoveryError != null) section(Text(c.discoveryError!)),
        if (c.catalogError != null) section(Text(c.catalogError!)),
        if (show(2) && found.artists.isNotEmpty) ...[
          heading('Исполнители'),
          section(
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (final artist in found.artists) artistCard(artist),
              ],
            ),
          ),
        ],
        if (show(1) && found.tracks.isNotEmpty) ...[
          heading('Треки'),
          trackSliver(found.tracks, inset),
        ],
        if (show(3) && found.albums.isNotEmpty) ...[
          heading('Альбомы'),
          section(AlbumGrid(albums: found.albums, controller: c)),
        ],
        if (nothingFound)
          SliverFillRemaining(
            hasScrollBody: false,
            child: empty(
              Icons.search_off,
              'Ничего не найдено',
              'Измените запрос или обновите каталог',
            ),
          ),
        if (show(1) && c.catalogTracks.isNotEmpty) ...[
          if (searching) heading('Ещё на Hitmox'),
          trackSliver(c.catalogTracks, inset),
          if (!c.catalogBusy && c.catalogNextOffset != null)
            section(
              Center(
                child: OutlinedButton(
                  onPressed: () => c.searchCatalog(c.catalogQuery, more: true),
                  child: const Text('Загрузить ещё'),
                ),
              ),
            ),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }

  Widget artistCard(CatalogArtist artist) => SizedBox(
    width: 112,
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      // The Deezer id is not a Hitmox id, so only the name is passed on.
      onTap: () => openArtist(context, c, artist.name),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          children: [
            ClipOval(
              child: Artwork(
                track: Track(
                  id: 'artist-cover:${artist.id}',
                  title: artist.name,
                  artist: artist.name,
                  source: '',
                  kind: 'album',
                  artwork: artist.artwork,
                ),
                size: 96,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              artist.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    ),
  );
}
