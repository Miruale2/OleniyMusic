part of 'music_shell.dart';

/// Settings page and account sign-in.
mixin _SettingsPage on _ShellState {
  Future<void> editAccount() async {
    final session = c.session;
    if (session == null) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _ProfileEditor(controller: c, account: session),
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
            if (c.session != null) {
              await editAccount();
              return;
            }
            final name = await ask(
              'Имя профиля',
              initial: c.profileName,
              label: 'Имя',
            );
            if (name != null) await c.rename(name);
          },
        ),
      ),
      const SizedBox(height: 20),
      Card(
        child: ListTile(
          leading: const Icon(Icons.cached_rounded),
          title: const Text('Кэш недавних треков'),
          subtitle: Text(
            c.recentCacheLimit == 0
                ? 'Автосохранение выключено'
                : 'Сохранять последние ${c.recentCacheLimit} треков для офлайн прослушивания',
          ),
          trailing: DropdownButton<int>(
            value: c.recentCacheLimit,
            underline: const SizedBox.shrink(),
            items: const [0, 10, 25, 50, 100]
                .map(
                  (n) => DropdownMenuItem<int>(
                    value: n,
                    child: Text(n == 0 ? 'Выкл.' : '$n'),
                  ),
                )
                .toList(),
            onChanged: (n) {
              if (n != null) c.setRecentCacheLimit(n);
            },
          ),
        ),
      ),
      const SizedBox(height: 28),
      SwitchListTile(
        title: const Text('Анимации'),
        subtitle: const Text(
          'Движение при свайпе, переходы плеера и пульсация',
        ),
        value: c.animationsEnabled,
        onChanged: c.setAnimationsEnabled,
      ),
      Text('Оформление', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final design in AppDesign.values)
            ChoiceChip(
              avatar: CircleAvatar(backgroundColor: AppTheme.swatch(design)),
              label: Text(design.label),
              selected: c.design == design.name,
              onSelected: (_) => c.setDesign(design.name),
            ),
        ],
      ),
      if (Platform.isAndroid)
        SwitchListTile(
          title: const Text('Пульсация под музыку'),
          subtitle: const Text(
            'Android требует доступ к микрофону для визуализатора. Анализируется общий звук устройства во время воспроизведения на главной. Звук не записывается и не отправляется.',
          ),
          value: c.reactiveHalo,
          onChanged: (enabled) async {
            if (enabled) {
              try {
                final granted = await const MethodChannel(
                  'wavesound/halo',
                ).invokeMethod<bool>('enable');
                if (granted != true) {
                  c.report('Нет разрешения или визуализатор недоступен');
                  return;
                }
              } on PlatformException {
                c.report('Визуализатор недоступен на устройстве');
                return;
              }
            }
            if (mounted) await c.setReactiveHalo(enabled);
          },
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
      ListTile(
        leading: const Icon(Icons.person_outline_rounded),
        title: const Text('Аккаунт'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => navigate(6),
      ),
      const SizedBox(height: 32),
      const Text('WaveSound · Flutter ${AppUpdates.currentVersion}'),
      const CheckAppUpdatesButton(),
      const SizedBox(height: 6),
      const Text('Android · iOS · macOS · Windows · Linux'),
      const SizedBox(height: 24),
    ],
  );

  Widget accountPage(double inset) => ListView(
    key: const PageStorageKey('account'),
    padding: EdgeInsets.all(inset),
    children: [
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
              ListTile(
                leading: const Icon(Icons.manage_accounts_outlined),
                title: const Text('Редактировать профиль'),
                subtitle: const Text('Имя, email и пароль'),
                onTap: c.busy ? null : editAccount,
              ),
              ListTile(
                leading: const Icon(Icons.people_outline),
                title: const Text('Друзья и приватность'),
                subtitle: const Text(
                  'Мой ник, история, плейлисты и публикации',
                ),
                onTap: () => Navigator.of(
                  context,
                ).push(MaterialPageRoute<void>(builder: (_) => SocialPage(c))),
              ),
              ListTile(
                leading: const Icon(Icons.workspace_premium_outlined),
                title: const Text('Подписка'),
                subtitle: Text(_accessLabel(c.session!)),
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
      const SizedBox(height: 16),
      ListTile(
        leading: const Icon(Icons.bar_chart),
        title: const Text('Статистика'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => navigate(4),
      ),
      ListTile(
        leading: const Icon(Icons.settings_outlined),
        title: const Text('Настройки'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => navigate(5),
      ),
    ],
  );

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
}

String _accessLabel(Session account) {
  if (account.role == 'admin') return 'Доступ администратора';
  final date = DateTime.fromMillisecondsSinceEpoch(
    account.subscriptionUntil * 1000,
  );
  if (date.isAfter(DateTime.now()))
    return 'До ${date.day}.${date.month}.${date.year}';
  return account.subscriptionRequired
      ? 'Нет активной подписки'
      : 'Свободный доступ';
}

class _ProfileEditor extends StatefulWidget {
  const _ProfileEditor({required this.controller, required this.account});
  final MusicController controller;
  final Session account;
  @override
  State<_ProfileEditor> createState() => _ProfileEditorState();
}

class _ProfileEditorState extends State<_ProfileEditor> {
  late final name = TextEditingController(text: widget.account.displayName);
  late final email = TextEditingController(text: widget.account.email);
  final current = TextEditingController(),
      password = TextEditingController(),
      repeat = TextEditingController();
  String? error;
  bool saving = false;
  @override
  void dispose() {
    for (final field in [name, email, current, password, repeat]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> submit() async {
    final sensitive =
        email.text.trim() != widget.account.email || password.text.isNotEmpty;
    if (name.text.trim().isEmpty || !email.text.contains('@')) {
      setState(() => error = 'Проверьте имя и email');
      return;
    }
    if (password.text != repeat.text) {
      setState(() => error = 'Пароли не совпадают');
      return;
    }
    if (sensitive && current.text.isEmpty) {
      setState(() => error = 'Введите текущий пароль');
      return;
    }
    if (widget.controller.session?.scope != widget.account.scope) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.controller.editProfile({
        'display_name': name.text.trim(),
        'email': email.text.trim(),
        if (sensitive) 'current_password': current.text,
        if (password.text.isNotEmpty) 'new_password': password.text,
      });
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted)
        setState(() {
          saving = false;
          error = e.toString();
        });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Профиль'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: name,
          decoration: const InputDecoration(labelText: 'Имя'),
          maxLength: 60,
        ),
        TextField(
          controller: email,
          keyboardType: TextInputType.emailAddress,
          decoration: const InputDecoration(labelText: 'Email'),
        ),
        const SizedBox(height: 16),
        const Text(
          'Для смены email или пароля нужен текущий пароль. На остальных устройствах потребуется войти заново.',
        ),
        for (final entry in [
          (current, 'Текущий пароль'),
          (password, 'Новый пароль (8–128 символов)'),
          (repeat, 'Повторите новый пароль'),
        ])
          TextField(
            controller: entry.$1,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(labelText: entry.$2),
          ),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: saving ? null : () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: saving ? null : submit,
        child: Text(saving ? 'Сохранение…' : 'Сохранить'),
      ),
    ],
  );
}
