import 'dart:async';

import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;
import 'package:url_launcher/url_launcher.dart';

import 'app_theme.dart';
import 'controller.dart';
import 'models.dart';
import 'services/public_catalog.dart' show CatalogArtist;
import 'widgets/account_dialog.dart';
import 'widgets/account_boundary.dart';
import 'widgets/app_update_scope.dart';
import 'widgets/artwork.dart';
import 'widgets/discovery_page.dart';
import 'widgets/mobile_player.dart';
export 'widgets/artwork.dart' show Artwork;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(const Bootstrap());
}

class Bootstrap extends StatefulWidget {
  const Bootstrap({super.key});
  @override
  State<Bootstrap> createState() => _BootstrapState();
}

class _BootstrapState extends State<Bootstrap> {
  late Future<MusicController> initialization;
  MusicController? ownedController;
  Future<MusicController> initialize() async {
    final value = await MusicController.create();
    if (!mounted) {
      await value.close();
      throw StateError('Окно закрыто');
    }
    ownedController = value;
    return value;
  }

  @override
  void dispose() {
    final value = ownedController;
    if (value != null) unawaited(value.close().catchError((Object _) {}));
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    initialization = initialize();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<MusicController>(
    future: initialization,
    builder: (context, snapshot) {
      if (snapshot.hasData) return OleniyApp(controller: snapshot.data!);
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(colorSchemeSeed: const Color(0xff698456)),
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: snapshot.hasError
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.error_outline, size: 48),
                        const SizedBox(height: 16),
                        const Text('Не удалось открыть библиотеку'),
                        const SizedBox(height: 8),
                        SelectableText(
                          '${snapshot.error}',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: () => setState(() {
                            initialization = initialize();
                          }),
                          child: const Text('Повторить'),
                        ),
                      ],
                    )
                  : const CircularProgressIndicator(),
            ),
          ),
        ),
      );
    },
  );
}

