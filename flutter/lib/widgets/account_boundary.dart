import 'package:flutter/material.dart';

import '../controller.dart';
import 'account_dialog.dart';
import 'artwork.dart';
import 'mobile_player.dart';

class AccountBoundary extends StatefulWidget {
  const AccountBoundary({
    super.key,
    required this.controller,
    required this.child,
  });
  final MusicController controller;
  final Widget child;
  @override
  State<AccountBoundary> createState() => _AccountBoundaryState();
}

class _AccountBoundaryState extends State<AccountBoundary>
    with WidgetsBindingObserver {
  late int _mode;
  int get mode => !widget.controller.signedIn
      ? 0
      : widget.controller.offlineOnly
      ? 1
      : 2;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _mode = mode;
    widget.controller.addListener(_changed);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    widget.controller.setForeground(state == AppLifecycleState.resumed);
  }

  void _changed() {
    if (!mounted || mode == _mode) return;
    setState(() => _mode = mode);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && mode != 2) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => switch (_mode) {
    0 => AccountWelcome(controller: widget.controller),
    1 => OfflineLibrary(controller: widget.controller),
    _ => widget.child,
  };
}

class AccountWelcome extends StatelessWidget {
  const AccountWelcome({super.key, required this.controller});
  final MusicController controller;
  Future<void> _login(BuildContext context) async {
    final credentials = await showDialog<AccountCredentials>(
      context: context,
      builder: (_) => const AccountDialog(),
    );
    if (credentials != null && context.mounted) {
      await controller.authenticate(
        credentials.base,
        credentials.email,
        credentials.password,
        credentials.name,
      );
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) => Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.music_note_outlined, size: 64),
                  const SizedBox(height: 24),
                  Text(
                    'Олений Music',
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  const SizedBox(height: 16),
                  const Text(
                    'Войдите или создайте аккаунт. После первого входа аккаунт сохранится, '
                    'а скачанные треки будут доступны без интернета.',
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 24),
                  if (controller.busy)
                    const CircularProgressIndicator()
                  else
                    FilledButton(
                      onPressed: () => _login(context),
                      child: const Text('Войти или зарегистрироваться'),
                    ),
                  if (controller.error != null) ...[
                    const SizedBox(height: 16),
                    Text(controller.error!, textAlign: TextAlign.center),
                  ],
                  const SizedBox(height: 16),
                  const Text(
                    'Для первого входа нужен интернет.',
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class OfflineLibrary extends StatelessWidget {
  const OfflineLibrary({super.key, required this.controller});
  final MusicController controller;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) {
      final tracks = controller.tracks
          .where((t) => t.localPath != null && t.kind != 'demo')
          .toList();
      return Scaffold(
        appBar: AppBar(
          title: const Text('Скачанная музыка'),
          actions: [
            IconButton(
              tooltip: 'Проверить подключение',
              onPressed: () => controller.checkConnection(),
              icon: const Icon(Icons.refresh),
            ),
            IconButton(
              tooltip: 'Выйти из аккаунта',
              onPressed: controller.busy ? null : controller.logout,
              icon: const Icon(Icons.logout),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  controller.connection == AccountConnection.checking
                      ? 'Проверяем подключение. Скачанные треки уже доступны.'
                      : 'Нет связи с сервером. Вход сохранён; доступны только треки на устройстве.',
                  textAlign: TextAlign.center,
                ),
              ),
              if (controller.error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Text(
                    controller.error!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              Expanded(
                child: tracks.isEmpty
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Text(
                            'На устройстве пока нет скачанных треков.',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    : ListView.builder(
                        itemCount: tracks.length,
                        itemBuilder: (context, index) {
                          final track = tracks[index];
                          return ListTile(
                            leading: Artwork(track: track, size: 48),
                            title: Text(
                              track.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              track.artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: Icon(
                              track.id == controller.current?.id
                                  ? Icons.graphic_eq
                                  : Icons.offline_pin_outlined,
                            ),
                            onTap: () => controller.play(track, tracks),
                          );
                        },
                      ),
              ),
              if (controller.current != null)
                ListTile(
                  title: Text(
                    controller.current!.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: const Text('Открыть плеер'),
                  leading: IconButton(
                    tooltip: 'Предыдущий трек',
                    onPressed: controller.previous,
                    icon: const Icon(Icons.skip_previous),
                  ),
                  trailing: IconButton(
                    tooltip: 'Следующий трек',
                    onPressed: controller.next,
                    icon: const Icon(Icons.skip_next),
                  ),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => MobilePlayer(
                        controller: controller,
                        onArtist: () {},
                        onAlbum: () {},
                        onSimilar: null,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}
