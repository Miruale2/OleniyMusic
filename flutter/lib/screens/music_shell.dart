import 'dart:async';

// Same Material deprecation info as in main.dart; not repeated per split file.
// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../controller.dart';
import '../models.dart';
import '../services/app_updates.dart';
import '../services/public_catalog.dart' show CatalogArtist;
import '../widgets/account_dialog.dart';
import '../widgets/app_update_scope.dart';
import '../widgets/artwork.dart';
import '../widgets/discovery_page.dart';
import '../widgets/mobile_player.dart';
import '../widgets/player_bar.dart';

part 'catalog_page.dart';
part 'dialogs.dart';
part 'full_player.dart';
part 'home_page.dart';
part 'library_page.dart';
part 'settings_page.dart';
part 'statistics_page.dart';
part 'track_list.dart';

class MusicShell extends StatefulWidget {
  const MusicShell({required this.controller, super.key});
  final MusicController controller;
  @override
  State<MusicShell> createState() => _MusicShellState();
}

/// State shared by the shell and the page mixins.
abstract class _ShellState extends State<MusicShell>
    with WidgetsBindingObserver {
  MusicController get c => widget.controller;
  int page = 0;
  String filter = '';
  final search = TextEditingController();
  Playlist? selectedPlaylist;
  bool showAlbums = false;
  int searchKind = 0;
  Timer? debounce;

  // Implemented by the page mixins or _MusicShellState.
  void navigate(int value);
  Future<String?> ask(String title, {String initial, String label});
  Future<void> newPlaylist();
  Future<void> addToPlaylist(Track track);
  void showImport();
  Future<void> showTrackAlbum(Track track);
  Widget empty(IconData icon, String title, String subtitle);
  Widget trackSliver(List<Track> items, double inset, {Playlist? playlist});
}

class _MusicShellState extends _ShellState
    with
        _TrackList,
        _Dialogs,
        _HomePage,
        _CatalogPage,
        _LibraryPage,
        _StatisticsPage,
        _SettingsPage,
        _FullPlayer {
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

  @override
  void navigate(int value) {
    setState(() {
      page = value;
      filter = '';
      search.clear();
      selectedPlaylist = null;
    });
    if (value == 1 && c.catalogTracks.isEmpty) unawaited(c.searchCatalog(''));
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

  Widget pageBody(bool wide) {
    final inset = wide ? 32.0 : 20.0;
    if (page == 0) return home(inset);
    if (page == 4) return statistics(inset);
    if (page == 5) return settings(inset);
    if (page == 1) return catalogPage(inset);
    return libraryPage(inset);
  }
}
