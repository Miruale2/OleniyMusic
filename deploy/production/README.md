# Изолированный стек Oleniy на общем VPS

На общем VPS работают `ctf_bot-bot-1` и `ctf_bot-db-1`. Их контейнеры, образы,
сети, тома, каталог `/home/ctf/ctf_bot` и системная PostgreSQL неприкосновенны.
Не перезапускать Docker, не менять firewall/daemon, не запускать prune, reboot,
системные обновления или `down -v`. Для **любой** потенциально влияющей операции
нужно отдельное согласие владельца. Владелец разрешил отдельный Oleniy-стек
без изменений бота; это не разрешение на изменение системных сервисов/бота.

Аудит на чтение 2026-12-04: 2 CPU / 1899 MiB RAM, MemAvailable ~1155 MiB.
Новый стек разделяет с ботом Docker/ядро/диск/ресурсы;
лимиты уменьшают, но не исключают риск. Сумма постоянных memory limits 640 MiB,
CPU limits 0.8 CPU; временный init ещё 128 MiB. Это ещё требует проверки
нагрузкой до реальных пользователей. Kubernetes на этом VPS не устанавливать.
Все контейнеры проекта имеют отдельные `oleniy_*` сети и тома; БД не публикуется.

## Предварительные условия (не менять автоматически)

- Отдельный проект `oleniy`, свой каталог `/home/ctf/oleniy` и лимиты CPU/RAM.
- Базовый `compose.yaml` — закрытый режим `127.0.0.1:18080`. Для текущего
  публичного режима ВСЕГДА добавлять `-f compose.public.yaml`.
- 2026-12-05 DNS A `music.oleny.fun` → `46.17.100.21` подтверждён,
  NS — `ns1.reg.ru`/`ns2.reg.ru`, AAAA отсутствует. Основной домен и его
  сайт/почту не меняли. Не добавлять AAAA без настроенного IPv6 этого сервера.
- Порты 80/443 свободны; существующие правила сети и процессы не изменять.
- Не использовать root/sudo пароли или SSH-ключ в .env/API. Скомпрометированные
  опубликованные учётные данные меняет владелец после согласования с ботом.

## Подготовка локально

```sh
mkdir -p deploy/production/bin
cd backend
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags='-s -w' -o ../deploy/production/bin/oleniy ./cmd/oleniy
CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags='-s -w' -o ../deploy/production/bin/bootstrap-admin ./cmd/bootstrap-admin
```

Сборка runtime-образа требует только FFmpeg, без Go/Python/NumPy на VPS.
Сам образ лучше собрать локально/в CI и передать на VPS. Имя образа версионировать
в `OLENIY_IMAGE`, не заменять никакие существующие образы/контейнеры бота.

`secrets.env` хранится **вне git**, mode 0600, каталог mode 0700:

```text
OLENIY_IMAGE=oleniy-server:VERSION
OLENIY_SITE_ADDRESS=http://:80
OLENIY_HTTP_BIND=127.0.0.1:18080
POSTGRES_PASSWORD=<новый случайный URL-safe пароль>
IMPORT_KEY=<новые 32 случайных байта в URL-safe base64>
RECOMMENDER_MODEL=
RECOMMENDER_ALLOW_RESEARCH=false
```

Для исследовательского включения перенести локальный `ml/artifacts/micro-v2-100k/go-model.json`
в `models/`, сверить SHA-256 и **явно подтвердить некоммерческий исследовательский
режим**. Только тогда `RECOMMENDER_MODEL=/models/go-model.json` и
`RECOMMENDER_ALLOW_RESEARCH=true`. Для публичного/коммерческого использования
нужен разрешённый датасет. Без модели работает прозрачный fallback, не «нейросеть».

После разрешения использовать ТОЛЬКО явно ограниченную команду:

```sh
docker compose --project-name oleniy --env-file secrets.env -f compose.yaml config --quiet
docker compose --project-name oleniy --env-file secrets.env -f compose.yaml up -d --no-build
```

До/после сравнить `State.StartedAt`, `RestartCount`, состояние и health обоих
контейнеров бота (не печатать их Config.Env и токены). При неожиданном изменении
остановить только проект oleniy и сообщить владельцу. Не «чинить» бота.

Первый админ создаётся одноразовым `bootstrap-admin`, только если админов ещё нет.
`BOOTSTRAP_ADMIN_EMAIL` и `BOOTSTRAP_ADMIN_PASSWORD` передаются через окружение
из отдельного защищённого файла (`--env-file`), а не аргументы/историю команд.
Команда не захватывает существующий email и не выводит пароль. Не заводить
известный/default пароль. Проверить повторный bootstrap → отказ.

Проверять через `ssh -N -L 18080:127.0.0.1:18080 ctf@SERVER`, затем
`http://127.0.0.1:18080/admin/`. Пароль приложения сохранён владельцу локально,
а не опубликован. До настройки HTTPS не открывать порт публично.
После корректного DNS проверить лицензию модели для публичного режима и
применить отдельный `-f compose.public.yaml` (требуется Compose с `!override`).
HTTPS выдаёт Caddy. `/` — стартовая страница,
`/admin/` — панель ролей/репортов/пользователей/треков, `/api/` — приложение.
Пароли и Bearer-токены не передавать по открытому HTTP/IP.

## Текущий публичный адрес

2026-12-05 включён **https://music.oleny.fun**. Caddy получил доверенный
сертификат Let's Encrypt (автопродление), HTTP перенаправляет на HTTPS.
Панель: `https://music.oleny.fun/admin/`. В приложении1.3.8 адрес сервера
нужно указать вручную; ранее выданный APK автоматически не меняется.
Существующие email/пароли аккаунтов не менялись.

При включении пересоздан ТОЛЬКО контейнер `oleniy-edge-1`:

```sh
docker compose --project-name oleniy --env-file secrets.env \
  -f compose.yaml -f compose.public.yaml config --quiet
docker compose --project-name oleniy --env-file secrets.env \
  -f compose.yaml -f compose.public.yaml up -d --no-deps --no-build edge
```

Если необходим откат в закрытый режим, только edge, без остановки API/БД:

```sh
docker compose --project-name oleniy --env-file secrets.env \
  -f compose.yaml up -d --no-deps --no-build edge
```

Перед переключением сохранены `backups/20261205-https*` (конфигурация,
дамп только Oleniy, checkpoint состояния контейнеров бота). Firewall,
системные сервисы и контейнеры бота не изменялись.
Проверены TLS/hostname, ready, роли/репорты, inference модели, согласие,
загрузка WAV/Opus worker, Range, ownership, ZIP-MP3 importer и вход/выход
панели в Chromium. Это не нагрузочный тест и не тест физического телефона.
Модель остаётся экспериментальной/некоммерческой; открытие HTTPS
не снимает ограничений лицензии датасета.

Перед обновлением — резервная копия только БД/медиа проекта oleniy, предыдущий
versioned image и .env. Откат приложения — предыдущий image; миграция 002
аддитивна. Не откатывать БД удалением таблиц/томов. Обучение только локально/Colab,
не на общем VPS. Реальное время исполнения Colab не заявляется без доступа.
