# Plezy fork changes

This record tracks differences from [edde746/plezy](https://github.com/edde746/plezy). The personal fork is [jalbertcory/plezy](https://github.com/jalbertcory/plezy).

## Baseline and branch scope

The current upstream baseline is `b3d4e66da12e340c8653c777f85aef5bb777ad97` from `edde746/plezy` `main` (2026-11-23), merged on branch `claude/fork-sync-merge-93fd22` on 2026-11-24 (previous baseline `8ef7c2cd9`, synced 2026-10-13; before that `96504b618d99113434029080e52d5e3413ec588d`). Until that branch is merged, fork `main` remains on `8ef7c2cd9`. Fork `main` carries the Android PRs #1, #2, #4 and #5 on top of its baseline; see Upstream sync history. This does not assert that the remote upstream has not advanced since the last fetch.

| Branch | Purpose | Feature status |
| --- | --- | --- |
| `main` | Upstream baseline plus merged Android PRs #1 (mini player/track languages) and #2 (credential recovery) | Merged 2026-10-13; host tests and Android debug build pass; device validation pending |
| `android-first` | Active Android-first work, created from the baseline | Local, uncommitted Android credential recovery implementation; host tests and Android debug build pass; device validation pending |
| `secure-credential-storage` | Preserved earlier shared and native credential draft | Uncommitted, unreleased, unvalidated draft; broader platforms pending explicit opt-in |

The original October 3 checkout layout used sibling directories: `plezy-android-first` and `plezy`. Those checkouts used the same Git repository and remotes. The original checkout retains all earlier feature edits. The original credential draft remains preserved without a feature commit on `android-first`. The separate review branches are recorded below. Both were merged into fork `main` on 2026-10-13 at Cory's request; no release has occurred.

## Android-first policy — local documentation change

Intent: default fork updates to Android and require a decision before propagating behavior to other apps.

Files: root `AGENTS.md`, `FORK_CHANGES.md`, and the fork-policy note in `README.md`. Copies also accompany the preserved draft. This changes agent instructions and documentation, not app runtime behavior or platform builds.

Baseline: `edde746/plezy` at `96504b618d99113434029080e52d5e3413ec588d`.

Status: policy committed locally on `android-first` as `2f2b24da288ba068350469578a50f172f3cd9846` (subsequent change-record edits are uncommitted). The preserved draft carries uncommitted copies of these documents. This policy commit accompanies the separate Android credential PR requested by Cory on October 13. The original checkout retains the Android-only runtime draft described below.

Validation: worktree branch and baseline inspected; both documents reviewed; `git diff --check` used for whitespace validation. These checks covered the policy commit only; runtime validation remains pending.

## Credential storage — preserved draft, not ready to ship

Intent: remove saved account tokens, refresh tokens, cookies, passwords, and authenticated download URLs from ordinary preference or task records. Keep nonsecret settings and downloaded media.

Baseline: `edde746/plezy` at `96504b618d99113434029080e52d5e3413ec588d`. The draft has no feature commit ID.

Approved direction: Android first. The draft predates this restriction and changes shared behavior. Its macOS, Windows, iOS, Linux, and tvOS paths are pending opt-in. The active branch uses a separate Android-only implementation and selectively adapts the Android downloader patch; the broader draft remains preserved.

Affected areas in the preserved checkout:

| Area | Files or directories | Draft scope |
| --- | --- | --- |
| Credential backend and migration | `lib/services/secure_credential_store.dart`, `credential_vault.dart`, `credential_preferences.dart`, `credential_migration.dart`, `lib/main.dart` | Shared startup and reference format; Android Keystore-backed plugin plus pending non-Android backends |
| Account and profile ownership | `lib/connection/`, `lib/profiles/`, `lib/database/app_database.dart`, `lib/screens/profile/profile_teardown.dart` | Shared scoped credentials, serialized migration, deletion, and logout |
| Saved sessions and preferences | `lib/services/storage_service.dart`, `sensitive_prefs.dart`, `prefs_recovery.dart`, `server_registry.dart`, tracker and Seerr stores, `lib/models/seerr/seerr_session.dart` | Shared migration of session JSON and legacy fields |
| Background downloads | `lib/services/secure_download_request.dart`, `download_manager_service.dart`, `lib/providers/download_provider.dart`, `packages/background_downloader/` | Android request-only URL resolution; shared task lifecycle; pending Apple and desktop modifications |
| Platform integration | `android/app/src/main/AndroidManifest.xml`, `tvos/Runner/AppDelegate.swift`, `.github/workflows/`, `linux/packaging/`, `pubspec.yaml` | Android backup disabled; Apple bridge, Linux packaging, and broad dependency integration remain pending |
| Tests and documentation | `test/flutter_test_config.dart`, credential/download tests, adapted registry/storage/profile tests, `test/test_helpers/`, `CREDENTIAL_STORAGE.md`, `README.md` | Fake backends and implementation notes; not a platform validation claim |

The draft pins `flutter_secure_storage` to 11.2.0. Its vendored downloader comes from [edde746/background_downloader](https://github.com/edde746/background_downloader) at `09690d61b29fe81feb5495cc9a5dc4349c0caef3`, retaining the MIT license and local patch notes. Plezy's original license and attribution remain intact.

Migration and compatibility concerns:

- Scoped `secure:v2:` references replace old preference or database values only after secure writes are read back. The legacy AES key is copied to secure storage before its preference copy is removed.
- Preference and identity operations are serialized in the process. OS storage and SQLite/preferences do not share a transaction. Interrupted operations can require reauthentication.
- A locked or unavailable store fails closed. Automatic Android reset is disabled. Missing secure items and corrupted storage are different cases; corrupted-key recovery remains incomplete, as described below.
- Live legacy download tasks are retired before secure requeueing. Completed files remain; interrupted legacy transfers restart. Paused rows remain paused. Logout cancels native transfers before credential deletion.
- The iOS draft protects resume archives in Keychain, but Apple's background URLSession owns the real authenticated request internally. That platform design is pending opt-in.
- Historical backups, SQLite free pages/WAL, and old recovery images are not securely erased. This work did not inspect or purge user data.
- Shared schema and startup changes cannot safely be made Android-only by deleting native Apple files. Android-first work needs a platform adapter that preserves the upstream credential format and behavior elsewhere. If that boundary cannot be maintained, ask before expanding scope.
- Old app builds may not understand newly stored references. Do not assume downgrades are compatible or activate migration before the recovery and rollback behavior is reviewed.

Validation of the preserved draft:

- Passed: 13 Linux dependency-check Python tests, Android manifest XML parsing, changed Python module parsing, and Git whitespace checks.
- Passed: Swift syntax parsing for the tvOS bridge and changed downloader files; isolated macOS type checking of the resume-store helper with a stub task type. These do not prove a Flutter/iOS/tvOS build works and do not approve platform expansion.
- Written, not run: 12 vault/migration tests and eight download credential/logout tests, including two new Android invalidation cases. Existing adapted tests and vendored plugin tests are also unrun.
- Pending: dependency resolution and generated lock/registrant updates, Dart formatting, analyzer, all Dart tests, Android build/device tests, and any separately approved platform builds.
- Flutter, Dart, and CocoaPods are absent from PATH. SDK approval remains pending. No real credential backend was invoked.

## Android corrupted-key review — gap in the preserved draft

Read-only source: [PR #762 author's comment](https://github.com/edde746/plezy/pull/762#issuecomment-4136044755), on a closed, unmerged upstream proposal. The author described brittle recovery when old keys become corrupted. No code or patch from that proposal was imported.

Preserved draft behavior: `AndroidOptions(resetOnError: false)` prevents automatic destructive reset. `SecureCredentialStore` converts native failures into a payload-free error. Reference and legacy source values remain available after failed reads, writes, or deletes.

Mock additions in the preserved draft: `test/test_helpers/secure_credentials.dart` can simulate permanent invalidation. `test/services/credential_vault_test.dart` checks repeated failure after migration without clearing references, and failure during migration without erasing the legacy source. These are regression specifications, not executed evidence of native Keystore behavior.

Gap in the preserved draft: the draft maps permanent key invalidation and temporary lock failures to the same retry path. A permanently unusable namespace can block startup, and logout can also fail while trying to delete its items. Retrying cannot restore lost cryptographic keys. The draft has no explicit user-directed credential reset and reauthentication flow. Do not turn on global automatic reset or delete application databases to hide this failure.

Before Android rollout, design a deliberate recovery path that preserves media and nonsecret settings, stops authenticated background tasks, limits deletion to app-owned credential state, and requests reauthentication. Distinguish temporary unavailability from permanent loss where the native API supports it. Validate locked, permanently invalidated, missing, restored, and interrupted-migration cases using fake credentials, followed by an approved Android test environment.

## Android credential recovery — local implementation draft

Intent: distinguish temporary storage failure from permanent key loss and provide an explicit, scoped reset followed by reauthentication. Status: committed for draft PR review on `codex/android-credential-recovery` at `19b6ebdf7faae90f1b6c13958e99bcd42a2918fb`. Host and fabricated-account disposable-emulator results are recorded below; additional device coverage remains pending. The original `android-first` copy remains uncommitted. No merge or release. Baseline remains `96504b618d99113434029080e52d5e3413ec588d`.

Scope: Android, including shared Android TV and Fire TV code. Root `AGENTS.md` applies in this worktree. The original `secure-credential-storage` checkout is preserved. Shared Dart entry points select the new adapter only on Android; other platforms retain upstream persistence and startup paths. The new native plugin declares Android only. The downloader's Apple and desktop sources are identical to its pinned source revision.

Implementation:

- `packages/android_credential_store/`: per-item Android Keystore AES-GCM keys, verified writes, payload-free error classification, revision checks, and a journal for interrupted reset. A confirmed reset removes one alias and ciphertext. There is no automatic reset or namespace-wide recovery deletion.
- `lib/services/android_credentials/`, `lib/widgets/android_credential_recovery_view.dart`, and `lib/main.dart`: startup/runtime failure routing, two manual checks per credential per app session, 15-second native-call bounds, a separate confirmation with Cancel focused by default, and an explicit continuation to sign-in. Temporary or unknown errors offer no reset. Interrupted reset requires renewed confirmation.
- Connection/profile registries, tracker/Seerr stores, `storage_service.dart`, and `app_database.dart`: Android-only migration and serialized identity changes. References replace source fields only after native readback; failed migration keeps legacy sources. Reset markers prevent automatic replay of retained legacy values. Fresh authentication replaces the selected credential.
- `download_manager_service.dart`, download provider/teardown, and the vendored downloader: Android task records use opaque references. Only a live HTTP request receives the resolved URL. Confirmed recovery stops tasks attributable to the selected sign-in. Full logout separately stops all app download tasks and removes app-owned credentials. Completed media and account/profile rows are not recovery cleanup targets.
- Android backup XML excludes the new ciphertext file but retains nonsecret reset/reauthentication journals, avoiding automatic replay after a restore.

Compatibility and remaining limits:

- Native storage and SQLite/preferences are separate commits. Revision checks, readback, and journals limit partial-operation effects; device testing is still required.
- Existing unscoped downloads and Plex local-profile downloads can lack sufficient account provenance. Recovery refuses reset before any cancellation when affected task ownership is ambiguous. This conservative block needs a product decision or an explicit task-provenance migration before broad rollout; it does not authorize cancelling another account's tasks.
- Reauthentication uses the existing account sign-in screen. Tracker/Seerr recovery directs users to the relevant profile's Settings. Native UI and TV focus behavior are unverified.
- Legacy AES keys and bootstrap values remain for recovery. Historical backup copies and SQLite free pages/WAL are not purged. This draft does not claim complete historical secret erasure.
- Older builds cannot interpret `android-secure:v1:` references. Do not downgrade a migrated data directory without a recovery plan.
- Android Keystore availability and the downloader's headless Flutter plugin registration require device validation, including missing keys, transient locks, corrupted ciphertext, restored data, and interruption between each persistence step.

Validation actually completed: Git whitespace check; XML parsing of the manifest, both backup rules, and plugin manifest; source comparison against downloader revision `09690d61b29fe81feb5495cc9a5dc4349c0caef3` confirmed exactly two Android Kotlin changes and one Android-guarded Dart change (plus local patch documentation).

Now **passing**: 25 focused fake-store/widget tests under `test/services/android_credentials/` and `test/widgets/android_credential_recovery_view_test.dart`. Cases cover permanent/transient failures, cancelled and successful scoped reset, stale confirmation, cancellation failure, interrupted reset/migration, preserved legacy values, reauthentication, unrelated accounts/media, download references, ownership ambiguity, bounded checks, and the non-Android vault path.

Dependency resolution, lockfile regeneration, Dart formatting/analyzer, and focused/affected tests are complete. Android debug compilation succeeded; fake-account emulator/device tests and Android TV/Fire TV focus checks remain pending. SDK installation was subsequently approved and completed; see the toolchain validation entry below. No real credential operation was performed.

See [Android recovery developer notes](ANDROID_CREDENTIAL_RECOVERY.md) and [downloader provenance](packages/background_downloader/PLEZY_PATCHES.md).

## Toolchain installation and host validation — 2026-10-03

Cory explicitly approved Flutter/Dart and required Android build tools. Root `AGENTS.md` now records that approval while retaining the restriction on new license acceptance and non-Android setup.

Tools:

- Installed official Flutter **3.47.1**, matching CI, at `../toolchains/flutter-3.47.1`; verified tag commit `6655482ec06e547f90abf8ae7590466f4415978d`. Bundled Dart is **3.13.1**. Source: https://github.com/flutter/flutter/releases/tag/3.47.1. Commands use explicit paths; shell profiles and global Git settings were not changed.
- Reused Android Studio's **OpenJDK 21.0.9**, Android command-line tools **20.0**, Platform Tools **37.0.1**, platform **36 revision 2**, and Build Tools **36.1.0** in the existing user SDK.
- Installed project-pinned **NDK 29.0.14206865** and **CMake 4.1.2** through the installed SDK manager. Gradle also required and installed **NDK 28.2.13676358** and **CMake 3.22.1** for plugin builds. Existing SDK licenses covered these packages; no new prompt was accepted, and no yes-to-all command was used.
- Gradle **9.6.1** uses the repository wrapper and pinned checksum. Pub/Gradle caches and Flutter configuration are task-local. Flutter bootstrap fetched its bundled host tooling, including iOS USB helper artifacts; no CocoaPods, Apple SDK installation, or Apple build was performed.

Results:

- `flutter pub get --no-example` succeeded. The root lockfile changes only the new local Android plugin and the pinned downloader's path source. Existing wakelock development dependencies were resolved with `--enforce-lockfile --no-example`, matching CI.
- Dart formatting completed for 25 changed/new Dart files. `flutter analyze --no-pub`: **No issues found**.
- Focused fake-store/widget suite: **25 passed**. Fixed a stale callback assertion and reset the injected store queue in each widget test's FakeAsync zone; neither change accesses native credentials.
- Existing Android downloader JVM unit tests: **16 passed**, no failures/errors/skips (`:background_downloader:testDebugUnitTest`). These do not exercise Android Keystore hardware or real background engines.
- Existing affected suites: **558 passed**, covering connections, profiles, vault/storage, downloads, trackers, Seerr, startup, database download operations, and profile teardown.
- First Android debug build reached the new plugin's Kotlin compile and exposed Java 17/Kotlin 21 target mismatch. Its Kotlin target now explicitly matches Java 17. Rebuild succeeded: `build/app/outputs/flutter-apk/app-debug.apk` (debug, Android arm64). Both the credential plugin and patched downloader compiled. The APK was not installed or launched. SHA-256: `b5d0b14c01ee7a24c218c2bff3b8510689d0b8a26dceafadc85b32c9241fe88e`.

Build warnings concern existing KGP migration and deprecated Gradle APIs; these did not fail the pinned build. Logs and a machine-readable summary are saved locally at `../validation/plezy-android-first/`.

All test credentials are fabricated. No app was launched against user data, no real credential operation ran, and no push/release occurred. Android Keystore hardware behavior, background Flutter-engine registration at runtime, backup/restore, and TV/Fire TV remote focus still require isolated device tests.

## Native target availability and delivery checkpoint — 2026-10-03

Read-only inventory found no connected Android target and one existing Play Store-enabled `Pixel_9_Pro_Fold` AVD. It is not an identified disposable target, so it was not started or modified. Actual Keystore, device migration/restart/logout, background-engine execution, backup/restore, and TV focus remain unverified. The smallest next prerequisite is a fresh disposable AVD using the already-installed Android 36 ARM64 image; no personal-device installation is authorized.

No explicit new SDK license agreement was accepted. The SDK manager used closed stdin, and Gradle reused pre-existing acceptance records. Both installed SDK license files retain modification timestamps from 2026-03-13 02:39:32 UTC, months before this task. No yes-to-all license command was used. The user's approval covered tool installation; it was not treated as acceptance of a new agreement.

A compact validation report and a complete binary-capable patch against the baseline are prepared under `../validation/plezy-android-first/`. `git apply --cached --check` against a temporary baseline index verifies patch applicability without changing the worktree index. The debug APK is 269,388,832 bytes; its SHA-256 appears in the toolchain entry above.

## Disposable Android native validation — 2026-10-03

Cory authorized a fresh disposable AVD. Created `Plezy_Disposable_API36_Arm64`, using the already-installed Android 36 ARM64 Play Store system image, with 2 GB RAM and two vCPUs. Data lives at `../avds/Plezy_Disposable_API36_Arm64.avd`; the existing `Pixel_9_Pro_Fold` AVD was not modified. No Google login, personal device, new software, or new license acceptance was used.

Added opt-in `AndroidCredentialDeviceTest.kt` instrumentation and a guarded alternate debug entrypoint, `integration_test/android_credential_probe.dart`. The probe does not replace normal app startup. It uses fabricated accounts, a separate SQLite file, and a loopback HTTP server. Native tests require an explicit disposable-test runner argument and an emulator check.

Verified:

- Four native instrumentation cases pass: actual Keystore write/read/delete across recreated Flutter engines; controlled deletion of one fabricated Keystore alias with permanent-loss classification and scoped reset; seeding a fabricated item; and reading/deleting it in a separate app process after force-stop. Unrelated items and a fabricated legacy recovery value remained intact. This tests missing-key loss, not biometric/lock-screen invalidation on physical hardware.
- The Dart probe passed persisted SQLite legacy migration with real Keystore readback, cancelled reset, confirmed missing-item reset, preservation of another fabricated account, and reauthentication. A second launch after force-stop read the same native values and cleared both fabricated accounts through the registry logout cleanup path.
- The probe reproduced a real background failure: the downloader used `FlutterEngine(context, null, false)`, disabling plugin registration. Android `Callbacks.kt` now uses the default registering constructor. The patched worker/headless callback completed a real 65,536-byte download from the probe's loopback server using a fabricated credential URL. The normal task object remained an opaque reference.
- Analysis remains clean; the 16 downloader JVM tests passed again after the callback-engine fix. The normal Android arm64 debug APK rebuilt successfully. Earlier 25 focused and 558 affected host tests remain the recorded passing runs.
- Instrumentation build uncovered three pre-existing MPV test calls using a callback as the new leading Boolean argument. Updated these Android-only test calls to `dispose(onComplete = ...)`; no player behavior changed.

Remaining limits: no backup/restore test, no Android TV/Fire TV image or focus test, no physical hardware/biometric invalidation, no transient locked-store device test, and no full interactive remote-server login/logout UI test. The actual native checks used fabricated values in an isolated emulator; they do not validate real accounts. Ambiguous legacy transfer ownership still deliberately blocks recovery.

The normal app reached its signed-out Plex/Jellyfin/Emby screen; UI hierarchy evidence is saved locally. The disposable emulator was then shut down and remains reusable.

The same Library report and patch identities are updated for these results. The APK is not attached or re-uploaded in this follow-up. No push/release occurred.

## Upstream sync history

2026-10-13: fork `main` fast-forwarded from `96504b618d99113434029080e52d5e3413ec588d` to upstream `8ef7c2cd9` (39 upstream commits). Fork `main` held no fork commits, so the sync had no conflicts. Both PR branches were then rebased onto it. The only overlap between them was this file, resolved by keeping both records. The rebased commits are `a3c9e1fed`/`25dd8d922` (credentials) and `59e6da1c6`/`dfbc8fbed` (mini player). The validation recorded in each PR's review-fix entry ran on the rebased code; the merged result was revalidated as recorded below. Future sync entries must record old and new commit IDs, affected fork entries, conflict resolutions, and tests actually run.

2026-11-24: merged upstream `b3d4e66da12e340c8653c777f85aef5bb777ad97` (234 commits after `8ef7c2cd9`) into fork `main` at `0ac291b56` on `claude/fork-sync-merge-93fd22`. Details in "Upstream sync to `b3d4e66da` — 2026-11-24" below.

## Separate Android credential PR — 2026-10-13

Intent: publish the existing Android-only credential implementation for review independently of [player/language PR #1](https://github.com/jalbertcory/plezy/pull/1). The isolated branch retains the Android-first fork policy commit `2f2b24da288ba068350469578a50f172f3cd9846` and is based on fork `main` at upstream baseline `96504b618d99113434029080e52d5e3413ec588d` from `edde746/plezy`. No upstream sync occurred. The saved pre-player diff and archive reproduced the credential source exactly; no player/language feature files were copied.

Scope: Android, including Android TV and Fire TV shared credential, migration, recovery, and background-download paths. Other platforms retain their existing adapters and vendored downloader behavior. The older multiplatform credential draft is preserved and excluded. Dependencies add the local Android-only plugin and replace the already-pinned downloader with the same revision plus documented Android changes. Existing MIT and Plezy GPL attribution remain intact.

Compatibility: `android-secure:v1:` references require this implementation. Legacy source values are retained until verified native migration succeeds. Do not downgrade a migrated data directory without a recovery plan. Legacy (non-`android-secure`) download tasks are left untouched by recovery; reference tasks whose owner cannot be resolved are cancelled with the reset rather than blocking it (see the review fixes below); backup/restore, TV focus, and other device limits above remain rollout prerequisites. Status: implementation committed as `19b6ebdf7faae90f1b6c13958e99bcd42a2918fb` on `codex/android-credential-recovery` for draft PR review, unreleased. Cory authorized the separate PR on October 13; merge and release remain outside scope.

Validation in the isolated PR checkout: **571 focused/affected host tests** and **168 additional database/service/sign-in tests** passed with fabricated fixtures and mocked stores. The exact CI analyzer guard passed with zero diagnostics. Formatting of all 25 app/plugin/test Dart files, credential XML parsing, app/local-patch whitespace, icon consistency, generated-file verification, strict translation hygiene, CI script guards, and unused-code/file checks passed. The Android arm64 debug APK built successfully using the approved existing SDK/JDK/cache paths. All **16 downloader JVM tests** passed with no failures, errors, or skips. Existing KGP/Gradle warnings remain. Vendored comparison verified the pinned revision and unchanged MIT license: 142 source files match, with only the three documented Android Kotlin files and Android-guarded Dart file modified.

The October 3 disposable-emulator results above are retained historical evidence, not new runs. No emulator, personal device, or real credential store was accessed during PR preparation. Remote CI, backup/restore, TV/Fire TV focus, physical invalidation, transient locks, and full remote sign-in UI remain pending. Logs and the source-preservation snapshot are local under `/private/tmp/plezy-credential-pr-20261013/`. New recovery UI copy is English; translation remains pending.

Whitespace scope: the imported upstream downloader contains existing trailing whitespace. It is retained for source identity, including untouched Apple/desktop files. Application changes and the four local vendor patches pass whitespace checks against their respective baselines.

## Credential PR review fixes — 2026-10-13

Intent: address review findings on [PR #2](https://github.com/jalbertcory/plezy/pull/2) before merge. Commit: `25dd8d9222b83dc2064090afe8335009464f3060` on `review/pr2`, rebased onto fork `main` after the upstream sync.

- `packages/background_downloader/.../Callbacks.kt`: the headless callback engine no longer auto-registers every plugin. It registers only `AndroidCredentialStorePlugin`, by reflection. Auto-registration let `os_media_controls` replace the live media-session token from a background download callback. `packages/android_credential_store/android/consumer-rules.pro` keeps the plugin constructor under R8. `PLEZY_PATCHES.md` records the change.
- `android_credential_recovery.dart`: transfer stopping skips legacy tasks and cancels reference tasks with unresolved ownership, instead of throwing and blocking the reset.
- `android_credential_store.dart` and `lib/main.dart`: only resettable sign-in failures send a running app to the recovery screen. A download-scoped failure stays with its download.
- `download_manager_service.dart`: the per-task credential is removed best-effort after a complete, canceled or not-found status, even when status handling throws.
- Declined: reclassifying `UnrecoverableKeyException` as transient. A truly lost key would then never offer a reset.
- Not addressed (minor): delete journaling, credential cleanup for failed tasks, backup restore forcing a reset, and a Plex server without `clientIdentifier` keeping its `enc:v1` token.

Validation in the session worktree: the CI quality steps passed (format, generated files, translations, icons, analyzer, unused code/files). The full `flutter test` run passed, **7,969 tests** with 6 skipped. The Android arm64 debug APK built. No emulator, device, or real credential store was used. Device validation remains pending.

## Android mini player and episode track languages — 2026-10-13


Intent: browse while a video keeps playing and make Japanese audio with English dialogue subtitles easier to select. Status: committed for draft PR review on `codex/android-mini-player-languages`, based on the fork’s `main`. Implementation commit: `59e6da1c6ec354cbd1f6c18d98a923346d332881` (originally `8729711dcfc69f599ca49356d1b1f1891939f1aa`, re-applied after the upstream sync); review fixes in `dfbc8fbedcd14b1284eb01f811e4d81ec13052d2`. Cory asked on October 13 for the PR to be reviewed, fixed and merged; release remains unauthorized.

Baseline: originally `edde746/plezy` at `96504b618d99113434029080e52d5e3413ec588d`; rebased onto the synced fork `main` at `8ef7c2cd9` (see Upstream sync history).

Approved scope: Android. Phone/tablet playback can minimize with a central downward swipe or the down-chevron button, then restore by tapping or swiping up on the mini player. The mini player has pause/play and close controls. This applies to the built-in VOD player inside the profile navigator. Live TV, external players, Automotive, and Watch Together do not minimize. Opening Live TV or another video while one is minimized stops the minimized one first. Android TV and Fire TV receive the language settings, track selection, and episode-card metadata; their remote-oriented playback does not gain swipe minimization. Other platforms retain their existing runtime behavior and await opt-in.

Affected files:

- `lib/navigation/android_video_session.dart`, `profile_session_screen.dart`, `lib/utils/video_player_navigation.dart`, `lib/screens/video_player_screen.dart`, its `parts/build.dart` and `parts/pip.dart`, and `lib/widgets/android_video_mini_player.dart` plus `video_controls/`: keep one keyed player screen across route moves, and place the existing native surface at the mini thumbnail rectangle (`setContainerRect` in the mpv and ExoPlayer Android plugins) while the browsing page clears that rectangle. Modal sheets hide the mini player without stopping playback. Closing or replacing playback uses the existing cleanup coordinator. System auto-PiP is disabled while minimized and restored with fullscreen playback. Playback prompts (play next, still watching) and playback failures restore fullscreen so they remain actionable. Replacing the episode from the mini player restores fullscreen first.
- `lib/utils/android_track_metadata.dart`, `lib/services/android_track_preferences.dart`, `settings_service.dart`, `track_selection_service.dart`, `plex_client.dart`, `jellyfin_client.dart` and its `parts/playback.dart`, and `lib/screens/settings/playback_settings_screen.dart`: Android language defaults apply after explicit/carried choices and before server fallback, including transcode negotiation. An explicitly requested audio stream or a saved per-item Plex audio choice (selected but not the file default) outranks the Android audio default. The Android subtitle default waits for a late-loading dialogue sidecar before falling back. Full-dialogue preference rejects labelled signs-only/forced candidates. If the requested language has only those candidates, the automatic selection is off; manual selection remains available. Semantic episode carry separates labelled dialogue and signs tracks.
- `lib/widgets/android_episode_tracks.dart`, `episode_card.dart`, and `lib/utils/track_label_builder.dart`: episode cards show audio and subtitle languages, subtitle role/title/codec/stream identity, and unknown metadata (subtitle detail superseded on 2026-11-01 by the English subtitle summary below). Mounted online cards fetch missing item metadata without opening playback. Multiple versions are labelled as an aggregate. Offline cards use supplied metadata. TV horizontal rails retain their existing presentation. New UI text is English; translation remains pending.
- Added Android preference/session/player-screen tests and updated affected settings, episode, gesture, Plex, and Jellyfin tests under `test/`.

Compatibility: new nullable `android_audio_language` and `android_subtitle_language` preferences default to following server settings. `android_prefer_dialogue_subtitles` defaults to true and applies when a subtitle language is configured. These keys participate in the existing settings import/reset registry but are ignored outside Android. No data migration, schema change, new dependency, or credential change was introduced. The native change is limited to the Android player plugins' `setContainerRect` call. Rollback removes this implementation; older builds ignore the new keys. A title can identify a language only when it provides unambiguous evidence. Untagged tracks remain unknown, and titles cannot prove subtitle content completeness.

Validation in the original checkout: **1,026 affected host tests passed**, covering Android track defaults and source negotiation, metadata/settings widgets, gesture conflicts, session persistence and close, native-surface transparency, real player-screen reparenting/retirement, existing video controls, navigation, track selection, and playback failures. After the modal-sheet visibility fix, all seven session/profile/player-screen tests passed again, including sheet dismissal without player recreation. Tests use fabricated fixtures and mocked stores. Whole-project `flutter analyze --no-pub` reports **No issues found**; `git diff --check` passes. The Android arm64 debug APK rebuilt successfully using Flutter 3.47.1 and the approved SDK/JDK/cache paths. Existing KGP migration warnings remain.

Prior work preservation: compared the saved pre-feature patch/archive with the final worktree. All 20 previously modified tracked files other than this change record and all 169 archived untracked files are unchanged. Plezy and dependency attribution remain intact.

Pending: interactive swipe/orientation/background/subtitle rendering checks on a disposable Android target, Android TV/Fire TV remote focus, and real-server metadata variation. No emulator or personal device was launched or modified for this feature, and no real credential values or stores were accessed. Validation logs and the pre-feature backup are local under `/private/tmp/plezy-before-player-20261013/`.

PR validation: feature files were extracted from the Android draft into this clean checkout. Credential code, dependency changes, and unrelated policy/documentation edits are excluded. In this isolated checkout, all 1,026 affected host tests passed. After the icon correction, all 22 mini-player/header/gesture tests passed again. The exact CI analyzer guard, changed-file formatting, icon consistency, generated-file verification, strict translation hygiene, CI script guards, and unused-code/file checks passed. The final Android arm64 debug APK built successfully with the original pinned dependencies. Remote CI and hands-on device/TV checks remain pending.

## Mini player PR review fixes — 2026-10-13

Intent: address review findings on [PR #1](https://github.com/jalbertcory/plezy/pull/1) before merge. Commit: `dfbc8fbedcd14b1284eb01f811e4d81ec13052d2` on `review/pr1`, rebased onto fork `main` after the upstream sync.

- Native mini placement: `SurfacePlayerCore`, `PlayerSurfaceHost`, `MpvPlayerCore`/`ExoPlayerCore` and both Android player plugins gain `setContainerRect`, so the existing SurfaceView moves to the mini thumbnail instead of staying fullscreen behind the Flutter window. `player_base.dart` exposes Android-only `setAndroidContainerRect`/`clearAndroidContainerRect`; restoring fullscreen clears the rectangle.
- `video_player_screen.dart`: play-next, still-watching and playback-failure states restore fullscreen and block minimizing. `episode_navigation.dart` restores fullscreen before replacing the episode from the mini player.
- `video_player_navigation.dart` and `live_tv_player_navigation.dart`: opening a video or Live TV while one is minimized stops the minimized player first. The duplicate-launch guard no longer swallows a relaunch of the minimized item.
- `track_selection_service.dart`, `track_manager.dart`, `playback_open.dart`, `android_track_preferences.dart`: an explicitly requested audio stream or a saved per-item Plex audio choice outranks the Android audio default. The Android subtitle default resolves against the source catalog and waits for a late-loading dialogue sidecar.
- Tests: `android_track_preferences_test.dart` and `android_video_session_test.dart` add saved/requested audio precedence, late sidecar, minimized-host and non-Android (iOS) checks.
- Known limits: subtitle rows carry no default flag, so a Plex per-episode saved subtitle can still be overridden by the Android subtitle default. The Watch Together confirm dialog while minimized uses the root navigator. ExoPlayer subtitle sizing in the mini rectangle is unverified.

Validation in the isolated PR worktree: the CI quality steps passed (format, generated files, translations, icons, analyzer, unused code/files). The full `flutter test` run passed, **7,967 tests** with 6 skipped. The Android arm64 debug APK built, compiling the new Kotlin. No emulator or device was used; interactive mini-player, orientation and TV checks remain pending.

## Merge of PRs #1 and #2 into fork `main` — 2026-10-13

Cory asked for both PRs to be reviewed, fixed and merged. PR #2 (credentials) was merged first, then PR #1 (mini player). The only conflict was this file: both records were kept, and the baseline and sync-history sections were updated. No code conflicts.

Validation of the merged tree: `flutter pub get`, then the CI quality steps (format, generated files, translations, icons, analyzer, unused code/files) passed. The full `flutter test` run passed, **7,993 tests** with 6 skipped. The Android arm64 debug APK built. Remote CI, device, emulator, Android TV and Fire TV checks remain pending; Cory will test on a device.

## Release build debug-signing fallback — 2026-10-25

Intent: keep local Android release APKs installable. Without `android/key.properties`, the `release` build type had no signing config, despite a comment claiming a debug fallback. `flutter build apk --release` produced an unsigned APK, and Android rejected it with `INSTALL_PARSE_FAILED_NO_CERTIFICATES`. Status: committed locally on `claude/samsung-tablet-build-deploy-e4ceca` as `0d3ba92ddf7f9b562654f4c7cea85fc2b115161a`, based on fork `main` at `cb85fbea768bbc9aa033b3cee6b070e21567ab85`. Pushed for review as [PR #3](https://github.com/jalbertcory/plezy/pull/3) at Cory's request on 2026-10-25; not merged or released.

Baseline: upstream `edde746/plezy` at `8ef7c2cd9` (unchanged; see Baseline and branch scope).

Affected file: `android/app/build.gradle.kts`. The `release` build type uses the `release` signing config when `key.properties` exists and the `debug` signing config otherwise. The `minified` test variant still forces debug signing; only its comment changed.

Approved scope: Android build configuration. It applies to every Android flavor sharing this build file, including Android TV and Fire TV builds of the same APK. No Dart, runtime behavior, or other platform changes.

Compatibility and rollback: CI and upstream release workflows always write `key.properties` first (`.github/workflows/build.yml`), so published release signing is unchanged. A debug-signed release APK cannot upgrade an install signed with the upload key, or vice versa, without uninstalling (which clears app data). Debug-signed release APKs are for local testing only and must not be distributed. Rollback restores the previous unsigned local release output.

Validation: `git diff --check` passes. With no `key.properties`, `flutter build apk --release --target-platform android-arm64` (Flutter 3.47.1, approved SDK/JDK/cache paths) succeeded. `apksigner verify --print-certs` reports the `CN=Android Debug` signer, matching the local debug keystore's SHA-256 fingerprint. The APK installed with `adb install -r` over an earlier, manually debug-signed build of the same commit on Cory's Samsung tablet, at Cory's request, and launched. No credentials were entered and no credential behavior was tested on that device. The CI signed-build path and the `minified` instrumentation variant were not rebuilt.

## Episode cards: English subtitle summary — 2026-11-01

Intent: Cory only needs to know whether an episode has English subtitles, so the full per-track subtitle list on Android episode cards was too much. The card's subtitle line now reads `English subtitles: Yes`, `Signs/songs only`, or `None listed`. Status: committed on `claude/english-subtitles-filter-25b9d1` as `e0226e85b04dd000b1614f010e9a0433140784c4`, opened as [PR #4](https://github.com/jalbertcory/plezy/pull/4) at Cory's request on 2026-11-01 and merged into fork `main` as `d6a43f47b952444e53ee563ca9baee00abd05a88`. That merge landed before the cross-review fix commit `f826cedb0109efc7e2b3bfe808a9911e3879c939` was pushed, so the fixes follow in [PR #5](https://github.com/jalbertcory/plezy/pull/5). Not released. Based on fork `main` at `41dde031f0d3e48902358efbdbe258c15dc50bdf`.

Baseline: upstream `edde746/plezy` at `8ef7c2cd9` (unchanged; see Baseline and branch scope).

Affected files: `lib/widgets/android_episode_tracks.dart` adds `androidEnglishSubtitleSummary`. It reuses `androidTrackLanguage` and `androidSubtitleRole`, so it gets the same title-based language fallback and dialogue/signs classification as the Android subtitle default. An English track with no role label counts as dialogue (`Yes`); signs/songs or forced-only English tracks report `Signs/songs only`; commentary, untagged or other-language tracks are not counted (an untagged sidecar that is really English shows `None listed`). An empty title falls back to the display title. The audio line is unchanged. `androidEpisodeTrackLabel` now formats audio only; its subtitle role/codec/stream detail branch was removed. `test/services/android_track_preferences_test.dart` replaces the subtitle label test with summary cases and an audio label check. `test/widgets/episode_card_test.dart` now expects the summary line on Android and no track lines on iOS.

Approved scope: Android, including Android TV and Fire TV, since the widget is shown only when `defaultTargetPlatform == TargetPlatform.android` in `episode_card.dart`. Other platforms are unaffected. No settings, persistence, migration, or dependency change. Rollback restores the previous widget and tests. New UI text is English; translation remains pending as for the original feature.

Validation (Flutter 3.47.1): `dart format` made no changes. `flutter analyze --no-pub lib test` and the CI unused-code check found no issues. An independent cross-review found that the initial commit broke `episode_card_test.dart`; that test and the review's smaller points (iOS assertion, empty-title fallback, commentary tracks, this record) were fixed in the follow-up commit. Afterwards the track preference, episode card and media detail tests passed (80). The full `flutter test --no-pub` run had **7,992 passed, 6 skipped, 2 failed**: both failures are `test/screens/livetv/guide_tab_test.dart` day-picker tests, which also fail on unchanged fork `main` on 2026-11-01 (the US DST change; expected day is off by one), so they are pre-existing and unrelated. APK build and on-device appearance were not checked.

## Upstream sync to `b3d4e66da` — 2026-11-24

Intent: bring in upstream fixes and features while keeping every fork change. Cory asked for the sync and merge on 2026-11-24. Status: merge committed locally on `claude/fork-sync-merge-93fd22` as `9ce8f62262deb4854547c9faade04ed794b7d94c` (parents `0ac291b56`, `b3d4e66da`). Pushed and opened as [PR #6](https://github.com/jalbertcory/plezy/pull/6) at Cory's request on 2026-11-24; not merged into fork `main` or released.

Baselines: old `8ef7c2cd9`; new `b3d4e66da12e340c8653c777f85aef5bb777ad97` (`edde746/plezy` `main`, 2026-11-23, 234 commits). Fork side: `0ac291b56` (fork `main` after PR #5).

Notable upstream changes: Watch Together rebuilt on "Open Watch Party" (`WatchCopy`, `joinsWatchTogether`; the old `WatchPlaybackLease` is gone); mpv on Android now comes from mpv-build's mpv-android AAR; theme presets and a custom theme editor (`monoTheme` now takes a `MonoPalette`); Supporter purchases; app icon choice; Simkl device-code sign-in; anime ID mappings; `TRADEMARKS.md`, which restricts use of the Plezy name and logo by distributed forks (this fork is personal and unreleased).

Overlap: 32 files changed on both sides. Conflict resolutions and follow-up fixes:

- `pubspec.yaml`/`pubspec.lock`: kept upstream's `flutter_localizations` and the fork's `android_credential_store` path plugin. `background_downloader` stays a path dependency on the vendored copy. The lockfile is upstream's, regenerated; it differs only by the credential plugin and the downloader's path source.
- `packages/background_downloader`: re-vendored from `ebdf69a7bdd03d410bfdfc700add08eed0de161d` to upstream's new pin `4f361e91f3cb79b7e48486b6397e43974b6e0452` (commits `7c341be`, `afa3fe6`, `4f361e9`, without `doc/`). The four fork patches re-applied unchanged; the tree now equals `4f361e9` apart from those patches and `PLEZY_PATCHES.md`, which records the new revision.
- `README.md`: upstream's new mpv-android credits and `TRADEMARKS.md` link, plus the fork-policy note and Android credential recovery paragraph.
- Mini player vs. Watch Together (`lib/utils/video_player_navigation.dart`, `lib/navigation/android_video_session.dart`): the old rule was that the player can minimize only when no Watch Together lease exists. It now reads: no minimizing when a `watchTogetherCopy` is passed, or when the device is in a room (`WatchTogetherProvider.isInSession`) for a streamed launch. Mini-player routes set `joinsWatchTogether: true`, matching upstream's non-mini VOD routes. `AndroidVideoSession` lost its lease field; `createSession` takes two arguments.
- `lib/screens/video_player/parts/episode_navigation.dart`, `parts/build.dart`, `video_player_screen.dart`, `widgets/video_controls/parts/playback_input.dart`: kept upstream's Watch Together version handling, `onReachedEnd` signature, unmounted-pointer guard and removed guest-exit guard, together with the fork's mini-restore step, `onMinimize`, swipe-down-to-minimize gesture and mini-aware exit check.
- Auto-merged fork code that was checked by hand: release debug-signing fallback (`build.gradle.kts`), credential backup rules (`AndroidManifest.xml`), credential wiring in `lib/main.dart`, `setContainerRect` in the native players and `player_base.dart`, and download task creation (the fork's Android credential epoch and URL handling are unchanged).
- Tests: `android_video_session_test.dart` and `android_mini_player_test.dart` use the two-argument `createSession`; `playback_settings_screen_test.dart` uses `monoTheme(MonoPalette.dark)`. Upstream added settings rows above the Android language group, which left the tile just past the viewport; that test now calls `ensureVisible` before tapping.

Credential coverage (code inspection only): Simkl's new sign-in still returns a `TrackerSession` saved through the tracker account store the fork already protects on Android. Supporter state comes from platform billing. Recent watch-party rooms (room code, relay scope, name, last use) and anime mapping caches are kept in ordinary preferences; they hold no account tokens, though a saved room code is enough to rejoin that room. No new credential store was added.

Approved scope: unchanged. Fork behavior stays Android-only (including Android TV and Fire TV); everything else is upstream behavior. No migration or stored-data format change by the fork in this merge.

Rollback: reset the branch to `0ac291b56`. Upstream's own migrations (themes, Supporter, Watch Together settings) are not reversible by the fork, so test on a disposable install first.

Toolchain: the earlier Flutter install had been removed. Official Flutter 3.47.1 was reinstalled by shallow clone at `/Users/jalbertcory/Documents/code/toolchains/flutter-3.47.1` and its tag commit was checked; this is within the October 3 approval. Android Studio's JDK and the existing SDK were reused, and no new license was accepted.

Validation (Flutter 3.47.1): `flutter pub get`, plus `flutter pub get --enforce-lockfile --no-example` in `packages/wakelock_plus`, as CI does. CI quality steps passed: `dart format` (1,670 files, 0 changed), `scripts/codegen.sh --check`, `clean_translations.py --check --strict`, `ci_guard_checks.sh` (41 OK), icon consistency, analyzer guard (0 issues), and unused code/files. Full `flutter test --no-pub`: **8,554 passed, 7 skipped, 1 failed**; the failure was the language-defaults settings test described above, and after the fix that file passes (11 tests). The `guide_tab_test.dart` day-picker failures seen on 2026-11-01 did not recur. `flutter build apk --debug --target-platform android-arm64` succeeded, compiling the credential plugin, the patched downloader and the merged Kotlin players with the mpv-android AAR (SHA-256 `933f1fa810fab7572cf69e31652ce35950eca86fa19c40577a4afe74c9ce9449`). It was not installed or launched. The downloader JVM tests were not re-run.

Remote CI on PR #6 (head `518ced6e3`, 2026-11-24): Unit Tests, Code Analysis, Dependency Validation, Android JVM and Native Tests, macOS, Linux and Windows native jobs passed. Native Formatting failed on the fork's `AndroidCredentialDeviceTest.kt` (ktlint 1.5.0; it had never been ktlint-clean); fixed with the pinned ktlint, a formatting-only change (semicolon-joined statements split onto lines), and `scripts/format_native.sh` now passes locally. Server checks (govulncheck: `gorilla/websocket` and Go standard library advisories) and Website checks (Bun audit: new `@sveltejs/kit`/`adapter-static` advisories, stale `deepmerge` baseline entry) fail identically on upstream `b3d4e66da` itself; they concern upstream's relay server and website, not the app or fork code, and are left for upstream. Apple iOS/tvOS jobs were cancelled because no macOS runner was available.

Pending: Android, Android TV and Fire TV device checks of the mini player, swipe-to-minimize, track language defaults, English subtitle summary, credential recovery and downloads with upstream's new mpv-android player; Watch Together on a device (confirm the player never minimizes in a room).

## Tracker backfill v1 (MAL, AniList) — PR #7, 2026-12-03

Intent: a manual, previewed, non-destructive push of watch history from a media server to MAL or AniList. It only adds or raises progress, re-reads each entry before writing, and skips the write if the entry changed. Adds and on-hold/dropped entries are opt-in per entry. After a run is applied, the tracker's settings section shows a "Last backfill" tile (date and counts) that reopens the saved report. Design and as-built notes: `TRACKER_BACKFILL_DESIGN.md`.

Status: committed as `97ac19766` on `claude/video-tracking-sync-417064` and open for review as jalbertcory/plezy PR #7. Not merged or released. Based on fork `main` at `ed08dec3c` (upstream baseline `b3d4e66da`).

Files:
- New: `lib/services/trackers/backfill/` (capability, plan models, planner, scanner, runner, last-run store `backfill_run_store.dart`), `lib/screens/settings/tracker_backfill_screen.dart`.
- Changed, additive: `lib/models/trackers/anime_list_snapshot.dart` (normalized list `status`), `mal_client.dart` and `anilist_client.dart` (status parsing; AniList 50-entry batch read), `anime_list_tracker_base.dart`, `mal_tracker.dart`, `anilist_tracker.dart` (guarded backfill write), `tracker_settings_screen.dart` (entry and last-run tiles in the MAL and AniList account sections), `lib/providers/trackers_provider.dart` (read-only `activeUserUuid` getter).
- Tests: `test/services/trackers/backfill/` (including `backfill_run_store_test.dart`), `test/screens/settings/tracker_backfill_gate_test.dart` (platform gate and last-run tile).

Platform scope: Android only; the entry tile is gated on `defaultTargetPlatform == TargetPlatform.android`. Android TV and Fire TV pass the same gate, so they get it too; whether to keep it there is open. The new shared methods are called only from the backfill screen, so iOS, macOS, Windows, Linux and other platforms behave as before. No other platform is approved or proposed.

Compatibility: one new, additive per-profile preference, `tracker_backfill_last_<mal|anilist>` (scoped with `profileScopedPrefsKey`), holding a versioned JSON summary of the last applied run: time, the tracker username, counts, and up to 500 entry titles with their result. No credentials or tokens. It is written only after an applied run, which only Android can start; unreadable or unknown versions are ignored. It is kept when the tracker is disconnected, and the tile names the account when it differs from the connected one. No existing keys, stored data formats, migrations or dependencies change. Live scrobbling, `markWatched`, `markUnwatched`, the coordinator and the write queue are unchanged. Backfill writes are not queued for retry; a rerun retries them. The screen is not kept awake (the wakelock controller is player-owned). UI text is English only, like other fork-only screens. Rollback: remove the new files and revert the additive edits; the leftover `tracker_backfill_last_*` keys are unused and harmless, or can be deleted.

Validation, 2026-12-03, Flutter 3.47.1 on the Mac host, fabricated sessions, mocked HTTP and in-memory preferences only (rerun after the last-run summary was added):
- `flutter test --no-pub test/services/trackers/backfill test/screens/settings/tracker_backfill_gate_test.dart`: 57 passed.
- `flutter test --no-pub` (full suite): 8612 passed, 7 skipped.
- `flutter analyze --no-pub lib test`: no issues. CI-scope `dart format --set-exit-if-changed` (excluding generated files): clean. `scripts/codegen.sh --check`, `clean_translations.py --check --strict`, `scripts/ci_guard_checks.sh`, `dart_code_linter` unused code and unused files: all pass.
- On device, 2026-12-03, at Cory's explicit request: `flutter build apk --release --target-platform android-arm64` of this uncommitted tree (debug-signed, no `key.properties`; built against the Android Studio SDK because the Homebrew SDK's NDK 28.2 directory is empty and it has no CMake) installed with `adb install -r` over 2.23.0 on Cory's Pixel phone, keeping app data. Cory signed in to his own MAL account himself and ran the backfill. The saved last-run tile reported 119 written, with no failures, skips or cancellations. Logcat (filtered, auth lines excluded) showed no backfill or MAL warnings; release builds drop the backfill's debug lines, so the logs do not confirm individual writes. No credential values or stores were read.
- Pending: spot-checking the written entries on MAL itself; an AniList run; a widget test of the scan/review/apply flow, including saving the summary after apply; Android TV and Fire TV focus checks.

## Android logcat output and backfill log lines — PR #7, 2026-12-03

Intent: make Android device logs readable while debugging fork features. On the first real backfill run, logcat had ANSI colour codes, every context map was labelled `ERROR:`, and the backfill wrote nothing above debug level, so a release build gave no record of the run.

Status: committed with the backfill in `97ac19766` and open for review in jalbertcory/plezy PR #7. Not merged or released. Based on fork `main` at `ed08dec3c` (upstream baseline `b3d4e66da`).

Files:
- `lib/utils/app_logger.dart` (upstream file): new `LogcatPrinter`, used as the console printer only when `!kIsWeb && defaultTargetPlatform == TargetPlatform.android`. It prints no colours and omits the `ERROR:` label for context maps. `MemoryAwareLogPrinter` wraps a redacted context map in `LogContext`, whose text is the same redacted string, so `SimplePrinter` output and the in-app log store are unchanged.
- `lib/services/trackers/backfill/backfill_scanner.dart`, `backfill_runner.dart`: info lines `Backfill: scan finished`, `Backfill: <service> plan ready` and `Backfill: <service> applied`, with counts only (no titles). Read and write failures move from debug to warning.
- `scripts/android_logcat.sh`: follows the app's own logcat lines from now on, with an optional regex, and always drops auth-looking lines.
- `test/utils/app_logger_test.dart`: logcat printer cases plus a check that `SimplePrinter` output is unchanged.

Platform scope: Android, including Android TV and Fire TV (same gate). iOS, macOS, Windows, Linux, tvOS and web keep `SimplePrinter` output byte-for-byte. No settings, persistence or dependency change. Upstream-sync note: `app_logger.dart` now differs from upstream; re-check this on the next sync. Rollback: revert these files.

Not changed: the Plex endpoint-race logging (`lib/utils/endpoint_race.dart`, `multi_server_manager.dart`), which logs one warning per failed candidate on every relay re-probe (about eight lines every two minutes for a server reachable only by relay). That is shared upstream behavior on every platform; on 2026-12-03 Cory chose to leave it as upstream has it.

Validation, 2026-12-03, Flutter 3.47.1 on the Mac host: `test/utils/app_logger_test.dart` (including the three new printer cases), the backfill tests and the settings screen tests passed (251). Full `flutter test --no-pub`: 8615 passed, 7 skipped. `flutter analyze --no-pub lib test`: no issues. `dart format` over the CI file set (app, tests and scripts; vendored `packages/` excluded as in CI, and unchanged here): 0 changed. `scripts/codegen.sh --check`, `clean_translations.py --check --strict`, `scripts/ci_guard_checks.sh`, `dart_code_linter` unused code and unused files: pass. `scripts/android_logcat.sh` passed `bash -n`, resolved the app uid on Cory's phone and ran without error; it printed no lines because the app was idle. Pending: a rebuilt APK showing the new logcat format and backfill lines on a device.

## Server watch-state migration (Plex → Jellyfin) — PR #8, 2026-12-04

Intent: a manual, previewed, add-only copy of watched state from a Plex server to a Jellyfin server signed in to the same profile, for the signed-in user only. Each watched Plex movie or episode is marked played on Jellyfin, with Plex's last-watched date sent as `datePlayed`. Resume points and play counts are not copied. Nothing is written to Plex, and nothing on Jellyfin is ever marked unwatched. Matching is by external ids (IMDb, TMDB, TVDB) scoped by kind. Episodes match by their own ids first, then by season and episode number where the season's episode counts agree; specials match by id only. Titles with no id match but a similar title (same kind, year within one) go to a "Possible matches" section to approve or mark "Not a match"; decisions are saved. Each batch is re-read before writing, so items watched meanwhile count as already watched and removed items as gone. The screen shows progress, cancel, and a report, and keeps the last run per server pair. Design and as-built notes: `SERVER_WATCH_MIGRATION_DESIGN.md`.

Status: committed as `a4f0fb8fe` on `claude/server-watch-migration` and open for review as jalbertcory/plezy PR #8. Not merged or released. Based on fork `main` at `a918e17d1` (upstream baseline `b3d4e66da`). Not run against a real Jellyfin server yet.

Files:
- New: `lib/services/server_migration/` (models, Plex and Jellyfin row parsers, matcher, runner, store), `lib/screens/settings/server_migration_screen.dart`, `SERVER_WATCH_MIGRATION_DESIGN.md`.
- Changed, additive: `lib/services/plex_client.dart` (`fetchSectionRowsWithGuids`), `lib/services/jellyfin_client/parts/browse.dart` (`fetchItemRowsWithProviderIds`), `lib/services/jellyfin_client/parts/watch_state.dart` (`markPlayedAt`, `fetchPlayedStates`; `markWatched` now delegates to a shared `_markPlayed` and sends the same request as before), `lib/screens/settings/services_settings_screen.dart` (a "Servers" group holding the entry).
- Tests: `test/services/server_migration/` (matcher, rows, store, runner, client requests), `test/screens/settings/server_migration_screen_test.dart`.

Platform scope: Android phones and tablets only. The entry is gated by `defaultTargetPlatform == TargetPlatform.android && !PlatformDetector.isTV()`, so Android TV and Fire TV do not show it; whether to offer it there is to be decided together with backfill v1. iOS, macOS, Windows, Linux and other platforms do not show it and are not proposed. The new client methods are shared code but are called only from the migration screen; `markWatched` behavior is unchanged on every platform.

Compatibility: two new, additive per-profile preferences scoped with `profileScopedPrefsKey`: `server_migration_matches_<plexServerId>_<jellyfinServerId>` (Plex id → Jellyfin id, or empty for "Not a match") and `server_migration_last_<plexServerId>_<jellyfinServerId>` (versioned JSON summary of the last applied run: time, counts, and up to 500 titles with their result, failures first). No credentials, tokens, URLs or response bodies are stored or logged; errors are reduced to an HTTP status or error type. Unreadable or unknown data is ignored. No existing keys, stored formats, migrations or dependencies change. Targets the current Jellyfin release only (`POST /UserPlayedItems/{id}?datePlayed=`). UI text is English only, like other fork-only screens. Rollback: remove the new files and revert the additive edits; the leftover `server_migration_*` keys are unused and harmless.

Validation, 2026-12-04, Flutter 3.47.1 on the Mac host, fakes, mocked HTTP and in-memory preferences only:
- `flutter test --no-pub test/services/server_migration test/screens/settings/server_migration_screen_test.dart`: 45 passed (39 service, 6 screen).
- `flutter test --no-pub` (full suite): 8660 passed, 7 skipped.
- `flutter analyze --no-pub lib test`: no issues. CI-scope `dart format` (excluding generated files and `packages/`): 0 changed. `scripts/codegen.sh --check`, `clean_translations.py --check --strict`, `scripts/ci_guard_checks.sh`, `dart_code_linter` unused code and unused files: all pass.
- Fixed during testing: a season Jellyfin lacks is now reported as no match instead of numbering differs; title containment now needs whole words and at least half the length, so "Alien" no longer suggests "Aliens vs Predator".
- Pending: a run on Cory's phone against a real Jellyfin server once it is set up (scan, review, apply, then spot-check items in Jellyfin); a device build of this tree.

## Personal Android APKs — 2026-12-15

Committed on fork branch `codex/android-apks` as `5e723ddccfc181e687e03cc0fad9284bc056c96e`,
unreleased. Fork main `12f92321f0cd4c52f8fad527491b31c16965ddd2` merged PR #8
and matches the tree of tested `05b64ca10`. Upstream remains edde746/plezy
main `b3d4e66da12e340c8653c777f85aef5bb777ad97`.

- .github/workflows/fork-android.yml and scripts/*android_apks.py build and
  validate separate ARM32, ARM64 and x86_64 APKs to prevent incomplete ABI
  installs on Android including Android TV and Fire TV. See ANDROID_APKS.md
  and AGENTS.md. No other platforms, dependencies or runtime changes.
- No migration. Preserve the original local signer and split version offsets
  for updates. CI artifacts are for clean test installs only. Revert this
  workflow and tooling to roll back automation. No signing setup changed.
- Four host tests passed. A previous mixed APK passed apksigner and zipalign
  but failed the new ABI check as intended. A repackaged ARM64 fixture
  passed validation with a disposable signer and failed the local signer
  pin as expected. Workflow security and action pins passed. Offline pub
  resolution succeeded. The sandbox blocked Gradle socket creation and an
  existing HTTP fixture test. GitHub reported zero checks on PR #9 and no
  run for a temporary branch push trigger. Full build and artifact upload
  unverified. No deployment or device tests.
- PR #9 follow-up to `da90a637a` on the same Android-only baseline.
  Added manifest checks to scripts/android_apks.py and tests for the
  application ID, version name and Flutter ABI version offsets. Six tests,
  workflow security and pin checks passed. Reproduced rejection of the
  mixed APK despite valid alignment and signing. No signing or app changes.
- Local Flutter 3.47.1 release build passed for all three ABIs, each with
  21 aligned, architecture-checked libraries and the original certificate.
  aapt confirmed com.edde746.plezy 2.26.0, codes 1160/2160/4160. All guard
  suites passed. Commit `39c6fe7aafc7c0fc7e0b8b793dba6aba44d873fe` still
  received zero checks. Temporarily expose the APK job through ci.yml
  for manual branch validation because direct dispatch returns HTTP 404.
- Removed the temporary dispatch option from `cab73a687c585c068fe8a72c597ffe286318ad1d`.
  GitHub rejected registered workflow dispatch with HTTP 422 (Actions
  disabled for this repository), even after approved re-enablement.
  Original permissions verified. Pending GitHub review, PR run, artifact
  download and post-merge main/dispatch checks. Draft PR #9 remains open.
- Rebuilt with manifest checks. Independent NDK llvm-readelf checks passed
  for all 63 libraries (identical sets across splits), as did aapt,
  zipalign -c -P 16 4 and apksigner v2 with the pinned SHA-256. No device
  installs or release. Added the Mac command to ANDROID_APKS.md.

## Android MyAnimeList backfill progress — 2026-12-15

Draft preserved in `e227ee5c8`, hardened in `0ba833f6e32430144e6627984b37c88728ac2ebc`, pushed for [PR #10](https://github.com/jalbertcory/plezy/pull/10) against fork main `5f3584749c3e605dce695927afe23219d0a0b5b4`. Unreleased. Upstream baseline [edde746/plezy main](https://github.com/edde746/plezy/commit/b3d4e66da12e340c8653c777f85aef5bb777ad97).

- In `lib/services/trackers/` (anime_list_tracker_base, mal, backfill_runner) and the snapshot model, Android backfill now reads `num_episodes_watched` and sends `num_watched_episodes` as form data per [MAL API v2](https://myanimelist.net/apiconfig/references/api/v2). Reject malformed detail and entry data. Keep explicit zero. Skip completed and rewatching entries. On-hold, dropped and missing entries stay opt-in.
- Cross-check opted-in additions against the authenticated list because MAL can omit list status without authentication. This costs extra paginated reads. Recheck account, status, progress, rewatch state and episode total before sending. Reject reductions. Validate the PUT response without replay. Separate GET and PUT requests leave a race with concurrent edits. Re-scan after an unconfirmed write, which may have reached MAL.
- MAL preview stays serial with a one-second gap and 20-second request deadline. Retry transport failures once after two seconds. Persistent failures and HTTP errors remain visible. Phone DNS cause unverified.
- Android, Android TV and Fire TV only via the existing settings gate. Other platforms await opt-in. AniList, mapping, storage, dependencies and build pipeline unchanged. No migration. Reverting restores unsafe reads and cannot undo writes. The shared manual mark-unwatched path still reads the wrong field and can skip a reset. Live mark-watched uses status and totals, not that counter. Neither path changed.
- Fabricated HTTP regressions in `test/services/trackers/` cover the three reported counts, bad reads, authentication, retry limits, stale plans and write confirmation. Flutter 3.47.1 tracker and settings gate run passed 380 tests before the extra refresh case. Full `flutter test --no-pub` passed 8,673 with 7 skipped. The additional refresh case passed. Flutter analysis, the CI analyzer and script guards, changed-file formatting, whitespace, six APK script tests and all three local 2.26.0+160 release splits passed, including pinned signer verification. No device installation during host validation.
- Remote CI blocked. GitHub reported no checks and returned HTTP 422 (Actions disabled) for both ci.yml and fork-android.yml dispatches despite enabled repository permissions. No permissions changed.
- Android phone preview, 2026-12-15. Verified matching signing certificates and installed the ARM64 split over the previous unsplit phone build (version code 160 to 2160). Repeated the read-only comparison with the same server and libraries. All 23 previously proposed updates showed nonzero MAL progress equal to the server target and moved to Skip. Both runs matched 303 entries and left 270 unmatched, including seven likely mapping gaps outside this fix. No errors or DNS failures appeared in the filtered log. No Apply or remote writes. TV and Fire TV checks remain pending. Returning to the lower version code would be a downgrade.

### PR #10 cross-review

- Android backfill only, including Android TV and Fire TV, on the same upstream baseline. In `anime_list_snapshot.dart` and `lib/services/trackers/`, compare MAL's `updated_at` when available. The [MAL detail example](https://myanimelist.net/apiconfig/references/api/v2) omits `num_times_rewatched`, so count-only edits cannot always be observed. Backfill never sends that counter. Check cancellation and account binding between list pages and before PUT. Mock tests cover later-page matches, invalid pagination and interrupted checks.
- The runner, saved report and `tracker_backfill_screen.dart` separate unconfirmed writes from refused targets. A timeout, server error or ambiguous success after sending warrants another scan. Unsafe targets count as skipped. MAL v1 reports add two outcome names. No migration or dependency change. Older builds ignore unknown outcomes and may undercount these runs. AniList reports retain their original keys.
- Opus found no important regressions on recheck. Shared live tracking and manual actions remain outside this change. In addition to the manual reset issue above, finishing a live rewatch could send one if MAL omits a previous count. Cross-platform fixes await approval.
- Review fixes committed in `201e50a6e5d0ea7709b666c948b35fe9cef70bce` for PR #10, unreleased. Full Flutter suite passed 8,678 tests with 7 skipped. Local checks passed with 386 tracker and widget tests, Flutter and CI analysis, formatting, whitespace, script guards, six APK pipeline tests and all three release splits with the pinned signer. No device testing of this revision or real writes.

## Android episode cards missing Plex subtitles — 2026-12-16

Both fixes committed as `c4eb993fe2a58349c6e2385feb905f6ba16debb9` on `codex/android-episode-subtitles` from fork main `19d338ded65e579871230b45563bf067b1417aa8`, unreleased. Upstream baseline [edde746/plezy main](https://github.com/edde746/plezy/commit/b3d4e66da12e340c8653c777f85aef5bb777ad97).

- Plex season listings can supply codec and HDR hints without actual tracks. `lib/services/plex_mappers.dart` marks these placeholders in `lib/media/media_stream.dart`. Only `lib/widgets/android_episode_tracks.dart` filters them out. Online cards with no real streams request episode details. Cards with only hints after lookup or offline show unavailable instead of reporting no English subtitles.
- Android, including Android TV and Fire TV where episode cards appear. Horizontal TV rails, quality labels, playback and other platforms remain unchanged. Other platforms await opt-in. No dependencies, stored format changes or migration. Revert these edits to roll back.
- Observed the original symptom on a phone. Three regressions in `test/widgets/android_episode_tracks_test.dart` failed before the fix. With the fix, 134 Flutter host tests passed across episode tracks, episode cards, track preferences, quality labels, Plex mapping and media details. Flutter analysis, formatting and whitespace checks passed.
- Six APK tooling tests and all three local 2.26.0+160 splits passed, including signer verification. Updated the phone in place with the ARM64 split (code 2160) and matched the installed APK hash to the build. Against live Plex, all 11 episode cards showed audio languages and English subtitle status. Eight reported Yes and three reported Signs/songs only. File Info confirmed a forced English track on one of those three. No playback check. Android TV and Fire TV device checks remain pending.

### Forced subtitle labels — 2026-12-16

- On the same upstream baseline, Android episode cards including Android TV and Fire TV only. In `lib/widgets/android_episode_tracks.dart`, report Forced for an English track flagged or titled forced. The flag alone cannot establish dialogue coverage. Reserve Signs/songs only for explicitly labelled tracks. Show Forced and signs/songs when both types occur, with Yes taking priority for ordinary English tracks.
- No change to playback, selection, other platforms, dependencies or storage. No migration. Revert the summary and its tests to restore the previous wording.
- A fabricated Plex regression in `test/widgets/android_episode_tracks_test.dart` failed before the change and passed after. Added mixed-track checks in `test/services/android_track_preferences_test.dart`. All 135 focused Flutter tests and Flutter analysis passed.
- Formatting, whitespace, six APK tooling tests and all three locally signed 2.26.0+160 release splits passed. Installed the verified ARM64 update in place and matched its SHA-256 on the phone. Rechecked all 11 live Plex cards. The three previously marked Signs/songs only now read Forced, and the other eight retained Yes. Playback content and Android TV and Fire TV device checks remain unverified.

## Android video mini player — 2026-12-16

Committed as `4799bc5ceeb299c58613c997ecc686ede4b49fee` for draft review
on `codex/android-mini-player-layout`, unreleased. Based on fork main
`a9158893771fbf875b3987468f8bdab6d1dc51c5`. Upstream baseline
[edde746/plezy main](https://github.com/edde746/plezy/commit/b3d4e66da12e340c8653c777f85aef5bb777ad97).

- Android phones and tablets only. In `lib/widgets/android_video_mini_player.dart`,
  `lib/navigation/android_video_session.dart` and `lib/screens/video_player_screen.dart`,
  replace the title with a larger 16:9 picture. Give the video and controls
  one rounded grey outline. Move the player and dismiss its fullscreen route
  in the same frame. Reuse the browse page's safe area while system bars return.
- Android's `shared/`, `mpv/` and `exoplayer/` player code confirms the native
  container bounds. Keep the picture black until placement and playback are
  ready. Ignore stale replies and retry a failed placement once. Clip the
  whole Flutter scene around the video so cached library artwork cannot show
  through. Tap and swipe gestures still work inside the picture.
- Android TV and Fire TV compile the shared plugins but retain remote playback
  without minimization. No changes to music, system PiP, storage or dependencies.
  Other platforms await opt-in. No migration. Revert Dart and Kotlin together.
- The first phone preview exposed library art on first minimize. A layer check
  in `test/navigation/android_video_session_test.dart` failed before the clip
  fix and passed afterward. Cory confirmed the fix and approved the final
  styling on the phone. The verified ARM64 previews used fork main
  `19d338ded65e579871230b45563bf067b1417aa8`. PR #11 then landed on main.
  The mini player implementation and test diffs are identical on both bases.
- Passed 340 navigation and video player tests on the polished preview.
  All 97 Android host tests passed across the surface host, mpv and ExoPlayer.
  Gradle reported these tests up to date on the PR base.
- On the PR base the full Flutter suite passed 8,685 tests with 7 skipped.
  Formatting, icons, CI analysis, whitespace and six APK tooling tests passed.
  All three local 2.26.0+160 splits passed package, ABI,
  alignment and pinned signer checks. No APK upload or new install. Locked
  rotation, subtitle rendering and TV device checks remain pending.

## Android TV backfill remote navigation — 2026-12-16

Committed as `c28c2633a21c41f4803901784878315683a3bd35` for draft review
on `codex/android-tv-backfill-navigation`, unreleased.
Fork main `98c63df6b7082d8b8854928112ea07bbcbb3918c` uses upstream
[edde746/plezy main](https://github.com/edde746/plezy/commit/b3d4e66da12e340c8653c777f85aef5bb777ad97).

- In `lib/screens/settings/tracker_backfill_screen.dart`, give each backfill
  phase a fresh focus scope in TV mode. Start at the first result and let
  the D-pad highlight and scroll through skipped, error and unmatched rows
  and both live and saved reports. Read-only rows have no Select action.
- MyAnimeList and AniList on Android TV, Fire TV and Android devices using
  TV mode. Ordinary phone and tablet UI stays unchanged. Other platforms
  await opt-in. No changes to tracker writes, storage or dependencies.
  No migration. Revert the screen edits to roll back.
- Two Flutter widget tests reproduced lost focus after scanning and when
  opening a saved report. With the fix, all 401 tracker, backfill, list tile
  and scroll scaffold tests passed. The three cases in
  `test/screens/settings/tracker_backfill_navigation_test.dart` use fake data
  and simulated remote keys, including cancellation and scrolling offscreen.
  Flutter analysis, changed-file formatting and whitespace checks passed.
  Live Apply and physical Android TV and Fire TV remote checks remain pending.

## Android playback recovery and Plex audio changes — 2026-12-16

Implemented as `7b2a69595566d0922ddd574f9f8d9e62dae64aca` on `codex/android-playback-recovery` from fork main `98c63df6b7082d8b8854928112ea07bbcbb3918c` (PR #12). Upstream baseline remains `edde746/plezy` main `b3d4e66da12e340c8653c777f85aef5bb777ad97`. Selected behavior adapted in Flutter from the following `edde746/plezy` kmp-rewrite commits. No beta merge, dependency changes or migration.

- `13f14f3e6dc1a774cd008ab64d6bcbc40e234f82` in `lib/screens/video_player/` and `video_player_screen.dart`. A 404 after a video transcode has rendered can reopen it at the saved position with a fresh transcode ID. Share the two-attempt EOF budget, respect server stops and guard against duplicate EOF or a failed sidecar. Initial failures, direct files, downloads and live TV retain their existing policies.
- `91feb8b69c59248f570c3a367cab64bc6705318b` and `afca7914b4ea484501f481c1249bacaf8f6fda60` in the player and `lib/services/{plex_client,track_manager,playback_initialization_types}.dart`. After Plex saves a manual audio change, check the current part and selected audio against fresh metadata and follow its subtitle or Off without saving that automatic choice back. Keep explicit choices, Android language defaults and the remember-selections setting.
- `284c04c30b8914d6d66c2e2b4561bcb0a13f7674` in `lib/main.dart` and `lib/services/multi_server_manager.dart`. Retry unreachable Plex servers every 30 seconds after the initial burst while foregrounded. This can wake sleeping servers. Stop on recovery, refusal, pause or disconnect.

Scope covers Android phones, tablets, Android TV and Fire TV. Other platforms keep existing behavior and await opt-in. Revert the changes together to roll back. Existing settings and storage formats are unchanged. Unreleased. No APK upload.

Validation on Flutter 3.47.1 with mock servers and fabricated data. The full suite on the implementation commit passed 8,695 tests with 7 skipped. The final focused run passed 703 tests in `test/screens/video_player/`, `test/navigation/`, profile binding, server management, Plex requests and track selection, including a Linux host variant for the platform gate. Flutter analysis of lib and test, Dart formatting, whitespace, script and workflow guards, six APK tooling tests and all three local 2.26.0+160 APKs passed, including ABI, manifest, alignment and pinned signer checks. The three specific fixes still need live-server testing. Android TV and Fire TV device checks remain pending.

Phone installation on 2026-12-16. Rechecked all three release splits and matched the existing signer. Updated the Pixel 11 Pro Fold in place with the ARM64 build of `7b2a69595566d0922ddd574f9f8d9e62dae64aca` (2.26.0, code 2160). The installed APK SHA-256 matched the local build. Cory confirmed normal playback on the phone. This installation predates the TV backfill changes in PR #13.

[PR #14](https://github.com/jalbertcory/plezy/pull/14) incorporates fork main `f6ce8737fd692da529c40b9640dfbfbbb9fe4a37` (PR #13). Both entries survived the change log conflict. The upstream baseline, Android scope and rollback instructions above still apply.

- In `playback_reload.dart`, `playback_initialization_types.dart` and `plex_client.dart`, avoid pinning Plex’s automatic subtitle on first open and preserve burned subtitles on recovery when the native player reports Off. Explicit changes still select the requested stream even when cached metadata points to an earlier choice.
- In `plex_client.dart`, `plex_auth_service.dart` and `multi_server_manager.dart`, preserve HTTP 401 and 403 through discovery when no route succeeds. Android stops retrying rejected access. A working route still wins.
- Cross-review cleared the fixes. All 205 focused tests passed, including Android and Linux subtitle cases, switching back to a cached track and loopback Plex refusals with fabricated credentials. Flutter analysis, formatting and whitespace checks passed. The phone installation predates these fixes.

Review fixes committed as `5dd528d3ce5f3ebaff4f426dcf00ad6cef595285`. The final Flutter suite passed 8,702 tests with 7 skipped. Repository script and workflow checks passed. Rebuilt all three 2.26.0+160 splits with `scripts/android_apks.py` and verified ABI, package, alignment and pinned signer. No new install or release. Live server and physical TV checks remain pending.

## Android TV audio and subtitle pickers on Home and episode details — 2026-12-16

Committed as `07c744711da30982306b113efd9807e751344347` on
`codex/tv-episode-subtitle-picker`, unreleased.
Fork main `272e95dd55adb813b457a913676737f566a81d23` uses upstream
[edde746/plezy main](https://github.com/edde746/plezy/commit/b3d4e66da12e340c8653c777f85aef5bb777ad97).

- Online show and season details in `lib/screens/media_detail_screen.dart`
  and `lib/screens/media_detail/` show “Hold OK for details” for the focused
  episode. Short OK still plays. The strip distinguishes No subtitles from
  Off with a count. The new hint and availability labels are in English.
- `lib/screens/discover_screen.dart` and `lib/widgets/tv_spotlight_scaffold.dart`
  show the same hint on server-backed Home episode and movie cards. Probe
  on hold only. Keep Home actions and normal Continue Watching and Episode
  Action preferences. `lib/utils/media_navigation_helper.dart` passes choices
  to Play or Details for the same server copy. Play from Beginning uses them
  too. Home clears them on return from normal activation, reload or version change.
- `lib/widgets/tv_track_menu.dart`, `tv_browse_rail.dart`, `media_card.dart`
  and `media_context_menu.dart` share the Android TV picker, including Fire
  TV and Android TV mode. Labels such as Subtitles (Off) and Audio (Japanese)
  use the same selection as the picker checkmarks. Missing tracks show disabled
  No subtitles or No audio rows. Pending or unprobed sources show unavailable
  info and update as metadata arrives.
  Phone UI and offline browsing are unchanged. Other platforms await opt-in.
- `lib/services/playback_track_preview.dart` and `lib/utils/video_player_navigation.dart`
  account for chosen audio in subtitle prediction and playback.
  Pass the audio stream ID and track preferences, including explicit subtitle
  Off, for the downloaded or saved version. Refresh, version change or leaving
  detail clears picks. No new storage, picker server writes, dependencies or
  migration. Revert the edits to restore the read-only strip.
- 702 targeted Flutter tests, analysis, changed-file formatting, whitespace
  checks and six APK tooling tests passed. Simulated D-pad tests in
  `test/screens/discover_screen_test.dart` and `media_detail_screen_test.dart`
  cover both rails, current labels after reopening, loading, missing tracks, focus return,
  cancel, version changes, combined choices, Off, navigation through Details,
  Play from Beginning and track resolution with fabricated data. Also checked
  that the Apple TV Home menu stays unchanged. The earlier Home picker
  received positive user feedback. The final labels and live playback still
  need physical Valerion and Fire TV checks. No install or deployment.
- Repository CI guards passed. All three local 2.26.0+160 APKs passed
  architecture, package, alignment and pinned signer checks. Confirmed
  the Home probe and menu strings in the Valerion ARM32 APK.

## Android Home watchlists — 2026-12-16

Committed as `16c7df00ae55e860240cb6b4c070a953f15db102` for draft review on
`codex/android-home-watchlists` from fork main `29ea9da57893de5e72d8b4c7ba425a2c4d5e3038`.
Upstream baseline [edde746/plezy main](https://github.com/edde746/plezy/commit/b3d4e66da12e340c8653c777f85aef5bb777ad97).
Unreleased.

- `lib/navigation/profile_session_screen.dart` enables two in-app Home rows
  on Android phones, tablets, Android TV and Fire TV. Other platforms
  await opt-in. The system launcher shelf is unchanged.
- `lib/providers/android_home_watchlists.dart` and `discover_provider.dart`
  place Plex Watchlist and MyAnimeList Watchlist (Plan to Watch) after
  Continue Watching. Each previews up to 20 distinct library items in
  source order from the first 100 entries per list. Empty rows stay hidden.
  Home refreshes and watchlist edits can send title and ID queries only to
  visible, online servers the profile owns or administers. A timeout stops
  further checks on that server and preserves confirmed matches.
- In `lib/profiles/active_plex_token.dart`, `lib/providers/catalog_sources_provider.dart`
  and `lib/services/plex_discover_client.dart`, automatic Plex Home previews
  require the switched user and parent account to match the active profile.
  Explore keeps its existing credential policy.
- `lib/services/catalog/catalog_library_matcher.dart` shares the existing
  ID and season lookup with Home. Home checks availability afresh, excludes
  hidden libraries and uses server cards. Explore retains its session cache.
  No changes to dependencies or stored data. No migration. Revert the
  edits and corresponding tests to roll back.
- Review identified shared-server queries, Plex owner fallback, unbounded
  scans and dropped matches on timeout. Follow-up review cleared all four.
  On the phone preview base, Flutter 3.47.1 passed 404 focused host tests with fabricated accounts
  and libraries in `test/providers/{discover_provider,catalog_sources_provider}_test.dart`.
  Analysis of lib and test, formatting, whitespace, six APK tooling tests and
  all three local 2.26.0+160 split checks passed (package, ABI, alignment and
  pinned signer). Full suite, live watchlists and TV device checks pending.
- Updated the Pixel 11 Pro Fold in place on 2026-12-16 with the reviewed
  ARM64 preview, version code 2160. Verified the existing signer beforehand
  and matched the installed APK SHA-256 to the verified local build afterward.
  No upload or release.
- The phone preview used fork main `272e95dd55adb813b457a913676737f566a81d23`
  before PR #15. The PR branch includes #15 and the same watchlist changes.
  On that base 480 focused Flutter tests passed, including the Android TV
  track picker and media detail tests. Flutter analysis, changed-file
  formatting and whitespace checks passed. No new build or install on that base.

## Android household watchlists and match cache — 2026-12-16

Committed as `9e1d2cbf3fcfc70fcd3e4180da1ca52c089240e0` on
`codex/android-household-watchlist-cache` from fork main
`ca70ae41ee310c53a6de82f800a4031a0caf7234` (PR #16). Upstream baseline
`edde746/plezy` main `b3d4e66da12e340c8653c777f85aef5bb777ad97`.
Android phones, tablets, Android TV and Fire TV only. Other platforms
await opt-in. No system launcher or background worker changes.

- `lib/navigation/profile_session_screen.dart`, `lib/providers/{catalog_sources_provider,android_home_watchlists,discover_provider}.dart`
  and `lib/services/{plex_auth_service,plex_discover_client}.dart` let a
  verified Plex Home member match titles on a visible online machine owned
  by the connected account or its Plex Home administrator. The account
  resource and Home user requests verify ownership only. Watchlist
  and library requests use the member's access. Unrelated shares stay out.
- `lib/services/catalog/android_catalog_library_matcher.dart` shares Plex
  and MyAnimeList matches between Explore and Home in the existing unpinned
  API cache, scoped by profile, client, server, source and entry. Each Home
  refresh fetches current membership and publishes cached and new cards
  progressively. Recheck hits after 24 hours and misses after 30 minutes.
  Keep last confirmed cards on failed lookups for up to seven days. Server
  library changes invalidate that server. Profile changes and logout clear
  volatile rows. No dependency or schema migration. Reverting leaves unused
  cache records until cleared.
- Passed 361 Flutter tests covering Plex authentication, catalog services, Home, Explore,
  profile sessions, source binding and catalog details, plus six APK tooling
  tests. Static analysis of lib and test and whitespace checks passed.
- Personal 2.26.0+160 APKs passed all three ABI, alignment, package and
  pinned signer checks. Updated the connected Pixel 11 Pro in place and
  compared the installed APK SHA-256 with the verified ARM64 build. The
  first test build checked only direct account ownership and showed neither
  row. After matching the Home administrator as well, verified both row
  headings in order below Continue Watching. This phone validation
  predates the review fixes. No release.
- Cold restart on that phone confirmed both rows drew from the cache and
  remained visible. From household verification to first published cards,
  Plex took 1.69 s initially and 0.10 s on restart. MyAnimeList took 7.83 s
  initially and 0.37 s on restart. These are two observations on one device.

### PR #17 review

- `d9a16c94085504f719f7efe9e5050280dc0da32f` uses the current confirmed
  library IDs from `lib/providers/libraries_provider.dart` to exclude
  revoked libraries. The matcher checks which IDs and titles a cached
  result covered, protects richer results from late responses and keeps
  technical quality fields for copy selection without file parts.
- `876ae355a2738f2fd712b13f0b077179e234bd5a` restarts Home rows when the
  confirmed library set changes mid-search and drops old cards. Reordering
  alone does not restart matching. Independent code review cleared all
  four findings. Final device checks on Android, Android TV and Fire TV
  remain pending.
- The full Flutter host suite at `876ae355a` passed with 8,738 tests
  and seven skips. Analysis of lib and test, formatting, whitespace,
  six APK tooling tests and all three local signed split checks passed.
  The final APKs supersede the earlier personal test builds.

## Android full Home watchlists — 2026-12-19

Local commits `3312fa6ab999a7277d19612b3fef1e4741864dc5` (browse grid) and
`20a60e29503e9011a047de69184cc34f0e1ff924` (source routing) on
`codex/android-watchlist-browse` from fork main
`fa9b2723fd4d252f4989c6fed474970bdec37bc7`. Upstream baseline
`edde746/plezy` main `b3d4e66da12e340c8653c777f85aef5bb777ad97`. Unreleased.

- `lib/providers/{android_home_watchlists,discover_provider}.dart` and
  `lib/screens/discover_screen.dart` add View All to the existing Plex and
  MyAnimeList Home rows. On touch, tap the row heading; on TV, select the
  View All tile at the end of the row. Home keeps its local-only previews
  and current empty-row policy.
- The full screen reads the exact profile-bound catalog, including entries
  that do not match a local library. It does not query media servers to
  match the entire list. Deduplication preserves distinct MAL seasons.
  Source changes or incomplete pagination fail with an error rather than
  displaying a replacement profile or silently truncating the watchlist.
- `lib/screens/hub_detail_screen.dart` defaults to title order and displays
  the existing alphabet jump control on the right. Touch and D-pad work
  with grid and list layouts. Scope: Android phones and tablets, Android TV
  and Fire TV. Shared code keeps existing other-platform and other-hub
  behavior. No dependency, persisted data, credential, or launcher changes.
  Revert both commits and their tests to roll back.

Validation: changed-file formatting, Git whitespace, and Dart analysis of
`lib` and `test` passed. Independent host runs passed 105 Home/provider and
33 grid/alpha widget tests using fake catalogs. No real account or physical
device test, Android APK build, install, or release.
The integrated Flutter suite passed 8,748 tests with seven skipped.

### PR #18 review fixes

- In `lib/providers/android_home_watchlists.dart`, keep the original
  profile's catalog source through Home preview rebuilds. Account
  replacement, binding, disposal and loss of Plex eligibility still block
  the open loader.
- In `lib/screens/hub_detail_screen.dart` and `lib/widgets/media_card*.dart`,
  give the alphabetized list and jump bar the same row height, allowing
  for scaled titles, metadata and summaries. In
  `lib/screens/libraries/alpha_jump_bar.dart`, cancel delayed D-pad jumps
  when focus leaves the watchlist bar, including on Android TV and Fire TV.
- Only Android Home watchlists opt in. Other platforms and other hubs keep
  their existing behavior. Same upstream baseline as above. No storage or
  dependency changes. Revert this fix to restore the earlier PR behavior.
- Three new host tests in `test/providers/discover_provider_test.dart` and
  `test/screens/hub_detail_screen_test.dart` reproduced the failures on
  `c6bc2d209`. A focused run passed 167 tests after the fixes. Analysis
  of lib and test, changed-file formatting and whitespace checks passed.
- Committed as `2008987b32c73918c4d3408e678ccf9e157a5ec1`. The full
  Flutter host suite passed with 8,751 tests and seven skips. A temporary
  widget check passed all 25 combinations of five library densities and
  five text scales from 100% to 200%. Device and live-account validation
  remain pending. Unreleased.

## Android ports of five upstream fixes — 2026-12-28

Committed as `1b01c66ae6533207620497845aa1890442e81212` on
`claude/upstream-fork-porting-cedb27` from fork main `b0fd93bca`.
Unreleased. The upstream baseline stays `edde746/plezy` main
`b3d4e66da12e340c8653c777f85aef5bb777ad97`: these are targeted ports, not a
sync, and the Kotlin Multiplatform rewrite is not adopted. Scope: Android
phones and tablets, Android TV and Fire TV; the standby fix is TV only.
Other platforms keep their behavior and await opt-in. No dependency,
stored-data or migration changes. Revert the change to roll back.

- **Anime list overwrite** (upstream `c8237c3fe`).
  `lib/services/catalog/{catalog_source,mal_catalog_source,anilist_catalog_source}.dart`
  and `lib/services/trackers/anilist/anilist_client.dart` read the title's
  status before Add to Watchlist and refuse if it is already on the list
  under another status, such as Watching or Completed.
  `lib/utils/watchlist_failure.dart` shows the reason. The new string is in
  all 23 `lib/i18n` files; the translations have had no native review.
- **Older offline position** (upstream `fb2c27795`).
  `lib/services/offline_watch_sync_service.dart` drops a queued position
  when the server recorded a later play. A failed lookup still sends it.
  Unlike upstream, a retry always sends, because our own first attempt may
  have set the server's play time, and the active profile is checked again
  after the lookup.
- **Hidden libraries in Continue Watching** (upstream PR 3379 and
  `ccef2feea`). `lib/services/plex_client.dart` asks Plex only for visible
  libraries, so hidden ones no longer use up the row. It falls back to the
  old request if the library list fails or an ID is not numeric.
- **Slow Plex detail pages** (upstream `2f450bdeb`). The detail read in
  `lib/services/plex_client.dart` no longer asks Plex to open every file.
  Playback and File Info still do, so Play from a detail page now makes one
  metadata request where it could previously use the cached one.
- **Playback after TV standby** (upstream `c38f5fed5`, #3399).
  `lib/screens/video_player_screen.dart` and
  `lib/screens/video_player/{parts/lifecycle,media_controls_screen_controller,tv_background_suspend_policy}.dart`
  keep a video paused after more than 30 seconds away, on demand and live.
  Watch Together can still catch the player up. A Play Next countdown that
  was on screen still continues on return, as before.

Validation: the full Flutter host suite ran in two halves, with 8,786
passed, seven skipped and two failed. Both failures were a missing
`libsqlite3.dylib`, most likely from the halves building native assets at
once; that file's 11 tests passed when rerun alone. The analyzer, formatting,
translation, guard, icon, unused-code and unused-file checks passed.
`scripts/codegen.sh --check` passed on the commit. Tests use fake servers and
players. On 2026-12-31 `scripts/android_apks.py` built all three split APKs
from `c01ee489a`; its ABI, version, alignment and signer checks passed, as
did its six unit tests. Nothing was installed. No device, TV standby, live
Plex, MyAnimeList or AniList check has been done.

### PR #19 review fixes

Committed as `7fda29d072f81a0f066ad1fc7b963b479634942f`. Same upstream
baseline and Android scope as above, including Android TV and Fire TV.
Other platforms await opt-in. No dependency, storage or migration changes.
Revert this commit to return to the initial ports. Unreleased.

- `lib/services/offline_watch_sync_service.dart` keeps the bookmark after
  a queued watched mark and checks for changes to the local revision,
  profile and session during the lookup. `lib/media/media_server_client.dart`,
  `lib/services/plex_client.dart` and `lib/services/jellyfin_client/parts/watch_state.dart`
  read the server timestamp directly, leaving the cached item intact so
  the next sync can detect a watch on another device.
- Plex uses the available provider library IDs for Continue Watching.
  When unavailable, Home filters the unscoped result without waiting for
  a second library request. Only the detail request with On Deck
  skips file checks. Track previews still check for unavailable versions.
- `lib/services/catalog/` and `lib/services/trackers/{mal,anilist}/`
  reject malformed list status replies before adding a title. Web stays
  outside all five Android changes, including the TV lifecycle policy.
- A single Flutter run on `1120554cd` passed 8,788 tests with seven skips.
  Three new tests reproduced the rewatch, cache and stale write issues
  before the offline fixes. Afterward all 367 focused host tests passed.
  The full Flutter suite passed 8,801 tests with seven skips on the revised
  code. Dart analysis of lib and test, formatting, whitespace, generated
  files, translations, icons, unused code and files, CI guard checks and
  six APK tooling tests passed locally. GitHub showed no checks on the
  original PR head.
  The earlier split APKs predate these fixes. No new build, device test,
  live account check, installation or release.
