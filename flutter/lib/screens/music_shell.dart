import 'social_page.dart';
import 'dart:io' show Platform;
import '../widgets/cover_accent.dart';
import '../app_theme.dart';
import '../widgets/halo_motion.dart';
import 'dart:async';
import 'dart:math' as math;

// Same Material deprecation info as in main.dart; not repeated per split file.
// ignore: deprecated_member_use
import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../controller.dart';
import '../models.dart';
import '../services/app_updates.dart';
import '../services/wave_mix.dart';
import '../services/wave_discovery.dart';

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
  bool playerOpen = false;
  int page = 0;
  String filter = '';
  final search = TextEditingController();
  Playlist? selectedPlaylist;
  _LibraryView libraryView = _LibraryView.tracks;
  int searchKind = 0;
  Timer? debounce;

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
    'Поиск',
    'Библиотека',
    'Избранное',
    'Статистика',
    'Настройки',
    'Аккаунт',
  ];
  static const icons = [
    Icons.home_outlined,
    Icons.search_rounded,
    Icons.library_music_outlined,
    Icons.favorite_outline,
    Icons.bar_chart,
    Icons.settings_outlined,
    Icons.person_outline_rounded,
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    c.addListener(onController);
  }

  bool _miniMoving = false;
  bool _refreshPending = false;
  final _miniRevision = ValueNotifier<int>(0);
  final _pageRevision = ValueNotifier<int>(0);
  Object? _builtShell;
  Object get _shellState => (
    c.design,
    c.animationsEnabled,
    c.current != null,
    c.connection,
    c.session,
    c.profileName,
    c.busy,
    c.busy ? c.progress : '',
  );

  void _refreshPage({required bool updateBar}) {
    if (_builtShell != _shellState) {
      setState(() {});
      return;
    }
    _pageRevision.value++;
    if (updateBar && c.current != null) _miniRevision.value++;
  }

  // Wait for the actual last frame, including interrupted drags and cancels.
  void _onMiniSwipe(bool moving) {
    if (!mounted) return;
    _miniMoving = moving;
    if (!moving && _refreshPending) {
      _refreshPending = false;
      if (!playerOpen) _refreshPage(updateBar: false);
    }
  }

  void onController() {
    if (!mounted) return;
    if (!playerOpen) {
      if (!_miniMoving) {
        _refreshPage(updateBar: true);
      } else {
        _refreshPending = true;
        _miniRevision.value++;
      }
    }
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
    _miniRevision.dispose();
    _pageRevision.dispose();
    search.dispose();
    debounce?.cancel();
    super.dispose();
  }

  int previousPage = 0;
  static final _homeTheme = ThemeData(
    useMaterial3: true,
    scaffoldBackgroundColor: const Color(0xFF0D0D12),
    colorScheme: ColorScheme.fromSeed(
      seedColor: const Color(0xFFBCAEFF),
      brightness: Brightness.dark,
      surface: const Color(0xFF0D0D12),
    ),
    navigationBarTheme: const NavigationBarThemeData(
      backgroundColor: Color(0xFF15151C),
      indicatorColor: Color(0xFF42395C),
    ),
  );
  String previousFilter = '';
  static const tabs = [0, 2, 3, 6];

  @override
  void navigate(int value) {
    debounce?.cancel();
    FocusScope.of(context).unfocus();
    if (value == 1 && page != 1) {
      previousPage = page;
      previousFilter = filter;
    }
    final returning = page == 1 && value == previousPage;
    setState(() {
      page = value;
      filter = returning ? previousFilter : '';
      search.text = filter;
      searchKind = 0;
      if (!returning && value != 1) {
        selectedPlaylist = null;
        libraryView = _LibraryView.tracks;
      }
    });
    if (value == 1) unawaited(c.searchCatalog(''));
  }

  Widget _header(BuildContext context, bool wide) {
    if (page == 1) {
      return Row(
        children: [
          BackButton(onPressed: () => navigate(previousPage)),
          Expanded(
            child: TextField(
              key: const ValueKey("catalog-search"),
              autofocus: true,
              controller: search,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Трек, исполнитель, альбом или ссылка',
                hintMaxLines: 1,
                suffixIcon: search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Очистить',
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          search.clear();
                          setFilter('');
                        },
                      ),
              ),
              onChanged: setFilter,
              onSubmitted: (q) {
                debounce?.cancel();
                c.searchCatalog(q);
              },
            ),
          ),
        ],
      );
    }
    return Row(
      children: [
        if (page == 0 && !wide) ...[
          const _BrandIcon(),
          const SizedBox(width: 7),
        ],
        if (!tabs.contains(page) && !wide)
          BackButton(onPressed: () => navigate(0)),
        Expanded(
          child: Text(
            selectedPlaylist?.title ??
                (page == 0 && !wide ? 'WaveSound' : labels[page]),
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w900,
              letterSpacing: -.9,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (c.connection == AccountConnection.offline)
          IconButton(
            tooltip: 'Нет связи с сервером. Проверить подключение',
            icon: const Icon(Icons.cloud_off_outlined),
            onPressed: c.refreshConnection,
          ),
        PopupMenuButton<int>(
          tooltip: 'Меню',
          icon: const Icon(Icons.more_horiz_rounded),
          onSelected: (id) {
            if (id == 8) {
              showImport();
            } else if (id == 7) {
              c.run(c.sync);
            } else {
              navigate(id);
            }
          },
          itemBuilder: (_) => [
            for (final (id, icon, label) in [
              (8, Icons.add_rounded, 'Добавить музыку'),
              if (c.session != null)
                (7, Icons.sync_rounded, 'Синхронизировать'),
              (4, icons[4], labels[4]),
              (5, icons[5], labels[5]),
            ])
              PopupMenuItem(
                value: id,
                enabled: id < 6 || !c.busy,
                child: Row(
                  children: [
                    Icon(icon),
                    const SizedBox(width: 12),
                    Text(label),
                  ],
                ),
              ),
          ],
        ),
        IconButton(
          tooltip: 'Поиск',
          icon: const Icon(Icons.search_rounded, size: 29),
          onPressed: () => navigate(1),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    _builtShell = _shellState;
    final theme = Theme.of(context);

    return PopScope(
      canPop: page == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) navigate(page == 1 ? previousPage : 0);
      },
      child: Theme(
        data:
            page == 0 &&
                (c.design == 'google' ||
                    c.design == 'forest' ||
                    theme.brightness == Brightness.light)
            ? _homeTheme
            : theme,
        child: TickerMode(
          enabled: !playerOpen,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              disableAnimations:
                  !c.animationsEnabled ||
                  MediaQuery.disableAnimationsOf(context),
            ),
            child: Builder(builder: _content),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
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
                              _BrandIcon(),
                              SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  'WaveSound',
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
                          10,
                          wide ? 32 : 12,
                          6,
                        ),
                        child: _header(context, wide),
                      ),
                      if (page == 2 || page == 3)
                        Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: wide ? 32 : 20,
                            vertical: 8,
                          ),
                          child: TextField(
                            controller: search,
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.search),
                              hintText: 'Поиск в библиотеке',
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
                      Expanded(
                        child: ListenableBuilder(
                          listenable: _pageRevision,
                          builder: (context, _) => pageBody(context, wide),
                        ),
                      ),
                      if (c.current != null &&
                          MediaQuery.viewInsetsOf(context).bottom == 0)
                        RepaintBoundary(
                          child: ListenableBuilder(
                            listenable: _miniRevision,
                            builder: (_, _) => PlayerBar(
                              controller: c,
                              onExpand: showPlayer,
                              onSwipe: _onMiniSwipe,
                            ),
                          ),
                        ),
                      if (!wide &&
                          (page == 1 ||
                              MediaQuery.viewInsetsOf(context).bottom == 0))
                        NavigationBar(
                          animationDuration:
                              MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : null,
                          height: 66,
                          elevation: 0,
                          selectedIndex: tabs.contains(page)
                              ? tabs.indexOf(page)
                              : 0,
                          onDestinationSelected: (index) =>
                              navigate(tabs[index]),
                          destinations: [
                            for (final i in tabs)
                              NavigationDestination(
                                icon: Icon(icons[i]),
                                selectedIcon: Icon(switch (i) {
                                  0 => Icons.home_rounded,
                                  2 => Icons.library_music_rounded,
                                  3 => Icons.favorite_rounded,
                                  _ => Icons.person_rounded,
                                }),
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
      if (value.trim().isEmpty) {
        c.searchCatalog('');
        return;
      }
      debounce = Timer(
        const Duration(milliseconds: 450),
        () => c.searchCatalog(value),
      );
    }
  }

  Widget pageBody(BuildContext context, bool wide) {
    final inset = wide ? 32.0 : 20.0;
    if (page == 0) return home(context, inset);
    if (page == 4) return statistics(inset);
    if (page == 5) return settings(inset);
    if (page == 6) return accountPage(inset);
    if (page == 1) return catalogPage(inset);
    return libraryPage(inset);
  }
}

class _BrandIcon extends StatelessWidget {
  const _BrandIcon();

  @override
  Widget build(BuildContext context) => ClipOval(
    child: ColoredBox(
      color: const Color(0xFF2D2E35),
      child: Image.asset(
        'assets/wavesound.png',
        width: 36,
        height: 36,
        cacheWidth: 144,
        excludeFromSemantics: true,
      ),
    ),
  );
}
