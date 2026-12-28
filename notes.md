# LibraryStore implementation and validation

Authored and verified by the main storage agent. Implementation changes are limited to flutter/lib/services/library_store.dart and the explicitly requested flutter/test/library_store_test.dart, with this notes.md recording evidence as requested by the workspace instructions. Shared models are imported from ../models.dart; no duplicate models, controller edits, pubspec edits or playback edits.

## Dependency integration

Parent should pin archive: ">=4.7.1 <5.0.0" in pubspec.yaml. Already documented in library_store.dart. Requires crypto and path; caller supplies private directory (path_provider). flutter_secure_storage/cryptography are not used here. Local pubspec.lock resolves archive 4.7.1.

## Behavior and limits

SHA-256 local content IDs; media/<sha256>/audio.<extension>; dedup independent of extension. Copies originals using streams; saveDownload retains ID/source/kind/account scope/all metadata and adds localPath. ZIP uses InputFileStream, ZipDecoder.decodeStream(verify: true), ArchiveFile.writeContent to bounded OutputFileStream, worker isolate, bounded metadata preflight, CRC validation and staging cleanup in finally. No content/readAsBytes for imported archives. ZIP audio hashing is a second sequential disk pass.

Limits: 10,000 ZIP entries, 32 MiB central directory, 2 GiB per entry/file/download, 8 GiB total advertised expanded archive content, 200:1 ratio for entries >1 MiB. All archive entries checked, even skipped non-audio entries. Only stored and deflate methods. Links, special files, traversal paths, encrypted entries and split archives rejected. Nested ZIPs not recursed. Audio type is extension-based; codec support is player-dependent. Filename stems become title; no tag/artwork/duration extraction.

Read/write metadata is explicit; importing media does not add metadata automatically. JSON is encoded as a snapshot, flushed in same-filesystem temporary storage and renamed over library.json. Per-instance serialization; no cross-process/store locks. Media publication errors can leave unreferenced committed files. Hard crashes can leave staging; finally handles normal errors, not process death. No directory fsync / power-loss guarantee. Use local private storage.

Audio and JSON are CLEARTEXT. Credentials must be stored separately in secure storage. AES-GCM is not implemented; playback/decryption integration is needed before enabling encrypted media.

## Reproducible checked-in tests

cd /Users/ash/Downloads/OleniyMusic/flutter
/tmp/oleniy-flutter-sdk/bin/flutter test test/library_store_test.dart --reporter expanded
Result: 31 tests passed on macOS arm64. Self-contained Dart-generated fixtures, including 128 MiB ZIP generated/consumed with bounded buffers. No Python or system zip needed by checked-in tests. Tests cover snapshots, replacement, failures/recovery, concurrency, imports, downloads, deduplication, progress, cleanup, malicious/invalid ZIPs, CRC/forged sizes, and byte accounting.

/tmp/oleniy-flutter-sdk/bin/flutter test --reporter expanded
Result: 109 tests passed. Full output: /tmp/oleniy-store-check/flutter-test.log

/tmp/oleniy-flutter-sdk/bin/flutter analyze lib/services/library_store.dart test/library_store_test.dart
Result: No issues found. Output: /tmp/oleniy-store-check/flutter-analyze.log

## Windows replacement source evidence

https://raw.githubusercontent.com/dart-lang/sdk/3.14.0/runtime/bin/file_win.cc
Retrieved into /tmp/oleniy-store-check/file_win.cc
RenameHelper at lines 781-815: line 799 flags = MOVEFILE_WRITE_THROUGH | MOVEFILE_REPLACE_EXISTING; line 813 MoveFileExW(old_path, new_path, flags).
File::Rename at lines 817-820 delegates to RenameHelper(kIsFile,...).
Thus existing regular-file replacement is supported without a service-level delete. The directory-symlink special case in Dart is rejected by this service before metadata rename. This is source verification, not a Windows runtime or power-failure test. Filesystem/permissions/open-handle failures still propagate. Replacement test is portable and ready for Windows CI; symlink-creation test skips Windows because privileges can be required.
SDK API contract also documents existing file/link replacement: /tmp/oleniy-flutter-sdk/bin/cache/dart-sdk/lib/io/file.dart lines 281-284.

## Earlier exploratory artifacts

/tmp/oleniy-store-check/package/verify.dart (22 standalone runtime checks)
/tmp/oleniy-store-check/fixtures/ (exploratory ZIP fixtures, including 128 MiB fixture)
Earlier CRC-fixture mistake in the new Flutter tests corrected: level 0 still selected deflate; fixture now explicitly selects CompressionType.none before changing a payload byte. Corrected CRC test passes.

# Flutter migration — orchestrator integration

Task: replace the Android-only client with Flutter supporting macOS, Windows,
iOS and Android. Original Kotlin client/backend retained, primary README now
points to flutter/. This is application migration; pwn-specific commands and
exploit.py do not apply. No binary addresses or exploit offsets are involved.

## Assignment and evidence

- Sartre (models/API): lib/models.dart, services/api_client.dart,
  test/api_client_test.dart, test/models_test.dart. Reads backend/music/
  auth.py, catalog.py, stream.py, import_api.py, common.py. Temp backend
  verification in /tmp/oleniy-api-check exercised real SQLite/FastAPI login,
  registration, 205-track pagination, favorite PUT/DELETE, playlists, logout,
  and Range 206. Parent independently ran checked-in tests. Header timeout test
  originally stalled on fixture cleanup; agent corrected with completers.
- Ampere (theme/widgets): app_theme.dart, widgets.dart; four Kotlin-equivalent
  themes and callback-based components. Parent integrated buildTheme in app.
- Ptolemy (public catalog): services/public_catalog.dart,
  test/public_catalog_test.dart. 18 offline fixture tests. Agent live verification:
  top/search/next pages had 48 items; resolve reached approved CDN, HTTP 206
  audio/mpeg. Public network availability remains outside fixture guarantees.
- Halley (storage): services/library_store.dart, test/library_store_test.dart;
  31 tests including streaming 128 MiB ZIP, malicious paths, CRC, concurrency,
  replacement and cleanup. Details in preceding storage section. File.rename
  Windows replacement verified against Dart source; Windows runtime pending.
- Boole (P2P): services/torrents.dart, test/torrents_test.dart;
  20 tests with actual local HTTP/UDP/TCP fixtures, BEP 9 metadata, SHA-1
  verification, malicious paths, failed peers/recovery, cancellation, timeouts.
  Agent ran three final repetitions. No public torrent download claimed.
- Archimedes (crypto): services/encrypted_audio.dart,
  test/encrypted_audio_test.dart; 34 tests for chunked AES-256-GCM, authenticated
  header/index/EOF, corrupt/truncated/swapped chunks, concurrent loopback Range,
  invalid key and shutdown. Parent integrated key generation in secure storage,
  encrypt -> metadata save -> delete managed plaintext ordering.
- Hume (verifier/playback): read-only review found account/play races,
  overwritten favorites, missing Track.status, missing lifecycle owner,
  missing startup sync and UI bypassing focus. Parent patched controller/UI;
  agent patched only services/playback.dart with serialized operations and
  generations, focus-aware toggle, callback error forwarding, cancellation,
  idempotent cleanup. Parent verified actual native playback independently.
- Orchestrator: controller.dart/main.dart, native platform projects/manifests,
  entitlements, CI, build script, docs, native integration tests, final builds.

## Parent verification commands and observed results

Environment: Darwin arm64, Xcode available; Flutter/Dart absent from PATH.
Installed temporary SDK using:
  git clone --depth 1 --branch stable https://github.com/flutter/flutter.git /tmp/oleniy-flutter-sdk
  /tmp/oleniy-flutter-sdk/bin/flutter --version
Observed Flutter 3.50.1, Dart 3.14.0. CocoaPods installed via brew install cocoapods.
Flutter generated Android/iOS/macOS/Windows runners with flutter create.

Commands run from flutter/ unless specified:
  flutter analyze --no-fatal-infos
  dart analyze lib test integration_test
Result: no errors/warnings, six informational Flutter 3.50 Material deprecations.
Standard Material import deliberately retained.

  flutter test --reporter expanded
Final observed result: 163 tests passed.
Full parent log: /tmp/oleniy-all-tests-final.log.

  flutter test integration_test -d macos --reporter expanded
Result: 2 tests passed. Full log: /tmp/oleniy-integration-final.log.
One test opens a real encrypted MP3 through local HTTP, checks native libmpv
position, seeks to 12 seconds, pauses/resumes/stops. Other creates actual
MusicController with path_provider/Keychain, loads/saves library and key,
plays demo, opens library/settings, changes persisted themes, closes resources.
macOS foreground request returned 1 in headless environment; native tests still
executed and passed. Screen capture unavailable (no display capture); no visual
inspection claimed. Earlier integration fixtures assumed a visible lazy row
and desktop-only settings text; corrected to inspect model/choose mobile
settings tooltip. Actual controller startup succeeds.

  flutter build macos --debug
Result: success. Started binary and queried VM service ext.flutter.debugDumpApp;
confirmed Bootstrap -> OleniyApp widget tree. Temp /tmp/oleniy-widget-tree.json.
Initial build with keychain-access-groups needed development signing. Fixed by
using macOS login Keychain (useDataProtectionKeyChain false), keeping sandbox
network client/server and user-selected read access. Secrets remain in Keychain.

  flutter build macos --release
Result: success, build/macos/Build/Products/Release/Oleniy Music.app (69.5 MB).
Log: /tmp/oleniy-macos-release.log. audio_session native plugin emits an upstream
unused-expression warning; Xcode script phase / SPM adoption warnings upstream.

  flutter build ios --simulator --debug
Result: success, build/ios/iphonesimulator/Runner.app. Physical iOS signing and
on-device foreground/background playback not verified. Android build downloads
its SDK/NDK dependencies; final result appended below when available.

Windows: source runner/CMake, plugins, and GitHub Actions windows-latest release
build added. Cannot build Windows from macOS; no Windows success claimed. CI
workflow has not been pushed or executed by this session.

## Integration limitations

Flutter README lists feature parity gaps: original-quality imports only (no
AAC 64/128/320 transcoder/recompression), no tag scanning/external cover matching,
artist/genre subpages/radio, no Room/Android Keystore migration or WorkManager
continuation. Source documents untouched. Device lockscreen/Bluetooth/sleep
verification and release credentials outstanding. Backend itself unchanged.
Previous LibraryStore section's cleartext limitation refers to that low-level
service; production controller now seals returned media using EncryptedAudio.
Transient import staging and JSON metadata remain unencrypted as documented.

## Final integration/build updates

