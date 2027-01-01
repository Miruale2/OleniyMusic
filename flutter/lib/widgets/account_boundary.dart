import 'package:flutter/material.dart';

import '../controller.dart';
import 'account_dialog.dart';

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
  late bool _signedIn;
  late bool _locked;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _signedIn = widget.controller.signedIn;
    _locked = widget.controller.session?.locked ?? false;
    widget.controller.addListener(_changed);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    widget.controller.setForeground(state == AppLifecycleState.resumed);
  }

  void _changed() {
    final locked = widget.controller.session?.locked ?? false;
    if (!mounted ||
        (widget.controller.signedIn == _signedIn && locked == _locked))
      return;
    _locked = locked;
    setState(() => _signedIn = widget.controller.signedIn);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !widget.controller.signedIn) {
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
  Widget build(BuildContext context) => _locked
      ? Scaffold(
          body: SafeArea(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.lock_outline, size: 48),
                  const SizedBox(height: 16),
                  Text(
                    'Нужна подписка',
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text(
                      'Обратитесь к администратору WaveSound для активации доступа.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                  FilledButton(
                    onPressed: () async {
                      final c = widget.controller;
                      final ok = await c.checkConnection();
                      if (ok && c.signedIn) {
                        await c.run(c.sync);
                        return;
                      }
                      if (context.mounted)
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              ok
                                  ? 'Подписка пока не активна'
                                  : 'Проверьте подключение к серверу',
                            ),
                          ),
                        );
                    },
                    child: const Text('Проверить подписку'),
                  ),
                  TextButton(
                    onPressed: widget.controller.logout,
                    child: const Text('Выйти'),
                  ),
                ],
              ),
            ),
          ),
        )
      : _signedIn
      ? widget.child
      : AccountWelcome(controller: widget.controller);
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
                    'WaveSound',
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
