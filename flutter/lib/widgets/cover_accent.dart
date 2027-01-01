import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/painting.dart';

/// The halo only needs a hue. Bound the work to 256 pixels per cover.
Future<Color?> coverAccent(String path) async {
  final buffer = await ui.ImmutableBuffer.fromFilePath(path);
  final codec = await ui.instantiateImageCodecFromBuffer(
    buffer,
    targetWidth: 16,
    targetHeight: 16,
  );
  try {
    final image = (await codec.getNextFrame()).image;
    try {
      final rgba = await image.toByteData();
      return rgba == null ? null : dominantAccent(rgba);
    } finally {
      image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

Color? dominantAccent(ByteData rgba) {
  final weights = List<double>.filled(24, 0);
  for (var i = 0; i + 3 < rgba.lengthInBytes; i += 4) {
    if (rgba.getUint8(i + 3) < 128) continue;
    final hsv = HSVColor.fromColor(
      Color.fromARGB(
        255,
        rgba.getUint8(i),
        rgba.getUint8(i + 1),
        rgba.getUint8(i + 2),
      ),
    );
    if (hsv.saturation < .16 || hsv.value < .12) continue;
    weights[(hsv.hue / 15).round() % 24] += hsv.saturation * hsv.value;
  }
  var best = 0;
  for (var i = 1; i < weights.length; i++) {
    if (weights[i] > weights[best]) best = i;
  }
  return weights[best] == 0
      ? null
      : HSVColor.fromAHSV(1, best * 15.0, .78, 1).toColor();
}
