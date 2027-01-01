import 'dart:typed_data';
import 'dart:ui' show Color;
import 'package:oleniy_music/widgets/cover_accent.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oleniy_music/widgets/halo_motion.dart';

void main() {
  test(
    'paused halo fades without moving and retargets from the current color',
    () {
      final motion = HaloMotion();
      addTearDown(motion.dispose);
      const red = Color(0xffff0000);
      const blue = Color(0xff0000ff);
      motion.transitionTo(red, animate: true);
      motion.transitionTo(blue, animate: true);
      motion.tick(50000, animateShape: false);
      final intermediate = motion.accent;
      expect(intermediate, isNot(red));
      motion.transitionTo(red, animate: true);
      expect(motion.accent, intermediate);
      for (var i = 2; i < 20; i++) {
        motion.tick(i * 50000, animateShape: false);
      }
      expect(motion.phase, 0);
      expect(motion.transitioning, isFalse);
      expect(motion.accent, red);
      motion.transitionTo(blue, animate: false);
      expect(motion.accent, blue);
      expect(motion.transitioning, isFalse);
    },
  );

  test('halo selects dominant hue, ignores transparent and grey pixels', () {
    final pixels = ByteData(20)
      ..setUint32(0, 0x777777ff)
      ..setUint32(4, 0xff000000);
    expect(dominantAccent(pixels), isNull);
    pixels
      ..setUint32(8, 0x00ff00ff)
      ..setUint32(12, 0xff0000ff)
      ..setUint32(16, 0x00ff00ff);
    final color = dominantAccent(pixels)!;
    expect(color.g, greaterThan(color.r));
    expect(color.g, greaterThan(color.b));
  });
  test('bass and treble react independently and decay after silence', () {
    final motion = HaloMotion();
    addTearDown(motion.dispose);
    motion.sample(1, 0);
    motion.tick(40000);
    expect(motion.bass, greaterThan(.5));
    expect(motion.treble, 0);
    motion.sample(0, 1);
    motion.tick(80000);
    expect(motion.treble, greaterThan(motion.bass));
    for (var i = 3; i <= 40; i++) {
      motion.tick(i * 40000);
    }
    expect(motion.treble, lessThan(.01));
    motion.reset();
    expect(motion.bass, 0);
  });

  test('high refresh displays do not redraw the halo on every frame', () {
    final motion = HaloMotion();
    addTearDown(motion.dispose);
    var paints = 0;
    motion.addListener(() => paints++);
    for (var i = 0; i <= 120; i++) {
      motion.tick(i * 8333);
    }
    expect(paints, inInclusiveRange(29, 31));
  });
}
