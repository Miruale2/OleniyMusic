import 'dart:io';
import 'package:flutter/services.dart';

/// Native RemoteViews widget. Actions go to audio_service's MediaSession.
class AndroidWidget {
  static const _channel = MethodChannel('dev.oleniy.music/widget');
  static void Function()? onOpenPlayer;
  static bool _ready = false;
  static Future<void> publish({
    String title = '',
    String artist = '',
    bool playing = false,
    String? artwork,
  }) async {
    if (!Platform.isAndroid) return;
    if (!_ready) {
      _ready = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'openPlayer') onOpenPlayer?.call();
      });
    }
    try {
      await _channel.invokeMethod<void>('publish', {
        'title': title,
        'artist': artist,
        'playing': playing,
        'artwork': artwork,
      });
    } on PlatformException {
      /* A widget must never interrupt playback. */
    } on MissingPluginException {
      /* Desktop/tests and old installed native shells. */
    }
  }
}