Final parent suite: 163 passed (/tmp/oleniy-all-tests-final.log).
Final native integration suite: 2 passed (/tmp/oleniy-integration-final.log).
Repeated iOS simulator build after all code changes: success
(/tmp/oleniy-ios-final.log).
Repeated macOS release build with original deer app icon restored on all
platforms: success, 69.8 MB (/tmp/oleniy-macos-release-final.log).
Icon generated using AppKit from the existing Android vector path, then sips
resized to platform catalogs; no new design/AI raster generation.
Format check of lib/test/integration_test: 20 files, 0 changes.
Analyzer: no errors/warnings, 7 info notices for Flutter Material deprecations.
YAML parsed with Ruby; bash -n scripts/build-flutter.sh and git diff --check pass.

Initial long Android build failed when integration_test was added to pubspec
while Gradle was still downloading SDK/NDK; generated registrant referenced a
plugin not present in that running Gradle configuration. Rebuilt after pub get.
This was an in-session concurrent dependency change; no workaround/hardcoded
registrant was committed. Final Android result follows.

Final Android build: SUCCESS.
  flutter build apk --debug
Output: build/app/outputs/flutter-apk/app-debug.apk, ~180 MiB debug universal APK.
Log: /tmp/oleniy-android-final.log; warm rebuild 92.4 seconds.
  $ANDROID_SDK/build-tools/36.0.0/apksigner verify --verbose .../app-debug.apk
Result: Verifies; v2=true; one signer.
  aapt dump badging .../app-debug.apk
Result: dev.oleniy.music, versionCode=9, versionName=1.0.0,
minSdk=26, targetSdk=36, network/wake lock/foreground media permissions.
SHA-256: 0a1d3e242346338eb2eaa6fa3d782ab04b85d795638e11bd4f76327379bff2fc
adb devices: no devices attached; no Android runtime success claimed.
file macOS release / iOS simulator executables confirms universal x86_64+arm64.
Windows build and physical Android/iOS device tests remain unexecuted.

# Artwork, albums and artist top (follow-up)

User asked for reliable song artwork, visible albums, navigation to artists and
playback of their songs in top order. Parent split independent work:
- Kant: PublicCatalog artist/relative+lazy artwork parsing and tests; then
  services/artist_top.dart + tests. Hitmox native artist listing has no verified
  popularity sorting. Real Deezer /search/artist + /artist/ID/top inspected.
  Live KDRR id 14016655: 1 top record (1024646912); ENZRO id 338605861: 6 records,
  primary artist may differ but contributor id verified. Provider rank numeric
  differs from /top ordering, so original endpoint order retained. Parent curl
  independently confirmed exact KDRR search and trusted tracklist endpoint.
- Rawls: expanded Track + Album; services/music_metadata.dart, models/tests.
  Public iTunes exact recording matching, bounded/rate-limited lookup, artwork
  fallback, exact-artist releases, disc/track ordered album songs. Discovery
  metadata has no playback URI; preview URLs are deliberately never used.
  Agent live KDRR: exact album cover, 16 releases, 13 songs on album.
- Gibbs: services/artwork_cache.dart + tests. Streamed, bounded, authenticated
  backend-independent covers; Hitmox headers; approved HTTPS hosts including
  actual cdn-images.dzcdn.net; local app-private embedded art; atomic disk cache,
  4 concurrent jobs, dedup, negative caching, retry/dispose. Metadata wait 90sec
  accommodates rate-limited queue; binary requests still timed out separately.
- Hegel: services/local_metadata.dart + tests; audio_metadata_reader 1.8.1,
  parsing on isolate before encryption, embedded image <=8MiB, app-private art.
  23 tests include ID3v2.3/2.4, FLAC image, corrupt sizes, sparse 3GiB WAV.
  Service bounds ID3/WAV/FLAC; dependency other containers/nested lengths are
  not universally bounded. Does not read the entire audio into RAM itself.
- Hubble: read-only review found unavailable discovery item blocking next(),
  and processing server source shadowing usable catalog. Parent fixed both:
  explicit play success/failure, bounded ranked scan, usable source selection,
  exact recording match; concurrent selection generation cancels scan.
- Parent: widgets/artwork.dart disk-backed lazy loading and identity reset,
  ArtworkScope above MaterialApp; widget cover update/cache test; controller
  metadata merge/persistence/account checks, import tags before sealing, album
  grouping; widgets/discovery_page.dart with ranked Deezer top + native catalog
  fallback labelled truthfully, Top/All songs switch, albums and track lists;
  main links artist via subtitle/menu/player and album via menu/player/library.
  Full streams resolve from private library or exact Hitmox recording; queue
  preserves provider ranking/disc order, skips unavailable full versions.
  Cached local art also passed to AudioService mediaItem for system controls.

Parent checks:
  flutter test --reporter expanded
  Result: 271 tests passed, /tmp/oleniy-discovery-tests-final.log.
  flutter test test/artwork_widget_test.dart
  Real Image.file decodes cache and changes track image without stale snapshot.
  flutter test test/discovery_navigation_test.dart
  Rank order -> album navigation, truthful fallback, Apple/Hitmox ID separation.
  flutter test test/discovery_queue_test.dart
  Missing ranked entry skipped; processing server never shadows ready catalog.
  flutter test integration_test -d macos
  Existing 2 native tests passed after discovery integration,
  /tmp/oleniy-discovery-native.log.

Builds after changes:
  flutter build macos --release -> success 70.7MB,
    /tmp/oleniy-discovery-macos.log
  flutter build apk --debug -> success,
    /tmp/oleniy-discovery-android.log
  flutter build ios --simulator --debug -> success,
    /tmp/oleniy-discovery-ios.log
Windows source/CI retained; Windows runtime not executed.
Extra embedded-album native UI fixture being checked separately below.

Follow-up final checks / version 1.1.0+10:
- Parent live end-to-end /tmp/oleniy-discovery-live.dart:
  top KDRR -> 1 song; first Слишком многого хотим! -> 4 exact full Hitmox
  matches -> resolved s2.deliciouspeaches.com; iTunes -> 16 albums,
  first Сбежим - EP -> 5 album tracks.
  Output /tmp/oleniy-discovery-live.log. This checks live source resolution,
  not just mocked ordering. Regional/catalog availability still varies.
- Native embedded-album fixture generates ID3v2.3 MP3 with real PNG, imports,
  extracts tags/art, AES seals audio, reloads JSON into new controller, opens
  Library -> Albums -> album, decodes local Image and plays encrypted track.
  /tmp/oleniy-album-native.log passed. Fixture uses in-memory secure storage
  because an extra unsigned test launch stalled on host Keychain access;
  actual Keychain and normal app startup remain covered by existing app_test.
- Full final native suite (all three fixtures) rerun after final integration;
  result recorded below. Log /tmp/oleniy-discovery-native-final.log.
- Full 271 test suite passed after all UI/queue tests.
- Version bumped to 1.1.0+10, main settings label updated.
- Final 1.1.0 macOS release and Android debug builds successful:
  /tmp/oleniy-discovery-macos-final.log (70.7MB)
  /tmp/oleniy-discovery-android-final.log
- Updated README documents albums/artists/top sources, offline cover cache,
  reimport for old encrypted files whose tags were never recorded, no previews,
  truthful missing top/full recording behavior.

Native CI test fixture adjustment: repeated launches of ad-hoc unsigned binaries
can block on the host's login Keychain prompt before app_test's first UI frame.
This was observed again on the final sequential suite. Both album_library_test
and app_test now use FlutterSecureStorage.setMockInitialValues for deterministic
CI, while the actual path_provider/media_kit/image decoding/filesystem/crypto
remain native. Earlier standalone actual Keychain startup passed; repeated
unsigned launch behavior is not claimed fixed by an application data workaround.
Production still uses secure system storage, and signed distribution remains the
expected path. Final sequential suite rerun after isolating test credentials.
Final sequential native integration suite: 3 tests passed (00:38),
/tmp/oleniy-discovery-native-final.log. Includes tags -> encrypted storage reload
-> local cover decoding -> album navigation -> actual playback, native seek,
and app navigation/themes. Final source format: 34 files, 0 changes.
Final analyzer: no errors/warnings; 12 Material import deprecation infos.
Final iOS simulator 1.1.0 build successful /tmp/oleniy-discovery-ios-final.log.
Final APK apksigner verifies and aapt reports dev.oleniy.music, version 1.1.0,
versionCode 10, minSdk26,targetSdk36. Debug APK ~182MiB universal; macOS release
~70.7MB. Windows runtime verification remains CI-only/unexecuted locally.

# 1.2 HQ artwork, personalized wave, Android/macOS optimizations

User explicitly limited builds/native testing to Android/macOS. Existing
Windows/iOS sources retained; CI now verifies on macOS and builds Android/macOS.
No iOS/Windows builds or tests executed in this update.

Assignments and verification:
- Laplace owned music_metadata.dart/artwork_cache.dart and their tests:
  GET itunes.apple.com/search term artist+song, entity=song, limit=10 using Dart
  Uri.https queryParameters (URLSearchParams is JavaScript and not a Flutter API).
  Exact recording/version/album checks, original artworkUrl100 retained, HQ
  requests 3000 then1000 then original; validates actual image decode not HTTP
  alone. Cache recording key excludes provider id/duration to share search,
  persisted match/winner/negative TTL and inflight dedup. HQ never calls mutating
  enrich callback; parent injects shared metadata service. Priority current-cover
  metadata requests, independent image transfer queue, thumbnail-first behavior.
  Agent final targeted 70 tests passed. Real decode exposed parent old 1px PNG
  fixture with invalid IDAT CRC; replaced invalid PNG in widget/native fixtures.
- Mendel owned recommendations.dart + tests (20+, final tests 22): likes/time/
  history artist affinity, own+related artists via Deezer, original top order,
  dedup same recording/provider ids, no previews, artist diversity, bounded HTTP,
  cache/dispose/offline fallback. Seed fallback keeps same/confirmed related
  artists, never unrelated library songs. discoveryBudget parameter bounds
  initial foreground wait; parent uses2s with local files,8s otherwise.
  Parent live script /tmp/oleniy-wave-recs-live.dart returned10 discovery tracks
  (Radiohead, Jeff Buckley) in3103ms; all source URIs empty, resolved later by
  controller. Related artist probe HTTP200 /artist/399/related.
- Russell owned widgets/mobile_player.dart + test/mobile_player_test.dart:
  Android primary view without inline queue, large HQ art, navigation/actions,
  responsive safe scroll,48px controls, streamed timeline/loading, system volume,
  separate lazy modal queue with selected row and keepWave.12 tests passed incl
  320px, font2.5, landscape, streams/error paths, lazy queue/wave preservation.
