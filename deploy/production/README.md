# Изолированный стек Oleniy на общем VPS

## WaveSound на `astolfo.ru`

2026-12-26 развёрнут отдельный стек `wavesound` в `/opt/wavesound` на VPS
`astolfo.ru`. DNS `music.astolfo.ru` указывает на этот сервер. Внешний HTTPS
терминирует отдельный Nginx vhost; запросы идут через loopback `127.0.0.1:18080`
к Caddy и API. Сертификат Let's Encrypt автопродлевается certbot. Проект имеет
отдельные Docker-сети, тома и PostgreSQL; существующие сайты и gateway не менялись.
Секреты лежат в `deploy/production/wavesound-secrets.env` на сервере, mode 0600.

Проверены `nginx -t`, редирект HTTP→HTTPS, сертификат hostname и
`https://music.astolfo.ru/health/ready` (`200`, `ready`). API и PostgreSQL
healthy. Для обслуживания только этого стека:

```sh
cd /opt/wavesound/deploy/production
docker compose --project-name wavesound --env-file wavesound-secrets.env \
  -f compose.yaml -f compose.nginx.yaml ps
```

##

Opt-in Prometheus/Grafana развёрнут: `monitoring/README.md`. При обслуживании
рабочего мониторинга добавлять `--env-file monitoring/monitoring.env` и
`-f compose.monitoring.yaml` к base/public. Без overlay обслуживается прежний
режим; не запускать общий `up` и не удалять новые monitoring volumes.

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

### Обновление1.4.0 (развёрнуто5декабря2026)

После отдельного разрешения владельца применена migration003 и развёрнут
`oleniy-server:20261205-sessions-140`. HTTPS register/refresh/revoke/logout,
истечение access и совместимость старого клиента проверены на удалённой fixture;
она удалена, реальный администратор не изменён. APK1.4.0+22 подходит.
Список тестов и ограничений — `../../SECURITY_REVIEW.md`.

Приватная резервная копия только Oleniy:
`/home/ctf/oleniy/backups/20261205-session-140`. Сохранены БД/медиа/конфигурация,
контрольные суммы и показатели состояния бота до изменений. Проверено чтение
дампа `pg_restore --list`, не выполнялось восстановление production-БД.
Бинарники собраны локально; на VPS только COPY в прежний runtime-слой,
без компиляции, apt или обучения. Пересозданы только API/worker/importer Oleniy,
миграция выполнена отдельным init, только edge Oleniy перезапущен для Caddy.
БД Oleniy и бот/его БД не перезапускались.

**Важно для отката:** новый backend переводит пароли с legacy scrypt на Argon2id
после успешного входа и использует Argon2id при регистрации/сбросе.
Поэтому предыдущий image, который понимает только scrypt, НЕ является
полноценным откатом: потребуется security-compatible rollback image либо
отдельно согласованное восстановление предварительной резервной копии БД
с риском потери новых данных. Подробнее: `../../backend/README.md`.
Ни в rollout, ни в rollback нельзя менять другие проекты, Docker daemon,
firewall или бот/его БД. Не удалять тома.

Подготовлен аварийный `oleniy-server:20261205-rollback-argon`: прежний backend
с модулем Argon2id/legacy-паролей и прошедшими unit-тестами. Он возвращает часть
старого поведения/рисков, поэтому использовать только для аварийного восстановления
доступности, без автоматического восстановления/удаления пользовательской БД.
