# Адаптивные иконки ярлыков Android

Дата: 2026-12-27

## Что изменено

- В `flutter/android/app/src/main/AndroidManifest.xml` иконки четырёх ярлыков
  (`shortcut_phone`, `shortcut_messages`, `shortcut_camera`, `shortcut_browser`)
  переведены с `@drawable/...` на `@mipmap/...`.
- Добавлены адаптивные иконки `res/mipmap-anydpi-v26/shortcut_*.xml` с фоном
  `@color/wave_graphite` и foreground из соответствующих `drawable-nodpi`
  PNG.
- PNG-ресурсы ярлыков приведены к размеру 1254×1254 (уменьшены с ~1 МБ до
  ~140–220 КБ каждый).

Изменения уже присутствовали в рабочем дереве до начала работы, сохранены и
включены в собранный APK; сборка Android подтверждает корректность ресурсов.

## Проверка

- `flutter build apk --release` завершился успешно (см.
  `05-verification-and-apk.md`).