- Leibniz read-only performance review: confirmed old N-scan/per-row index issue,
  whole-theme rebuilds, history quadratic stats and metadata write amplification.
  Parent fixed indexes/cached visible scope, filtered recent lookup, visible-ID
  statistics set,15s bounded metadata coalescing+no-op check, theme-only listener,
  streamed playback widgets, lazy desktop queue and thumbnail-sized decode.
  Review found wave manual selection/refill races; parent patched generations,
  live queue preservation, refill identity cleanup, next stale guard and Previous
  wave preservation. Save failure no longer reports opened audio as play failure.
- Parent controller/UI integration: home My Wave, track/menu/full player similar,
  refill near queue end, old wave cancellation, no automatic arbitrary global
  chart. Artwork preview while HQ fetches; shared secure metadata and source
  covers retained. Main theme not reconstructed for every controller change.
  Added wave_controller_test with pending manual cancellation/coalesced stale
  refill/cached immutable view checks.

Parent tests:
  flutter test --reporter expanded
  Final result324 tests passed, /tmp/oleniy-wave-tests-final.log.
  flutter analyze --no-fatal-infos
  No errors/warnings;15 Material import deprecation infos only.
  dart format --output=none --set-exit-if-changed lib test integration_test
  40 files,0 changes. git diff --check passes.

Android actual runtime:
  SDK emulator -avd Medium_Phone_API_36.1 -no-window -no-audio -no-boot-anim
    -gpu swiftshader_indirect (log /tmp/oleniy-wave-emulator.log)
  adb devices -> emulator-5554 device; Android API36.1 arm64.
  flutter test integration_test/android_player_test.dart -d emulator-5554
  First fixture used tooltip for textual Queue button; corrected finder.
  Final updated test starts controller wave via deterministic recommendation
  fixture, plays actual media_kit demo, opens MobilePlayer, asserts next song
  absent initially, opens separate queue, plays second song and wave stays active.
  Result1 test passed; /tmp/oleniy-wave-android-native-final.log.
  Network recommendation logic separately verified with mocks+live script;
  runtime uses real native player/file storage with credential mock.

macOS native:
  flutter test integration_test -d macos --reporter expanded
  Result4 tests passed, /tmp/oleniy-wave-macos-native-final.log. Native encrypted
  media/seek, embedded art+album persistence, app/theme/navigation, mini-player.
  An intermediate failure was invalid fixture PNG after stricter actual decode;
  fixed fixture. Another live test pointer id collided after offscreen tap;
  hitTestable navigation finder and explicit pointer ids stabilized fixture.
  Headless foreground command reports1, but tests execute; credential mock used
  to avoid unsigned host Keychain dialogs as in previous update.

Parent actual iTunes image check:
  curl -G https://itunes.apple.com/search --data-urlencode 'term=Radiohead Karma Police'
    --data-urlencode entity=song --data-urlencode limit=10
  Exact Radiohead/Karma Police/OK Computer chosen from results, not first result.
  artworkUrl100 final path replaced with3000x3000bb.jpg -> HTTP200,1153212 bytes.
  sips -g pixelWidth -g pixelHeight /tmp/oleniy-hq-live.jpg ->3000 x3000.
  Mock tests separately cover3000 rejection,1000/original success/no-match source
  retention and warm-disk lookup reuse. API keys not used.

Version1.3.0+12, Android/macOS release build logs:
  /tmp/oleniy-wave-android-release.log
  /tmp/oleniy-wave-macos-release.log
Final build/signature/size results appended after completion.

Final build/install results:
- macOS release71.0MB built successfully.
- Android release universal APK82.0MB built successfully, version1.2.0+11,
  minSdk26,targetSdk36. Build uses existing debug signing configuration, so this
  is an optimized local release build rather than Play Store production signing.
- apksigner verify --verbose: verifies, v2=true, one signer.
- adb install -r app-release.apk: Success.
- adb shell am start -W ...MainActivity: Status ok, COLD launch2318ms, process5291.
  This is a single emulator observation, not a statistically measured benchmark.
- Viewed emulator release screenshot: home/My Wave/card+navigation renders
  without overflow, file /tmp/oleniy-wave-release-screen.png. Android UI native
  integration provides queue/full-player assertions in addition to screenshot.
- Parsed CI matrix -> [android,macos], no iOS/Windows job in this iteration.

Final verifier follow-up patched two additional guards: reject retained scoped
server/offline tracks before reading local source, and detach stale refill handle
when replacing a wave. Added offline foreign-account regression;6 focused queue/
wave guard tests passed. Rebuilt Android/macOS releases after these guards and
reran full suite (final count below). Final325 count supersedes324 with the additional
foreign-account regression included. Android/macOS-native results above refer to the same feature
implementation before these narrow guards, separately covered by focused tests.
Final post-guard result:325 tests passed (00:08), both release rebuilds successful,
Android82.0MB decimal (~78MiB), macOS71.0MB. Final APK signature verifies.

# 1.3 macOS mobile player, manual-skip feedback, continuous wave

User requested hidden macOS inline queue, mobile-like macOS UI, replace artist
when skipped >3 times, and continuing wave. Tests/builds remain Android/macOS.

Assignments:
- Pauli: main.dart, macOS MainFlutterWindow.swift, macos_player_test.dart. macOS
  now opens shared MobilePlayer in separate full route with close affordance;
  queue only opens explicitly. Default Cocoa content480x820,min360x560, restored
  size/position via autosave; user can still enlarge. Fixed narrow sidebar label
  overflow. Widget test480x820,360x560,1100x820;1 passed.
- Locke: recommendations.dart/tests: excludedArtists optional argument and
  canonical artistKey; bans apply roots/local/discovery/known contributors.
  Banned seed still anchors related lookup. exploration rotates bounded3-artist
  windows among10 related results.33 targeted tests, no unverified pagination.
- Gauss: wave_feedback.dart/tests: cumulative deliberate skips per author in
  current wave; fourth excludes once, bounded256 counters, immutable snapshots,
  resets on new wave.9 targeted tests passed.
- Plato read-only review: identified duplicate current-ID sentinel replay trap,
  same-song skip count tied to unchanged revision, system Stop retry restart,
  stale advance coalescing and async failure silence. Parent patched those;
  no agent code edits. Parent reruns/extra tests documented below.
- Parent: controller/Playback completion separation, continuous bounded refill,
  retry, replay guards and tests, MobilePlayer status text, version1.3.0+12.

Behavior:
- Manual UI Next/native skip increments once per playback occurrence; normal
  completion uses onCompleted and never records dislike. On fourth deliberate
  skip author is rejected for current wave, removed from pending queue and
  filtered in all next discovery/local recycling. New wave resets counters.
- Refill first excludes history, explores another related window when empty,
  then relaxes recent-track exclusions/recycles eligible known recordings.
  Artist bans persist during recycling. Tracks may repeat because catalogs are
  finite; no claim of infinitely many unique songs. Queue history compacted to
  prevent duplicate-ID playback cursor traps and unbounded growth.
- Single eligible recording explicitly replays without duplicate queue entry;
  each replay changes occurrence revision so four manual skips still reject it.
- If no eligible source/network available, keep wave active with status and
  retry5/10/20/40/60seconds. Stop/manual selection cancels retry and old intents.
  User Stop callback now informs controller; playback errors advance without
  marking manual skip, repeat-one does not replay known failed source.

Parent evidence:
  flutter test test/continuous_wave_test.dart test/wave_controller_test.dart test/discovery_queue_test.dart
  14 passed including4skip replacement/pending removal, natural completions,
  eight repeated queue advances, single-track replay4skips, background refill
  no duplicate sentinel, rejected-only waiting, finite ordinary queues.
  flutter test --reporter expanded
  354 passed, /tmp/oleniy-continuous-all-tests.log.
  flutter analyze --no-fatal-infos
  no errors/warnings; Material deprecations + one unnecessary test import removed.
  git diff --check and format pass.

Native:
  flutter test integration_test -d macos
  4 passed, /tmp/oleniy-continuous-native-macos.log. Shared player/queue fixture
  now executes on macOS too; natural complete doesn't record skip, manual next
  does, native stop leaves wave inactive. Same actual media/crypto/file tests.
  flutter test integration_test/android_player_test.dart -d emulator-5554
  1 passed, /tmp/oleniy-continuous-native-android.log; API36.1 arm64 emulator.
  Credentials mocked to avoid unsigned Keychain prompts, audio/filesystem native.

Release builds:
  flutter build macos --release -> successful71.0MB,
    /tmp/oleniy-continuous-macos-release.log
  flutter build apk --release -> final output below,
    /tmp/oleniy-continuous-android-release.log
Final1.3 build validation: Android release82.0MB built, apksigner verify passed,
adb install -r returnedSuccess; macOS release71.0MB built. Both version1.3.0+12.
No iOS/Windows builds in this turn. Source format44 files0changes/diff checks pass.
Final verifier caught native-open failure being eligible for fallback replay;
parent marks failed attempt revision and added regression recovering an earlier
valid song instead of replaying unopened one. Full suite final355 tests passed;
releases rebuilt after one-line guard. Existing native4mac+1android checks remain
applicable, and focused source-failure regression independently verifies guard.


2026-12-04 · Go/PostgreSQL branch synchronized with origin/main (4f2a412).
- Resolved upstream Python edits by keeping the completed Go rewrite; removed
  backend/music and backend/tests rather than restoring unused Python modules.
- Preserved upstream Flutter offline-import fix/tests and the expanded platform
  workflows, including the legacy Android workflow and explicit SDK packages.
- Updated Go backend checkout to actions/checkout@v5 with GIT_DEFAULT_HASH=sha256,
  explicit github.ref and persist-credentials=false, matching the remote branch.
- Ported upstream concurrent queue coverage to Go/PostgreSQL: 20 tracks and
  20 imports, 8 concurrent claimers each; every ID claimed once, attempts=1.
- Validation: go test -race -v ./... on isolated PostgreSQL 17 plus the legacy
  MySQL transfer fixture passed; go vet and both Go command builds passed.
  actionlint 1.7.7 passed for all three workflows; manifest/configure checks and
  git diff --check passed. Flutter is not installed locally; platform checks
  run in GitHub Actions after push.

2026-12-04 · Codex · local verification/APK of rewrite/go-backend (c4e3411).
- Created verify/go-backend-apk from the remote Go/PostgreSQL branch, without
  merging into penis or pushing. Existing databases, media, .env and APKs kept.
