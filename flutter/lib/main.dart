import 'dart:async';

import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;

import 'app_theme.dart';
import 'controller.dart';
import 'screens/music_shell.dart';
import 'widgets/account_boundary.dart';
import 'widgets/app_update_scope.dart';
import 'widgets/artwork.dart';
export 'screens/music_shell.dart' show MusicShell;
export 'widgets/artwork.dart' show Artwork;
export 'widgets/player_bar.dart' show PlayerBar, time;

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
        title: 'WaveSound',
        builder: (context, child) {
          final media = MediaQuery.of(context);
          return MediaQuery(
            data: media.copyWith(
              disableAnimations:
                  media.disableAnimations || !controller.animationsEnabled,
            ),
            child: child!,
          );
        },
        debugShowCheckedModeBanner: false,
        theme: buildTheme(controller.design, Brightness.light),
        darkTheme: buildTheme(controller.design, Brightness.dark),
        themeAnimationDuration: controller.animationsEnabled
            ? const Duration(milliseconds: 200)
            : Duration.zero,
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
  late (String, bool) _appearance;
  (String, bool) get _current =>
      (widget.controller.design, widget.controller.animationsEnabled);
  @override
  void initState() {
    super.initState();
    _appearance = _current;
    widget.controller.addListener(_changed);
  }

  void _changed() {
    if (mounted && _current != _appearance) {
      setState(() => _appearance = _current);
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
