# Локальный стенд ветки huii · 3 декабря 2026

## Что запущено

Рабочая копия `/home/Miruale/oleniy-penis`, ветка `huii`, база `cefd175`.
Основной клиент — `flutter/`. Старый Kotlin `android/` не изменялся.

В этой среде не было Docker/kubectl/Flutter в PATH и не было sudo без пароля.
Инструменты установлены только в игнорируемый `.tools/`; запущен отдельный
rootless Docker через пользовательский systemd `oleniy-docker.service`.
Kubernetes — kind `oleniy-music`, node `v1.35.0`. Kubeconfig находится в
`.tools/containers/kubeconfig`; пользовательский `~/.kube/config` не заменялся.

MySQL 8.4, auth/catalog/ingest/stream/worker/importer/gateway и p2p-seeder
имеют готовые pod. `schema-init-v2` завершился. PVC сохраняет базу и аудио.
Секреты созданы `scripts/configure.py` в `.env` с mode 600, не включены в Git.

Адреса текущего компьютера в домашней сети:

| Сервис | Адрес |
| --- | --- |
| API gateway | `http://192.168.1.15:8081` |
| Поиск P2P / .torrent metadata | `http://192.168.1.15:8090` |
| BitTorrent TCP | `192.168.1.15:6881` |

Они доступны, пока компьютер включён, пользовательский systemd и rootless
Docker работают. IP выдан DHCP и может поменяться. Порты проброшены на
`0.0.0.0` для телефона; это стенд для доверенной LAN, без TLS на HTTP.
VPN телефона должен разрешать локальную сеть. Интернет/NAT-доступ не настроен.
Автозапуск после перезагрузки не установлен; volume не удаляется.

## Управление

```sh
bash scripts/local-services.sh status
bash scripts/local-services.sh forward
bash scripts/local-services.sh stop
```

Эти команды используют собственный kubeconfig. `stop` отключает пробросы,
сохраняя кластер/данные. Для полной остановки runtime:

```sh
systemctl --user stop oleniy-api-forward oleniy-p2p-forward oleniy-docker
```

Для нового компьютера с Docker/kind/kubectl:
`bash scripts/deploy-kind.sh`. NodePort-конфигурация — `k8s/local/kind.yaml`.
На текущем уже созданном кластере используются port-forward, а не публикация
порта через контейнер node. Скрипт загружает образы в kind заранее: прямой
pull из pod в этой VPN-среде завершался таймаутами.

## Передатчик P2P

В **Настройки → P2P-сервер в локальной сети** указать
`http://192.168.1.15:8090`. После этого поиск P2P читает каталог локального
передатчика. Пустое значение возвращает APIBay; переключение отменяет старые
задачи и очищает результаты. Адрес сохраняется в библиотеке.

Передатчик раздаёт только явно помещённые в `/media/public` файлы. В его pod
этот подкаталог смонтирован read-only как `/public-media`; личные треки
аккаунтов ему не доступны. Сейчас добавлен только сгенерированный CC0
`aurora.mp3`, не коммерческая музыка.

```sh
bash scripts/local-services.sh publish /path/to/your/audio.mp3
```

Это намеренная публикация выбранного аудио всем, кто имеет сетевой доступ
к стенду. Передатчик не скачивает внешние торренты и не публикует личную
библиотеку автоматически. 1000 файлов максимум, до 2 ГиБ каждый; плоская
директория, symlink и не-аудио игнорируются. Пересканирование при rollout.
TCP BEP3 с ограниченными запросами + BEP9/10 metadata, HTTP search/manifest,
SHA-1 кусков и infohash. До 32 соединений, таймауты, неизменность файла.
Нет DHT/PEX/uTP, раздачи с телефона или публичной регистрации на трекерах.

Локальному источнику разрешены только peer IP того же явно заданного
пользователем host. Ограничения публичных tracker peers остаются прежними.

## Проверено в настоящем кластере

- MySQL/миграция и все 8 deployments Ready.
- Gateway: регистрация тестового пользователя → MP3 upload `202` → worker
  encode Opus → stream Range `206`, первые байты `OggS`. Тестовые записи и
  сгенерированный пароль оставлены только в локальной MySQL, без вывода токена.
- Flutter TorrentService: HTTP search/manifest → TCP загрузка всех кусков →
  SHA-1 → точное сравнение скачанного `aurora.mp3` с исходным CC0 asset.
  Команда: `OLENIY_TEST_SEED=http://127.0.0.1:8090 flutter test test/torrents_test.dart`.
- Отдельный Python socket-test проверяет metadata, кусок и отказ от
  запроса с недопустимой длиной; symlink/private JSON не появляются в раздаче.

## Обновления APK

Клиент автоматически один раз при запуске проверяет latest GitHub Release
`Miruale2/OleniyMusic`. Если есть более новая стабильная версия с APK,
показывает предложение; также есть ручная проверка в настройках.
Скачивание открывается на странице релиза, установка — штатным Android
с подтверждением пользователя. Нет скрытого self-install или проверки
произвольного внешнего download URL. Git-коммит/Actions artifact сами по себе
не считаются опубликованным обновлением.

Workflow `.github/workflows/android-release.yml` проверяет код, собирает
подписанный APK и SHA256 и публикует новую версию после push в `penis`
или на теге `android-vX.Y.Z`. Повторный push не заменяет опубликованный APK.
Нужны GitHub Actions secrets:

- `ANDROID_KEYSTORE_BASE64`
- `ANDROID_STORE_PASSWORD`
- `ANDROID_KEY_ALIAS`
- `ANDROID_KEY_PASSWORD`

Также нужна variable `ANDROID_CERT_SHA256` для проверки подписи готового APK.
Настройка Secrets: `RELEASING.md` и `scripts/configure-release-signing.sh`.
Используйте один
долгоживущий ключ и возрастающий versionCode; иной сертификат Android не
примет обновлением поверх установленной сборки. Нельзя хранить ключ/пароли
в репозитории. Обычная локальная debug APK подписана локальным debug key.
Полностью автоматическая установка потребует Play distribution/MDM/device
owner/root — обычному приложению это недоступно.

Backend обновляется сборкой нового immutable image tag, загрузкой в kind,
`kubectl set image` и rollout status. Доступ к локальному kubeconfig из
публичного GitHub runner не публиковать. Pull-based GitOps/self-hosted runner
можно подключить отдельно; автодеплой снаружи сейчас не установлен.
