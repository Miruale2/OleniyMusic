# Local Android media service fixes

Base: `audio_service` **0.18.19**, pub.dev archive (unmodified MIT LICENSE
included). Hosted archive SHA-256 from the project's original lockfile:
`95f3267f3449eb5cf71c8fcf1d556f57af1e898e2dc5815fb168d1843653edb7`.
Dart/Darwin sources are unchanged. No edits to the user's global pub cache.

## Why

`AudioService.onDestroy()` clears its static `listener`. If the FlutterEngine
and `AudioHandlerInterface` survive the stopped service, restarting the
service doesn't rerun `onAttachedToEngine` or `configure`. All the session's
`onSkipToNext/onSkipToPrevious/onPlay/onPause` methods return with a null
listener. A notification can exist while its buttons silently do nothing.
This lifecycle hole is also described upstream:
https://github.com/ryanheise/audio_service/issues/1176

## Changes

- Built-in control icons resolve through compile-time `R.drawable` references.
  In the delivered 1.3.3 release APK the resource shrinker removed all seven
  icons referenced only by strings from Dart. `getIdentifier` then returned 0;
  on Android 13+ the stop `CustomAction.Builder` rejected that ID **before**
  `setPlaybackState` / `enterPlayingState`, so playback continued without a
  system media card. App-level `raw/oleniy_keep.xml` also protects the icon names.
  Custom host icon names continue to use the existing dynamic lookup.
- After `getFlutterEngine` in service `onCreate`, reattach the existing
  `AudioHandlerInterface` as the `ServiceListener`, if present.
- Repeat the idempotent check before handling `onStartCommand` intents.
  If this is a cold engine, leave binding to normal engine setup; no
  fabricated/stale callback is installed.
- Explicit media-button, transport and queue session flags.
- `CATEGORY_TRANSPORT` is set when the original MediaStyle notification is
  built. The Activity no longer re-posts/rebuilds the notification.
- Small process-local counters for native transport callbacks, exposed
  read-only to diagnostics. No network analytics.
- Three Robolectric tests simulate listener clearing with an existing Dart
  channel and assert real native callbacks encode the next/previous/play/pause
  and MEDIA_BUTTON commands onto that channel after reattachment. They do not
  boot Flutter JNI or emulate Samsung SystemUI.
- Three more Robolectric tests on Android API 35 reproduce the zero-icon
  exception, check all seven built-in mappings and construct stop/forward/
  rewind custom actions and a playback state with their real resource IDs.
  These are deliberately separate from the final APK audit below: a passing
  debug/JVM test alone cannot detect release-only resource stripping.

Run from `flutter/android` after `flutter pub get`:

```sh
./gradlew :audio_service:testDebugUnitTest
```

After **every optimized release build**, from the repository root:

```sh
python3 scripts/verify-media-apk.py flutter/build/app/outputs/flutter-apk/app-release.apk \
  --aapt2 "$ANDROID_HOME/build-tools/36.0.0/aapt2"
```

This audit fails on the old 1.3.3 APK, and checks the retained drawable IDs
and ZIP integrity of the final artifact rather than inspecting source files.

Device verification still needed: lockscreen/shade controls on the reported
Samsung/One UI version, including pause, task removal and playing another
track without killing the app. Do not mistake a passing channel regression
for a verified OEM UI result.
