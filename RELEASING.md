# Android, Apple и desktop → GitHub Releases

## Повторная проверка1.4.2

Версия1.4.2+24 предназначена для исправлений после повторного аудита1.4.1.
Published1.4.1 не перезаписывается. Прогон Android integration использует
`--no-dds`; при любом результате сохраняет logcat/Activity exit-info и настоящий
exitcode. Ошибки native runtime нельзя считать просто «ошибкой CI» без logcat.

Итог: опубликован `android-v1.4.2`,23assets для Android/Windows/Linux/macOS/iOS,
source`4da4614a0f98d998ed186a2a861e51eef827223bc204b276a33bb8533eb4a1d0`.
Проверены source/version24/размер/digest каждого пакета;1.4.1assets неизменны.
Публичный APK82720414байт,
SHA256`d9bf1202836987f6187813b8c194ab214bde70e7e69b23a013e5f0b51d506baa`,
копия `Downloads/Oleniy-Music-1.4.2-release.apk` с checksum.

Нативный Android теперь проходит через официальный integrationDriver, без
зависимости от DDS golden stream. Проверяет UI/аудио, реальный updater-channel
и отклонение внешнего APK, затем два encrypted native playback теста. Мобильный
AudioService handler создаётся один раз на suite. Namespace совпадает с прежним
installed appID; fully-qualified Activity сохранена, данные/подпись не меняются.
При неуспехе logcat/exit-info доступны7дней как Actions artifact. Нативные
macOS/Linux проверки также прошли.1.4.1упдейтер на реальном latest1.4.2
обнаруживает все5пакетов; Androidзагрузка и SHA256проверены без установки.

## 1.4.1

Версия1.4.1+23 включает updater и подготовку следующего трека. Backend с
private metrics и Prometheus/Grafana уже развёрнут отдельно; приложение не
устанавливает серверные контейнеры. Настройки доступа к мониторингу приватные.
Release notes: `flutter/UPDATES.md`, `deploy/production/monitoring/README.md`.
1.4.0 для всех пяти платформ опубликован и остаётся неизменяемым.

1.4.1 опубликован: `https://github.com/Miruale2/OleniyMusic/releases/tag/android-v1.4.1`.
23assets всех5платформ проверены по manifest/source/digest/size, latest=1.4.1.
Source приложения505560a; последующие исправления workflow не меняли тег/APK.
GoCI/403Fluttertests и5native macOS/2native Linux прошли; encrypted two-tone
native next transition подтверждён обеими desktopплатформами. Android integration
emulator дважды потерял Dart VM Service до тестов; это НЕ пройденная проверка
Samsung/физического телефона. CIAPK успешно собран/подписан/проверен.

Public CIAPK:82720414bytes,
SHA256`495a440e5d9d707986e3067218c878e71d5421cf3a85c392a3200109545e827f`.
Локальная копия `Downloads/Oleniy-Music-1.4.1-release.apk`; прежний локальный
build `Oleniy-Music-1.4.1.apk` сохранён отдельно, не подменял опубликованный CIasset.

## Текущая ветка с Go backend

### Повторная сборка остальных платформ для уже опубликованного Android

Если Android1.4.0 уже опубликован, не перемещать его тег и не заменять APK.
В Apple/Desktop workflow запустить `workflow_dispatch` с `source_ref` =
`refs/tags/android-v1.4.0`, `source_sha` =
`93919fa6512a441e5d2d303672c54d370c51a42abef0260cd41501dc9285f99c`.
Workflow берётся из исправленной текущей ветки, приложение и publish-проверки —
из указанной исходной ревизии. Оба job проверяют полный SHA, platform manifest
сохраняет source commit приложения и совпадает с Android manifest. Изменения
только workflow запускаются вручную, чтобы не пересобирать уже опубликованное
приложение из другого commit.

Причина первоначального сбоя четырёх release-сборок: общий unittest discovery
импортировал `test_manifests.py`, а свежие runner не имели `yaml`. Теперь перед
тестами явно устанавливается PyYAML6.0.4; Apple/Desktop фиксируют Python3.12.

Workflow перенесены из `penis` без слияния старой клиентской ветки.
Автосборки запускаются для `feat/server-roles-recommendations`, тегов
`android-v*` и вручную. Для1.4.0 ожидается тег `android-v1.4.0`, versionCode22.
Токены/ключи не включаются в Git; Android использует существующие signing secrets
и проверяет прежний SHA-256 сертификата, новый CI debug key не публикуется.

Android публикуется первым. Apple/Desktop ждут его JSON manifest и проверяют
version/build/package/source_commit, затем добавляют свои неизменяемые assets.
При провале Android остальные сборки остаются Actions artifacts и не создают
преждевременный частичный релиз. Публичный backend с migration003 уже развёрнут.
Существующий проверенный AndroidAPK1.4.0 подходит, пересборка из-за сервера
не требуется. Перед публикацией все платформы должны собираться из одного commit.

Авторизация восстановлена владельцем;93919fa запушен, Android1.4.0 опубликован.
Остальные платформы первоначально упали на отсутствующем PyYAML и пересобираются
указанным выше способом. Не помещать PAT/SSH/keystore в исходники.