- The branch client was 1.3.0+12. Set 1.3.7+19 and the settings version label,
  preserving dev.oleniy.music and the existing local Android signing key.
  This is the rewrite branch's Flutter client, not a merge of the later penis UI:
  home-screen widgets, P2P sharing and other penis-only changes remain absent.
- Restored a monochrome notification icon and resource-shrinker keep rules for
  dynamically resolved audio_service icons. Added scripts/verify-media-apk.py;
  the final release retains all 8 checked drawable resources.
- Added opt-in flutter/test/api_backend_live_test.dart and documented its use.
  It uses the real Flutter ApiClient against running Go all/worker processes:
  register, login, me, upload WAV, worker Opus encoding, catalog, favorites,
  playlists, authenticated stream/Range, account isolation and revoked sessions.
- Built a separate local PostgreSQL 17.7 toolchain (source SHA-256 checked).
  Used only fresh temporary music_test/music_http databases and media under
  /tmp/oleniy-go-verify-5jl0f4db. All test Go/PG processes stopped afterwards.
- PASS: go test ./... -count=1, go vet ./..., gofmt check and both Go commands
  built. TEST_DATABASE_URL go test -race ./... -count=1 -v ran the actual
  PostgreSQL integration suite, including 601-track pagination, ownership,
  ranges/HEAD/If-Range, real FFmpeg conversion, concurrent queue claims,
  ZIP/playlists/cancellation and fake-provider Yandex flows.
  Evidence: /tmp/oleniy-go-{unit,vet,race,build,transfer-build}.log.
  Optional legacy MySQL transfer test SKIPPED (no isolated MySQL source);
  live Yandex OAuth and live external music providers were not tested.
- PASS: scripts/tests/test_manifests.py (5 checks), test_configure.py,
  Dart format (46 files/0 changes), git diff --check, Flutter analyze
  (0 errors/warnings; 16 existing Material deprecation infos), Flutter test
  with OLENIY_TEST_SERVER (359 passed, including the real-backend smoke test).
  Evidence: /tmp/oleniy-go-flutter-{final-analyze,live-full}.log.
- PASS: flutter build apk --release, final APK ZIP integrity, 8-icon audit,
  apksigner v2 verification, application ID/version/minSdk/targetSdk audit.
  Release APK: /home/Miruale/Downloads/Oleniy-Music-1.3.7-Go.apk
  (82,071,791 bytes), with adjacent .apk.sha256 file.
  SHA-256: a5d3092d3ca71d0df0829c3b7a680efbde3b31a5e94257b8c59aa71fe91ad62c
  Signing certificate SHA-256:
  64e6dd07529381caa08d5ac29034a012f635a1e52b0287964bd064c828fdda33.
  Same certificate as the previous local APK; versionCode=19, minSdk=26,
  targetSdk=36. Evidence: /tmp/oleniy-go-apk-{build,media-audit,signature,badging}.log.
  No Android device/emulator was attached; native playback, installation and
  Samsung lock-screen behavior were NOT verified on hardware. No release/push.

2026-12-04 · Codex · accounts, hybrid wave and isolated VPS deployment.
- Work is on rewrite/go-backend, based on c4e3411. Prior APK verification
  changes retained. User authorized a separate Oleniy stack; bot changes remain
  forbidden. Domain/DNS was explicitly deferred. No git push or GitHub release.
- Migration 002 adds user/junior_admin/admin, disabled accounts, JSON settings,
  reports, admin audit and consented recommendation events. Admin mutations
  recheck current roles under transactions/locks; other admins and destructive
  self-removal/demotion are protected. Password reset revokes sessions. Account
  deletion cascades data and removes media. In-flight transcoding cannot restore
  deleted track files. Auth/media volume wiring updated in Compose and k8s.
- Added web admin UI (roles, profile/settings, block, password reset, deletion,
  track metadata/delete, reports/resolution, audit), one-time bootstrap-admin,
  per-IP auth limiting and bounded scrypt concurrency. Plaintext passwords and
  tokens are not audited/logged. Admin cannot grant another user's consent.
- Wave integration reranks only validated Flutter candidates using the exported
  neural artist tower/MLP in Go, with local fallback on timeout/offline/old API.
  Explicit in-app consent; events listen>=30s, skip, like/unlike. Revocation
  erases events; 90-day/10000 event limits, per-account profile, idempotent IDs.
- Trained locally, NOT in Colab: v2 uses 143233 unique play/tag user-artist pairs,
  train=106965, users=1516, artists=10000, 194400 parameters, best epoch=30/40.
  Offline sampled NDCG@10 neural .568679 vs popularity .431726; HR .776385.
  Go export SHA-256 002b62476c1731fe6b2ed86d35eb6e0a93a78633fbbbd6da39e887a63acfc681.
  Four real NumPy golden scores pass Go with tolerance1e-5. New-user profile
  adapter is NOT evaluated by these offline metrics. Research/noncommercial
  license is explicit; weights absent from APK/git. Updated Colab generator.
- PASS: Go vet/gofmt, isolated PostgreSQL go test -race ./... including role
  escalation/demotion protection, disabled sessions, audit, account/media delete,
  consent/idempotency/erasure, bootstrap first-only and NumPy golden checks.
  Existing real FFmpeg, ZIP and compatibility suites pass. Optional MySQL
  transfer skipped (no source MySQL); live Yandex OAuth not exercised.
  Logs: /tmp/oleniy-accounts-{race,final-vet,bootstrap,bootstrap-repeat}.log.
- PASS: full Flutter live suite367 tests; analyze0errors/warnings (16 existing
  Material deprecation infos); Dart format47files/0changes; 8 NumPy tests;
  manifest6checks, configure checks, JS syntax and git diff --check.
  /tmp/oleniy-accounts-flutter-live.log, /tmp/oleniy-wave-analyze.log.
- Deployed ONLY under /home/ctf/oleniy on supplied VPS, Compose project oleniy,
  own networks/volumes. Go binaries built locally; runtime image built remotely
  in a capped container256MiB/.35CPU. Fixed mkdir -p and copied executable modes
  discovered during container verification. No host package install, Docker
  restart, firewall modification, bot files/env/networks/volumes or host DB edits.
  Existing postgres image referenced by immutable ID without changing bot tag.
  Versioned runtime image oleniy-server:20261204-accounts-138 (73abf7804756).
  Database/API/worker/importer/Caddy running, limits640MiB total/.8CPU;
  all Oleniy restarts0, OOMfalse. Snapshot usage~149MiB, host available~1013MiB.
- Only listener127.0.0.1:18080; access over SSH tunnel, no public HTTP/passwords,
  no DNS/80/443 changes. Research model explicitly enabled for closed testing.
  First admin created; private app credentials in Downloads/Oleniy-Server-Admin.txt
  (0600). SSH/sudo/root secrets never added to git or application configuration.
  Remote bootstrap.env/archive removed after use. Initial Oleniy pg_dump saved
  /home/ctf/oleniy/backups/initial-verified.dump (0600,27KiB).
- PASS on VPS over tunnel: roles/reports, consent, neural-hybrid ranking using
  actual model, WAV upload->Opus worker, Range, ownership and ZIP-MP3 importer.
  Test accounts/media removed via Oleniy API. Real Chromium verified admin login,
  users, audit and logout. /tmp/oleniy-remote-smoke.log,
  /tmp/oleniy-admin-browser-test.log, /tmp/oleniy-remote-final-audit.log.
- Bot checkpoint unchanged: ctf_bot-bot-1 running, StartedAt
  2026-11-19T17:31:06.319535275Z, restarts0; ctf_bot-db-1 running/healthy,
  StartedAt2026-11-19T17:30:59.845855727Z, restarts0. No bot content/actions used.
- Android1.3.8+20 release delivered Downloads/Oleniy-Music-1.3.8-Go.apk,
  82317783bytes, SHA25605878e42cfef4f2899acf1d67d89e3a92db8344259552a6b8b1d48a688141a82.
  apksigner verification passes, same previous signing certificate,8media icons
  retained, ZIP integrity passes. No connected Android device: installation,
  native playback/Samsung and phone-to-server tunnel untested on hardware.
  Domain/public HTTPS remains deferred per user. APK does not magically expose
  the private server; users need a secure tunnel until HTTPS/domain is ready.

2026-12-05 · Codex · corrected public hostname to music.oleny.fun.
- User clarified the registered domain is oleny.fun. Updated the pending public
  Compose override and Flutter default server URL; existing APK1.3.8 is unchanged.
- Google/Cloudflare DNS and both hosting.reg.ru resolvers report NXDOMAIN for
  music.oleny.fun A/AAAA; apex oleny.fun still points at the registrar hosting.
  HTTPS/public ports were NOT enabled while the hostname is missing.
- Read-only VPS checkpoint: Oleniy API/database healthy, bot StartedAt unchanged,
  bot/container DB restarts0, bot DB healthy. No bot/system-service changes.

2026-12-05 · Codex · prepare requested feature branch publication.
- Created feat/server-roles-recommendations from rewrite/go-backend with all
  verified server/admin/model/Flutter work above, preserving the Go rewrite base.
- Pre-commit scan of57changed/new source files found no deployment secret values,
  private keys, GitHub credentials, weights, datasets, database dumps or APKs.
  Runtime secrets/binaries/model artifacts remain ignored outside the commit.
- Rechecked go vet, go test ./... (DB tests skip without TEST_DATABASE_URL;
  actual race/integration/live results recorded above), gofmt,6manifest checks,
  configure checks,8NumPy tests,JS syntax,Dart format47files/0changes and Flutter
  analyze0errors/warnings (16existing Material deprecation infos).
- Publication changes only GitHub/git state; no VPS/bot actions in this task.

2026-12-05 · Codex · music.oleny.fun HTTPS enabled and verified.
- DNS now resolves A46.17.100.21 on Cloudflare and ns1.reg.ru; NSns1/ns2.reg.ru,
  no AAAA or subdomain CAA. VPN blocked SSH; used a per-connection Wi-Fi socket
  binding via a temporary local ProxyCommand, without changing system/VPN routes.
- Saved only Oleniy DB/config backups as /home/ctf/oleniy/backups/20261205-https*.
  Validated Compose base+public override and recreated ONLY oleniy-edge-1 with
  --no-deps --no-build. No daemon, firewall, API/DB/worker/importer or bot changes.
- Let's Encrypt certificate for music.oleny.fun obtained automatically.
  Strict external TLS validation passes (no -k), TLS1.3, expires2027-03-05;
  HTTP308 -> HTTPS, HTTPS /health/ready200. Cert fingerprint
  82ca5e89607df250203cb799713c043218cf1f9631b874e04dc352772622991f.
  Edge ports80/443 only; application/DB remain private, original resource limits.
