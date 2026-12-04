# Tracker backfill — design

Status: v1 (MAL and AniList) implemented as a local, uncommitted draft on `claude/video-tracking-sync-417064`, written 2026-12-03 against fork `main` at `ed08dec3c`. Trakt and Simkl (v2) are design only. Sections marked **v1 as built** describe the code; the rest is the design for later phases.

## Goal

Push the watch history a media server already holds (Plex first; Jellyfin works through the same `MediaServerClient` interface) to the trackers a Plezy profile has connected. Tracker lists that were maintained by hand must not be damaged.

The backfill is a manual, repeatable operation you start yourself. It is not a background sync and it only writes to trackers. Nothing is read back into the server.

## Non-goals

- Tracker → server sync, and server → server migration (a separate design).
- Continuous sync. Live playback, manual marks and offline replay already reach trackers through `TrackerCoordinator`.
- Ratings, watchlists and resume positions.
- Any change to live tracker behaviour. The existing write paths stay the same.

## Principles

1. **Preview before writing.** Every run builds a plan, shows it, and writes only after you confirm it.
2. **Never destroy.** A backfill only adds or raises. It never removes history, lowers progress, deletes an entry, or changes a score, dates, the rewatch count or a status you chose (dropped, on hold) unless you opt in per entry.
3. **Repeatable by construction.** Planning re-reads tracker state each time, so a second run plans only what is still missing. No run checkpoint is needed.
4. **Recheck at write time.** A series write re-reads the entry right before writing. If the entry changed since planning, the write is skipped and reported.

## Flow

Select → Scan → Resolve → Read tracker state → Plan → Review → Apply → Report

### 1. Select

**v1 as built.** The backfill is started from one tracker's account section in tracker settings ("Backfill from server", MAL and AniList only). The screen picks:
- a source server, when the profile has more than one;
- movie and show libraries, defaulting to those the tracker's library filter allows (`shouldScrobbleForLibrary`).

It needs only a connected account. It does not check `canWriteWatched`, because that flag is about live scrobbling settings, not a manual run.

### 2. Scan the source

**v1 as built** (`BackfillScanner`, read-only):
- Pages through each library with `fetchLibraryPagedContent` (page size 200, via `drainPages`).
- Movies: keeps `isWatched`.
- Shows: keeps `viewedLeafCount > 0`, then calls `fetchPlayableDescendants(show)` and keeps watched episodes with a season and episode number.
- Items still in progress are ignored.

`lastViewedAt` is not recorded in v1; only the history trackers (v2) need it.

### 3. Resolve IDs

**v1 as built.** One `TrackerIdResolver` for the whole scan, so show IDs are cached across episodes. It is the same Fribb and Anime-Lists path live playback uses, with `includeAnimeProgress: false` (no per-episode progress lookups).

Items that cannot be resolved go into an **Unmatched** list. That list usually points to a library matching problem on the server.

Target progress per list entry follows the existing container rule (`_ManualSeriesProgress`): the highest mapped anime episode number, else the count of watched episodes. Example: Plex has episodes 1, 2 and 5 watched and they map to anime episodes 1, 2 and 5, so the target is 5. Seasons that map to different entries become separate rows, labelled "(S2)" or "(Specials)".

### 4. Read tracker state

**v1 as built.** Each tracker is read once per run, before planning, paced per service:

| Tracker | Read | Pacing |
|---|---|---|
| MAL | `getAnimeListSnapshot`, one request per entry | 1 s between requests |
| AniList | new `getAnimeListSnapshots`: one `Page(media(id_in:))` query for up to 50 entries | 2 s between requests |

`AnimeListSnapshot` gained a normalized `status` (`planning`, `watching`, `completed`, `onHold`, `dropped`, `other`; null when the anime is not on the list). Only the backfill reads it.

Design for v2:

| Tracker | Read |
|---|---|
| Trakt | `GET /sync/watched/movies` and `/sync/watched/shows` (new client methods) |
| Simkl | `/sync/all-items/{type}/{status}` (`getAllItems` exists; episode fields need checking) |
| MDBList | No read; excluded |

### 5. Plan

**v1 as built** (`planBackfillEntry`, pure). Given target T, current progress P and the entry's episode total N (if known). Progress to write is T capped at N; it completes when it reaches N. A movie writes progress 1, completed.

| Current entry | Result | Selected by default |
|---|---|---|
| Not on list | **Add** | No |
| `plan_to_watch` | **Update** to watching or completed | Yes |
| `watching`, P < T, or reaching N | **Update** | Yes |
| Any status where writing would lower progress | Skip (up to date) | — |
| `completed` | Skip. Never starts a rewatch. | — |
| Rewatching (MAL `is_rewatching`, AniList `REPEATING`) | Skip | — |
| Unrecognized status | Skip | — |
| `on_hold` / `dropped` that would be raised | **Conflict** | No |
| Not returned by the service / read failed | Error | — |

Design for v2, history trackers (Trakt, Simkl), per movie or episode: skip anything already in the watched set; otherwise add with `watched_at` = `lastViewedAt`. Nothing is ever removed.

### 6. Review

**v1 as built.** The review says that nothing has been written yet. Groups: Update, Add to list, On hold or dropped (conflicts), Skip, Errors, Unmatched. Writable groups have a select-all and a checkbox per entry; only Updates start selected. "Apply N changes" shows a time estimate and asks for confirmation.

### 7. Apply