## Модель рекомендаций для следующей версии

`ml/Oleniy_Micro_Recommendations.ipynb` — запускаемый Colab notebook для
research baseline. Он обучает маленький CPU NumPy-ранжировщик на публичном
Last.fm HetRec 2011, сохраняет `.npz` веса/словарь/метрики/model card и
сравнивает neural с random/popularity на одинаковых candidate pools.
Прежний релиз1.3.6 от этой модели не зависит;1.4.0 использует серверный inference
при включённом согласии на персонализацию.
Нельзя считать notebook «обученным в Colab» до фактического запуска Run all
в Colab; локальный trainer уже проверен на том же архиве.

## Windows и Linux

`.github/workflows/desktop-release.yml` собирает Windows x64 на Windows
runner и Linux x64 на Ubuntu 22.04 после push в текущую серверную ветку и вручную.
Файлы добавляются к тому же `android-vX.Y.Z`; Android и Apple assets
не заменяются. Каждая платформа может публиковаться независимо от другой.

- Windows 10/11 x64: `windows-x64-Setup.exe` — per-user установщик Inno
  Setup; либо ZIP portable bundle. В ZIP нужен **весь** каталог с DLL/data,
  одиночный `oleniy_music.exe` не самодостаточен. Visual C++ runtime DLL
  включены. Authenticode-сертификата нет, возможен SmartScreen.
- Linux x64: `linux-x64.tar.gz`, распаковать и запустить
  `./start-oleniy-music.sh`. Сохраняются executable bits и структура lib/data.
  Сборка Ubuntu 22.04, glibc 2.35+. Нужны GTK3, libsecret, libmpv и
  desktop keyring/Secret Service. Для Ubuntu 22.04: `sudo apt install libgtk-3-0
  libsecret-1-0 libmpv1 gnome-keyring`; на Ubuntu 24.04 используется `libmpv2`.
  Не заявлена переносимость на musl/Alpine.

Перед упаковкой проверяются PE/ELF архитектура, runtime/assets и отсутствие
приватных ключей/выходящих из bundle symlink. На Windows выполняется startup
smoke-test, на Linux — native encrypted playback test с виртуальным экраном
и PulseAudio sink. Рядом с файлами публикуются SHA256, JSON исходного commit
и README по установке.

## macOS и iPhone

`.github/workflows/apple-release.yml` собирает обе платформы на macOS runner
после push в серверную ветку и через `workflow_dispatch`. Текущая версия добавляется
к существующему `android-vX.Y.Z`; Android APK не заменяется. Опубликованные
Apple assets неизменяемы: для изменения нужно поднять версию. В каждом
Apple JSON указан фактический source commit; в текущем CI он должен совпадать
с Android manifest перед добавлением платформ.

- macOS: `.zip` с `.app` и `.dmg` с Applications shortcut. Подпись ad-hoc,
  без Developer ID и notarization. Gatekeeper может потребовать разрешения
  через «Конфиденциальность и безопасность → Всё равно открыть».
- iPhone: `ios-unsigned.ipa` с **device arm64** Payload. Это не симулятор и
  не TestFlight. Перед установкой нужна подпись, например через AltStore
  или Sideloadly со своим Apple ID. Для обычного подписанного распространения
  нужны Apple Developer certificate/provisioning profile; их пока нет в Secrets.

Архивы создаются через `ditto`, сохраняя executable bits и framework symlinks.
Проверяются Info.plist identifier/version, настоящий executable, platform,
macOS codesign, IPA Payload, SHA256 и digest загруженного asset. Файлы ключей
Apple (`.p12`, `.mobileprovision`) исключены из git.

Перед упаковкой macOS проходят native integration tests воспроизведения,
очереди и библиотеки. IPA проверяется сборкой/структурой; физический iPhone
и его установка этим не проверяются. Исторические Apple версии не выдумываются
из APK — Apple assets собираются из указанного реального git revision.

Рабочая ветка: **`feat/server-roles-recommendations`**.
`.github/workflows/android-release.yml` запускается:

- при push изменений приложения/сборки в серверную ветку;
- при push тега `android-vX.Y.Z`;
- вручную через Actions (`workflow_dispatch`; GitHub показывает кнопку,
  когда workflow присутствует также в default branch).

Для проверки компилятора без нового релиза запустите workflow с
`verify_only=true`: он собирает/тестирует/подписывает APK, оставляет artifact,
но **не** заменяет опубликованный APK. Допустим тот же режим через временную
repository variable `ANDROID_VERIFY_ONLY=true` (после проверки её удаляют).

Релиз создаётся **только для новой версии**. Опубликованные APK не
пересобираются и не заменяются при повторном push. Для новой версии измените:

1. `flutter/pubspec.yaml`: например, `version: 1.3.5+17`.
2. Если ветка содержит старый `flutter/lib/services/app_updates.dart`,
   обновите также `AppUpdates.currentVersion`. В текущей серверной ветке этого
   модуля нет; единственный источник версии — `pubspec.yaml`.
3. Увеличивайте и версию, и `versionCode`. Не переиспользуйте старый tag.