- Full smoke over public HTTPS PASS: register/admin roles/reports, consent,
  actual neural-hybrid rank, WAV upload->Opus worker, Range, ownership isolation,
  ZIP-MP3 importer. Synthetic accounts/media erased afterwards: one real admin,
  tracks0/events0. Real Chromium HTTPS login, users, audit and logout PASS.
  /tmp/oleniy-public-{smoke,browser,certificate,final-audit}.log/json evidence.
- Final bot checkpoint exactly matches pre-change file (cmp): both running,
  original2026-11-19 StartedAt, restarts0, bot database healthy. Oleniy API/DB/
  workers StartedAt unchanged, all restarts0/OOMfalse. Host MemAvailable~1011MiB.
- Updated public runbook,7manifest regression checks and research model docs.
  Noncommercial experiment remains explicit; no APK weights or commercial claim.
  Existing1.3.8APK can connect by manually entering https://music.oleny.fun;
  account emails/passwords unchanged. No physical-phone test or new APK claimed.

2026-12-05 · Codex · Android1.3.9+21 with configured public HTTPS service.
- Added validated AccountDialog with default ApiClient.defaultBase=
  https://music.oleny.fun, ordinary email/password login/registration, autofill
  and optional self-hosted server field. Removed mandatory URL prompt and the
  old delayed controller disposal. Settings now present an account, not a server.
- Sync refreshes /api/auth/me and persists current email/role/consent instead
  of keeping stale UI permissions after a server-side promotion or change.
- Added5account-dialog UI cases (default/registration/errors/custom URL/cancel/
  320px+1.5textscale),3session-refresh cases and opt-in public deployment smoke.
  Final Flutter suite374passed/2explicit skips, analyze0errors/warnings with
  18Material deprecation infos, Dart format and diff checks pass.
  /tmp/oleniy-139-{tests-final,dialog-final,analyze-final}.log.
- Actual Flutter ApiClient over strict HTTPS passed public smoke: administrator
  login, disposable registration, promotion and refresh, consent, neural rank,
  WAV upload->worker Opus, catalog/favorites and stream bytes0-63. Changed only
  fixture email/password, verified old session revocation/new login, then erased
  the fixture and its media. Real administrator credentials NEVER changed.
  Used a temporary per-connection TCP-forward to bypass workstation VPN;
  SecureSocket validates the original hostname/default CAs, no TLS bypass.
  Initial test-only proxy attempts failed; final /tmp/oleniy-139-public-client.log
  passes all checks. No runtime app proxy or VPN routing changes were introduced.
- Built releaseAPK82,350,551bytes, dev.oleniy.music1.3.9/code21, min26/target36,
  same signing certificate64e6dd07529381caa08d5ac29034a012f635a1e52b0287964bd064c828fdda33.
  apksigner, ZIP integrity,8media icon resources pass. All3ABI libapp.so contain
  music.oleny.fun; no private administrator password is embedded.
  Deliverable: /home/Miruale/Downloads/Oleniy-Music-1.3.9.apk + .apk.sha256.
  SHA2568a54492da17552ab87bf6eee8ae035b7222f84752dd8eb21ce476f5fe9810107.
  /tmp/oleniy-139-{apk-build,media-audit,signature,badging}.log.
- Updated instructions: private admin text file is a note only; edit the account
  through web admin then manually update the note. No file-based account syncing.
- Final read-only VPS check: API healthy/restarts0, original bot containers
  running/StartedAt unchanged/restarts0, bot DBhealthy. /tmp/oleniy-139-server-final.log.
  No backend/daemon/container config changes, no real user data edits. APK/native
  installation and Samsung playback not hardware-tested in this turn.

2026-12-05 · Codex · retire bootstrap administrator and clarify account controls.
- Owner explicitly requested removing the old "Администратор" account after
  promoting the personal Miruale account. Read-only preflight verified both
  active admins and zero bootstrap-owned tracks; preserved personal account.
- Existing API already supported deleting non-admin accounts and demoting a
  junior admin to user. Updated web UI labels to explicit Russian actions in
  user list/detail, with confirmation; admins have no delete/demotion buttons.
  Generic backend admin protections remain unchanged.
- Added integration assertions for immediate demotion of an existing session,
  revoked moderator privileges and deletion of a junior account/session.
  Actual isolated PostgreSQL race suite passed, plus live Flutter suite375pass/
  1skip. /tmp/oleniy-account-controls-local.log, /tmp/oleniy-accounts-race.log.
- Backed up ONLY Oleniy DB and prior admin JS, then updated bind-mounted static
  JS without restarting any container. Chromium verified demote/delete buttons
  on disposable accounts and absence of admin delete/demotion controls.
  /tmp/oleniy-admin-controls-browser.log. The saved bootstrap password was no
  longer valid; no password was reset or read. Used a short-lived10-minute
  operator session for the retiring account, then logged it out.
- Retired EXACT bootstrap ID/email/name in a guarded DB transaction under the
  moderation advisory lock, after checking the preserved Miruale admin and
  absence of bootstrap tracks/import jobs. This is an explicit one-time operator
  action requested by owner, NOT a new admin API privilege. Recorded
  user.bootstrap_retired_by_operator audit action. Sessions cascade deleted.
  Final DB: only Miruale remains, roleadmin/enabled; bootstrap absent/sessions0.
  Personal password and sessions never changed. Backups retained mode0600.
- Read-only final server/bot evidence: /tmp/oleniy-account-removal-final.log.
  Original bot StartedAt/restarts unchanged, bot DB healthy, Oleniy APIhealthy.
  No daemon/firewall/bot edits, no APK rebuild needed for static web controls.
  Prior uncommitted1.3.9Flutter work preserved; no push performed in this task.

2026-12-05 · Codex · mandatory persistent account, offline boundary and security review.
- Continued on feat/server-roles-recommendations without resetting prior work.
  Added root AccountBoundary: signed-out registration/login required; remembered
  session remains during network verification/errors and exposes only current
  account's existing local files offline. Online search/wave/download/remote
  queues and new artwork requests are unavailable offline. Legacy device-local
  imports/playlists are claimed once by the first signed-in account. Added
  foreground-only connection checks and stale route dismissal on logout/offline.
- SessionVault serializes secure-storage writes, avoids redundant writes, and
  separates deferred offline revocations from the current login. ApiClient uses
  persistent login, bounded JSON/deadlines, single-flight refresh and race-safe
  persistence. Passwords never enter library JSON. Explicit logout clears local
  identity immediately, even when busy; network errors do not erase identity.
- Added additive migration003 (refresh hash/index and event retention index).
  Access24h, independent random256-bit stable refresh until security revoke or
  account/session deletion; max32sessions. Legacy clients keep7day nonpersistent
  sessions. refresh/revoke/logout, password reset/block/delete were exercised.
  New passwords use Argon2id19MiB/t2/p1; legacy scrypt upgrades on valid login.
  Stable refresh is a long-lived secret, not rotating-token replay detection.
- Hardened login against password/email/block changes during KDF by locking and
  rereading the account. Deterministic regression tests wait for PostgreSQL's
  actual blocking PID then commit the concurrent mutation; all3cases reject
  stale credentials without creating a session. Admin mutations recheck active
  session/role transactionally; junior list hides admin accounts/email/settings.
  Tested register/settings mass assignment, IDOR, role downgrade and revocation.
- Replaced ParseMultipartForm with streaming to media volume, one upload slot,
  bounded fields/parts/deadlines/cleanup,512MiB audio/8GiB archive protective
  limits,2GiB disk reserve and admission checks for20GiB track sizes/2imports.
  These checks are NOT a hard filesystem quota or distributed rate limiter.
  ZIP directory is bounded before archive/zip allocation (4MiB/50000entries,
  including ZIP64); tested20MiB multipart without filling tmpfs and malformed/
  flooded inputs.5GiB real ZIP was not exercised. HTTP12/stream8 and password
  KDF1 concurrency limits fail fast rather than queue without bound.
- Hardened Yandex HTTP against private/link-local/metadata/DNS-rebinding SSRF
  and authenticated cross-host redirects; bounded MP3 download/space. FFmpeg
  thread count1. JSON/header/idle/upload deadlines and no-store/nosniff set.
  Updated x/crypto0.60.0 and indirect sys/text/sync.
- Final persistent verification evidence: .tools/security-audit/final/ (ignored,
  no production credentials). verify-final.py creates isolated PostgreSQL17,
  runs go vet and go test -race ./... with integration DB, builds3commands,
  applies migration003, bootstraps first admin and rejects repeated bootstrap,
  then starts local Go API/worker/importer and actual model for Flutter tests.
  Final run PASSED; all its local processes stopped. Optional MySQL source test
  skipped, no live Yandex OAuth flow. No production mutation or load testing.
- Flutter392tests passed/1explicit production-smoke skip; analyze0errors/
  warnings with20existing Material deprecation infos; dart format54files0changes.
  Offline1000row host-widget test rendered8visible rows and20scroll gestures
  without exceptions (~1513ms host test, NOT Samsung/native FPS). Native app
  integration expectation now covers mandatory gate; no real phone attached.
- FuzzByteRange132198executions/10seconds, no crash.7manifest/client checks,
  configure checks, real Caddy validation and8NumPy tests passed.16independent
  source-NPZ predictions matched Go JSON-model inference within1e-5 (race mode).
  govulncheck: no known vulnerabilities. OSV checked111hosted Pub lockfile
  versions:0findings. This does not scan every native FFmpeg/libmpv/container
  package and is NOT an independent pentest or guarantee of no vulnerabilities.
- Local p95 handler+SQL,8clients,GOMAXPROCS1/GOMEMLIMIT64MiB: auth1.282ms,
  catalog200/600tracks59.742ms, neural rank100candidates14.166ms. These latest
  benchmarks ran alongside local APK compilation; not WAN/TLS/VPS guarantees.
  Password verification48.9ms/19MiB allocations. Local post-test RSS API77544KiB,
  worker18052KiB,importer15604KiB; memory soft-limit is not an RSS/cgroup cap.
- Read-only VPS snapshot: existing Oleniy containers ~124MiB total,0–0.44%CPU
  each idle, host MemAvailable1053920KiB. This is OLD deployed backend, not this
  candidate. Bot StartedAt2026-11-19T17:31:06.319535275Z/restarts0; bot DB
  StartedAt2026-11-19T17:30:59.845855727Z/restarts0/healthy. Only status/counters
  inspected; no bot data/config/services, Docker daemon or firewall changed.
