# Поиск трека по ссылке YouTube Music / Яндекс Музыки / SoundCloud

Дата: 2026-12-27

## Проблема

Строка поиска принимала только текстовый запрос. Если вставить ссылку на трек
из YouTube Music, Яндекс Музыки или SoundCloud, выполнялся обычный поиск по
каталогам и ссылка не давала карточку трека.

## Что изменено

- `ProviderResolver` (`flutter/lib/services/provider_resolver.dart`):
  - `looksLikeUrl` распознаёт HTTP(S)-ссылки и ссылки без схемы
    (`youtu.be/…`, `music.youtube.com/…`, `music.yandex.ru/…`,
    `soundcloud.com/…`, `on.soundcloud.com/…`);
  - `_parseLink` разбирает:
    - YouTube Music / YouTube: `/watch?v=`, `youtu.be/`, `/shorts/`,
      `/embed/`, `/live/`, `/v/`;
    - Яндекс Музыка: `/album/{album}/track/{id}`, `/track/{id}`;
    - SoundCloud: `soundcloud.com/{user}/{track}` (включая приватный токен
      `/s-…`), `soundcloud.com/tracks/{id}`, `api(-v2).soundcloud.com/tracks/{id}`,
      короткие ссылки `on.soundcloud.com/…` с проверкой редиректов;
  - `lookup(input)` возвращает `Track` (`kind: discovery`) с id
    `youtube:…` / `yandex:…` / `soundcloud:…`, метаданными,
    `source`-ссылкой провайдера и `sourceProvider`;
  - проверяются допустимые хосты (защита от `music.youtube.com.evil.example`),
    HTTPS, числовые/11-символьные идентификаторы, размеры ответов.
- `Track` (`flutter/lib/models.dart`):
  - `providerName` и `providerLink` поддерживают SoundCloud;
  - `sourceLabel` показывает SoundCloud.
- `_CatalogSearch.searchCatalog` (`flutter/lib/controller/catalog_search.dart`):
  - при вставке ссылки не делает обычный запрос в Яндекс/YouTube;
  - вызывает `providerResolver.lookup`, сохраняет результат в `linkTrack` или
    ошибку в `linkError`, корректно сбрасывает состояние при новом поиске и
    учитывает ревизию запроса (устаревший ответ не перезаписывает новый).
- `catalog_page.dart`: новая секция «По ссылке» с карточкой найденного трека и
  текстом ошибки; секция учитывает выбранный фильтр (Всё / Яндекс Музыка /
  YouTube Music). Подсказка поля поиска обновлена: «Трек, исполнитель, альбом
  или ссылка». Найденный трек воспроизводится и кэшируется тем же путём, что и
  результаты поиска YouTube Music.

## Проверка

- `flutter test test/provider_resolver_test.dart`: позитивные/негативные ссылки,
  подмена хостов, YouTube / Яндекс / SoundCloud lookup, короткие ссылки
  `on.soundcloud.com`.
- `flutter test test/provider_playback_test.dart`: `searchCatalog` со ссылкой
  заполняет `linkTrack`, не запускает каталожные запросы, показывает `linkError`
  для неподдерживаемой ссылки и очищает состояние.
- Полный `flutter test` проходит (см. `04-verification-and-apk.md`).
