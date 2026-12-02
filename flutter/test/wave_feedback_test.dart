import 'package:flutter_test/flutter_test.dart';
import 'package:oleniy_music/models.dart';
import 'package:oleniy_music/services/recommendations.dart';
import 'package:oleniy_music/services/wave_feedback.dart';

Track track(String artist, {String id = 'song'}) =>
    Track(id: id, title: 'Song', artist: artist, source: '/music/$id.mp3');

void main() {
  late WaveFeedback feedback;

  setUp(() {
    feedback = WaveFeedback();
  });

  test(
    'fourth skipped playback excludes and returns the display name once',
    () {
      final song = track('  Björk  ');
      expect(WaveFeedback.skipThreshold, 4);
      for (var count = 1; count < WaveFeedback.skipThreshold; count++) {
        expect(feedback.recordSkip(song), isNull);
        expect(feedback.skips['björk'], count);
        expect(feedback.excludes(song), isFalse);
      }

      expect(feedback.recordSkip(song), 'Björk');
      expect(feedback.excludes(song), isTrue);
      expect(feedback.excludedArtists, {'björk'});
      expect(feedback.recordSkip(song), isNull);
      expect(feedback.skips['björk'], 5);
    },
  );

  test(
    'counts different recordings and repeated plays of the same recording',
    () {
      expect(feedback.recordSkip(track('Artist', id: 'first')), isNull);
      expect(feedback.recordSkip(track('Artist', id: 'second')), isNull);
      expect(feedback.recordSkip(track('Artist', id: 'first')), isNull);
      expect(feedback.recordSkip(track('Artist', id: 'first')), 'Artist');
      expect(feedback.skips, {'artist': 4});
    },
  );

  test('uses recommendation normalization for Unicode, case and spaces', () {
    const variants = ['  ЁЛКА\tBjörk  ', 'елка björk', 'ЕлКа   BJÖRK'];
    for (final artist in variants) {
      expect(feedback.recordSkip(track(artist)), isNull);
    }
    expect(feedback.recordSkip(track('Ёлка Björk')), 'Ёлка Björk');
    expect(feedback.skips, {Recommendations.artistKey(variants.first): 4});
    expect(feedback.excludedArtists, {'елка björk'});
    for (final artist in variants) {
      expect(feedback.excludes(track(artist)), isTrue);
    }
    expect(feedback.excludes(track('Ёлка Björk & Other')), isFalse);
  });

  test('artists accumulate independently across interleaved skips', () {
    for (var i = 0; i < 3; i++) {
      expect(feedback.recordSkip(track('Alpha')), isNull);
      expect(feedback.recordSkip(track('Beta')), isNull);
    }
    expect(feedback.recordSkip(track('Alpha')), 'Alpha');
    expect(feedback.excludes(track('Beta')), isFalse);
    expect(feedback.skips, {'alpha': 4, 'beta': 3});
    expect(feedback.recordSkip(track('Beta')), 'Beta');
    expect(feedback.excludedArtists, {'alpha', 'beta'});
  });

  test('empty canonical artist names do not consume counters', () {
    for (final artist in ['', ' \t\n ', '---']) {
      for (var i = 0; i < 5; i++) {
        expect(feedback.recordSkip(track(artist)), isNull);
      }
      expect(feedback.excludes(track(artist)), isFalse);
    }
    expect(feedback.skips, isEmpty);
    expect(feedback.excludedArtists, isEmpty);
  });

  test('exposes immutable snapshots and resets the entire session', () {
    for (var i = 0; i < 4; i++) {
      feedback.recordSkip(track('Artist'));
    }
    feedback.recordSkip(track('Other'));
    final skips = feedback.skips;
    final excluded = feedback.excludedArtists;
    expect(() => skips['artist'] = 0, throwsUnsupportedError);
    expect(() => skips.clear(), throwsUnsupportedError);
    expect(() => excluded.add('other'), throwsUnsupportedError);
    expect(() => excluded.clear(), throwsUnsupportedError);

    feedback.reset();
    expect(feedback.skips, isEmpty);
    expect(feedback.excludedArtists, isEmpty);
    expect(feedback.excludes(track('Artist')), isFalse);
    expect(skips, {'artist': 4, 'other': 1});
    expect(excluded, {'artist'});
    for (var i = 0; i < 3; i++) {
      expect(feedback.recordSkip(track('Artist')), isNull);
    }
    expect(feedback.recordSkip(track('Artist')), 'Artist');
  });

  test('new instances do not share counters or exclusions', () {
    for (var i = 0; i < 4; i++) {
      feedback.recordSkip(track('Artist'));
    }
    final nextWave = WaveFeedback();
    expect(nextWave.skips, isEmpty);
    expect(nextWave.excludedArtists, isEmpty);
    expect(nextWave.excludes(track('Artist')), isFalse);
  });

  test('bounds counters at 256 without evicting excluded artists', () {
    for (var i = 0; i < 4; i++) {
      feedback.recordSkip(track('Blocked'));
    }
    for (var i = 0; i < 600; i++) {
      feedback.recordSkip(track('Artist $i'));
      expect(feedback.skips.length, lessThanOrEqualTo(256));
    }
    expect(feedback.skips.length, 256);
    expect(feedback.excludes(track('Blocked')), isTrue);
    expect(feedback.skips['blocked'], 4);
    expect(feedback.skips.containsKey('artist 0'), isFalse);
    expect(feedback.skips['artist 599'], 1);
    expect(feedback.recordSkip(track('Blocked')), isNull);
    expect(feedback.skips['blocked'], 5);
  });

  test('retains all exclusions when the entire bounded store is excluded', () {
    for (var i = 0; i < 256; i++) {
      for (var skip = 0; skip < 4; skip++) {
        feedback.recordSkip(track('Artist $i'));
      }
    }
    expect(feedback.recordSkip(track('Additional artist')), isNull);
    expect(feedback.skips.length, 256);
    expect(feedback.excludedArtists.length, 256);
    expect(feedback.skips.containsKey('additional artist'), isFalse);
    expect(feedback.excludes(track('Artist 0')), isTrue);
    expect(feedback.excludes(track('Artist 255')), isTrue);

    feedback.reset();
    expect(feedback.recordSkip(track('Additional artist')), isNull);
    expect(feedback.skips, {'additional artist': 1});
  });
}
