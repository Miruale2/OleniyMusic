# 1.3.4+16 · отсутствующая системная карточка · 3 декабря 2026

Локальная сборка ветки `huii`, без коммита/push по просьбе пользователя.
Предыдущие незакоммиченные исправления UI и lifecycle сохранены.

## Найденная причина

Проверен **доставленный APK 1.3.3**, не только исходники/debug.
В его resource table остался `ic_stat_music`, но отсутствовали **все семь**
`audio_service_*` иконок кнопок. В `resources.txt` они отмечены как
`not reachable`: имена передавались строками из Dart и искались через
`getIdentifier`, что не защищало их от release resource shrinker.

На Android 13+ кнопка Stop превращается в `PlaybackStateCompat.CustomAction`.
Иконка после удаления имеет ID 0. `CustomAction.Builder` выбрасывает
`IllegalArgumentException: You must specify an icon resource id to build a CustomAction`.
Это происходит в начале `AudioService.setState`, **до** `setPlaybackState`
и `enterPlayingState`/создания foreground-уведомления.
Звук играет через media_kit, но системная карточка не публикуется.
Это отдельная ошибка от ранее исправленной потери listener.

## Исправлено

- В локальном audio_service built-in иконки разрешаются прямыми ссылками
  `R.drawable.*`. Поиск пользовательских иконок приложения сохранён.
- `android/app/src/main/res/raw/oleniy_keep.xml` явно сохраняет эти иконки
  и small icon в оптимизированном APK.
- `AudioService.asyncError` обрабатывается приложением. Ошибка публикации
  системного плеера выводится через обычный UI ошибки, но не переключает
  исправный трек как будто это ошибка декодирования. Подписка отменяется
  при закрытии Playback.
- Скрипт `scripts/verify-media-apk.py` проверяет resource table и целостность
  **готового APK**. Добавлен в signed release workflow до выдачи артефакта.
- Версия приложения, экран настроек и проверка обновлений: 1.3.4+16.

## Проверки

- Flutter analyze: 0 ошибок / 0 warnings; 17 прежних deprecation-info.
- Flutter test: **364 пройдено**, 1 необязательный live P2P пропущен.
  Новая регрессия проверяет обработку platform publication errors без
  остановки музыки/ошибки декодирования и отмену подписки при close.
- Android/Robolectric: **6 пройдено**:
  - 3 прежних lifecycle/channel теста на API 28;
  - 3 новых на API 35: исключение при нулевой иконке, семь статических
    mappings, построение stop/forward/rewind custom actions и PlaybackState.
- Скрипт аудита **падает на прежнем 1.3.3 APK** из-за семи отсутствующих
  ресурсов и **проходит на 1.3.4 APK**: все 8 иконок, включая small icon,
  имеют ненулевые ID в окончательной resource table.
- Release build успешен, ZIP цел, подпись APK v2 проверена.
  Package `dev.oleniy.music`, versionCode 16, versionName 1.3.4, SDK 26–36.
  Сертификат совпадает с предыдущим APK: локальный Android debug key,
  SHA-256 `64e6dd07529381caa08d5ac29034a012f635a1e52b0287964bd064c828fdda33`.

APK: `~/Downloads/Oleniy-Music-1.3.4.apk`, **82 140 727 байт**.
SHA-256: `c6d7d911a198a07a849aa8dc9935d87c6b6dafbec73fd4f06cb80545c09f929a`.

## Что ещё требует телефона

Физического Samsung или Android-эмулятора здесь нет. Эти тесты доказывают
release-дефект и его исправление, но не заменяют проверку One UI.
Обновить поверх старого приложения, без удаления данных:

1. Запустить трек и открыть шторку: карточка с названием/обложкой и
   previous/play-pause/next.
2. Заблокировать экран и проверить те же кнопки/перемотку.
3. Проверить запуск следующего трека после Stop, паузы и повторного
   открытия приложения. При паузе старое поведение dismissible notification
   и idle timeout сохранено.
4. Если карточка всё ещё отсутствует, во время воспроизведения открыть
   «Настройки → Системный плеер · диагностика»: нужны sessionConnected,
   handlerAttached, playbackState, transportNotification и состояние канала.
   Не требуется предварительно удалять приложение/библиотеку или менять
   настройки энергосбережения, чтобы скрыть ошибку.
