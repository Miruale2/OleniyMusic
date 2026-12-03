# 1.3.3+15 · Android media buttons · 3 декабря 2026

Локальная сборка, без коммита/push по просьбе пользователя.

Исправлена потеря AudioService.ServiceListener при пересоздании Android
сервиса с живым FlutterEngine. Кнопки шторки/lockscreen используют тот же
обработчик, что и UI; при перезапуске повторно подключается существующий
AudioHandlerInterface. Музыкальная категория задаётся в исходном MediaStyle
уведомлении. Перепубликация уведомления из Activity удалена.

Патч воспроизводимо включён через `third_party/audio_service`, а не изменением
глобального pub-cache. MIT LICENSE и описание изменений включены.

Проверки:

- Flutter analyze: 0 ошибок, 0 warnings, 17 прежних deprecation-info.
- Полный Flutter suite: **363 пройдено**, 1 необязательный live P2P пропущен.
- **3 Android/Robolectric JVM-теста пройдены**: потеря listener воспроизводится,
  повторное подключение восстанавливает native → MethodChannel next/previous,
  pause/play; проверен также путь ACTION_MEDIA_BUTTON и холодный engine.
- Dart-регрессия: next/previous через native transport API и click
  продолжают вызывать callbacks после трёх stop/open циклов.
- Release APK сборка успешна, ZIP/подпись v2 проверены.
  Package `dev.oleniy.music`, versionCode 15, versionName 1.3.3,
  SDK 26–36. Сертификат прежний локальный debug key.

APK: `~/Downloads/Oleniy-Music-1.3.3.apk`, 82 118 791 байт.
SHA-256: `4c9452b32dc3371a9a27db22141c9447132d4b1ab506bfab6c142504d2d8e4aa`.

Физического Samsung/эмулятора нет. Native channel regression не заменяет
проверку SystemUI/One UI. Для проверки на телефоне: воспроизведение →
next/previous в шторке и на lockscreen → остановка/новый запуск трека →
те же кнопки повторно. Если проблема остаётся, диагностический экран
показывает listenerAttached и счётчик/последнюю команду, полученную от Android.
