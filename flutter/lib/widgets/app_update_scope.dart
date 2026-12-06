import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../controller.dart';
import '../services/app_updates.dart';

class AppUpdateScope extends StatefulWidget {
  const AppUpdateScope({
    super.key,
    required this.controller,
    required this.child,
  });
  final MusicController controller;
  final Widget child;
  @override
  State<AppUpdateScope> createState() => _AppUpdateScopeState();
}

class _AppUpdateScopeState extends State<AppUpdateScope>
    with WidgetsBindingObserver {
  final updater = AppUpdates();
  Timer? timer;
  AppUpdate? available;
  File? downloaded;
  String? dismissed;
  bool checking = false, downloading = false;
  int received = 0, total = 0;
  String? message;
  DateTime? lastCheck;
  bool foreground = true;
  late bool _wasOnline;
  bool get online => widget.controller.online;
  Directory get directory =>
      Directory(p.join(widget.controller.store.directory.path, 'updates'));

  @override
  void initState() {
    super.initState();
    _wasOnline = online;
    WidgetsBinding.instance.addObserver(this);
    widget.controller.addListener(changed);
    // Tests/embedded shells do not opt into network update checks.
    if (widget.controller.requireAccount) {
      timer = Timer.periodic(const Duration(hours: 6), (_) => check());
      WidgetsBinding.instance.addPostFrameCallback((_) => check());
    }
  }

  void changed() {
    if (!mounted || online == _wasOnline) return;
    _wasOnline = online;
    setState(() {});
    if (widget.controller.requireAccount && online) unawaited(check());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground && widget.controller.requireAccount) unawaited(check());
  }

  Future<void> check({bool manual = false}) async {
    if (!mounted || checking || !foreground || !online) return;
    if (!manual &&
        lastCheck != null &&
        DateTime.now().difference(lastCheck!) < const Duration(hours: 6))
      return;
    setState(() {
      checking = true;
      lastCheck = DateTime.now();
    });
    try {
      final update = await updater.check();
      if (!mounted) return;
      setState(() {
        if (available?.key != update?.key) downloaded = null;
        available = update;
        if (manual) dismissed = null;
        message = manual && update == null
            ? 'Установлена актуальная версия'
            : null;
      });
      // Automatic transfer only on Android's unmetered network. Installation
      // is ALWAYS a visible Package Installer confirmation, never silent.
      if (update != null &&
          downloaded == null &&
          !manual &&
          Platform.isAndroid) {
        try {
          final unmetered = await const MethodChannel(
            'dev.oleniy.music/updates',
          ).invokeMethod<bool>('unmetered');
          if (unmetered == true && mounted && online) unawaited(fetchUpdate());
        } catch (_) {
          // Other platforms and denied network state simply offer the button.
        }
      }
    } catch (_) {
      if (mounted && manual)
        setState(
          () => message = 'Не удалось проверить обновления. Попробуйте позже.',
        );
    } finally {
      if (mounted) setState(() => checking = false);
    }
  }

  Future<void> fetchUpdate() async {
    final update = available;
    if (update == null || downloading || !online) return;
    setState(() {
      downloading = true;
      message = null;
      received = 0;
      total = update.bytes;
    });
    try {
      final file = await updater.download(
        update,
        directory,
        cancelled: () => !mounted || !online,
        onProgress: (value, max) {
          if (mounted)
            setState(() {
              received = value;
              total = max;
            });
        },
      );
      if (mounted && available?.key == update.key)
        setState(() {
          downloaded = file;
          message = 'Пакет скачан, SHA-256 проверен';
        });
    } catch (_) {
      if (mounted)
        setState(
          () => message =
              'Не удалось скачать или проверить обновление. Повторите загрузку.',
        );
    } finally {
      if (mounted) setState(() => downloading = false);
    }
  }

  Future<void> install() async {
    final file = downloaded;
    if (file == null) return;
    try {
      if (Platform.isAndroid) {
        final result = await const MethodChannel('dev.oleniy.music/updates')
            .invokeMethod<String>('install', {
              'path': file.path,
              'build': available!.build,
            });
        if (mounted && result == 'permission') {
          setState(
            () => message =
                'Разрешите обновления из Олений Music и снова нажмите «Установить»',
          );
        }
      } else if (Platform.isWindows) {
        // Installer is interactive; never run downloaded content through a shell.
        await Process.start(
          file.path,
          const [],
          mode: ProcessStartMode.detached,
        );
      } else if (Platform.isMacOS) {
        await Process.run('/usr/bin/open', [file.path]);
      } else if (Platform.isLinux) {
        // Archive is intentionally not executed or unpacked over a running app.
        await launchUrl(Uri.directory(directory.path));
        if (mounted)
          setState(
            () => message =
                'Распакуйте архив в папку приложения и перезапустите его',
          );
      } else if (Platform.isIOS) {
        await launchUrl(available!.page, mode: LaunchMode.externalApplication);
      }
    } catch (_) {
      if (mounted)
        setState(
          () => message =
              'Не удалось открыть установщик. Пакет сохранён в папке обновлений.',
        );
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(changed);
    updater.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final update = available;
    return _UpdatesAccess(
      check: () => check(manual: true),
      checking: checking,
      child: Column(
        children: [
          Expanded(child: widget.child),
          if (online && update != null && dismissed != update.key)
            Material(
              color: Theme.of(context).colorScheme.surfaceContainerHigh,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Доступна версия ${update.version}',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      if (message != null) Text(message!),
                      if (downloading)
                        LinearProgressIndicator(
                          value: total == 0 ? null : received / total,
                        ),
                      if (Platform.isIOS)
                        const Text(
                          'iPhone: новая IPA требует подписи через AltStore/Sideloadly.',
                        ),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: 8,
                        children: [
                          TextButton(
                            onPressed: downloading
                                ? null
                                : () => setState(() => dismissed = update.key),
                            child: const Text('Позже'),
                          ),
                          if (Platform.isIOS)
                            FilledButton(
                              onPressed: () => launchUrl(
                                update.page,
                                mode: LaunchMode.externalApplication,
                              ),
                              child: const Text('Открыть релиз'),
                            )
                          else if (downloaded == null)
                            FilledButton(
                              onPressed: downloading ? null : fetchUpdate,
                              child: Text(
                                downloading
                                    ? 'Загрузка…'
                                    : 'Скачать обновление',
                              ),
                            )
                          else
                            FilledButton(
                              onPressed: install,
                              child: Text(
                                Platform.isLinux
                                    ? 'Открыть папку'
                                    : 'Установить',
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (online && message != null && update == null)
            Material(
              child: ListTile(
                dense: true,
                title: Text(message!),
                trailing: IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => message = null),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _UpdatesAccess extends InheritedWidget {
  const _UpdatesAccess({
    required this.check,
    required this.checking,
    required super.child,
  });
  final VoidCallback check;
  final bool checking;
  @override
  bool updateShouldNotify(_UpdatesAccess oldWidget) =>
      checking != oldWidget.checking;
}

class CheckAppUpdatesButton extends StatelessWidget {
  const CheckAppUpdatesButton({super.key});
  @override
  Widget build(BuildContext context) {
    final access = context.dependOnInheritedWidgetOfExactType<_UpdatesAccess>();
    return OutlinedButton.icon(
      onPressed: access == null || access.checking ? null : access.check,
      icon: const Icon(Icons.system_update_alt),
      label: Text(
        access?.checking == true
            ? 'Проверяем обновления…'
            : 'Проверить обновления',
      ),
    );
  }
}
