# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository layout

Three independent codebases share one repo. Docs (README.md, flutter/README.md, VERIFICATION.md, notes.md) and the app UI are in Russian.

- `flutter/`: the **primary** client (Android, iOS, macOS, Windows) in one Dart codebase. Web/Linux are not set up.
- `android/`: the older Kotlin/Compose/Media3 client (v0.8). It is kept for comparison and for its existing library. Its storage, `.opv` format and keys are **not** compatible with the Flutter client.
- `backend/`: Go microservices with PostgreSQL plus `gateway/` (NGINX), `compose.yaml` and `k8s/`. Both clients talk to the same API, so do not break the backend contract.

## Commands

### Flutter (run from `flutter/`)

The pinned toolchain is Flutter 3.50.1 stable / Dart 3.14. `flutter` is not on PATH on this machine; set `FLUTTER_BIN` or use the full path.

```sh
flutter pub get
dart format --output=none --set-exit-if-changed lib test integration_test   # CI fails on unformatted code
flutter analyze --no-fatal-infos        # must have no errors or warnings; Material deprecation infos are expected
flutter test                            # unit and widget tests in test/
flutter test test/library_store_test.dart            # a single file
flutter test test/models_test.dart --plain-name "…"  # a single test
flutter test integration_test/app_test.dart -d macos # native integration tests (real player and plugins)
```

`scripts/build-flutter.sh android|ios|macos|windows` runs pub get, analyze, test and then the build. CI is `.github/workflows/flutter.yml`: format, analyze and test on macOS, then an Android debug APK build and a macOS release build with integration tests.

### Backend

Run from `backend/` with Go 1.27+, FFmpeg and ffprobe:

```sh
go test ./...
go vet ./...
TEST_DATABASE_URL='postgres://music:password@localhost:5432/music_test?sslmode=disable' go test -race ./...
```

Integration tests require a real, isolated PostgreSQL database. They create their own
users and delete their rows. Without `TEST_DATABASE_URL`, the integration package
explicitly skips. Concurrent queue tests use PostgreSQL `FOR UPDATE SKIP LOCKED`.
The optional MySQL transfer test also requires `MYSQL_TEST_SOURCE_URL` pointing to
an empty isolated MySQL database. See `backend/README.md` for data migration and
service commands. MySQL is only needed to transfer or test legacy data.

To run the full stack: `python3 scripts/configure.py` once (it writes `.env`), then `docker compose up --build -d`. Never use `docker compose down -v`, because it deletes music and the database. For Kubernetes, use `bash scripts/deploy-kind.sh`.

### Legacy Kotlin client

Run `bash scripts/build-apk.sh` with `JAVA_HOME` (JDK 21) and `ANDROID_HOME` (SDK 36, build-tools 35.0.0) set. It runs `:app:assembleDebug :app:lintDebug :app:testDebugUnitTest` and writes the APK to `dist/`. Network tests are skipped unless you set `OLENIY_LIVE_HITMOX`, `OLENIY_LIVE_ITUNES`, `OLENIY_LIVE_CATALOG`, `OLENIY_LIVE_KDRR` or `OLENIY_LIVE_ARTISTS` to `1`. `scripts/check-room-migration.py` checks the Room schema migrations.

## Flutter architecture

- `main.dart`: `Bootstrap` awaits `MusicController.create()`, then shows `MusicShell`, the adaptive shell (side navigation on desktop, bottom navigation on mobile or narrow windows). Most screens live in this one file. Larger widgets are in `widgets.dart` and `widgets/`.
- `controller.dart`: `MusicController` (a `ChangeNotifier`) is the single app state and owns every service. UI code calls into the controller, not into the services directly.
- `services/`: each concern is a plain class with its own tests in `test/<name>_test.dart`:
  - `library_store`: library JSON (written to a temp file, then renamed over the old one) and import of files and ZIPs (in an isolate, with streaming, CRC checks and size and ratio limits, using SHA-256 content IDs). Files are cleartext at this stage. The controller then encrypts them through `encrypted_audio` and deletes the staging copy.
  - `encrypted_audio`: the `.opv` container (AES-256-GCM in 1 MiB blocks; the key is in secure storage). Playback reads it through a loopback HTTP server that requires a random token, so no decrypted file is ever written to disk.
  - `playback`: media_kit (libmpv), plus audio_service and audio_session for background playback and media controls on mobile.
  - `api_client`: own-server API (auth, catalog, stream with a Bearer token). It allows plain HTTP only for local IPs and localhost.
  - `public_catalog`: parses the Hitmox HTML catalog without running JavaScript. `artist_top` and `recommendations` use Deezer for artist tops and the "Моя волна" wave. `music_metadata` and `artwork_cache` use the iTunes Search API, with HQ artwork and an on-disk cache. `torrents`: a minimal P2P client (APIBay, UDP trackers, BEP 9, peerwire).
- `notes.md` records which agent wrote which part and the evidence for each verification run. When you finish a verified change, record the evidence in the same style.

## Backend architecture

The `backend/cmd/oleniy/` entrypoint starts services from `internal/app/`:

- `auth`, `catalog`, `ingest` and `stream` are separate Go HTTP services. The NGINX
  gateway routes `/api/auth/`, `/api/catalog/`, `/api/upload/` and `/api/stream/`.
- `internal/httpapi/` preserves the API consumed by both clients. `internal/store/`
  owns PostgreSQL queries, transactions, durable queues and lease claims.
- `internal/media/` transcodes audio to Opus using FFmpeg. `internal/imports/`
  handles Yandex and ZIP imports. `internal/security/` keeps the legacy scrypt,
  token digest and Fernet formats. `migrations/` contains versioned PostgreSQL DDL.
- `cmd/migrate-mysql/` transfers a read-only legacy MySQL snapshot into empty
  PostgreSQL atomically. It is not used by normal server processes.
- Audio is stored on a media volume, never as BLOBs. CI checks the Go services on
  PostgreSQL and the separate MySQL-to-PostgreSQL transfer. All workflows must use
  the SHA-256 checkout configuration already used in `flutter.yml`.
