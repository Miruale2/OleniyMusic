# Исправление HTTP 403 при воспроизведении YouTube Music

Дата: 2026-12-27

## Проблема

При воспроизведении треков YouTube Music загрузка аудио с `googlevideo.com`
завершалась `HTTP 403`.

## Причина

Проверено на реальных запросах и сверено с актуальным `yt-dlp`:

1. Прямые аудио-URL YouTube теперь часто содержат параметр `rqh=1`. Такой URL
   отдаёт аудио **только на конечный Range-запрос** вида `Range: bytes=a-b`.
   Запрос без `Range`, `Range: bytes=0-` (открытый диапазон) и слишком
   большой диапазон получают `403`. Поэтому MPV/libmpv с прямым URL и
   прежний `_openHttpStream` без `Range` не могли воспроизвести трек.
2. Обычные клиенты InnerTube (`IOS`, `ANDROID`, `ANDROID_VR`) без GVS PO-токена
   для музыкальных треков отдают только первые ~60 секунд файла: запросы к
   смещениям дальше ~60 с возвращают `403` даже по свежему URL и с новым
   `visitorData`.
3. В актуальном `yt-dlp` (2026.12.12) основными клиентами стали
   `IOS_PRODUCER` и `VISIONOS`. Проверка показала, что `IOS_PRODUCER` отдаёт
   прямые аудио-URL `m4a` (itag 139/140) с доступом ко всему файлу, а
   `VISIONOS` после получения `visitorData` из первого ответа и повтора
   запроса также отдаёт полные прямые аудио-URL.

## Что изменено

- `ProviderResolver` (`flutter/lib/services/provider_resolver.dart`):
  - цепочка клиентов YouTube: `IOS_PRODUCER` (header 92) → `VISIONOS`
    (header 101) → `IOS` → `ANDROID` → `ANDROID_VR`; параметры взяты из
    актуального `yt-dlp`;
  - для `VISIONOS` (и других клиентов) при `LOGIN_REQUIRED`/недоступности
    выполняется повтор запроса с `visitorData` из `responseContext`
    (в `context.client.visitorData` и заголовке `X-Goog-Visitor-Id`);
  - в тело запроса `player` добавлен `playbackContext` с
    `html5Preference: HTML5_PREF_WANTS`;
  - при поиске аудио клиент без прямых аудио-URL пропускается (fallback на
    следующий клиент);
  - скачивание YouTube-аудио переведено на bounded Range-поток:
    `_openYoutubeRangeStream` запрашивает файл чанками (по умолчанию 1 МиБ,
    настраивается `youtubeChunkSize`) с `Range: bytes=start-end`, проверяет
    `206` и `Content-Range`, контролирует общий размер и обрыв потока;
  - при `403` на чанк ссылка перезапрашивается у `player` (с новым
    `visitorData`/клиентом) с проверкой, что это тот же файл (itag, MIME,
    `contentLength`, `lastModified`, `audioTrack`); при слишком большом
    диапазоне размер чанка уменьшается вдвое (до 64 КиБ) с повтором;
  - если файл подменить нельзя или все попытки исчерпаны, выводится
    понятная ошибка `YouTube Music отказал в доступе к аудио (HTTP 403)`;
  - для URL-ссылок `lookup` использует тот же клиент и очищает суффикс
    ` - Topic` у автора.
- `_resolveAudio` (`flutter/lib/controller/player_queue.dart`):
  - discovery-треки провайдеров теперь **всегда** сначала скачиваются в
    локальный зашифрованный кэш (`cached: true`) и воспроизводятся из `.opv`,
    без передачи `googlevideo`-URL в MPV. При `recentCacheLimit == 0` трек
    остаётся в кэше только пока он текущий и удаляется при переключении/
    следующем запуске.
- Версия приложения поднята до `1.4.3+26` (`pubspec.yaml`,
  `AppUpdates.currentBuild`), чтобы APK ставился обновлением поверх сборки
  `1.4.3+25`; тестовый будущий релиз в `app_updates_test.dart` сдвинут на
  `1.4.4+27`.

## Проверка

- `dart format --output=none --set-exit-if-changed lib test integration_test`
  — 85 файлов, 0 изменений.
- `flutter analyze --no-fatal-infos` — 0 ошибок/warnings (только info).
- `flutter test --no-pub` — 435 passed, 3 skipped, 0 failed.
- Новые unit-тесты (`provider_resolver_test.dart`):
  - выбор `IOS_PRODUCER`, fallback на `VISIONOS` с `visitorData` и приоритет
    `m4a`;
  - bounded Range-чанки (`bytes=0-3`, `bytes=4-7`, `bytes=8-9`) и проверка
    `Content-Range`;
  - обновление отклонённого URL при `403` и продолжение того же файла;
  - отказ от смешивания файла с другими метаданными;
  - уменьшение размера чанка при `403` на слишком большой диапазон.
- `provider_playback_test.dart`: поведение при выключенном кэше обновлено под
  временное хранение текущего трека.
- Реальный smoke (вне unit-тестов): полные треки
  `Daft Punk — Around the World` (6 953 417 байт, 429.53 с, AAC) и
  `Imagine Dragons — Believer` (3 309 731 байт, 204.35 с, AAC) скачаны
  целиком через `ProviderResolver`, проверены `ffprobe`; URL имели
  `c=IOS_PRODUCER`, `rqh=1`.
- APK: `flutter build apk --release --target-platform android-arm64` —
  44 500 049 байт, SHA-256
  `9d33ea82a59b717f27cf81aafa3c44d9147a5694703cfd4eb4923fe595a52e12`;
  `aapt2`: `dev.oleniy.music`, versionCode 26, versionName 1.4.3, minSdk 26 /
  targetSdk 36; `apksigner` v2 — Verified; `verify-media-apk.py` — PASS.
  APK отправлен в Telegram (и сохранён локально в
  `/home/vlad/Downloads/OleniyMusic-1.4.3+26-arm64.apk`).