- Built/audited signed release1.4.0+22, dev.oleniy.music,min26/target36,
  82498011bytes, same certificateSHA256
  64e6dd07529381caa08d5ac29034a012f635a1e52b0287964bd064c828fdda33.
  APK signature/ZIP integrity/8media icons/all3ABI hostname checks passed.
  /home/Miruale/Downloads/Oleniy-Music-1.4.0-candidate.apk + .apk.sha256;
  SHA256f9e54c49d03b932450780dfee53bd030aea5d44bf801fcacc6ecc318a234ca8f.
  NOT physically installed/tested on Samsung.
- Added SECURITY_REVIEW.md and backend/Flutter/deployment documentation.
  Outstanding: no MFA/email verification, server data/backups not application-
  encrypted/E2EE, off-host restore untested, native CVE scan not comprehensive,
  research model noncommercial license, no measured online recommendation lift.
  Previously shared system secrets should be rotated separately, not silently.
- IMPORTANT: new backend/migration003 NOT deployed. Current public VPS remains
  prior version; APK alone cannot enable persistent refresh. Rollout needs only
  Oleniy backup/versioned image/migration/checks and separate approval. Argon2id
  upgrades mean a scrypt-only old image is NOT a complete password-compatible
  rollback; prefer a compatible rollback build, not an unscheduled DB restore.
  No commit/push/release/deploy performed; owner requested report before push.

2026-12-05 · Codex · authorized Oleniy-only rollout and cross-platform release preparation.
- Owner explicitly authorized backend/migration deployment, reuse/rebuild APK,
  push and releases for all platforms; bot restriction remains absolute.
  Read-only preflight found only the personal admin, schema1/2 and no active
  imports/tracks. Original bot/database StartedAt and restart counters recorded.
- Built static trimmed linux/amd64 binaries LOCALLY, not on shared VPS:
  oleniy SHA2562f22a6bfacfa8ef60c7e55a6b50f70e7c7aa35d8da0797b7e553b7399dd13b11;
  bootstrap-admin24d9a93bd5a099876aa9f85166f059600ddd138306336e4a395e04e6194a0487.
  Also built emergency compatibility fallback from previous HEAD backend plus
  current Argon2/legacy password module/deps; its security unit tests passed.
  The fallback reverts some hardening and is NOT the preferred permanent image.
- Private /home/ctf/oleniy/backups/20261205-session-140 holds custom DBdump28KiB,
  media archive10KiB and config archive30KiB, mode0600 under0700, plus SHA256s
  and state checkpoints. pg_restore --list reads the dump; full restore not run.
  Initial dump-list invocation lacked docker exec -i, read no input and stopped
  before touching services; corrected and repeated backup preparation.
- New images use ONLY existing Oleniy runtime layers plus binary COPY, no apt,
  Go compilation, host updates or model training. Prepared
  oleniy-server:20261205-sessions-140 and
  oleniy-server:20261205-rollback-argon, verified binary hashes inside image.
- Stopped/recreated ONLY Oleniy API/worker/importer and ran additive003 through
  resource-limited init. First compose-run invocation consumed SSH script stdin;
  detected that Oleniy remained stopped, immediately reran with -T </dev/null.
  Migration was safely idempotent, and services resumed on the new version.
  Migration schema1/2/3 and refresh_digest column checked. Database not restarted.
  Caddy config validated; restarted ONLY Oleniy edge because its admin API is
  deliberately disabled. No automatic DB restore/deletion, no volume removal.
- Verified real HTTPS CA/hostname and ready, persistent registration, Argon2 and
  token digests, role injection/admin denial, genuinely expired access refresh,
  access rotation, logout/revoke/idempotence and old7-day login compatibility.
  Only randomized disposable fixture changed, then deleted with all sessions.
  Real administrator password/role/sessions/data never changed. External strict
  HTTPS /health/ready also200; no TLS bypass. This was a smoke test, not load.
- Final VPS snapshot: API21.7MiB,worker6.922MiB,importer8.934MiB,Caddy13.65MiB,
  PostgreSQL40.45MiB (~92MiB total);0–0.43%CPU per Oleniy container at snapshot,
  MemAvailable1056268KiB, no Oleniy OOM/restarts. Only original admin remains.
  Bot19Nov17:31:06.319535275Z and DB19Nov17:30:59.845855727Z StartedAt identical
  to preflight, restarts0, DBhealthy. No bot content/config/processes, Docker
  daemon, firewall/system services or other projects touched.
- Existing signed1.4.0+22 APK matches the deployed API and needs no server-driven
  rebuild. Retained candidate, copied verified bytes to
  /home/Miruale/Downloads/Oleniy-Music-1.4.0.apk + .apk.sha256, same signing key/
  version/82498011bytes/SHA256f9e54c49d03b932450780dfee53bd030aea5d44bf801fcacc6ecc318a234ca8f.
  No physical-phone install or native Samsung FPS test claimed.
- Recovered proven release helpers/workflows and Linux runner from origin/penis
  WITHOUT merging that old client branch or replacing current app sources.
  Triggers now target feat/server-roles-recommendations/android-v*; Android,
  macOS ZIP/DMG, unsigned device iOS IPA, Windows ZIP/Setup.exe and Linux x64
  archive. Android requires the existing signing secrets/cert; no new CI debug
  signer. Version metadata supports absence of old AppUpdates service on Go
  branch; if present, its duplicate version must still match pubspec.
- Added exact-source Android-manifest wait before Apple/Desktop publication to
  avoid independent workflows racing to publish a partial release. Added tests
  for version/build/tag/package/source mismatch. Linux enabled in wrapper and
  regenerated plugin registration with Flutter pub get --offline.
  Apple .p12/mobileprovision now ignored. Keys/tokens never added to source.
- Validation:35release/helper tests pass; actionlint all workflows0findings;
 7manifest/client checks/configure tests/bash -n pass; final Flutter391passed/
  2explicit environment-dependent skips, analyze0errors/warnings with20existing
  Material deprecation infos, Dart format54files0changes. Earlier local live Go
  suite392pass/1skip remains valid. New platform builds have NOT run on CI yet.
- GitHub blocker confirmed, not inferred from networking: anonymous API and
  fetch via strict TLS work, but org.freedesktop.Secret.Collection Locked=true
  for login keyring; bounded gh auth status times out, SSH GitHub rejects the
  available local key(publickey). Requested owner unlock/re-auth, did not guess
  passwords, reset keyring, extract unrelated secrets or weaken TLS/storage.
  Public fetch confirms feature upstream still20e6551; remote not overwritten.
  Push/new Actions runs/new GitHub release assets remain UNCONFIRMED/BLOCKED.
- Logs/scripts: .tools/security-audit/rollout-140/ (private/ignored). Updated
  SECURITY_REVIEW.md, backend/Flutter/deployment/RELEASING documentation.

2026-12-05 · Codex · repair non-Android1.4.0 release validation.
- Read actual four failed Apple/Desktop job logs: all stopped before Flutter
  build with ModuleNotFoundError: yaml while unittest discovery imported
  test_manifests.py. Ordinary Flutter CI and Go/Android release CI succeeded.
  Android1.4.0 is already public with3assets; non-Android assets were absent.
- Explicitly install pinned PyYAML6.0.4 before release tests on every runner;
  Apple/Desktop use Python3.12. Added workflow regression tests;37helper tests
  and actionlint pass. No change to app version, Android artifact or release tag.
- Apple/Desktop workflow_dispatch accepts application source_ref/source_sha,
  checked in BOTH build/publish. Repairs build app commit93919fa from the
  immutable Android tag, while using corrected CI workflow from the new branch.
  Workflow-only edits no longer auto-build a different-source existing version.
  This preserves the exact-source manifest guard instead of weakening it.
- Next: dispatch both fixed workflows against android-v1.4.0 and inspect actual
  uploaded assets. Logs: .tools/security-audit/release-followup/ (ignored).
  Monitoring is a separate authorized change, not installed by this commit.

2026-12-06 · Codex · completed1.4.0 platform repair and isolated monitoring rollout.
- Apple repair47560542614 and Desktop repair47560544955 completed SUCCESS.
  Public android-v1.4.0 now23assets: real Windows ZIP/Setup, Linux archive,
  macOS ZIP/DMG, unsigned device iOSIPA plus manifests/checksums. Compared every
  platform manifest source93919fa and asset digest; original3Android asset
  IDs/sizes/digests unchanged. No invented binaries or moved release tags.
- Added opt-in private Prometheus listener to Go API/worker/importer, random
  bearer file, independent registry/process/Go metrics, bounded route/method/
  status labels, queue aggregates sampled30s/1secondtimeout, SQLpool and worker
  execution counters. Never IDs/emails/query strings/passwords/track titles.
  httpsnoop preserves Range/Flusher/ResponseController read deadlines.
- Local Go vet/race with isolatedPostgres passed, including telemetry auth/
  privacy/stream/deadline/SQL regressions;392Flutterpass/1publicskip;43Python
  profile/helper tests/actionlint/promtool config+rules tests passed. govulncheck
  no known findings. Middleware microbench +~.8microseconds (not WAN promise).
  Disabled metrics preserve prior behavior. New app schema migration not needed.
- Shared VPS preflight~1011MiBMemAvailable/49Gidisk, no active imports. Backed up
  only Oleniy DB/config under backups/20261205-monitoring-140. Built static Go
  locally, imageCOPY only onVPS. Pinned Prometheus3.16/Grafana13.3.2 image digests.
  Private internal monitoring network, no host ports/docker socket/host mounts.
  Prom≤128MiB/.05CPU, Grafana≤256MiB/.1CPU, swapoff/lowshares/OOMpriority500,
  readonly root/capdrop/PID/loglimits;24h/256MBTSDB retention plus head/WAL.
- Initial private-umask config permissions blocked unprivileged Prometheus;
  corrected only nonsecret config dirs/files755/644 and added prepare-files.py
  regression test. Secret parent0700/leaf0444 to support multiple containerUIDs.
  Random Grafana encryption key persisted separately from bootstrap password.
  No secrets or resolved Compose config committed/printed. Existing secret bytes
  preserved across copy-retry; no real user password changes.
- Grafana full-default startup hit exit137/restart; automatic guard stopped ONLY
  new monitoring, app remained old and healthy. Restricted unused backendplugins,
  duplicate Grafana alert engine/expressions, kept Prometheus datasource/panels.
  Warm startup passed unchanged memory/CPU caps; then rolled only Oleniy app
  processes to monitoring image and edge to opt-inCaddyfile. No bot/database/
  daemon/firewall changes, no host service installs or training/load tests.
- Final live HTTPS verified appready/auth unchanged, public metrics inaccessible,
  Grafana login/admin and14panel dashboard,3app targets/query through datasource,
  org-home preference, strict app/admin CSP and separate Grafana nonceCSP.
  RealChromium sign-in/dashboard rendered without runtimeexceptions; privatePNG.
  Initial browser selector escaping error fixed only in ignored verification;
  final browser-check PASS. Caddy restart initialTLS race retried successfully.
