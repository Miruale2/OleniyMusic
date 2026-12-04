# Go backend · PostgreSQL

Сервер совместим с существующими Flutter- и Android-клиентами: маршруты `/api/auth`,
`/api/catalog`, `/api/upload`, `/api/stream`, поля JSON, Opus и Range-запросы сохранены.
Клиентам не требуется обновление. Сохранены scrypt-пароли, SHA-256 сессии,
идентификаторы треков и Fernet-шифрование заданий с прежним `IMPORT_KEY`.

## Структура

```text
cmd/oleniy/          точка входа серверного бинарника
cmd/migrate-mysql/   отдельная утилита переноса прежних данных
internal/app/       запуск сервисов и фоновых циклов, завершение по сигналам
internal/config/    переменные окружения
internal/domain/    модели API и идентификаторы
internal/httpapi/   маршрутизация, авторизация, каталог, загрузки и стриминг
internal/store/     PostgreSQL, транзакции, очереди и блокировки SKIP LOCKED
internal/security/  scrypt, токены и совместимое с Python Fernet-шифрование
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
| `MAX_UPLOAD_MB` | Ограничение отдельного аудиофайла; `0` — без ограничения |

`sslmode=disable` в примерах предназначен для локальной БД и закрытой сети Compose.
Для удалённой БД укажите подходящие параметры TLS в `DATABASE_URL`.
Миграции выполняются одной транзакцией под advisory lock; версия записывается
в `schema_migrations`. Очереди используют `FOR UPDATE SKIP LOCKED`.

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

Из корня репозитория: `python3 scripts/tests/test_manifests.py` и
`python3 scripts/tests/test_configure.py` проверяют конфигурацию и сохранение секретов.