**v1 as built** (`BackfillRunner.apply`). The coordinator is not used and not changed:
- **Guarded write.** `BackfillSeriesTracker.writeBackfillProgress` (MAL and AniList, via the shared anime-list base) checks the account is still the one the plan was read from, re-reads the entry uncached, and writes only if status, progress and rewatch state still match the plan. It writes progress and status (MAL form fields `num_watched_episodes` and `status`; AniList `progress` and `status`) and nothing else. `markWatched` and `markUnwatched` are unchanged.
- **Pacing.** One entry at a time, twice the service's read interval between writes (each write is a read plus a write).
- **Cancellation.** Cancel stops between writes; the rest are reported as cancelled. A disconnect, rebind or profile switch changes the tracker's account binding, which stops the run and reports the rest as "account changed".
- **No retry queue.** A failed write is reported. Running the backfill again re-plans and retries it. This keeps backfill writes out of the persisted live-write queue.
- **Lifecycle.** The run happens in a foreground screen. Back during a scan or write cancels it instead of leaving; closing the screen also cancels. The screen is not kept awake: `wakelock_controller` is owned by the player, so sharing it would need a design change. Long runs may need the device's screen timeout raised.

Design for v2: dated history writes in batches of 100, at most one per second, for Trakt and Simkl.

### 8. Report

**v1 as built.** Counts and per-entry lists for: written, changed since planning, account changed, not found, failed (with the error) and cancelled. It notes that a rerun plans only what is still missing.

**Last run (v1 as built).** After every applied run, including a cancelled or partial one, the report is saved per profile and tracker (`BackfillRunStore`, preference `tracker_backfill_last_<service>` via `profileScopedPrefsKey`). It is versioned JSON: finish time, tracker username, counts by result, and up to 500 entries (title, result, progress, completed, error). A cancelled scan saves nothing, because nothing was written. Under "Backfill from server", a "Last backfill: <date>" tile shows counts such as "12 written · 1 failed · 2 skipped" and opens the saved report, rendered by the same code as the live report. The tile names the account when it differs from the connected one. The record is kept when the tracker is disconnected.

## Code layout

**v1 as built.** New files:
- `lib/services/trackers/backfill/backfill_series_tracker.dart`: the `BackfillSeriesTracker` capability and the write outcome.
- `lib/services/trackers/backfill/backfill_plan.dart`: plan, report, progress and cancel models.
- `lib/services/trackers/backfill/backfill_planner.dart`: the plan rules (pure).
- `lib/services/trackers/backfill/backfill_scanner.dart`: source scan.
- `lib/services/trackers/backfill/backfill_runner.dart`: paced read and apply.
- `lib/services/trackers/backfill/backfill_run_store.dart`: the saved last-run summary.
- `lib/screens/settings/tracker_backfill_screen.dart`: the screen and its Android-only entry tile.

Additive changes to shared code:
- `anime_list_snapshot.dart`: the `status` field.
- `mal_client.dart`, `anilist_client.dart`: status parsing; AniList batch read.
- `anime_list_tracker_base.dart`, `mal_tracker.dart`, `anilist_tracker.dart`: implement `BackfillSeriesTracker`.
- `tracker_settings_screen.dart`: MAL and AniList account sections get the entry and last-run tiles.
- `trackers_provider.dart`: a read-only `activeUserUuid` getter for the profile-scoped key.

## Platform scope

Android only, per `AGENTS.md`. The entry tile appears only when `defaultTargetPlatform == TargetPlatform.android`. Android TV and Fire TV run the same check, so they get the tile too; that is still an open question (a long review list is awkward with a remote).

The new methods exist on every platform but are called only from the backfill screen. Behaviour on other platforms is unchanged. The only new stored data is the additive last-run preference above; no existing keys, formats or dependencies change. UI text is English only for now.

## Testing

**v1, run 2026-12-03** (Flutter 3.47.1, host only, fabricated sessions and mocked HTTP):
- `test/services/trackers/backfill/backfill_planner_test.dart`: the series rule table, defaults, movies, errors.
- `test/services/trackers/backfill/backfill_scanner_test.dart`: fake server and resolver; watched filtering, mapped-episode target, count fallback, per-season split, unmatched, cancellation.
- `test/services/trackers/backfill/backfill_runner_test.dart`: batching and pacing, read failures, account switch during read and apply, changed entries, failed writes, cancellation.
- `test/services/trackers/backfill/backfill_tracker_writes_test.dart`: MAL and AniList status parsing, AniList batch read, the exact write payloads, and no write when the entry or account changed.
- `test/services/trackers/backfill/backfill_run_store_test.dart`: record from report, the 500-item cap, save/load per profile and tracker, unreadable data.
- `test/screens/settings/tracker_backfill_gate_test.dart`: the tile shows on Android only; the last-run tile's date, counts and reopened report; the account note.

Not yet done: the screen's scan/review/apply widget flow (including saving after apply), and an on-device check in the disposable emulator with fabricated accounts.

## Phasing

1. **v1 (implemented, uncommitted):** MAL and AniList from Plex.
2. **v2:** Trakt and Simkl history with dated plays.
3. **Later:** MDBList, Jellyfin as the source (works through the interface, untested), in-progress items.

## Open questions

1. **Android TV and Fire TV:** keep the tile there, or phones and tablets only?
2. **History dates (v2):** last-viewed date (proposed), the time of the run, or the service's "unknown date"?
3. **Gaps:** keep "highest episode watched" (built), or count only up to the first unwatched episode?
4. **Keep-awake:** add a backfill-owned wakelock, or leave long runs to the device's screen timeout?

Settled for v1: adds and conflicts are always planned but never selected by default; you opt in per entry.
