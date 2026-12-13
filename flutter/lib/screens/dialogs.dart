part of 'music_shell.dart';

/// Playlist, import, torrent and album dialogs.
mixin _Dialogs on _ShellState {
  @override
  Future<String?> ask(
    String title, {
    String initial = '',
    String label = 'Название',
  }) async {
    final input = TextEditingController(text: initial);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: input,
          autofocus: true,
          maxLength: 200,
          decoration: InputDecoration(labelText: label),
          onSubmitted: (v) => Navigator.pop(context, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, input.text),
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
    // The route's exit transition may still hold its TextField.
    Future<void>.delayed(const Duration(seconds: 1), input.dispose);
    return result;
  }

  @override
  Future<void> newPlaylist() async {
    final title = await ask('Новый плейлист');
    if (title != null) await c.createPlaylist(title);
  }

  @override
  Future<void> addToPlaylist(Track track) async {
    final local = c.playlists.where(c.canEditPlaylist).toList();
    final selected = await showDialog<Playlist>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Добавить в плейлист'),
        children: [
          for (final playlist in local)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, playlist),
              child: Text(playlist.title),
            ),
          SimpleDialogOption(
            onPressed: () {
              Navigator.pop(context);
              unawaited(newPlaylist());
            },
            child: const Row(
              children: [
                Icon(Icons.add),
                SizedBox(width: 12),
                Text('Создать плейлист'),
              ],
            ),
          ),
        ],
      ),
    );
    if (selected != null) await c.addToPlaylist(selected, track);
  }

  @override
  void showImport() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ListTile(
              title: Text('Добавить музыку'),
              subtitle: Text('Файлы сохраняются в библиотеке приложения'),
            ),
            ListTile(
              leading: const Icon(Icons.audio_file_outlined),
              title: const Text('Аудиофайлы'),
              subtitle: const Text('MP3, AAC, M4A, Ogg, Opus, FLAC, WAV'),
              onTap: () {
                Navigator.pop(context);
                unawaited(c.importFiles());
              },
            ),
            ListTile(
              leading: const Icon(Icons.folder_zip_outlined),
              title: const Text('ZIP-архив'),
              subtitle: const Text('Импортировать музыку и создать плейлист'),
              onTap: () {
                Navigator.pop(context);
                unawaited(c.importFiles(zip: true));
              },
            ),
            if (c.session != null)
              ListTile(
                leading: const Icon(Icons.cloud_download_outlined),
                title: const Text('Яндекс Музыка'),
                subtitle: const Text('Импорт через подключённый сервер'),
                onTap: () {
                  Navigator.pop(context);
                  unawaited(c.startYandex());
                  navigate(5);
                },
              ),
            ListTile(
              leading: const Icon(Icons.hub_outlined),
              title: const Text('P2P · Музыкальные раздачи'),
              subtitle: const Text('Поиск и загрузка торрентов'),
              onTap: () {
                Navigator.pop(context);
                showTorrents();
              },
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  void showTorrents() {
    final query = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (context) => ListenableBuilder(
        listenable: c,
        builder: (context, _) => AlertDialog(
          title: const Text('P2P · Поиск музыки'),
          content: SizedBox(
            width: 640,
            height: 440,
            child: Column(
              children: [
                TextField(
                  controller: query,
                  autofocus: true,
                  maxLength: 200,
                  decoration: InputDecoration(
                    labelText: 'Исполнитель или альбом',
                    suffixIcon: IconButton(
                      tooltip: 'Найти',
                      onPressed: c.torrentSearching
                          ? null
                          : () => c.searchTorrents(query.text),
                      icon: const Icon(Icons.search),
                    ),
                  ),
                  onSubmitted: (value) => c.searchTorrents(value),
                ),
                if (c.torrentSearching || c.busy)
                  const LinearProgressIndicator(),
                if (c.progress.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(c.progress),
                  ),
                Expanded(
                  child: c.torrentResults.isEmpty
                      ? const Center(
                          child: Text('Введите запрос для поиска раздач'),
                        )
                      : ListView.builder(
                          itemCount: c.torrentResults.length,
                          itemBuilder: (context, index) {
                            final item = c.torrentResults[index];
                            return ListTile(
                              title: Text(
                                item.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${item.sizeLabel} · раздающих: ${item.seeders}',
                              ),
                              trailing: IconButton(
                                tooltip: 'Скачать в библиотеку',
                                onPressed: c.busy
                                    ? null
                                    : () => c.downloadTorrent(item),
                                icon: const Icon(Icons.download_outlined),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
          actions: [
            if (c.busy)
              TextButton(
                onPressed: c.cancelTorrent,
                child: const Text('Отменить загрузку'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Закрыть'),
            ),
          ],
        ),
      ),
    ).whenComplete(
      () => Future<void>.delayed(const Duration(seconds: 1), query.dispose),
    );
  }

  @override
  Future<void> showTrackAlbum(Track track) async {
    try {
      var enriched = c.displayTrack(track);
      if (enriched.album.isEmpty || enriched.albumId.isEmpty) {
        enriched = await c.enrichMetadata(enriched) ?? enriched;
      }
      if (!mounted) return;
      if (enriched.album.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Альбом для этого трека не найден')),
        );
        return;
      }
      openAlbum(
        context,
        c,
        Album(
          id: enriched.albumId.isNotEmpty
              ? enriched.albumId
              : 'library:${enriched.artist}|${enriched.album}',
          title: enriched.album,
          artist: enriched.artist,
          artwork: enriched.artwork,
          artistId: enriched.artistId,
        ),
      );
    } catch (e) {
      c.report(e);
    }
  }
}
