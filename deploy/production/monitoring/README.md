# Prometheus + Grafana: только Oleniy

Развёрнуто и проверено6декабря2026: HTTPS login,14-panel dashboard,3application
targets up, Prometheus rules/config valid. Пройден реальный Chromium login/render
без runtime exceptions. Исходные StartedAt/restarts/health бота/егоБД совпали.
Grafana RSS~235MiB/256MiB, Prometheus~44MiB/128MiB, hostMemAvailable~862MiB
в проверенном снимке. Малый запас Grafana требует наблюдения; лимит не повышался.
Первоначальный полный набор plugins вызвал неудачный startup/exit137; защитный
откат остановил только мониторинг. Рабочий профиль отключает неиспользуемые
datasource backend plugins, Grafana alert engine и expressions (правила выполняет
Prometheus), с сохранением Prometheus datasource и базовых panels. Первый запуск
под .1CPU может занимать несколько минут. Не сокращать deadline readiness.

Выбран стек метрик приложения, без агента на телефоне, без host/Docker-exporter,
без доступа к боту, его БД, Docker socket, PID namespace или каталогам хоста.
Производственный профиль — отдельный opt-in overlay к существующему Compose,
не Kubernetes на общем VPS.

## Что собирается

- Состояние API/worker/importer, CPU/RSS/goroutines собственных процессов.
- Количество и длительность HTTP-запросов, класс ответа, число запросов в работе.
  Для streaming duration измеряется до окончания ответа.
- Состояние пула подключений к PostgreSQL **приложения**, ожидания пула.
- Агрегированные статусы импортов: одна ограниченная выборка в30секунд, timeout1с.
- Завершения worker-операций/ошибки получения очереди. Это технические счётчики,
  НЕ индивидуальная история прослушивания.

Labels содержат зарегистрированный шаблон маршрута, не фактический URL.
Email, user/track IDs, названия, query string, содержимое запросов, пароли,
session/OAuth/metrics-токены в метрики не попадают. Не добавлять такие labels.

## Доступ и защита

- Grafana: `https://music.oleny.fun/monitoring/`; отдельный `monitor-admin`.
  Приложение и Grafana не разделяют пароли/сессии/роли. Регистрация и anonymous
  access выключены, cookies Secure/SameSiteStrict, собственная nonce-CSP Grafana.
- Данные входа владельцу: `~/Downloads/Oleniy-Monitoring-Admin.txt`, mode0600.
  Это памятка, не синхронизируемая настройка. Пароль меняется в Grafana; переменная
  bootstrap password не переустанавливает пароль уже существующей SQLite БД.
- Prometheus не опубликован. `/metrics` слушает отдельный private9108, защищён
  случайным256-битным bearer, не обычным аккаунтом. Порты9090/3000/9108 на хост
  не отображаются; сервисы мониторинга находятся в internal-сети `monitoring`.
- Три отдельных secret-file (metrics bearer, bootstrap password и случайный
  Grafana encryption secret key) хранятся под приватным `monitoring/secrets/` (0700).
  Сами leaf-файлы0444 нужны разным container UID; host-пользователи без доступа
  к приватному каталогу прочитать их не могут. Secret mounts — read-only.
  Секреты и `monitoring.env` игнорируются Git. Не выводить resolved Compose config:
  он также содержит существующий пароль БД из базового окружения.
  Secret key Grafana сохранять вместе с её БД; не регенерировать при обновлении.

## Бюджет общего VPS

Prometheus≤128MiB/.05CPU, Grafana≤256MiB/.10CPU, swap для них отключён,
read-only rootfs, cap_drop ALL, no-new-privileges, PID/log limits. OOM priority
повышен **только для этих новых контейнеров**, не для других служб.
Это ограниченный single-admin профиль, а не рекомендуемый sizing большого
Grafana-инстанса. Проверить фактический RSS/CPU/OOM после запуска/запросов;
если не помещается, остановить только мониторинг и согласовать отдельный хост.
Не увеличивать лимиты за счёт бота.

Prometheus: scrape/evaluation30s, максимум5000samples на target, queries≤2,
100000samples/query; хранение24ч/256MB плюс активный head/WAL. Retention size —
НЕ жёсткая файловая квота; это не включает активные файлы и SQLite Grafana.
Диск и запасы RAM проверять перед rollout. Внешних renderer/plugins не ставить.

## Запуск/обслуживание

Сначала локальная проверка/backup/согласование. Реальные images pin по digest
в приватном `monitoring/monitoring.env`. Не подставлять `latest`.

```sh
cd /home/ctf/oleniy
python3 monitoring/prepare-files.py
docker compose --project-name oleniy --env-file secrets.env \
  --env-file monitoring/monitoring.env \
  -f compose.yaml -f compose.public.yaml -f compose.monitoring.yaml config --quiet
```

После каждого распаковывания с `umask077` обязательно повторить `prepare-files.py`
и config validation: иначе каталог bind mount может стать0700/0600 и контейнер
с другим UID не прочитает YAML. Скрипт не генерирует/не меняет содержимое секретов,
не следует symlink и не касается каталогов вне monitoring-профиля.

Мониторинг требует backend с `METRICS_ADDR`/`METRICS_TOKEN_FILE`.
Перед перезапуском worker/importer проверить отсутствие активного импорта.
Применять ТОЛЬКО перечисленные службы, `--no-deps --no-build`, с проверкой
health, scrape targets, HTTPS, публичной недоступности метрик и исходных
StartedAt/restarts/health бота. Не запускать общий `up`/`down`/`prune`.
Основной Caddyfile не заменяется: overlay подключает отдельную конфигурацию,
которая сохраняет исходные политики /admin и /api.

## Тревоги и ограничения

Правила Prometheus: недоступные метрики, неуспешная выборка БД, 5xx, p95 и память.
Их состояние видно на dashboard. Внешний receiver уведомлений **не настроен**:
нужен отдельно согласованный email/webhook/Alertmanager. Существующий бот для
уведомлений НЕ используется. Логи/трейсы/FPS телефона этим стеком не собираются.

Дашборд: `Oleniy / Oleniy · обзор сервиса`, UID `oleniy-overview`.
Генерация: `python3 scripts/generate-monitoring-dashboard.py`, проверка `--check`.
`promtool check config` и `promtool test rules` обязательны перед выкладкой.
JSON dashboard и provisioning доступны в репозитории, credentials — нет.

## Откат

Сначала с теми же тремя Compose-файлами остановить **только** `grafana prometheus`.
Вернуть предыдущий `OLENIY_IMAGE` и применить ТОЛЬКО `api worker importer edge`
через базовый+public профиль, без monitoring overlay и без `--remove-orphans`.
Исходный Caddyfile остаётся на месте. Новые monitoring volumes сохранить.
Мониторинг не меняет схему/данные аккаунтов, поэтому DBrestore не требуется.
Нельзя изменять/останавливать бота, его БД или Docker daemon.
