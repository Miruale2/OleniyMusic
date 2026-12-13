# Go backend · PostgreSQL

Production opt-in мониторинг: `METRICS_ADDR=:9108`,
`METRICS_TOKEN_FILE=/run/secrets/metrics_token`. Порт не публиковать, отдельный
bearer-file обязателен. Без переменной listener не создаётся.
Собираются только агрегаты собственных процессов/SQLpool/очереди, без user/track
IDs и URL/query. Профиль/лимиты/rollback:
`../deploy/production/monitoring/README.md`.

Сервер совместим с Flutter-клиентом и уже установленными сборками прежнего Kotlin-клиента: маршруты `/api/auth`,
`/api/catalog`, `/api/upload`, `/api/stream`, поля JSON, Opus и Range-запросы сохранены.
Старые клиенты сохраняют совместимость. Прежние scrypt-пароли проверяются и
обновляются до Argon2id после входа; SHA-256 сессии, идентификаторы треков и
Fernet-шифрование заданий с прежним `IMPORT_KEY` сохранены. Новому клиенту1.4.0
для долгосрочных сессий необходим этот backend с миграцией003.

## Структура

```text
cmd/oleniy/          точка входа серверного бинарника
cmd/migrate-mysql/   отдельная утилита переноса прежних данных
internal/app/       запуск сервисов и фоновых циклов, завершение по сигналам
internal/config/    переменные окружения
internal/domain/    модели API и идентификаторы
internal/httpapi/   маршрутизация, авторизация, каталог, загрузки и стриминг
internal/store/     PostgreSQL, транзакции, очереди и блокировки SKIP LOCKED
internal/security/  Argon2id, legacy scrypt, токены и совместимое с Python Fernet
internal/media/     безопасные пути, HTTP Range, ffprobe/ffmpeg
internal/imports/   ZIP/Яндекс, прогресс, отмена и дедупликация
internal/yandex/    HTTP-адаптер Яндекс Музыки
internal/transfer/  перенос снимка MySQL в пустую PostgreSQL
migrations/         транзакционные SQL-миграции с учётом версий
integration/        проверки API с настоящей БД
```

## Запуск

Go 1.27+, PostgreSQL 17, `ffmpeg` и `ffprobe`. Из корня репозитория:

```sh
python3 scripts/configure.py
docker compose up --build -d
```

`configure.py` создаёт `.env` с `POSTGRES_PASSWORD` и `IMPORT_KEY`. При обновлении
старого `.env` добавляет пароль PostgreSQL, сохраняя прежние ключи и пароли MySQL.
Python используется только утилитами конфигурации и генерации манифестов;
для генератора Kubernetes и проверок манифестов нужен также PyYAML.
В серверном образе Python нет. Docker и Kubernetes используют один Go-сервер.

Для запуска без Docker, из `backend/`:

```sh
go build -o /tmp/oleniy ./cmd/oleniy
export DATABASE_URL='postgresql://music:password@localhost:5432/music?sslmode=disable'
export MEDIA_ROOT=/tmp/oleniy-media
/tmp/oleniy migrate
/tmp/oleniy all
# В отдельных процессах с теми же переменными:
/tmp/oleniy worker
/tmp/oleniy importer
```

`all` включает четыре HTTP API. В Compose/Kubernetes они запускаются отдельно
командами `auth`, `catalog`, `ingest`, `stream`. `worker` кодирует Opus, `importer`
обрабатывает ZIP и Яндекс. При SIGTERM обработчики заканчивают текущую задачу
и прекращают брать новые. HTTP-сервер завершает активные запросы до 30 секунд.

| Переменная | Значение |
| --- | --- |
| `DATABASE_URL` | Обязательно: `postgres://…` или `postgresql://…`; поддерживаются параметры TLS pgx |
| `MEDIA_ROOT` | Каталог медиа, по умолчанию `./data/media` |
| `IMPORT_KEY` | Прежний Fernet-ключ, требуется для Яндекс-импорта |
| `HTTP_ADDR` | Адрес HTTP, по умолчанию `:8000` |
| `MAX_UPLOAD_MB` | Ограничение отдельного аудиофайла; `0` — защитный лимит512MiB |
| `DB_MAX_CONNECTIONS` | Размер пула1–100, по умолчанию20; shared VPS использует4 |

