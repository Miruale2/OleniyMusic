part of 'music_shell.dart';

/// Home page.
mixin _HomePage on _ShellState {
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
}
