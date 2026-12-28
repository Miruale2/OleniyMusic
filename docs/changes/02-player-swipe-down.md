# Свайп вниз для закрытия полного плеера

Дата: 2026-12-27

## Проблема

На Android полный плеер открывался как `showModalBottomSheet` с фиксированной
высотой 96% и `SingleChildScrollView` без привязанного контроллера прокрутки.
Свайп вниз по содержимому не уменьшал и не закрывал шторку.

## Что изменено

- `flutter/lib/screens/full_player.dart`:
  - шторка на Android обёрнута в `DraggableScrollableSheet`
    (`expand: false`, `initialChildSize: 0.96`, `minChildSize: 0.42`,
    `maxChildSize: 0.96`);
  - `NotificationListener<DraggableScrollableNotification>` закрывает маршрут
    (`Navigator.maybePop`) при достижении минимального размера во время
    перетаскивания вниз;
  - контроллер прокрутки передаётся в `MobilePlayer`.
- `flutter/lib/widgets/mobile_player.dart`: добавлен необязательный
  `scrollController`, который привязывается к `SingleChildScrollView`
  (`ValueKey('mobile-player-scroll')`).
- Поведение macOS (полноэкранная страница) и остальных платформ не менялось.

## Проверка

- Добавлен widget-тест `flutter/test/full_player_swipe_test.dart`: на Android
  открывает полный плеер нажатием по мини-плееру, выполняет свайп вниз по
  `mobile-player-scroll` и проверяет, что `MobilePlayer` закрыт без исключений.
- Полный `flutter test` проходит (см. `04-verification-and-apk.md`).
