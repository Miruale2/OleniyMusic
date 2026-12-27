part of 'music_shell.dart';

/// Online catalog page.
mixin _CatalogPage on _ShellState {
  Widget catalogPage(double inset) {
    if (c.connection == AccountConnection.offline) {
      final saved = filtered(c.offline);
      return CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: ListTile(
              title: const Text('Поиск в скачанных треках'),
              trailing: IconButton(
                tooltip: 'Проверить подключение',
                onPressed: c.refreshConnection,
                icon: const Icon(Icons.cloud_off_outlined),
              ),
            ),
          ),
          if (saved.isNotEmpty)
            trackSliver(saved, inset)
          else
            const SliverToBoxAdapter(
              child: Center(child: Text('Ничего не найдено')),
            ),
        ],
      );
    }
    final searching = filter.trim().isNotEmpty && filter == c.catalogQuery;
    final query = filter.trim().toLowerCase();
    final local = query.isEmpty
        ? <Track>[]
        : c.tracks
              .where(
                (t) =>
                    (t.kind != 'discovery' || t.localPath != null) &&
                    '${t.artist} ${t.title} ${t.album}'.toLowerCase().contains(
                      query,
                    ),
              )
              .take(5)
              .toList();
    final found = c.discovery;
    // The chips are hidden without a query, so the chosen one must not apply.
    final selected = searching ? searchKind : 0;
    bool show(int kind) => searching && (selected == 0 || selected == kind);
    final link = c.linkTrack;
    final linkMatches =
        searching &&
        link != null &&
        (selected == 0 ||
            (selected == 1 && link.id.startsWith('yandex:')) ||
            (selected == 2 && link.id.startsWith('youtube:')));
    Widget section(Widget child) => SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: inset, vertical: 8),
      sliver: SliverToBoxAdapter(child: child),
    );
    Widget heading(String text) =>
        section(Text(text, style: Theme.of(context).textTheme.titleLarge));
    final nothingFound =
        searching &&
        (selected != 0 || local.isEmpty) &&
        !linkMatches &&
        c.linkError == null &&
        !c.catalogBusy &&
        (!show(1) || c.catalogError == null && c.catalogTracks.isEmpty) &&
        (!show(2) || c.discoveryError == null && found.tracks.isEmpty);
    return CustomScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      key: ValueKey(query),
      slivers: [
        if (query.isEmpty) ...[
          section(
            const Text(
              'Поиск по каталогам или ссылке: YouTube Music, Яндекс Музыка, SoundCloud',
            ),
          ),
          if (c.recent.isNotEmpty) ...[
            heading('Недавно слушали'),
            trackSliver(
              <String, Track>{
                for (final t in c.recent) t.id: t,
              }.values.take(8).toList(),
              inset,
            ),
          ],
        ],
        if (searching)
          section(
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (kind, label) in const [
                  'Всё',
                  'Яндекс Музыка',
                  'YouTube Music',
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
        if (searching && c.linkError != null) section(Text(c.linkError!)),
        if (linkMatches) ...[
          heading('По ссылке'),
          trackSliver([link], inset),
        ],
        if (selected == 0 && local.isNotEmpty) ...[
          heading('В библиотеке'),
          trackSliver(local, inset),
        ],
        if (show(1) && c.catalogError != null ||
            show(2) && c.discoveryError != null)
          section(
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: c.catalogBusy ? null : () => c.searchCatalog(filter),
                icon: const Icon(Icons.refresh),
                label: const Text('Повторить поиск'),
              ),
            ),
          ),
        if (show(2) && c.discoveryError != null)
          section(Text(c.discoveryError!)),
        if (show(1) && c.catalogError != null) section(Text(c.catalogError!)),
        if (show(2) && found.tracks.isNotEmpty) ...[
          heading('YouTube Music'),
          trackSliver(found.tracks, inset),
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
          if (searching) heading('Яндекс Музыка'),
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
}
