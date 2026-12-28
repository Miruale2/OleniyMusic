part of 'music_shell.dart';

/// Settings page and account sign-in.
mixin _SettingsPage on _ShellState {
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
