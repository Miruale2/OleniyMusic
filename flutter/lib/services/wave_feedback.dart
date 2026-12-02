import '../models.dart';
import 'recommendations.dart';

/// Deliberate skip feedback for one active wave, cleared by [reset].
///
/// The caller records each skipped playback once, including repeat plays of
/// the same track. Natural completion does not count as a skip. Counts are
/// cumulative across other artists' plays and have no elapsed-time threshold.
class WaveFeedback {
  static const skipThreshold = 4;
  static const _maxArtists = 256;

  final _skips = <String, int>{};
  final _excludedArtists = <String>{};

  Set<String> get excludedArtists => Set.unmodifiable(_excludedArtists);

  Map<String, int> get skips => Map.unmodifiable(_skips);

  /// Records one skipped playback and returns the artist's trimmed display
  /// name only when this skip newly excludes them. Stored keys are canonical.
  ///
  /// At capacity, the oldest non-excluded artist's counter is discarded.
  /// Exclusions survive until [reset]; if all 256 artists are excluded, skips
  /// for additional artists are ignored so session memory remains bounded.
  String? recordSkip(Track track) {
    final key = Recommendations.artistKey(track.artist);
    if (key.isEmpty) return null;

    if (!_skips.containsKey(key) && _skips.length == _maxArtists) {
      String? oldest;
      for (final artist in _skips.keys) {
        if (!_excludedArtists.contains(artist)) {
          oldest = artist;
          break;
        }
      }
      if (oldest == null) return null;
      _skips.remove(oldest);
    }

    final count = (_skips[key] ?? 0) + 1;
    _skips[key] = count;
    if (count == skipThreshold && _excludedArtists.add(key)) {
      return track.artist.trim();
    }
    return null;
  }

  bool excludes(Track track) =>
      _excludedArtists.contains(Recommendations.artistKey(track.artist));

  void reset() {
    _skips.clear();
    _excludedArtists.clear();
  }
}
