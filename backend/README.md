# Go backend

Сервер совместим с существующими Flutter- и Android-клиентами: маршруты `/api/auth`,
`/api/catalog`, `/api/upload`, `/api/stream`, поля JSON, Opus и Range-запросы сохранены.
Клиентам не требуется обновление. Существующая MySQL-схема, scrypt-пароли,
SHA-256 сессии и Fernet `IMPORT_KEY` также поддерживаются.

## Структура

```text
cmd/oleniy/          точка входа единого бинарника
internal/app/       запуск сервисов и фоновых циклов, завершение по сигналам
internal/config/    переменные окружения
internal/domain/    модели API и идентификаторы
internal/httpapi/   маршрутизация, авторизация, каталог, загрузки и стриминг
internal/store/     SQL, транзакции, очереди и блокировки SKIP LOCKED
internal/security/  scrypt, токены и совместимое с Python Fernet-шифрование
internal/media/     безопасные пути, HTTP Range, ffprobe/ffmpeg
internal/imports/   ZIP/Яндекс, прогресс, отмена и дедупликация
internal/yandex/    HTTP-адаптер Яндекс Музыки
migrations/         встроенная SQL-схема
integration/        проверки API с настоящей БД
```

## Запуск

Go 1.27+, MySQL 8.4, `ffmpeg` и `ffprobe`. Из корня репозитория:

```sh
python3 scripts/configure.py
docker compose up --build -d
```

Python используется только утилитами конфигурации и генерации манифестов.
В серверном образе Python нет. Docker и Kubernetes используют один Go-бинарник.

Для запуска без Docker, из `backend/`:

```sh
go build -o /tmp/oleniy ./cmd/oleniy
export DATABASE_URL='mysql://music:password@localhost:3306/music?charset=utf8mb4'
export MEDIA_ROOT=/tmp/oleniy-media
/tmp/oleniy migrate
/tmp/oleniy all
# В отдельных процессах с теми же переменными:
/tmp/oleniy worker
/tmp/oleniy importer
```

`all` включает четыре HTTP API. В Compose/Kubernetes они по-прежнему запускаются
отдельно командами `auth`, `catalog`, `ingest`, `stream`. `worker` кодирует Opus,
`importer` обрабатывает ZIP и Яндекс. При SIGTERM обработчики заканчивают текущую
задачу и прекращают брать новые. HTTP-сервер завершает активные запросы до 30 секунд.

Переменные окружения:

| Имя | Значение |
| --- | --- |
| `DATABASE_URL` | Обязательно: `mysql://…`, прежний `mysql+pymysql://…` или Go MySQL DSN |
| `MEDIA_ROOT` | Каталог медиа, по умолчанию `./data/media` |
| `IMPORT_KEY` | Прежний Fernet-ключ, требуется для Яндекс-импорта |
| `HTTP_ADDR` | Адрес HTTP, по умолчанию `:8000` |
| `MAX_UPLOAD_MB` | Ограничение отдельного аудиофайла; `0` — без ограничения |

## Обновление Python → Go

Остановите старые сервисы и сделайте резервную копию БД и медиа. Не удаляйте тома,
`.env` и `IMPORT_KEY`. Новый `migrate` создаёт только недостающие таблицы; существующие
данные не перезаписывает. После запуска используйте прежний URL gateway и аккаунт.
Незавершённые задания подхватываются по истечении их lease. ZIP-импорт принимает MP3;
отдельная загрузка поддерживает прежний набор аудиоформатов.

## Проверки

```sh
cd backend
go test ./...
go vet ./...
# Настоящая изолированная БД, в которой разрешены CREATE TABLE и тестовые записи:
TEST_DATABASE_URL='mysql://music:password@localhost:3306/music_test' go test -race ./...
```

Без `TEST_DATABASE_URL` интеграционный пакет явно пропускается. Тесты создают
собственных пользователей и удаляют только их записи; для тестов предназначена
отдельная БД. Проверяются прежние пароли/Fernet из Python, сеансы, права доступа,
601 трек с пагинацией, экранирование поиска, избранное, Range/HEAD/If-Range,
загрузка и реальная конвертация WAV → Opus, испорченное аудио, очереди и конкурентный
захват, ZIP и плейлисты, отмена и Яндекс Device Flow. Внешний Яндекс заменён тестовым
провайдером; доступность настоящего аккаунта этими тестами не проверяется.