Pipeline: проверка версии/тега → постоянный signing key → Flutter
analyze/test → release build → Android media-service regressions → проверка
версии/подписи/иконок **финального APK** → artifact → draft Release →
загрузка APK, SHA256 и JSON metadata → публикация.

Публикация получает `contents: write` только в отдельной job. Для неё
достаточно стандартного `GITHUB_TOKEN`, персональный PAT в workflow не нужен.
Ключ подписи не передаётся в job публикации; после сборки удаляется.
Сертификат восстановленного keystore проверяется до сборки. Финальный APK
явно подписывается `apksigner` из закреплённого build-tools 36.0.0 тем же ключом;
проверка fingerprint после подписи остаётся обязательной. Gradle/debug-key
по умолчанию на случайном runner не определяет подпись распространяемого APK.

Репозиторий использует Git objects **SHA-256**. Для checkout в Actions явно
задан `GIT_DEFAULT_HASH=sha256`; без этого Git на runner создаёт SHA-1 repo и
падает с `mismatched algorithms: client sha1; server sha256` до сборки.
Checkout выполняется по именованному ref с проверкой ожидаемого commit ID.

## Один раз: сохранить текущую подпись в GitHub Secrets

SSH-авторизация позволяет push, но **не** настройку Secrets или загрузку
Release через API. Нужен GitHub CLI, авторизованный владельцем репозитория:

```sh
gh auth login --hostname github.com --git-protocol ssh --skip-ssh-key --web
bash scripts/configure-release-signing.sh --legacy-local-key
```

Скрипт читает **существующий** локальный `debug.keystore`, проверяет
сертификат уже выданных APK и отправляет непосредственно в GitHub:

- secret `ANDROID_KEYSTORE_BASE64`;
- secret `ANDROID_STORE_PASSWORD`;
- secret `ANDROID_KEY_ALIAS`;
- secret `ANDROID_KEY_PASSWORD`;
- variable `ANDROID_CERT_SHA256`.

Ни ключ, ни пароли не записываются в репозиторий или workflow logs.
Если `gh` не в PATH, задайте `GH_BIN`. Если keystore в другом месте,
задайте `OLENIY_KEYSTORE`. Нужен JDK (`keytool`) в PATH.

Исторические 1.3.2–1.3.4 подписаны одним локальным **debug** сертификатом:
`64e6dd07529381caa08d5ac29034a012f635a1e52b0287964bd064c828fdda33`.
Он сохраняется только для совместимости с уже установленным приложением,
это не production distribution key. Новый случайный CI debug key не подходит:
Android не примет его APK поверх текущего. Для настоящего нового production
ключа потребуется отдельная стратегия миграции подписи/переустановка.
Не коммитьте keystore/base64 ключа и не публикуйте их как artifacts.

Пока Secrets не настроены, сборка новой версии намеренно останавливается с
понятной ошибкой, а не выдаёт APK с несовместимой подписью.

## Архивные версии

`scripts/publish-android-archives.py` загружает уже существующие APK без
пересборки. Сначала проверяет ZIP/размер/SHA256, затем создаёт draft, загружает
APK + `.sha256` + JSON metadata, проверяет размеры assets и публикует.
Архивные версии помечаются `latest=false`; актуальная версия — `latest`.
Уже опубликованные релизы сохраняются, не заменяются.

В 1.3.2/1.3.3 **есть известная release-ошибка системного плеера**. Эти APK
предназначены для диагностики/отката, не рекомендуются вместо 1.3.4.
Точные отдельные git-снимки их незакоммиченных промежуточных исходников не
сохранились; это явно указано в описаниях и JSON архивных релизов.

Архивный publisher ожидает уже существующие lightweight-теги с целевыми
коммитами из manifest и проверяет их перед созданием draft. Не подменяет
базовый коммит на default branch. Draft читается через Release ID
(`/releases/tags/...` не возвращает draft); релиз становится публичным
только после проверки всех загруженных assets.

Android штатно запрещает понижение versionCode при установке поверх новой
версии. Наличие старого APK в Releases не означает безопасный downgrade
без подготовки данных. `git revert` откатывает **исходники**, не уже
установленное приложение.

## Конфликт Android-пакетов при установке

Debug-сборки из обычного CI/IDE теперь имеют application ID
`dev.oleniy.music.debug`, а release сохраняет `dev.oleniy.music`. Это позволяет
установить тестовую сборку рядом с основной, даже если временный debug-key
runner отличается. До разделения debug APK мог выдавать «конфликт пакетов»
при попытке заменить release с другой подписью. Приложения используют разные
изолированные хранилища; автоматического переноса библиотеки в debug нет.

Для обновления основного приложения скачивайте APK из **Releases**, а не
debug artifact из Flutter platforms. APK 0.8.0, 1.3.1 и 1.3.4 из локального
архива проверены: одинаковый release application ID и сертификат, возрастающий
versionCode. На подключённом телефоне ошибка установки пока не воспроизведена
(ADB devices пуст); если конфликтует именно release, нужен точный текст
Android Package Installer/`adb install` и версия уже установленного приложения.
