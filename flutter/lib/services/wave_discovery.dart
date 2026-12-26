import 'dart:math';
import '../models.dart';
import 'public_catalog.dart';
import 'recommendations.dart';

/// Public catalog cards only. Never feed an external link into auto-advance.
class WaveDiscovery {
  WaveDiscovery(this.catalog);
  final PublicCatalog catalog;

  Future<List<Track>> find(
    List<Track> library,
    Map<String, int> seconds,
    List<String> history,
    Set<String> banned, {
    Random? random,
  }) async {
    final rng = random ?? Random();
    final known = library.map(Recommendations.recordingKey).toSet();
    final recent = history.reversed.take(25).toSet();
    final roots = <String, ({String name, double score})>{};
    for (final t in library) {
      final name = t.artist.trim();
      final key = Recommendations.artistKey(name);
      if (key.isEmpty ||
          name.length > 100 ||
          banned.contains(key) ||
          t.kind == 'demo')
        continue;
      final score =
          (t.liked ? 36 : 0) +
          min(30, (seconds[t.id] ?? 0) / 10) +
          (recent.contains(t.id) ? 15 : 0) +
          rng.nextDouble() * 25;
      if (score > (roots[key]?.score ?? -1))
        roots[key] = (name: name, score: score);
    }
    final rootsByTaste = roots.values.toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    if (rootsByTaste.isEmpty) return [];
    var successes = 0;
    Future<List<Track>> read(Future<List<Track>> Function() query) async {
      try {
        final rows = await query().timeout(const Duration(seconds: 6));
        successes++;
        return rows;
      } catch (_) {
        return [];
      }
    }

    final groups = await Future.wait([
      for (final root in rootsByTaste.take(2)) ...[
        read(() async => (await catalog.search(query: root.name)).tracks),
        read(() => catalog.youtube(root.name)),
      ],
    ]);
    if (successes == 0)
      throw const CatalogException('Каталоги временно недоступны');
    final results = <Track>[];
    for (var i = 0; i < 20; i++) {
      for (final group in groups) {
        if (group.length <= i) continue;
        final t = group[i];
        final artist = Recommendations.artistKey(t.artist);
        if (t.providerLink == null ||
            t.title.trim().isEmpty ||
            artist.isEmpty ||
            banned.contains(artist) ||
            !known.add(Recommendations.recordingKey(t)))
          continue;
        results.add(t);
      }
    }
    return results.take(20).toList();
  }
}