`sslmode=disable` в примерах предназначен для локальной БД и закрытой сети Compose.
Для удалённой БД укажите подходящие параметры TLS в `DATABASE_URL`.
Миграции выполняются одной транзакцией под advisory lock; версия записывается
в `schema_migrations`. Очереди используют `FOR UPDATE SKIP LOCKED`.

## Постоянный вход и ограничения1.4.0

При `POST /api/auth/register` или `/api/auth/login` передайте `persistent:true`.
Ответ содержит `token`, `refresh_token`, `expires_in:86400` и `user`.
Без флага сохранён прежний контракт: access на7дней, без refresh.
Непрозрачные случайные256-битные секреты в БД представлены только SHA-256-хешами.
Пароли новых аккаунтов — Argon2id19MiB/t2/p1, соль случайная, KDF-параметры
ограничены при чтении; legacy scrypt проверяется без изменения старого пароля.

```text
POST /api/auth/refresh {refresh_token} → новый access, тот же refresh, user
POST /api/auth/revoke  {refresh_token} → {ok:true}, идемпотентно
POST /api/auth/logout Authorization: Bearer ACCESS → отзыв всей этой сессии
```

Refresh не истекает по таймеру: действует до выхода, сброса пароля, блокировки,
удаления аккаунта или вытеснения лимитом32сессии. Стабильность refresh позволяет
пережить потерю ответа/перезапуск клиента; это долгосрочный секрет, не хранить
его в логах, JSON библиотеки или открытых preferences. Access обновляется.
Роль/disabled проверяются по актуальной БД, а административные изменения ещё
раз проверяют токен и роль внутри транзакции. Младшим админам не возвращаются
email/настройки/список админских аккаунтов. Пароль в API не раскрывается.

Ограничения экземпляра HTTP-процесса:12обычных запросов/8stream, одна KDF и
одна загрузка одновременно; избыток отклоняется без очереди. При нескольких
репликах это НЕ общий распределённый rate limit. Приём новых загрузок проверяет
глобальный порог20GiB записанных размеров треков и максимум2активных импорта;
это admission check, не жёсткая файловая квота (staging/БД/backup также занимают
место). Резерв диска2GiB, архив≤8GiB; ZIP central directory≤4MiB/50000entries.
Большой архив не копируется в16MiBtmpfs. FFmpeg использует один поток.

### Порядок обновления и отката

Сначала согласуйте rollout и сделайте приватные резервные копии **только Oleniy**:
БД, медиа, конфигурации, прежнего versioned image. Обновите backend и примените
`oleniy migrate` (additive003), проверьте ready/auth/refresh/revoke/права, затем
распространяйте APK. Один APK не меняет backend. После старого формата сессии
пользователю может понадобиться один повторный вход.

Обновление scrypt→Argon2id необратимо для прежнего бинарника, не умеющего Argon2id:
одного отката image недостаточно после первых новых регистраций/входов.
Предпочтителен security-compatible rollback image. Восстановление БД из
предварительного backup — крайний вариант с потерей более поздних изменений,
только по отдельному согласованию. Не удалять тома и не затрагивать другие
проекты/бота/его БД, Docker daemon, firewall или системные службы.

Доказательства проверок и оставшиеся ограничения: `../SECURITY_REVIEW.md`.

## Перенос данных из MySQL

Переход разделён на два коммита: Go с прежней MySQL, затем PostgreSQL.
Сам запуск новой конфигурации создаёт новую БД; прежние записи переносит
только явная команда `migrate-mysql`. Существующие MySQL-тома не удаляются.

1. Сделайте резервные копии MySQL, медиа и `.env`. Остановите HTTP-сервисы,
   `worker` и `importer`, оставив старую MySQL доступной.
2. Выполните `python3 scripts/configure.py` и запустите PostgreSQL:
   `docker compose up -d postgres`. Целевая БД должна быть без пользовательских данных.