- Final snapshot API17MiB,workers~10/21MiB,Caddy17MiB,DB27MiB,
  Grafana235MiB,Prom44MiB; hostMemAvailable882440KiB, allhealthy/restarts0/OOMfalse.
  Bot/database19NovStartedAt/restart0/healthy same. Grafana remains near256MiB;
  observe rather than silently raising budgets. Alerts evaluated/displayed, NO
  external notification receiver, no reuse of existing bot. Logs ignored under
  .tools/security-audit/monitoring/. Credentials owner-note only0600:
  Downloads/Oleniy-Monitoring-Admin.txt, URLhttps://music.oleny.fun/monitoring/.
- Monitoring stage finished before updater/playback work per owner's ordering.

2026-12-06 · Codex ·1.4.1 updater and bounded native next-track preparation.
- Followed owner sequence: monitoring complete/browser verified, then updater,
  then playback. Version1.4.1+23, same dev.oleniy.music/signer. No1.4.0asset edits.
- New AppUpdates automatically checks stable latest on foreground/online,6h
  throttle and manual settings button. No account credentials sent to GitHub.
  Exact repository URLs/platform manifest/version+build/source/digest/size checks,
  stream≤512MiB/idle20s/overall15min/SHA256 then atomic rename; corrupt/cancelled
  partial cleaned, valid package reused. Android unmetered autotransfer only;
  user confirmation always required. Native canonical private path/package/
  increasing version/certificate checks, Android26+compatible signatures and
  nonexported FileProvider. Windows interactive Setup, macOS DMG, Linux archive,
  iOS release/signing notice. Not silent updates/AppStore/TestFlight integration.
  Existing1.4.0needs one manual install. Security limits documented UPDATES.md.
- Fixed duplicate next resolver race: advance revision recorded AFTER _advance
  starts its synchronous play revision. UI selection now immediate, ownership
  checked before exposure; library JSON save no longer awaited by audio controls.
- Background lookahead resolves only one next source; native playing+next list
  uses mpv gapless/prefetch with~10s/4MiB demux limit and diskcacheoff. Manual next
  jumps prepared item without newdecoderopen; natural transition adopts metadata
  once. EncryptedAudio authenticates/warms≤1MiB first blockRAM, EOF/header still
  checked, clear/replace/close erases warm buffer. Account/wave/play revisions
  prevent stale source reuse, shuffle/repeat-one clear preparation. Failures
  don't interrupt current track, background retry≤1/15s. No zero-gap guarantee
  on unavailable network/formats, no full plaintext library/disk copy/crossfade.
- Tests:403Flutterpass/2explicit environment skips; analyze0errors/warnings,
  48Material/style informational diagnostics; Dart format59files. New updater6,
  prepared nativeengine3, slowdisk/duplicate-resolver2 and encrypted warmcache/
  tamper regressions passed. Real encrypted two-tone native transition test
  added to existing macOS/Linux CI; no physical Samsung/iPhone attached locally.
- ReleaseAPK build succeeded, dev.oleniy.music1.4.1/code23/min26target36, same
  certificate64e6dd07529381caa08d5ac29034a012f635a1e52b0287964bd064c828fdda33.
  Signature/ZIP/8mediaicons passed. Downloads/Oleniy-Music-1.4.1.apk + checksum.
  First local parallel test/build attempt regenerated integration_test registrant
  during compile and failed; sequential tests then release build succeeded.
-43Pythonprofile/helper tests, actionlint, Go race/vet with isolatedDB, live392
  Flutter (before updater) and private3process metrics scrapes, promtool rules,
  govulncheck0findings recorded. Source changes prepared for authorized push and
 1.4.1releaseCI; publication/nativeCI results will be checked separately.
- Runtime Oleniy monitoring already deployed; app DB schema unchanged. Existing
  bot and DB untouched/StartedAt+restarts preserved. Private Grafana admin note
  remains outsideGit. All logs/artifacts under ignored .tools/security-audit/.

2026-12-06 · Codex ·1.4.1Windows CI portability repair.
- Linux release native encrypted two-tone prefetch/transition test PASSED in
  run47573791163; Go and ordinary verifyCI also passed. Windows release helper
  validation exposed CP1252 decoding of Russian dashboardJSON and meaningless
  POSIX644 assertions on Windows, before compiling app. No application failure.
- Marked VPS-permission regression POSIX-only, dashboard IO explicitlyUTF8.
  Desktop packaging workflow runs UTF8 release-focused tests; full VPS/profile
  tests remain backendLinuxCI. Workflow-only rebuild can still checkout exact
  application505560a from android-v1.4.1, preserving release source integrity.

- Follow-up actual Windows build/startup succeeded, package helper still read
  Cyrillic updater source with CP1252. PYTHONUTF8 is now job-wide (not only
  unittest invocation), and dispatch supports windows-only to leave already
  published Linux assets immutable. Rebuilt Linux archive nondeterminism was
  correctly rejected by digest guard; no overwrite occurred.

2026-12-06 · Codex ·1.4.1 publication completed and verified.
- Authorised server branch pushed: app/source505560a plus CI-only5ae70af/cd362c0.
  Tagandroid-v1.4.1 pins505560a, not moved. BackendCI47573791125 success,
 403Fluttertests+2environment skips onmacOS; native macOS5tests and Linux2tests
  PASSED, including real encrypted two-tone playlist automatic next adoption
  without decoder reopen. Windows compiler+startup smoke and final packaging
 47576366311 succeeded with UTF8/windows-only dispatch from fixedworkflow and
  exact source/tag505560a, no source-identity guard weakened.
- Androidrelease47573791081 compiled/signed/audited/uploaded artifactsuccess;
  automatic publish got GitHubintegration403. Retrieved ORIGINALCIartifact,
  reverified APKsignature/icons/ZIP/version23+signer+manifestSHA/source, created
  draft/uploaded with authenticated owner CLI, checked remoteassetdigests then
  published. No signing key changes/locally fabricated CIclaims. Public APK
 82720414bytes/SHA256495a440e5d9d707986e3067218c878e71d5421cf3a85c392a3200109545e827f,
  copied to Downloads/Oleniy-Music-1.4.1-release.apk+checksum. Earlier local
 82711779byte build preserved separately. Existing1.4.0assets untouched.
- Apple build artifacts succeeded but delayed publishcheckout detected branch
  advancing to CI-onlyfix, correctly refused revision mismatch. Retrieved both
  original successful macOS/iosCI artifacts47573791157, checked source/digests,
  appended immutably with owner CLI. Linux initially published from first run;
  repeat differing archive correctly refused overwrite. Rebuilt only missing
  Windows using correctedworkflow, then published without replacing Linux.
- FINAL verified public release470697080/android-v1.4.1, lateststable1.4.1,
 23assets (Android,WindowsSetup/ZIP,Linux,macOSDMG/ZIP,unsigneddeviceiOSIPA and
  checksums/manifests/README). Fetched all5remoteJSONmanifests, all source505560a,
  every artifactdigest/size matches. Evidence release141-complete.json and
  platformJSON under ignored .tools/security-audit/monitoring/.
- Android emulator integration failed BEFORE tests: initial DDS startupfailure,
  retry getVersion112service disappeared;0tests executed. APK/Android compilation
  passed, but native Androidruntime/updateinstallation/Samsung NOT verified.
  No repeated blind reruns or misleading all-greenclaim. Documented limitation.
- Final read-only servercheck: API/Grafana/Promhealthy/restart0/OOMfalse,
  MemAvailable879968KiB; bot and DB originalStartedAt/restart0/DBhealthy match
  pre-monitoringcheckpoint. Monitoring credentials remain owner0600noteonly.
  No auto-update installation forced; existing1.4.0requires1manualinstall.

2026-12-06 · Codex · repeat audit for1.4.2, no existing release replacement.
- Owner asked to recheck/push/release. Started clean server branch atf56f702,
  remote/latest1.4.1 and23platform assets confirmed. VPSread-only health/targets/
  credentialsCSP/data queries pass; API/Grafana/Promrestart0/OOMfalse, all4targets
  up, MemAvailable862168KiB. Bot+DB originalStartedAt/restart0/health unchanged;
  no deployed code/container/network/DB changes in this audit.
- Found and fixed lookahead race: UI selectedB immediately while network waits,
  timer could queueC on still-playingA. Track-opening generation now gates
  speculation, including failure paths; a deterministic regression crosses the
  actual1second tick whileBresolve is blocked and proves onlyB thenC are queued.
- Suppressed duplicate controller completion while native engine owns a queued
  successor (EOF may precede playlist event). Failed native append clears prepared
  state. Added EOF-order regression; existing nativeengine/Range/tamper tests pass.
- Updater scope reacts only to connectivity changes, not every playback tick;
  transfer progress throttled100ms, stale download cannot attach to a newer
  available manifest. Added actual1byte-chunk progress/cancellation regression.
  Release metadata also checks currentBuild matches pubspec when present.
-1.4.2+24 bumped without changing1.4.1tag/artifacts. Android integration now
  --no-dds with always-collected logcat/activityexit diagnostics and real failure
  code. Release publisher gates exact-source verify+android-integration success;
  missing/skipped/cancelled/crashednative never counts as success. Added3gate tests.
- Final fresh local isolatedPostgres verification PASSED: govet/gorace all packages
  with DB, modelNumPyGolden,3binaries/migration/bootstrap refusal, actualGoAPI/
  worker/importer+private3scrapes. Flutter407passed/1publicsmoke skip; analyze
  0errors/warnings (Material/styleinfos only).47Pythonhelper/profiletests and8ML
  tests/actionlint/format/diffchecks pass; govulncheck no known vulnerabilities.
  First attempt pub-get hung on workstation network and was stopped; final run
  used offline dependency resolution and --no-pub, local services all stopped.
  Logs .tools/security-audit/recheck-142/ ignored, no productionloadtest.
- Next step: native Android CI with diagnostics, compile/audit new APK, publish
 1.4.2only after those checks. Physical Samsung/iPhone not connected locally.

- Actual fresh Android diagnostics on69a259c identified a tooling failure, not
  conjecture: UI/audio test executed (+1), no AndroidRuntime FATAL/native crash,
  but `flutter test --no-dds` subscribed to DDS-only
  integration_test.VmServiceProxyGoldenFileComparator and got Invalidparams.
  Both initial/reference artifacts were retained; failure was NOT filtered away.
  Switched to official integrationDriver over flutter drive --no-dds, with the
  same strict exitcode/logcat capture. Now runs UI/audio AND encrypted2track
  nativegapless tests; verifies real Android updater channel rejects externalAPK
  without launching installer. Old unpublished1.4.2candidate will not be tagged.
