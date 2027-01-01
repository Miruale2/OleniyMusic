part of 'music_shell.dart';

mixin _HomePage on _ShellState {
  List<Track>? _source;
  int _rankingRevision = -1;
  final _first = <Track>[];
  final _top = <Track>[];
  final _liked = <Track>[];

  // The controller replaces the visible list on library or account changes.
  // Keep only the rows actually shown, preserving library order on ties.
  void _updateShelves() {
    final tracks = c.tracks;
    if (identical(tracks, _source) && _rankingRevision == c.listeningRevision) {
      return;
    }
    _source = tracks;
    _rankingRevision = c.listeningRevision;
    _first.clear();
    _top.clear();
    _liked.clear();
    for (final t in tracks) {
      if (t.liked && _liked.length < 10) _liked.add(t);
      if (t.status != 'ready' ||
          (t.localPath == null &&
              (t.kind == 'discovery' || t.kind == 'hitmox'))) {
        continue;
      }
      if (_first.length < 16) _first.add(t);
      final score = c.listened[t.id] ?? 0;
      if (score <= 0 ||
          (_top.length == 10 && score <= c.listened[_top.last.id]!)) {
        continue;
      }
      var index = _top.length;
      while (index > 0 && score > c.listened[_top[index - 1].id]!) {
        index--;
      }
      _top.insert(index, t);
      if (_top.length > 10) _top.removeLast();
    }
  }

  Widget home(BuildContext context, double inset) {
    _updateShelves();
    final recent = <String, Track>{
      for (final t in c.recent) t.id: t,
    }.values.take(16).toList();
    final shelf = recent.isEmpty ? List<Track>.of(_first) : recent;
    final picks = _top.isNotEmpty ? _top : _liked;
    final textScale = MediaQuery.textScalerOf(context);
    final tile = MediaQuery.sizeOf(context).width < 380 ? 114.0 : 132.0;
    Widget heading(String title, {VoidCallback? more}) => SliverToBoxAdapter(
      child: Padding(
        padding: EdgeInsets.fromLTRB(inset, 20, inset, 12),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -.6,
                ),
              ),
            ),
            if (more != null)
              IconButton(
                tooltip: 'Показать все',
                onPressed: more,
                icon: const Icon(Icons.chevron_right_rounded),
              ),
          ],
        ),
      ),
    );
    return CustomScrollView(
      key: const PageStorageKey('home'),
      slivers: [
        SliverToBoxAdapter(child: _WaveHero(controller: c)),
        if (shelf.isNotEmpty) ...[
          heading(
            recent.isEmpty ? 'Из библиотеки' : 'Недавно слушали',
            more: () {
              navigate(2);
              if (recent.isNotEmpty)
                setState(() => libraryView = _LibraryView.history);
            },
          ),
          SliverToBoxAdapter(
            child: SizedBox(
              height:
                  tile +
                  18 +
                  textScale.scale(15) * 1.5 +
                  textScale.scale(13) * 1.5,
              child: ListView.separated(
                key: const PageStorageKey('recent-shelf'),
                padding: EdgeInsets.symmetric(horizontal: inset),
                scrollDirection: Axis.horizontal,
                itemCount: shelf.length,
                separatorBuilder: (_, _) => const SizedBox(width: 14),
                itemBuilder: (context, index) {
                  final t = c.displayTrack(shelf[index]);
                  return SizedBox(
                    width: tile,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: () => c.selectTrack(t, shelf),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Stack(
                            children: [
                              Artwork(track: t, size: tile),
                              if (c.current?.id == t.id)
                                const Positioned(
                                  bottom: 8,
                                  right: 8,
                                  child: CircleAvatar(
                                    radius: 15,
                                    backgroundColor: Color(0xDD15131E),
                                    child: Icon(
                                      Icons.equalizer_rounded,
                                      size: 19,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 9),
                          Text(
                            t.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                              height: 1.3,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            t.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Theme.of(
                                context,
                              ).colorScheme.onSurfaceVariant,
                              fontSize: 13,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ] else
          SliverToBoxAdapter(
            child: Center(
              child: FilledButton.tonalIcon(
                onPressed: c.busy ? null : showImport,
                icon: const Icon(Icons.add),
                label: const Text('Добавить музыку'),
              ),
            ),
          ),
        if (picks.isNotEmpty) ...[
          heading(
            _top.isEmpty ? 'Любимые треки' : 'Часто слушаете',
            more: () => navigate(_top.isEmpty ? 3 : 4),
          ),
          trackSliver(picks.take(10).toList(), inset),
        ],
        const SliverToBoxAdapter(child: SizedBox(height: 24)),
      ],
    );
  }
}

class _WaveHero extends StatelessWidget {
  const _WaveHero({required this.controller});
  final MusicController controller;

  void _suggestions(BuildContext context) {
    final c = controller;
    final scope = c.session?.scope;
    final results = WaveDiscovery(
      c.catalog,
    ).find(c.tracks, c.listened, c.history, c.waveFeedback.excludedArtists);
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => FractionallySizedBox(
        heightFactor: .75,
        child: Column(
          children: [
            Text(
              'За пределами библиотеки',
              style: Theme.of(sheet).textTheme.titleLarge,
            ),
            const Padding(
              padding: EdgeInsets.all(14),
              child: Text(
                'Нажми на песню, чтобы открыть её в сервисе.',
                textAlign: TextAlign.center,
              ),
            ),
            Expanded(
              child: FutureBuilder<List<Track>>(
                future: results,
                builder: (_, state) {
                  if (scope != c.session?.scope || !c.online)
                    return const Center(child: Text('Нет подключения'));
                  if (state.connectionState != ConnectionState.done)
                    return const Center(child: CircularProgressIndicator());
                  final tracks = state.data ?? [];
                  if (tracks.isEmpty)
                    return Center(
                      child: Text(
                        state.hasError
                            ? 'Каталоги временно недоступны'
                            : 'Новых песен пока нет',
                      ),
                    );
                  return ListView.builder(
                    itemCount: tracks.length,
                    itemBuilder: (_, i) {
                      final t = tracks[i];
                      return ListTile(
                        leading: Artwork(track: t),
                        title: Text(
                          t.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${t.artist} · ${t.providerName}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: const Icon(Icons.open_in_new_rounded),
                        onTap: () {
                          if (scope == c.session?.scope && c.online)
                            c.selectTrack(t, [t]);
                        },
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _configure(BuildContext context) {
    final c = controller;
    final seeds = <String, Track>{
      for (final t in [
        if (c.current != null) c.current!,
        ...c.recent,
        ...c.favorites,
        ...c.tracks,
      ])
        if ((t.kind != 'discovery' || t.localPath != null) &&
            t.status == 'ready' &&
            (t.kind != 'hitmox' || t.localPath != null))
          t.id: t,
    }.values.take(30).toList();
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .84,
      ),
      builder: (sheet) => ListView(
        shrinkWrap: true,
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 18),
            child: Text(
              'Запустить волну',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
          ),
          for (final mode in WaveMode.values)
            ListTile(
              leading: Icon(switch (mode) {
                WaveMode.balanced => Icons.graphic_eq_rounded,
                WaveMode.familiar => Icons.favorite_rounded,
                WaveMode.fresh => Icons.explore_rounded,
              }),
              title: Text(mode.label),
              subtitle: Text(switch (mode) {
                WaveMode.balanced => 'Знакомые и новые треки вперемешку',
                WaveMode.familiar => 'Больше лайков и частых прослушиваний',
                WaveMode.fresh => 'Больше непрослушанного из библиотеки',
              }),
              selected: c.waveActive && c.waveMode == mode,
              onTap: () {
                Navigator.pop(sheet);
                c.startWave(mode: mode);
              },
            ),
          if (c.online && seeds.isNotEmpty)
            ListTile(
              leading: const Icon(Icons.travel_explore_rounded),
              title: const Text('Найти новое'),
              subtitle: const Text(
                'Поиск по любимым исполнителям в Яндекс Музыке и YouTube Music',
              ),
              onTap: () {
                Navigator.pop(sheet);
                _suggestions(context);
              },
            ),
          if (c.waveActive)
            ListTile(
              leading: const Icon(Icons.queue_music),
              title: const Text('Обычная очередь'),
              onTap: () {
                Navigator.pop(sheet);
                c.stopWave();
              },
            ),
          if (seeds.isNotEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(18, 18, 18, 10),
              child: Text(
                'Волна по треку',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
            ),
          for (final t in seeds)
            ListTile(
              leading: Artwork(track: t),
              title: Text(
                t.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                t.artist,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () {
                Navigator.pop(sheet);
                c.startWave(seed: t);
              },
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final active = c.waveActive && c.current != null;
    return SizedBox(
      height: (MediaQuery.sizeOf(context).height * .33).clamp(244.0, 352.0),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: StreamBuilder<bool>(
              stream: c.current == null
                  ? null
                  : c.playback.player.stream.playing,
              initialData: c.current != null && c.playback.player.state.playing,
              builder: (_, state) => _WaveHalo(
                c.current == null ? null : c.displayTrack(c.current!),
                playing: c.current != null && state.data == true,
                reactive: c.reactiveHalo,
                onError: () {
                  if (!c.reactiveHalo) return;
                  unawaited(c.setReactiveHalo(false));
                  c.report(
                    'Реакция на звук недоступна. Проверь разрешение на микрофон.',
                  );
                },
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 22),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                StreamBuilder<bool>(
                  stream: active ? c.playback.player.stream.playing : null,
                  initialData: active && c.playback.player.state.playing,
                  builder: (context, state) {
                    final playing = active && state.data == true;
                    return TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 12,
                        ),
                      ),
                      onPressed: c.waveLoading
                          ? null
                          : () {
                              if (active) {
                                c.playback.toggle();
                              } else {
                                c.startWave();
                              }
                            },
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (c.waveLoading)
                              const SizedBox.square(
                                dimension: 32,
                                child: CircularProgressIndicator(
                                  color: Colors.white,
                                  strokeWidth: 3,
                                ),
                              )
                            else
                              Icon(
                                playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                size: 54,
                                color: Colors.white,
                                semanticLabel: playing
                                    ? 'Пауза'
                                    : 'Включить волну',
                              ),
                            const SizedBox(width: 4),
                            const Text(
                              'Моя волна',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 36,
                                fontWeight: FontWeight.w900,
                                letterSpacing: -1.3,
                                shadows: [
                                  Shadow(color: Colors.black45, blurRadius: 18),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
                if (active && c.waveTitle != 'Моя волна')
                  Text(
                    c.waveTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white),
                  ),
                const SizedBox(height: 10),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.white,
                    backgroundColor: const Color(0x88262341),
                    side: const BorderSide(color: Colors.white24),
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                  ),
                  onPressed: c.waveLoading ? null : () => _configure(context),
                  icon: const Icon(Icons.tune_rounded, size: 18),
                  label: const Text('Настроить'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _WaveHalo extends StatefulWidget {
  const _WaveHalo(
    this.track, {
    required this.playing,
    required this.reactive,
    required this.onError,
  });
  final bool playing, reactive;
  final VoidCallback onError;
  final Track? track;
  @override
  State<_WaveHalo> createState() => _WaveHaloState();
}

class _WaveHaloState extends State<_WaveHalo>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  final motion = HaloMotion();
  final contours = _Contours();
  bool get animateShape => widget.playing || widget.track == null;
  late final ticker = createTicker(_tick);
  void _tick(Duration elapsed) {
    motion.tick(elapsed.inMicroseconds, animateShape: animateShape);
    if (!animateShape && !motion.transitioning) _syncMotion();
  }

  StreamSubscription<dynamic>? levels;
  bool foreground = true;
  bool enabled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    foreground = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    _syncMotion();
  }

  void _syncMotion() {
    final animate =
        enabled && foreground && (animateShape || motion.transitioning);
    if (animate && !ticker.isActive) ticker.start();
    if (!animate && ticker.isActive) {
      ticker.stop();
      motion.reset();
    }
    if (!animate ||
        !widget.playing ||
        !widget.reactive ||
        !Platform.isAndroid) {
      levels?.cancel();
      levels = null;
      motion.sample(0, 0);
    } else {
      levels ??= const EventChannel('wavesound/levels')
          .receiveBroadcastStream()
          .listen(
            (event) {
              final pair = event as List;
              motion.sample(
                (pair[0] as num).toDouble(),
                (pair[1] as num).toDouble(),
              );
            },
            onError: (Object _) {
              if (mounted) widget.onError();
            },
          );
    }
  }

  void _setAccent(Color? color) {
    motion.transitionTo(color, animate: enabled && foreground);
    _syncMotion();
  }

  int generation = 0;
  Timer? paletteTimer;

  @override
  void didUpdateWidget(_WaveHalo oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncMotion();
    if (oldWidget.track?.id != widget.track?.id ||
        oldWidget.track?.artwork != widget.track?.artwork) {
      _updateColor();
    }
  }

  void _updateColor() {
    final track = widget.track;
    final request = ++generation;
    paletteTimer?.cancel();
    if (!TickerMode.valuesOf(context).enabled) return;
    _setAccent(
      track == null
          ? null
          : HSVColor.fromAHSV(
              1,
              (track.id.hashCode % 360).toDouble(),
              .8,
              1,
            ).toColor(),
    );
    final cache = ArtworkScope.maybeOf(context);
    if (track == null || cache == null) return;
    paletteTimer = Timer(const Duration(milliseconds: 350), () async {
      try {
        final path = await cache.resolve(track);
        if (!mounted || generation != request || path == null) return;
        final color = await coverAccent(path);
        if (!mounted || generation != request || color == null) return;
        _setAccent(color);
      } catch (_) {
        // A missing cover keeps the track-specific fallback palette.
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    enabled =
        TickerMode.valuesOf(context).enabled &&
        !MediaQuery.disableAnimationsOf(context);
    _updateColor();
    _syncMotion();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    paletteTimer?.cancel();
    levels?.cancel();
    ticker.dispose();
    motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(painter: _HaloPainter(motion, contours)),
  );
}

class _HaloPainter extends CustomPainter {
  final _Contours contours;
  _HaloPainter(this.motion, this.contours) : super(repaint: motion);
  Color? _lastAccent;
  List<Color> _palette = spectrum;

  List<Color> get palette {
    final accent = motion.accent;
    if (accent == _lastAccent) return _palette;
    _lastAccent = accent;
    if (accent == null) return _palette = spectrum;
    final hsv = HSVColor.fromColor(accent);
    return _palette = [
      for (final offset in const [0, 26, 64, 15, -45, -90, -50, -18, 0])
        hsv.withHue((hsv.hue + offset) % 360).toColor(),
    ];
  }

  final HaloMotion motion;
  static const spectrum = [
    Color(0xFFFF505D),
    Color(0xFFFFAD39),
    Color(0xFFFF4EAB),
    Color(0xFF933CFF),
    Color(0xFF376AFF),
    Color(0xFF25E9FF),
    Color(0xFF8052FF),
    Color(0xFFFF398A),
    Color(0xFFFF505D),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final t = motion.phase * 2 * math.pi;
    final pulse = 1 + .105 * motion.bass;
    final tint = 68 * motion.treble - 24 * motion.bass;
    final center = size.center(Offset.zero);
    final w = math.min(size.width * .395, size.height * .69) * pulse;
    final h = size.height * .35 * pulse;
    final bounds = Rect.fromCenter(center: center, width: w * 2, height: h * 2);
    final shader = SweepGradient(
      colors: tint.abs() < .5
          ? palette
          : palette.map((c) {
              final hsv = HSVColor.fromColor(c);
              return hsv.withHue((hsv.hue + tint) % 360).toColor();
            }).toList(),
      transform: GradientRotation(t),
    ).createShader(bounds);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawOval(
      bounds.inflate(h * .36),
      Paint()
        ..shader = const RadialGradient(
          radius: .5,
          colors: [Color(0xFF2D1659), Color(0xBB6018BC), Color(0x006018BC)],
          stops: [0, .62, 1],
        ).createShader(bounds.inflate(h * .36)),
    );
    final paths = contours.paths(center, w, h, t);
    final paint = Paint()
      ..shader = shader
      ..style = PaintingStyle.stroke;
    for (var i = 0; i <= 12; i++) {
      final f = i / 12;
      final path = paths[i];
      if (i == 6) {
        canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = h * .32
            ..shader = shader
            ..color = Colors.white.withValues(alpha: .24),
        );
      }
      paint.strokeWidth = 1.1 + 1.7 * math.sin(math.pi * f);
      paint.color = Colors.white.withValues(alpha: .18 + .59 * f * f);
      canvas.drawPath(path, paint);
    }
    canvas.drawOval(
      bounds,
      Paint()
        ..shader = const RadialGradient(
          radius: .5,
          colors: [Color(0xDD100927), Color(0x00100927)],
        ).createShader(bounds),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HaloPainter oldDelegate) =>
      oldDelegate.motion != motion || oldDelegate.contours != contours;
}

// While paused, palette transitions only change the shader.
class _Contours {
  Object? _key;
  final _paths = <Path>[];
  List<Path> paths(Offset center, double w, double h, double t) {
    final key = (center, w, h, t);
    if (_key == key) return _paths;
    _key = key;
    _paths.clear();
    // Two contours share the same angle samples but drift independently.
    final inner = <Offset>[], outer = <Offset>[];
    for (var i = 0; i < 80; i++) {
      final a = 2 * math.pi * i / 80;
      final ray = Offset(w * math.cos(a), h * math.sin(a));
      inner.add(
        center +
            ray *
                (.78 +
                    .09 * math.sin(3 * a + 2 * t) +
                    .05 * math.cos(5 * a - t)),
      );
      outer.add(
        center +
            ray *
                (1.03 +
                    .13 * math.cos(4 * a - 2 * t) +
                    .10 * math.sin(3 * a + t)),
      );
    }

    for (var i = 0; i <= 12; i++) {
      final f = i / 12;
      final path = Path();
      for (var j = 0; j < inner.length; j++) {
        final x = inner[j].dx + (outer[j].dx - inner[j].dx) * f;
        final y = inner[j].dy + (outer[j].dy - inner[j].dy) * f;
        if (j == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      _paths.add(path..close());
    }
    return _paths;
  }
}
