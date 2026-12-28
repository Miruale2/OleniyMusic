import 'dart:math';
import '../models.dart';
import 'recommendations.dart';

enum WaveMode {
  balanced('Баланс', [0, 1, 2, 0, 3, 1, 0, 2, 1, 0]),
  familiar('Любимое', [0, 0, 1, 0, 0, 2, 0, 1, 0, 0]),
  fresh('Открытия', [2, 1, 3, 2, 1, 2, 0, 1, 2, 3]);

  const WaveMode(this.label, this.pattern);
  final String label;
  // Familiar, unheard by familiar artists, unheard by other artists, deep cuts.
  final List<int> pattern;
}

/// A snapshot of one account. Build a varied shortlist before the server
/// ranking cap, then interleave its ranked lanes without losing artist spacing.
class WaveMix {
  WaveMix(
    List<Track> library,
    Map<String, int> seconds,
    List<String> history,
    Map<String, int> skips,
    this.mode, {
    Random? random,
  }) {
    final rng = random ?? Random();
    final known = <String>{};
    final played = history.toSet();
    for (final t in library) {
      final artist = Recommendations.artistKey(t.artist);
      _artist[t.id] = artist;
      if (t.liked || (seconds[t.id] ?? 0) >= 30) known.add(artist);
    }
    final last = history.reversed.take(min(12, library.length ~/ 3)).toSet();
    for (final t in library) {
      final time = seconds[t.id] ?? 0;
      final heard = played.contains(t.id) || time > 0;
      _lane[t.id] = (t.liked && (mode != WaveMode.fresh || heard)) || time >= 90
          ? 0
          : heard
          ? 3
          : known.contains(_artist[t.id])
          ? 1
          : 2;
      if (last.contains(t.id) || history.lastOrNull == t.id) _recent.add(t.id);
      if ((skips[t.id] ?? 0) > 0) _skipped.add(t.id);
      _score[t.id] =
          rng.nextDouble() * 42 +
          (t.liked ? 20 : 0) +
          min(time, 1800) / 90 -
          25 * (skips[t.id] ?? 0);
    }
  }

  final WaveMode mode;
  final _artist = <String, String>{};
  final _lane = <String, int>{};
  final _score = <String, double>{};
  final _recent = <String>{}, _skipped = <String>{};

  List<Track> shortlist(
    List<Track> library,
    Set<String> exclude,
    Set<String> banned,
    Track? seed,
  ) {
    final keys = {
      for (final t in library) t.id: Recommendations.recordingKey(t),
    };
    final blocked = <String>{
      if (seed != null) Recommendations.recordingKey(seed),
      for (final t in library)
        if (exclude.contains(t.id)) keys[t.id]!,
    };
    final artist = seed == null ? null : Recommendations.artistKey(seed.artist);
    final choices =
        library
            .where(
              (t) =>
                  !banned.contains(_artist[t.id]) &&
                  (artist == null || artist == _artist[t.id]) &&
                  !exclude.contains(t.id) &&
                  !blocked.contains(keys[t.id]),
            )
            .toList()
          ..sort((a, b) => _score[b.id]!.compareTo(_score[a.id]!));
    final seen = <String>{};
    final lanes = List.generate(4, (_) => <Track>[]);
    for (final t in choices) {
      if (seen.add(keys[t.id]!)) lanes[_lane[t.id]!].add(t);
    }
    // A long tail of unheard tracks should survive even with thousands of likes.
    return [
      for (var i = 0; i < 100; i++)
        for (final lane in lanes)
          if (i < lane.length) lane[i],
    ].take(100).toList();
  }

  List<Track> sequence(
    List<Track> ranked,
    int limit, {
    List<Track> previous = const [],
  }) {
    final pool = List<Track>.of(ranked);
    final out = <Track>[];
    final artists = previous
        .map((t) => Recommendations.artistKey(t.artist))
        .toList();
    while (pool.isNotEmpty && out.length < limit) {
      final lane = mode.pattern[out.length % mode.pattern.length];
      var best = 0;
      var bestScore = double.negativeInfinity;
      for (final (index, t) in pool.indexed) {
        final artist = _artist[t.id];
        final score =
            (_score[t.id] ?? 0) * .55 -
            index * .42 +
            (_lane[t.id] == lane ? 100 : 0) -
            (_recent.contains(t.id) ? 450 : 0) -
            (_skipped.contains(t.id) ? 200 : 0) -
            (artists.lastOrNull == artist ? 150 : 0) -
            (artists.length >= 2 && artists[artists.length - 2] == artist
                ? 45
                : 0);
        if (score > bestScore) {
          bestScore = score;
          best = index;
        }
      }
      final next = pool.removeAt(best);
      out.add(next);
      artists.add(_artist[next.id] ?? Recommendations.artistKey(next.artist));
    }
    return out;
  }
}