- Preemptive native harness review found audio_service.init is single-use per
  process (asserted in pinned dependency). Two native playback cases now share
  one mobile handler and close it at suite teardown, not initialize twice.
  Test targets explicitly force-stop ONLY dev.oleniy.music on emulator between
  runs. Flutter's pinned source also uses namespace as pre-build package ID;
  aligned namespace with existing installed dev.oleniy.music and kept the SAME
  actual fully-qualified MainActivity. This does NOT change applicationId/key
  or user data; added manifest/Gradle/source regression. 1.4.2not published yet.

2026-12-06 · Codex ·1.4.2final native validation and immutable release verified.
- Application source4da4614, releaseversion1.4.2+24. ALL5 exact-source workflows
  completedSUCCESS: Android47622282022, desktop47622282049, backend47622281998,
  Apple47622281987, fullFlutter47622282097. Android publishing gate waited for
  actual verify+android-integration success, no manual bypass/owner publication.
  Earlier unpublished sources69a/9c were not tagged; obsolete waiting jobs stopped.
- Android job145995834357 ran officialintegrationDriver for UI/audio and native
  encrypted2track playback. Both targets report Alltests passed. Actual native
  updater method channel returned networkstate and rejected outsideAPK before
  launching installer. No AndroidRuntime FATAL/crash workaround or ignored exit.
  MPV sequential encrypted transition succeeded on Android, Linux andmacOSCI.
- Public android-v1.4.2/latest,23assets. Downloaded all5remoteJSONmanifests and
  verified source4da4614/version1.4.2/build24 and every artifact size+GitHubdigest.
  Gitref pins exactsource4da,1.4.1's23assetIDs/digests/sizes match oldsnapshot.
  Newrelease was fully automated; no replacement archives or moved oldtags.
- Downloaded publicAPK and rechecked ZIP/signature/8mediaicons/manifestchecksum:
 82720414bytes,SHAd9bf1202836987f6187813b8c194ab214bde70e7e69b23a013e5f0b51d506baa,
  same certificate64e6dd07529381caa08d5ac29034a012f635a1e52b0287964bd064c828fdda33.
  Delivered Downloads/Oleniy-Music-1.4.2-release.apk+.sha256. Older local
 1.4.2candidate builds preserved separately, not substituted for CIasset.
- Ran actual previous1.4.1 AppUpdates source against real latest using anonymous
  strictTLS: all5platform offers accepted exactURL/size/digest/cert validation.
  Oldupdater streamed actual newAndroidpackage and SHA256verified it, no installer
  launched/userdatachanged. One follow-up request timedout on workstationVPN;
  full repeated probe passed, no timeout/TLS weakening. Logs real-upgrade-*.
- Repeat VPS read-only HTTPSGafanadashboard andtargets healthy; bot+DBStartedAt/
  restarts unchanged. No server deployment/databasechanges for1.4.2. Browser
  sign-in/render rerunPASSED; no secrets exported. Nativephone/Samsung hardware
  and full interactive installoverexisting1.4.1 not available, not claimed.
- Final scripts portabletestUTF8 fix for identitytest only, no appsource/tag
  changed.47previous helpertests+newidentity test=48pass. Dart/Go scans have
  no known vulnerabilities (govulncheck and111hostedPubpackages/OSV0findings).
  All evidence ignored under .tools/security-audit/recheck-142/. Reportnotes
  pushed separately after publication to preserve immutable appsource.

## 2026-12-13 — Linux launcher: mpv segfault (Claude Sonnet 5.5)
- Released 1.4.2 linux-x64 on Arch (mpv from pacman) segfaulted: coredump shows
  libmpv -> lua_pcall -> libluajit -> _Unwind_RaiseException resolved into
  libflutter_linux_gtk.so. `scripts/desktop-release.py` launcher now preloads
  libgcc_s.so.1. LD_DEBUG=bindings on the patched local install shows libluajit
  binding _Unwind_RaiseException to libgcc_s. Crash not reproduced on demand;
  no new release packaged.

## 2026-12-13 — Sectioned search and artist page player (Claude Sonnet 5.5, sonnet-coder)
- Catalog search shows Deezer artists, tracks and albums plus Hitmox results;
  each source keeps its own error. sonnet-coder reviewed and tested the main
  session's implementation. Artist/album pages use the shared PlayerBar; it no
  longer stretches to the screen height (widget test: 600px before, under 120 after).
- `flutter analyze --no-fatal-infos` no errors/warnings, `flutter test` 410 passed,
  2 skipped. Linux release built on Arch with
  CXXFLAGS=-Wno-deprecated-literal-operator and installed locally; user screenshots
  showed the search page. Last player bar fix not checked in a live window.

## 2026-12-13 — Structure cleanup (sonnet-coder agents, reviewed by Claude Sonnet 5.5)
- main.dart/controller.dart split into screens/ and controller/ parts; PlayerBar in
  widgets/; artist_top renamed to deezer; version text from AppUpdates.
- Release workflows trigger on main; published desktop platforms are skipped.
- Legacy Kotlin client, its CI and scripts removed; hitmox fixtures moved to
  flutter/test/fixtures.
- Read-only review agent: no serious findings. Checked: 411 Flutter tests (2
  skipped), 49 script tests, analyze without errors/warnings, Linux release build.
  Not checked: GitHub Actions runs, live UI, other platform builds.

## 2026-12-27 — YouTube Music playback/cache, swipe-down player, link search (omp)
- Provider playback/cache (`fee572e`): added `ProviderResolver` for YouTube Music
  (InnerTube clients IOS → ANDROID → ANDROID_VR, m4a itag 140 preferred),
  SoundCloud (client_id scraping, HLS init+m4s concatenation) and Yandex Music
  (public download-info or exact YouTube fallback). Tapping a discovery track
  plays in-app, downloads encrypted `.opv` into recent cache (or streams direct
  when cache limit is 0); permanent download/conversion via menu. `selectTrack`
  no longer redirects to provider sites; cache trimming covers provider tracks;
  lookahead never downloads unplayed discovery tracks.
- Full player (`dfc0656`): Android bottom sheet uses `DraggableScrollableSheet`
  + `NotificationListener` and `MobilePlayer` scroll controller; swipe down
  closes the sheet. Widget test `full_player_swipe_test.dart` covers it.
- Link search (`fee572e`): pasted YouTube Music/YouTube/youtu.be, Yandex Music
  and SoundCloud (incl. `on.soundcloud.com`) links resolve to a discovery card
  rendered under «По ссылке»; host allowlists and input validation applied.
- Existing worktree shortcut-icon changes committed separately (`9cdc00c`) and
  included in APK. Per-change docs in `docs/changes/01..05-*.md`.
- Verification: `dart format --output=none --set-exit-if-changed lib test
  integration_test` 85 files/0 changed; `flutter analyze --no-fatal-infos` 0
  errors/warnings (82 info); `flutter test --no-pub` 428 passed, 3 skipped,
  0 failed (new: 15 resolver, 6 controller, 1 swipe widget tests). Real network
  smoke: YouTube audio URL download, SoundCloud HLS concat validated by ffprobe
  (213.89s AAC), Yandex preview→YouTube fallback. Go unavailable locally;
  backend untouched.
- APK: `flutter build apk --release` universal 84,746,843 bytes (sha256
  de85a6d9…b863); `--target-platform android-arm64` 45,261,121 bytes (sha256
  78599c1b…c114). arm64 verified by aapt2 (dev.oleniy.music 1.4.2+24,
  minSdk 26 / targetSdk 36), apksigner v2 (debug cert), verify-media-apk PASS.
  arm64 APK sent to Telegram chat 1188448062 (message 190); universal exceeds
  Bot API 50 MB limit and kept at /tmp/Oleniy-Music-1.4.2-universal.apk.
  No physical device/emulator attached; install/native playback not rechecked
  on hardware.

## 2026-12-27 — YouTube Music 403 fix: bounded Range + IOS_PRODUCER/VISIONOS (omp)
- Repro & root cause: googlevideo URLs with `rqh=1` return 403 without a bounded
  `Range: bytes=a-b` (no Range / `bytes=0-` / oversized ranges fail); regular
  IOS/ANDROID/ANDROID_VR clients without GVS PO token serve only first ~60 s of
  music tracks (offset >~60 s always 403, even fresh URL/visitorData); local
  yt-dlp 2026.03.17 failed the same way. Verified current yt-dlp (2026.12.12)
  default clients: IOS_PRODUCER (header 92) returns full-length plain m4a audio
  URLs for tested tracks; VISIONOS (header 101) does after retrying with
  `visitorData` from the first response.
- Changed `ProviderResolver`: client chain `IOS_PRODUCER → VISIONOS → IOS →
  ANDROID → ANDROID_VR` with visitorData retry and `playbackContext`;
  `_openYoutubeRangeStream` downloads 1 MiB bounded Range chunks, validates
  206/Content-Range/length, renews URL on 403 keeping same itag/MIME/len/
  lastModified/audioTrack, halves chunk size down to 64 KiB if edge rejects
  range; Topic suffix stripped from URL-lookup authors. `_resolveAudio` always
  caches provider tracks into encrypted `.opv` before playback (with cache
  limit 0 only current track stays cached until switch/relaunch).
- Version bumped to 1.4.3+26 (AppUpdates.currentBuild 26; app_updates_test
  future fixture 1.4.4+27). Per-change doc `docs/changes/06-youtube-range-403-fix.md`.
- Verification: dart format 85 files/0 changed; flutter analyze 0 errors/warnings
  (83 info); flutter test 435 passed, 3 skipped, 0 failed. Real smoke: full
  `Jb6gcoR266U` (6,953,417 bytes, 429.53 s AAC) and `Kx7B-XvmFtE` (3,309,731
  bytes, 204.35 s AAC) downloaded via ProviderResolver and ffprobe-validated.
  Yandex API returned 451 during retry smoke (rate/region); unit fallback tests
  cover it.
- APK: `flutter build apk --release --target-platform android-arm64` 44,500,049
  bytes sha256 9d33ea82a59b717f27cf81aafa3c44d9147a5694703cfd4eb4923fe595a52e12;
  aapt2 dev.oleniy.music 1.4.3+26 minSdk 26/targetSdk 36; apksigner v2 Verified;
  verify-media-apk PASS. Sent to Telegram (message 195), saved
  `/home/vlad/Downloads/OleniyMusic-1.4.3+26-arm64.apk`. No device/emulator
  install tested.