3. Передайте прежнее подключение через `MYSQL_SOURCE_URL`. В той же сети Compose
   прежняя MySQL обычно доступна как `mysql:3306`:

   ```sh
   # MYSQL_SOURCE_URL содержит mysql://… или прежний mysql+pymysql://…
   docker compose build init
   docker compose run --rm --no-deps -e MYSQL_SOURCE_URL init migrate-mysql
   ```

   Для запуска с хоста, из `backend/`:

   ```sh
   # DATABASE_URL — целевая PostgreSQL; MYSQL_SOURCE_URL — прежняя MySQL
   go run ./cmd/migrate-mysql
   ```

4. Сохраните прежний `IMPORT_KEY` и тот же том `media-data`/`MEDIA_ROOT`.
   После проверки результата запустите `docker compose up -d`.
   Клиенты используют прежний адрес gateway и прежние аккаунты.

Утилита читает согласованный снимок MySQL в режиме read-only. Все восемь таблиц
пишутся в одной PostgreSQL-транзакции: пользователи, сессии, треки, избранное,
плейлисты/позиции, задания импорта и связи источников. При ошибке изменения
откатываются. Для непустой целевой БД перенос отклоняется. Исходная БД и медиа
не меняются. Перенос сохраняет ID и не требует перекодирования аудио.
При Kubernetes используйте ту же утилиту в одноразовом Pod с доступом к обеим БД;
базовые NetworkPolicy разрешают только PostgreSQL, поэтому доступ к прежней MySQL
для переноса следует настроить отдельно на время этой операции.

## Проверки

```sh
cd backend
go test ./...
go vet ./...
# Настоящая изолированная БД:
TEST_DATABASE_URL='postgres://music:password@localhost:5432/music_test?sslmode=disable' go test -race ./...
# Дополнительно тест переноса из изолированной пустой MySQL:
MYSQL_TEST_SOURCE_URL='mysql://music:password@localhost:3306/music_test' \
TEST_DATABASE_URL='postgres://music:password@localhost:5432/music_test?sslmode=disable' \
go test -race ./...
```

Без переменных подключения соответствующие интеграционные тесты явно пропускаются.
Тесты API создают собственных пользователей и удаляют их записи. Тест переноса
использует отдельную временную схему PostgreSQL и пустую исходную MySQL.
Проверяются прежние пароли/Fernet из Python, сеансы, права доступа, 601 трек,
пагинация, экранирование поиска, избранное, Range/HEAD/If-Range, загрузка,
реальная конвертация WAV → Opus, сбои аудио, очереди и конкурентный захват,
ZIP/плейлисты, отмена, Яндекс Device Flow и перенос MySQL → PostgreSQL.
Внешний Яндекс заменён тестовым провайдером; живой аккаунт не проверяется.

### Проверка Flutter с работающим Go-сервером

Поднимите **изолированную тестовую** PostgreSQL, выполните `oleniy migrate`,
запустите `oleniy all` и `oleniy worker` с одним тестовым `MEDIA_ROOT`.
Из `flutter/`:

```sh
OLENIY_TEST_SERVER=http://127.0.0.1:18080 flutter test test/api_backend_live_test.dart
```

Укажите фактический адрес `HTTP_ADDR`. Тест разрешает только loopback-адреса,
но всё равно не должен обращаться к рабочей БД: он создаёт аккаунты и медиа.
Проверяет настоящий `ApiClient`, регистрацию/вход/выход, WAV → Opus через
фоновый worker, каталог, избранное, плейлисты, Range и доступ другого аккаунта.
Без переменной окружения явно пропускается. Android-устройство не требуется;
нативный плеер и экран блокировки этим тестом не проверяются.

Из корня репозитория: `python3 scripts/tests/test_manifests.py` и
`python3 scripts/tests/test_configure.py` проверяют конфигурацию и сохранение секретов.

## Роли и администрирование

Миграция 002 добавляет роли `user`, `junior_admin`, `admin`, блокировку,
настройки аккаунта, репорты, журнал действий и opt-in события рекомендаций.
Регистрация всегда создаёт обычного пользователя, независимо от полей запроса.
Роль и блокировка перечитываются из БД на каждом запросе. Пароли/токены не
попадают в ответы административного API и журнал. Мутации ролей сериализованы
и повторно проверяют права в транзакции.

