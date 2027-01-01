import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'dart:ui' show Color;

/// Smooth attacks and slower decay independently of the display refresh rate.
class HaloMotion extends ChangeNotifier {
  double phase = 0, bass = 0, treble = 0;
  double _low = 0, _high = 0;
  int? _last;
  int _age = 0;

  Color? _from, _to;
  double _progress = 1;
  bool get transitioning => _progress < 1;
  Color? get accent => transitioning ? Color.lerp(_from, _to, _progress) : _to;

  void transitionTo(Color? target, {required bool animate}) {
    if (animate && target == _to) return;
    _from = accent;
    _to = target;
    _progress = animate && _from != null && target != null && _from != target
        ? 0
        : 1;
    notifyListeners();
  }

  void sample(double low, double high) {
    _low = low.clamp(0, 1);
    _high = high.clamp(0, 1);
    _age = 0;
  }

  void tick(int micros, {bool animateShape = true}) {
    final elapsed = micros - (_last ?? 0);
    if (elapsed < 32000 && elapsed >= 0) return;
    _last = micros;
    final dt = elapsed.clamp(0, 80000) / 1000000;
    if (transitioning) _progress = math.min(1, _progress + dt / .65);
    if (!animateShape) {
      notifyListeners();
      return;
    }
    _age += elapsed.abs();
    if (_age > 180000) sample(0, 0);
    double follow(double old, double value) =>
        old + (value - old) * (1 - math.exp(-dt / (old < value ? .038 : .17)));
    bass = follow(bass, _low);
    treble = follow(treble, _high);
    phase = (phase + dt * (1 + bass * 2) / 14) % 1;
    notifyListeners();
  }

  void reset() {
    sample(0, 0);
    bass = treble = 0;
    _last = null;
    notifyListeners();
  }
}
