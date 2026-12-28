# Проверка изменений и сборка APK

Дата: 2026-12-27

## Команды и результаты

Выполнено из `flutter/` на Flutter 3.50.1 / Dart 3.14:

```sh
dart format --output=none --set-exit-if-changed lib test integration_test
# Formatted 85 files (0 changed)

flutter analyze --no-fatal-infos
# 0 errors / 0 warnings; 82 info (Material deprecation / style)

flutter test --no-pub
# 428 passed, 3 skipped, 0 failed
```

Пропущенные 3 теста — зависящие от внешнего окружения/сервера проверки
(`public_server_smoke_test`, `api_backend_live_test` и аналогичные); они не
падали. `go` в рабочей среде отсутствует, backend не изменялся.

Добавленные/обновлённые тесты:

- `test/provider_resolver_test.dart` — 15 тестов;
- `test/provider_playback_test.dart` — 6 тестов;
- `test/full_player_swipe_test.dart` — 1 widget-тест.

## Ручной smoke реальных провайдеров

Через `ProviderResolver` на реальной сети проверены:

- YouTube Music URL → `lookup` и `resolve` вернули прямой `m4a`-поток
  (`googlevideo.com`), HTTP Range/скачивание байтов работает; выбор аудио
  itag 140 и fallback клиентов `IOS → ANDROID → ANDROID_VR` подтверждён;
- SoundCloud URL → `lookup` и `resolve` вернули HLS-плейлист; склейка
  `init.mp4` + `m4s` сегментов дала валидный AAC/m4a (ffprobe:
  `duration=213.89s`, `codec_name=aac`);
- ссылка Яндекс Музыки `https://music.yandex.ru/track/270950` → публичный
  `download-info` содержит только preview, сработал точный fallback на
  YouTube Music и вернулся полный аудиопоток.

## APK

Сборка:

```sh
export ANDROID_HOME=/media/vlad/Data1/android-sdk
flutter build apk --release
# universal (arm64-v8a + armeabi-v7a + x86_64): 84,746,843 bytes
# /tmp/Oleniy-Music-1.4.2-universal.apk
# sha256: de85a6d93e00f0b97513738acae1481b5e8c1e8c15463ab43efd4e6104f4b863

flutter build apk --release --target-platform android-arm64
# arm64-v8a: 45,261,121 bytes (45.3 MB)
# /tmp/Oleniy-Music-1.4.2-arm64.apk
# sha256: 78599c1bea82b948945b66c2dabce281afe47e366aced3202b4700e3ee98c114
```

Проверки arm64 APK:

- `aapt2 dump badging`: package `dev.oleniy.music`, versionCode `24`,
  versionName `1.4.2`, minSdk `26`, targetSdk `36`;
- `apksigner verify --print-certs`: Verified, APK Signature Scheme v2, debug
  certificate (штатная локальная конфигурация проекта);
- `python3 scripts/verify-media-apk.py ...`: PASS, все 8 медиа-иконок
  сохранены.

Примечание о размере: универсальный APK 84.7 МБ не проходит ограничение
Telegram Bot API на отправку документов (50 МБ), поэтому в Telegram отправлена
arm64-сборка 45.3 МБ (подходит для современных Android-смартфонов).
Проверка установки/запуска на физическом устройстве или эмуляторе не
выполнялась — устройство не подключено.
