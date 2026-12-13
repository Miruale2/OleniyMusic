part of 'music_shell.dart';

/// Listening statistics page.
mixin _StatisticsPage on _ShellState {
  Widget statistics(double inset) {
    final visibleIds = c.tracks.map((t) => t.id).toSet();
    final seconds = c.listened.entries
        .where((e) => visibleIds.contains(e.key))
        .fold<int>(0, (sum, item) => sum + item.value);
    final top = c.tracks.where((t) => (c.listened[t.id] ?? 0) > 0).toList()
      ..sort(
        (a, b) => (c.listened[b.id] ?? 0).compareTo(c.listened[a.id] ?? 0),
      );
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.all(inset),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${seconds ~/ 3600} ч ${(seconds % 3600) ~/ 60} мин',
                  style: Theme.of(context).textTheme.displaySmall,
                ),
                const SizedBox(height: 8),
                const Text('Время прослушивания на этом устройстве'),
                const SizedBox(height: 28),
                Text(
                  'Чаще всего слушаете',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ],
            ),
          ),
        ),
        if (top.isEmpty)
          SliverFillRemaining(
            child: empty(
              Icons.bar_chart,
              'Статистика появится после прослушивания',
              'Учитывается время, когда музыка действительно играет',
            ),
          )
        else
          trackSliver(top.take(20).toList(), inset),
        SliverPadding(
          padding: EdgeInsets.all(inset),
          sliver: SliverToBoxAdapter(
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () async {
                  final confirmed = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('Очистить статистику?'),
                      content: const Text(
                        'История и время прослушивания на этом устройстве будут удалены.',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('Отмена'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('Очистить'),
                        ),
                      ],
                    ),
                  );
                  if (confirmed == true) await c.clearStatistics();
                },
                child: const Text('Очистить статистику'),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