class OleniyApp extends StatelessWidget {
  const OleniyApp({required this.controller, super.key});
  final MusicController controller;
  @override
  Widget build(BuildContext context) => _ThemeListener(
    controller: controller,
    builder: (context, _) => ArtworkScope(
      cache: controller.artworkCache,
      child: MaterialApp(
        title: 'Олений Music',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(controller.design, Brightness.light),
        darkTheme: buildTheme(controller.design, Brightness.dark),
        themeMode: controller.design == 'cyberpunk'
            ? ThemeMode.dark
            : controller.design == 'forest'
            ? ThemeMode.light
            : ThemeMode.system,
        locale: const Locale('ru'),
        supportedLocales: const [Locale('ru'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: AccountBoundary(
          controller: controller,
          child: AppUpdateScope(
            controller: controller,
            child: MusicShell(controller: controller),
          ),
        ),
      ),
    ),
  );
}

/// Metadata/position changes must not rebuild MaterialApp or recalculate themes.
class _ThemeListener extends StatefulWidget {
  const _ThemeListener({required this.controller, required this.builder});
  final MusicController controller;
  final Widget Function(BuildContext, Widget?) builder;
  @override
  State<_ThemeListener> createState() => _ThemeListenerState();
}

class _ThemeListenerState extends State<_ThemeListener> {
  late String _design;
  @override
  void initState() {
    super.initState();
    _design = widget.controller.design;
    widget.controller.addListener(_changed);
  }

  void _changed() {
    if (mounted && widget.controller.design != _design) {
      setState(() => _design = widget.controller.design);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, null);
}

class MusicShell extends StatefulWidget {
  const MusicShell({required this.controller, super.key});
  final MusicController controller;
  @override
  State<MusicShell> createState() => _MusicShellState();
}

class _MusicShellState extends State<MusicShell> with WidgetsBindingObserver {
  MusicController get c => widget.controller;
  int page = 0;
  String filter = '';
  final search = TextEditingController();
  Playlist? selectedPlaylist;
  bool showAlbums = false;
  int searchKind = 0;
  Timer? debounce;
  static const labels = [
    'Главная',
    'Каталог',
    'Библиотека',
    'Избранное',
    'Статистика',
    'Настройки',
  ];
  static const icons = [
    Icons.home_outlined,
    Icons.explore_outlined,
    Icons.library_music_outlined,
    Icons.favorite_outline,
    Icons.bar_chart,
    Icons.settings_outlined,
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    c.addListener(onController);
  }

  void onController() {
    if (!mounted) return;
    setState(() {});
    if (c.error == null) return;
    final message = c.error!;
    c.clearError();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            duration: const Duration(seconds: 6),
          ),
        );
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      unawaited(c.save().catchError((Object e) => c.report(e)));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    c.removeListener(onController);
    search.dispose();
    debounce?.cancel();
    super.dispose();
  }

  void navigate(int value) {
    setState(() {
      page = value;
      filter = '';
      search.clear();
      selectedPlaylist = null;
    });
    if (value == 1 && c.catalogTracks.isEmpty) unawaited(c.searchCatalog(''));
  }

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

  Future<void> newPlaylist() async {
    final title = await ask('Новый плейлист');
    if (title != null) await c.createPlaylist(title);
  }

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

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 900;
    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.mediaPlayPause): ActivateIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              unawaited(
                c.playback.toggle().catchError((Object e) => c.report(e)),
              );
              return null;
            },
          ),
        },
        child: Scaffold(
          body: SafeArea(
            child: Row(
              children: [
                if (wide)
                  SizedBox(
                    width: 224,
                    child: Column(
                      children: [
                        const Padding(
                          padding: EdgeInsets.fromLTRB(24, 32, 24, 26),
                          child: Row(
                            children: [
                              Icon(Icons.forest, size: 30),
                              SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  'Олений',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 24,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        for (var i = 0; i < labels.length; i++)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 3,
                            ),
                            child: ListTile(
                              selected: page == i,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                              selectedTileColor: Theme.of(
                                context,
                              ).colorScheme.secondaryContainer,
                              leading: Icon(icons[i]),
                              title: Text(labels[i]),
                              onTap: () => navigate(i),
                            ),
                          ),
                        const Spacer(),
                        Padding(
                          padding: const EdgeInsets.all(20),
                          child: FilledButton.tonalIcon(
                            onPressed: c.busy ? null : showImport,
                            icon: const Icon(Icons.add),
                            label: const Text('Добавить музыку'),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                          child: Row(
                            children: [
                              const CircleAvatar(
                                child: Icon(Icons.person_outline),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  c.session?.displayName ?? c.profileName,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                if (wide) const VerticalDivider(width: 1),
                Expanded(
                  child: Column(
                    children: [
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          wide ? 32 : 20,
                          20,
                          wide ? 32 : 20,
                          12,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                selectedPlaylist?.title ?? labels[page],
                                style: Theme.of(context).textTheme.headlineSmall
                                    ?.copyWith(fontWeight: FontWeight.w800),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            if (!wide)
                              IconButton(
                                tooltip: 'Статистика',
                                onPressed: () => navigate(4),
                                icon: const Icon(Icons.bar_chart),
                              ),
                            if (!wide)
                              IconButton(
                                tooltip: 'Настройки',
                                onPressed: () => navigate(5),
                                icon: const Icon(Icons.settings_outlined),
                              ),
                            if (c.session != null)
                              IconButton(
                                tooltip: 'Синхронизировать',
                                onPressed: c.busy ? null : () => c.run(c.sync),
                                icon: const Icon(Icons.sync),
                              ),
                            IconButton(
                              tooltip: 'Добавить музыку',
                              onPressed: c.busy ? null : showImport,
                              icon: const Icon(Icons.add),
                            ),
                          ],
                        ),
                      ),
                      if (page == 1 || page == 2 || page == 3)
                        Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: wide ? 32 : 20,
                            vertical: 8,
                          ),
                          child: TextField(
                            controller: search,
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.search),
                              hintText: page == 1
                                  ? 'Трек, исполнитель или альбом'
                                  : 'Поиск в библиотеке',
                              suffixIcon: search.text.isEmpty
                                  ? null
                                  : IconButton(
                                      onPressed: () {
                                        search.clear();
                                        setFilter('');
                                      },
                                      icon: const Icon(Icons.close),
                                    ),
                            ),
                            onChanged: setFilter,
                            onSubmitted: page == 1
                                ? (q) => c.searchCatalog(q)
                                : null,
                          ),
                        ),
                      if (c.busy)
                        Column(
                          children: [
                            const LinearProgressIndicator(),
                            if (c.progress.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.all(8),
                                child: Text(c.progress),
                              ),
                          ],
                        ),
                      Expanded(child: pageBody(wide)),
                      if (c.current != null)
                        PlayerBar(controller: c, onExpand: showPlayer),
                      if (!wide)
                        NavigationBar(
                          selectedIndex: page < 4 ? page : 0,
                          onDestinationSelected: navigate,
                          destinations: [
                            for (var i = 0; i < 4; i++)
                              NavigationDestination(
                                icon: Icon(icons[i]),
                                label: labels[i],
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void setFilter(String value) {
    setState(() {
      filter = value;
    });
    if (page == 1) {
      debounce?.cancel();
      debounce = Timer(
        const Duration(milliseconds: 450),
        () => c.searchCatalog(value),
      );
    }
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

  Widget pageBody(bool wide) {
    final inset = wide ? 32.0 : 20.0;
    if (page == 0) return home(inset);
    if (page == 4) return statistics(inset);
    if (page == 5) return settings(inset);
    if (page == 1) return catalogPage(inset);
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
          subtitle: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: track.artist.isEmpty
                ? null
                : () =>
                      openArtist(context, c, track.artist, id: track.artistId),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Text(
                track.status == 'ready'
                    ? track.artist
                    : '${track.artist} · ${track.status}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Theme.of(context).colorScheme.primary),
              ),
            ),
          ),
          onTap: () => c.play(track, items),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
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
                  if (track.localPath == null &&
                      ['hitmox', 'server', 'discovery'].contains(track.kind))
                    const PopupMenuItem(
                      value: 'download',
                      child: Text('Скачать для офлайн'),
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

  Widget home(double inset) {
    final recent = c.recent;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.all(inset),
          sliver: SliverToBoxAdapter(
            child: Container(
              padding: const EdgeInsets.all(28),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(24),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.forest, size: 42),
                  const SizedBox(height: 22),
                  Text(
                    'Музыка в вашем ритме',
                    style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'Любимые треки, собственная библиотека и новые открытия. На любом устройстве.',
                  ),
                  const SizedBox(height: 24),
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      FilledButton.icon(
                        onPressed: () => navigate(1),
                        icon: const Icon(Icons.explore_outlined),
                        label: const Text('Открыть каталог'),
                      ),
                      OutlinedButton.icon(
                        onPressed: c.busy ? null : showImport,
                        icon: const Icon(Icons.add),
                        label: const Text('Моя музыка'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(inset, 0, inset, 20),
          sliver: SliverToBoxAdapter(
            child: Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.waves, size: 32),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            c.waveActive ? c.waveTitle : 'Моя волна',
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Музыка по вашей библиотеке, избранному и прослушиваниям. Знакомые песни и похожие исполнители.',
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          onPressed: c.waveLoading ? null : () => c.startWave(),
                          icon: c.waveLoading
                              ? const SizedBox.square(
                                  dimension: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.play_arrow),
                          label: Text(
                            c.waveLoading
                                ? 'Подбираем музыку…'
                                : c.waveActive
                                ? 'Обновить волну'
                                : 'Включить волну',
                          ),
                        ),
                        if (c.waveActive)
                          TextButton(
                            onPressed: c.stopWave,
                            child: const Text('Обычная очередь'),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          sliver: SliverToBoxAdapter(
            child: Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                metric(
                  'Треков',
                  '${c.tracks.length}',
                  Icons.music_note_outlined,
                  () => navigate(2),
                ),
                metric(
                  'Избранное',
                  '${c.favorites.length}',
                  Icons.favorite_outline,
                  () => navigate(3),
                ),
                metric(
                  'Офлайн',
                  '${c.offline.length}',
                  Icons.offline_pin_outlined,
                  () => navigate(2),
                ),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(inset, 28, inset, 16),
          sliver: SliverToBoxAdapter(
            child: Text(
              recent.isEmpty ? 'Знакомство с плеером' : 'Недавно слушали',
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
            ),
          ),
        ),
        trackSliver(
          recent.isEmpty
              ? c.tracks.where((t) => t.kind == 'demo').toList()
              : recent.take(8).toList(),
          inset,
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }

  Widget metric(String label, String value, IconData icon, VoidCallback tap) =>
      SizedBox(
        width: MediaQuery.sizeOf(context).width < 420 ? 95 : 160,
        child: Card(
          child: InkWell(
            onTap: tap,
            borderRadius: BorderRadius.circular(16),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon),
                  const SizedBox(height: 16),
                  Text(value, style: Theme.of(context).textTheme.headlineSmall),
                  Text(label),
                ],
              ),
            ),
          ),
        ),
      );

  Widget statistics(double inset) {
    final visibleIds = c.tracks.map((t) => t.id).toSet();
    final seconds = c.listened.entries
        .where((e) => visibleIds.contains(e.key))
        .fold<int>(0, (sum, item) => sum + item.value);
    final top = c.tracks.where((t) => (c.listened[t.id] ?? 0) > 0).toList()
      ..sort(
        (a, b) => (c.listened[b.id] ?? 0).compareTo(c.listened[a.id] ?? 0),
      );
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.all(inset),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${seconds ~/ 3600} ч ${(seconds % 3600) ~/ 60} мин',
                  style: Theme.of(context).textTheme.displaySmall,
                ),
                const SizedBox(height: 8),
                const Text('Время прослушивания на этом устройстве'),
                const SizedBox(height: 28),
                Text(
                  'Чаще всего слушаете',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ],
            ),
          ),
        ),
        if (top.isEmpty)
          SliverFillRemaining(
            child: empty(
              Icons.bar_chart,
              'Статистика появится после прослушивания',
              'Учитывается время, когда музыка действительно играет',
            ),
          )
        else
          trackSliver(top.take(20).toList(), inset),
        SliverPadding(
          padding: EdgeInsets.all(inset),
          sliver: SliverToBoxAdapter(
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () async {
                  final confirmed = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('Очистить статистику?'),
                      content: const Text(
                        'История и время прослушивания на этом устройстве будут удалены.',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('Отмена'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('Очистить'),
                        ),
                      ],
                    ),
                  );
                  if (confirmed == true) await c.clearStatistics();
                },
                child: const Text('Очистить статистику'),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget settings(double inset) => ListView(
    padding: EdgeInsets.all(inset),
    children: [
      Text('Профиль', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 12),
      Card(
        child: ListTile(
          leading: const CircleAvatar(child: Icon(Icons.person_outline)),
          title: Text(c.session?.displayName ?? c.profileName),
          subtitle: Text(
            c.session?.email ?? 'Локальный профиль · сервер не требуется',
          ),
          trailing: const Icon(Icons.edit_outlined),
          onTap: () async {
            final name = await ask(
              'Имя профиля',
              initial: c.profileName,
              label: 'Имя',
            );
            if (name != null) await c.rename(name);
          },
        ),
      ),
      const SizedBox(height: 28),
      Text('Оформление', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final theme in const [
            ['google', 'Google'],
            ['cyberpunk', 'Киберпанк'],
            ['forest', 'Лес'],
            ['mono', 'Моно'],
          ])
            ChoiceChip(
              label: Text(theme[1]),
              selected: c.design == theme[0],
              onSelected: (_) => c.setDesign(theme[0]),
            ),
        ],
      ),
      const SizedBox(height: 28),
      Text('Библиотека', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 12),
      Card(
        child: Column(
          children: [
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: const Text('Хранилище приложения'),
              subtitle: Text(
                '${(c.storageBytes / 1024 / 1024).toStringAsFixed(1)} МБ · ${c.offline.length} треков офлайн',
              ),
            ),
            const ListTile(
              leading: Icon(Icons.high_quality_outlined),
              title: Text('Оригинальное качество'),
              subtitle: Text(
                'Импорт без перекодирования. Поддерживаются MP3, AAC, Opus, FLAC и WAV.',
              ),
            ),
            ListTile(
              leading: const Icon(Icons.add),
              title: const Text('Импортировать музыку'),
              onTap: c.busy ? null : showImport,
            ),
          ],
        ),
      ),
      const SizedBox(height: 28),
      Text('Аккаунт', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 12),
      if (c.session == null)
        Card(
          child: ListTile(
            leading: const Icon(Icons.cloud_outlined),
            title: const Text('Войти или зарегистрироваться'),
            subtitle: const Text(
              'Вход, синхронизация библиотеки и импорт Яндекс Музыки',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: c.busy ? null : showLogin,
          ),
        )
      else
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.cloud_done_outlined),
                title: Text(c.session!.displayName),
                subtitle: Text(
                  '${c.session!.email} · ${switch (c.session!.role) {
                    'admin' => 'Администратор',
                    'junior_admin' => 'Младший админ',
                    _ => 'Пользователь',
                  }}',
                ),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.auto_awesome_outlined),
                title: const Text('Персональная «Моя волна»'),
                subtitle: const Text(
                  'Отправлять серверу прослушивания, пропуски и оценки. '
                  'При отключении серверная история рекомендаций удаляется.',
                ),
                value: c.session!.recommendationsConsent,
                onChanged: c.busy ? null : c.setRecommendationsConsent,
              ),
              if (c.session!.role == 'admin' ||
                  c.session!.role == 'junior_admin')
                ListTile(
                  leading: const Icon(Icons.admin_panel_settings_outlined),
                  title: const Text('Управление сервисом'),
                  onTap: () => launchUrl(
                    Uri.parse('${c.session!.base}/admin/'),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
              ListTile(
                leading: const Icon(Icons.sync),
                title: const Text('Синхронизировать библиотеку'),
                onTap: c.busy ? null : () => c.run(c.sync),
              ),
              ListTile(
                leading: const Icon(Icons.cloud_download_outlined),
                title: const Text('Импортировать Яндекс Музыку'),
                onTap: c.busy ? null : c.startYandex,
              ),
              ListTile(
                leading: const Icon(Icons.logout),
                title: const Text('Выйти из аккаунта'),
                onTap: c.busy ? null : c.logout,
              ),
            ],
          ),
        ),
      if (c.session != null) ...[
        const SizedBox(height: 28),
        Row(
          children: [
            Expanded(
              child: Text(
                'Серверные импорты',
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            IconButton(
              tooltip: 'Обновить импорты',
              onPressed: c.refreshJobs,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        for (final job in c.jobs)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${job['kind']} · ${job['status']}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if ('${job['message'] ?? ''}'.isNotEmpty)
                    Text('${job['message']}'),
                  if ((job['total'] as num? ?? 0) > 0)
                    Text('${job['processed']} / ${job['total']}'),
                  if ('${job['user_code'] ?? ''}'.isNotEmpty)
                    SelectableText(
                      'Код подтверждения: ${job['user_code']}',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  if ('${job['verification_url'] ?? ''}'.isNotEmpty)
                    TextButton(
                      onPressed: () async {
                        final uri = Uri.tryParse('${job['verification_url']}');
                        if (uri != null &&
                            uri.scheme == 'https' &&
                            const {
                              'ya.ru',
                              'oauth.yandex.ru',
                              'oauth.yandex.com',
                              'passport.yandex.ru',
                              'passport.yandex.com',
                            }.contains(uri.host)) {
                          await launchUrl(
                            uri,
                            mode: LaunchMode.externalApplication,
                          );
                        }
                      },
                      child: const Text('Открыть подтверждение Яндекса'),
                    ),
                  if (['waiting', 'running', 'queued'].contains(job['status']))
                    TextButton(
                      onPressed: c.busy
                          ? null
                          : () => c.cancelJob('${job['id']}'),
                      child: const Text('Отменить импорт'),
                    ),
                ],
              ),
            ),
          ),
      ],
      const SizedBox(height: 32),
      const Text('Олений Music · Flutter 1.4.2'),
      const CheckAppUpdatesButton(),
      const SizedBox(height: 6),
      const Text('Android · iOS · macOS · Windows · Linux'),
      const SizedBox(height: 24),
    ],
  );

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

  Future<void> showLogin() async {
    final result = await showDialog<AccountCredentials>(
      context: context,
      builder: (context) => const AccountDialog(),
    );
    if (result != null && mounted) {
      await c.authenticate(
        result.base,
        result.email,
        result.password,
        result.name,
      );
    }
  }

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

  void showPlayer() {
    final platform = Theme.of(context).platform;
    if (platform == TargetPlatform.android ||
        platform == TargetPlatform.macOS) {
      Widget player(BuildContext playerContext) => MobilePlayer(
        controller: c,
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
        showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          useSafeArea: true,
          showDragHandle: false,
          builder: (sheetContext) => SizedBox(
            height: MediaQuery.sizeOf(sheetContext).height * .96,
            child: player(sheetContext),
          ),
        );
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

String time(Duration duration) {
  final seconds = duration.inSeconds.clamp(0, 999999);
  return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
}

class PlayerBar extends StatelessWidget {
  const PlayerBar({
    required this.controller,
    this.onExpand,
    this.expanded = false,
    super.key,
  });
  final MusicController controller;
  final VoidCallback? onExpand;
  final bool expanded;
  @override
  Widget build(BuildContext context) {
    final track = controller.current == null
        ? null
        : controller.displayTrack(controller.current!);
    if (track == null) return const SizedBox.shrink();
    final player = controller.playback.player;
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final controls = StreamBuilder<bool>(
      stream: player.stream.playing,
      initialData: player.state.playing,
      builder: (context, snapshot) => Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            tooltip: 'Предыдущий',
            onPressed: controller.previous,
            icon: const Icon(Icons.skip_previous),
          ),
          IconButton.filled(
            tooltip: snapshot.data! ? 'Пауза' : 'Воспроизвести',
            iconSize: expanded ? 40 : 26,
            onPressed: () => controller.playback.toggle().catchError(
              (Object e) => controller.report(e),
            ),
            icon: Icon(snapshot.data! ? Icons.pause : Icons.play_arrow),
          ),
          IconButton(
            tooltip: 'Следующий',
            onPressed: controller.next,
            icon: const Icon(Icons.skip_next),
          ),
        ],
      ),
    );
    final timeline = StreamBuilder<Duration>(
      stream: player.stream.duration,
      initialData: player.state.duration,
      builder: (context, duration) => StreamBuilder<Duration>(
        stream: player.stream.position,
        initialData: player.state.position,
        builder: (context, position) {
          final max = duration.data!.inMilliseconds.toDouble();
          return Row(
            children: [
              if (expanded || wide)
                Text(
                  time(position.data!),
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              Expanded(
                child: Slider(
                  value: max > 0
                      ? position.data!.inMilliseconds.toDouble().clamp(0, max)
                      : 0,
                  max: max > 0 ? max : 1,
                  onChanged: max > 0
                      ? (value) => controller.playback.seek(
                          Duration(milliseconds: value.round()),
                        )
                      : null,
                ),
              ),
              if (expanded || wide)
                Text(
                  time(duration.data!),
                  style: Theme.of(context).textTheme.labelSmall,
                ),
            ],
          );
        },
      ),
    );
    if (expanded) {
      return Column(children: [timeline, const SizedBox(height: 8), controls]);
    }
    // A Slider fills any bounded height, so the bar must not inherit one.
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [bar(context, track, wide, timeline, controls)],
    );
  }

  Widget bar(
    BuildContext context,
    Track track,
    bool wide,
    Widget timeline,
    Widget controls,
  ) {
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
        child: Row(
          children: [
            Expanded(
              flex: 3,
              child: InkWell(
                onTap: onExpand,
                child: Row(
                  children: [
                    Artwork(track: track, size: 42),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            track.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          Text(
                            track.artist,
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
            if (wide)
              Expanded(
                flex: 4,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: timeline,
                ),
              ),
            controls,
          ],
        ),
      ),
    );
  }
}
