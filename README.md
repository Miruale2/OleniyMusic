# Олений Music · Flutter

Основной кроссплатформенный клиент находится в [`flutter/`](flutter/README.md).
Один Dart-код обслуживает **Android, iOS, macOS и Windows**. Бэкенд переписан на Go с сохранением API клиентов.
Структура и команды сервера описаны в [`backend/README.md`](backend/README.md).

```sh
cd flutter
flutter pub get
flutter run -d macos       # на macOS
# flutter run -d windows   # на Windows
# flutter run             # подключённое Android/iOS-устройство
```

Требования, сборки, проверенные возможности и ограничения:
[документация Flutter-клиента](flutter/README.md).
Автоматические сборки четырёх платформ: [Flutter CI](.github/workflows/flutter.yml).

## Своя музыка: быстрый запуск бэкенда

Нужны Docker Engine и Docker Compose v2 на сервере/компьютере:

```bash
python3 scripts/configure.py
docker compose up --build -d
docker compose ps
```

`configure.py` один раз создаёт `.env` с случайными паролями PostgreSQL и правами `600`.
Пароли не нужно вводить в приложении. PostgreSQL не публикуется на порту хоста.
При обновлении с MySQL сначала выполните [перенос данных](backend/README.md#перенос-данных-из-mysql).

В приложении: **Настройки → Войти или зарегистрироваться**.

1. Нажать «Другой сервер» и указать `http://192.168.1.10:8080`, заменив адрес на
   локальный IP сервера. Клиент и сервер должны быть в одной доверенной сети.
   Для Android Emulator: `http://10.0.2.2:8080`.
2. Войти или зарегистрироваться (пароль от 8 символов).
3. Локальные файлы и ZIP: **Добавить музыку**. Они сохраняются на устройстве
   без загрузки на сервер.
4. Перенос Яндекс Музыки: **Добавить музыку → Яндекс Музыка** после входа.
   Пароль Яндекса приложение не запрашивает.

Для удалённого сервера обязателен **HTTPS**. Клиент допускает обычный HTTP только
для локальных IP/localhost: он не шифрует пароль и токен в локальной сети.
Не направлять порт 8080 напрямую в интернет без TLS reverse proxy.
По умолчанию приложение подключается к `https://music.oleny.fun`. Каталог Hitmox работает
напрямую; личная серверная библиотека и миграция Яндекса требуют бэкенда.

Остановить бэкенд, сохранив музыку и базу:

```bash
docker compose down
```

Не применять `down -v`, если нужно сохранить данные.

## Микросервисы

```text
Клиент
    │ HTTPS / HTTP в локальной сети
    ▼
NGINX API gateway
    ├── auth     ─── регистрация, scrypt, opaque sessions ───┐
    ├── catalog  ─── поиск, библиотека, избранное ──────────┤
    ├── ingest   ─── потоковая загрузка ─── media PVC      ├── PostgreSQL 17
    └── stream   ─── HTTP Range ◀────────── media PVC      │
                                      ▲                  │
                           transcoder worker ────────────┘
                           FFmpeg → Opus VBR
```

Шесть отдельно запускаемых и масштабируемых Go-процессов и отдельный gateway,
включая importer для миграции Яндекса/серверного ZIP-импорта.
PostgreSQL хранит пользователей, хеши паролей, хеши токенов, метаданные, избранное
и устойчивую очередь задач. **Аудио хранится на persistent volume, не BLOB в БД.**

В MVP сервисы используют общую схему одного PostgreSQL, что упрощает согласованность
и запуск. Это осознанное упрощение, не полная изоляция БД каждого сервиса.
В production следующий шаг — отдельные схемы/права и контракты событий.
Redis/Kafka для минимальной версии не требуются.

Worker забирает задачи через `SELECT ... FOR UPDATE SKIP LOCKED`, назначает lease
на 2 часа и восстанавливает задачи после падения worker. После трёх прерываний
задача помечается ошибкой. Некорректный аудиофайл сразу получает статус `failed`.
Исходник удаляется после завершения обработки, успешный Opus остаётся в хранилище.

## Сжатие

FFmpeg: `libopus`, **96 кбит/с VBR**, stereo, 48 kHz, compression level 10.
API также принимает битрейты 64/96/128/160/192 кбит/с.

Opus — **сжатие с потерями**. Из уже сжатого MP3 нельзя восстановить исходное
качество; желательно загружать FLAC/WAV или качественные оригиналы.
Размер/экономия зависят от исходника; оригинальный и итоговый размеры доступны
в API. ZIP/GZip для повторного «сжатия» Opus не используются.

Поддерживаемый ввод: MP3, WAV, FLAC, AAC, M4A, Ogg, Opus, WebM, AIFF, WMA;
содержимое проверяется декодером, одного расширения недостаточно.
По умолчанию **нет искусственного лимита размера файла/всей библиотеки**:
нужен свободный диск. Администратор может задать `MAX_UPLOAD_MB` сервису ingest.
Длительность отдельного трека ограничена 24 часами, время одного кодирования —
90 минутами. Нет HLS/ABR/CDN. Офлайн-треки доступны после локального ZIP-импорта
или скачивания в приложении.

## Kubernetes

### Одноузловой dev-кластер kind

Установить Docker, kind, kubectl, затем:

```bash
bash scripts/deploy-kind.sh
kubectl --context kind-oleniy-music -n oleniy-music port-forward \
  --address 0.0.0.0 svc/gateway 8080:8080
```

Скрипт создаёт отдельный кластер `oleniy-music`, собирает/загружает образ,
создаёт Secret, применяет dev overlay и ждёт миграцию и rollout.
Dev overlay использует RWO media volume и рассчитан **только на один узел**.
Port-forward с `0.0.0.0` — только в доверенной сети.

### Существующий многоузловой кластер

1. Собрать backend image и отправить в свой registry.
2. Заменить `oleniy-music-backend:go-postgres` на свой образ через kustomize `images`.
3. В namespace `oleniy-music` создать Secret `music-secrets`:

   ```bash
   kubectl apply -f k8s/base/namespace.yaml
   python3 scripts/configure.py --k8s | kubectl apply -f -
   ```

4. Настроить StorageClass: базовый media PVC требует **RWX** (например, NFS/CSI);
   PostgreSQL использует RWO. Без подходящего storage provisioner PVC останутся Pending.
5. Применить `kubectl apply -k k8s/base`.
6. Создать TLS Ingress на Service `gateway:8080` и настроить домен.
   Для ingress-nginx разрешить размер загрузки:
   `nginx.ingress.kubernetes.io/proxy-body-size: "0"`,
   а таймауты `proxy-read-timeout` / `proxy-send-timeout` — `600`.

В комплекте StatefulSet PostgreSQL, persistent volumes, schema-init-postgres-v1 Job,
readiness/liveness probes, resource requests/limits, non-root контейнеры
и NetworkPolicy. Политики работают только с CNI, который их поддерживает.
Для production ещё нужны резервные копии PostgreSQL/аудио, мониторинг, HA БД,
лимиты/квоты пользователей, аудит зависимостей, обновления образов и ingress/TLS.
Эти production-компоненты не имитируются заглушками.

## Основной API

| Метод | Путь | Назначение |
|---|---|---|
| POST | `/api/auth/register` | `{email, password, display_name}` |
| POST | `/api/auth/login` | `{email, password}` → `{token, user}` |
| GET / POST | `/api/auth/me`, `/api/auth/logout` | аккаунт / выход |
| GET | `/api/catalog/tracks?q=&favorites=false&limit=200&offset=0` | библиотека |
| PUT / DELETE | `/api/catalog/tracks/{id}/favorite` | избранное |
| POST | `/api/upload/tracks` | multipart `file`, `title`, `artist`, `bitrate` |
| GET / HEAD | `/api/stream/{id}` | Opus, HTTP Range |
| POST | `/api/upload/zip` | multipart `file`, `playlist_name` → задача |
| POST | `/api/upload/yandex` | `{include_playlists: true}` → device OAuth |
| GET | `/api/upload/imports` | статус и отчёт задач |
| POST | `/api/upload/imports/{id}/cancel` | отмена |
| GET | `/api/catalog/playlists`, `/api/catalog/playlists/{id}/tracks` | плейлисты |

Все трековые операции требуют `Authorization: Bearer ...`.
Чужие треки не видны: MVP предоставляет личную, а не публичную библиотеку.
Используйте только музыку, которую вправе сохранять и воспроизводить.
Яндекс поддерживается через device OAuth и доступные аккаунту полные MP3;
интеграции Spotify и обхода DRM здесь нет.

## Сборка и тесты

Клиент: см. [документацию Flutter-клиента](flutter/README.md). Сервер:

```bash
cd backend
go test ./...
go vet ./...
```

Для интеграционного аудиотеста нужны `ffmpeg` и `ffprobe`.
Интеграционные тесты Go работают с настоящей PostgreSQL (переменная `TEST_DATABASE_URL`).
Проверяются API клиентов, изоляция пользователей, сессии, поиск и пагинация,
избранное, ZIP/Яндекс, очереди, HTTP Range и реальная конвертация WAV → Opus.
Команды запуска приведены в `backend/README.md`.

Статус проведённых проверок: `VERIFICATION.md`.

## Структура

`flutter/` — клиент;
`backend/cmd/` — Go CLI; `backend/internal/` — серверные пакеты;
`backend/migrations/` — SQL-схема; `gateway/` — NGINX;
`k8s/base`, `k8s/dev` — Kubernetes; `scripts/` — сборка и запуск.
Демо-аудио сгенерировано `scripts/generate-demo.py`, передано в общественное
достояние по CC0; это не чужие коммерческие записи.