| Роль | Возможности |
|---|---|
| Пользователь | Своя музыка, плейлисты и настройки; без модерации |
| Младший админ | Найти пользователя по имени/ID, отправить репорт админу, повысить обычного пользователя до младшего админа |
| Админ | Аккаунты, блокировка/разблокировка, email/имя, сброс пароля/отзыв сессий, настройки, роли, удаление аккаунта/медиа, метаданные/удаление треков, рассмотрение репортов, журнал |

Другого админа нельзя изменить/удалить/разжаловать; self-delete и self-demotion
админа запрещены, чтобы не потерять управление. Админ не может включить
сбор персональных событий вместо другого пользователя. Исходный пароль
пользователя никогда не доступен, только сброс. Настройка качества — предпочтение,
не автоматическое перекодирование ранее загруженных файлов.

Основные маршруты:

```text
GET    /api/admin/users?q=&limit=50&offset=0
GET    /api/admin/users/{user_id}
PATCH  /api/admin/users/{user_id}       {display_name,email,disabled,settings}
PUT    /api/admin/users/{user_id}/role  {role}
PUT    /api/admin/users/{user_id}/password {password}
DELETE /api/admin/users/{user_id}
GET    /api/admin/users/{user_id}/tracks
PATCH  /api/admin/tracks/{track_id}    {title,artist,album}
DELETE /api/admin/tracks/{track_id}
POST   /api/moderation/reports         {user_id,reason}
GET    /api/admin/reports
PATCH  /api/admin/reports/{report_id}  {status,resolution}
GET    /api/admin/audit
PATCH  /api/auth/settings              {recommendations_consent,theme,audio_bitrate}
```

Панель на `/admin/` находится в `deploy/production/web`; токен только в памяти
вкладки, без localStorage и вставки серверных строк через HTML. API принимает
Bearer Authorization; первые админ-креды создаёт `cmd/bootstrap-admin` из
защищённого окружения. Повторный bootstrap при наличии админа отклоняется.
Администраторские удаления требуют writable media volume у auth-сервиса
(Compose/Kubernetes обновлены). Перед публичным доступом нужен HTTPS.

## Гибридная «Моя волна»

`POST /api/recommendations/events`: `event_id`, `track_id`, `artist`,
`kind` (`listen`, `skip`, `like`, `unlike`, `dislike`), `seconds`.
Сбор выключен по умолчанию; согласие через настройки. Повтор `event_id`
идемпотентен, хранится не более 10000 событий/90 дней на аккаунт.
Отзыв согласия удаляет все события. Профиль не смешивается между пользователями.

`POST /api/recommendations/rank`: до 100 кандидатов `{id,artist}`.
Сервер возвращает только их порядок/score и явную стратегию `fallback` или
`neural-hybrid`. Flutter сохраняет проверенные источники аудио, bans/дедупликацию;
сбой, старый сервер или двухсекундный таймаут оставляет локальный микс.
Событие listen отправляется после 30 секунд реального воспроизведения,
ручной skip/like/unlike — отдельно. Демо не отправляется. Это не переобучение
веса модели на лету; события персонализируют профиль inference.

`RECOMMENDER_MODEL` указывает на проверенный JSON-export (`ml/export_go.py`).
Go не требует Python/NumPy и не загружает pickle. Исследовательские веса
Last.fm включаются только при `RECOMMENDER_ALLOW_RESEARCH=true`; для публичного
коммерческого использования нужны разрешённые данные. Без модели используется
fallback. Метрики trainer не измеряют качество адаптера для новых app users.

`DB_MAX_CONNECTIONS` ограничивает пул (1–100); `AUTH_REQUESTS_PER_MINUTE`
ограничивает login/register по IP, scrypt выполняется по одному запросу за раз.
`TRUST_PROXY=true` разрешён только за своим прокси, который перезаписывает
`X-Real-IP`, при недоступном напрямую API. Внешние настройки бота не меняются.
