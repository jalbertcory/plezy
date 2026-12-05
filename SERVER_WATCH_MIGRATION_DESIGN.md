# Server watch-state migration (Plex → Jellyfin) — design

Status: v1 implemented on branch `claude/server-watch-migration` (uncommitted), written 2026-12-04 against fork `main` at `a918e17d1`. It has been tested only with unit and widget tests against fakes and mocked HTTP, because no Jellyfin server exists yet. Cory reviewed the first draft on 2026-12-04, and his decisions are recorded below.

## Goal

Line up a Jellyfin server's **watched state** with a Plex server's, for the user signed in to each server in the same Plezy profile. This supports moving off Plex. Running it again later picks up anything watched on Plex since the last run.

It is a manual operation: choose what to copy, scan, review, apply. It never writes to Plex.

## Decisions (Cory, 2026-12-04)

- **Newest Jellyfin only.** There is no fallback for older servers.
- **Watched state only.** No resume points and no play counts. When Plex knows when an item was last watched, that date is copied as the Jellyfin played date.
- **Signed-in user only.** The migration reads from the Plex user and writes to the Jellyfin user that the profile is signed in as.
- **Possible matches.** A title that cannot be matched by id, but has a similarly named title on Jellyfin, is listed for you to approve or reject.
- **Target state.** The first run targets a new Jellyfin server with no history. The only safety requirement is that Plex's watch history is never touched.

## Non-goals

- Continuous or two-way sync. Jellyfin → Plex, and Emby as the target.
- Resume points, play counts, ratings, favorites, playlists and collections.
- Music, photos, home videos and live TV. Only movies and TV episodes are copied.
- Other Plex Home users or other Jellyfin users.

## Principles

1. **Preview, then apply.** Nothing is written until you confirm the plan.
2. **Only add.** The migration only marks items watched. It never marks anything unwatched, and it never changes an item Jellyfin already has as watched.
3. **Match by id, or by your approval.** Automatic matches need a shared TMDB, TVDB or IMDb id. A title-only match happens only when you approve it.
4. **Repeatable.** A rerun plans only items that are still unwatched on Jellyfin. Approved matches are remembered, so you approve each one once.
5. **The source is read-only.** Every Plex request in this feature is a GET.

## Flow

### 1. Select

The entry is in the services settings screen, in a **Servers** group below the trackers: **Copy watch history between servers**. It opens a screen where you pick:

- a Plex source and a Jellyfin target from the profile's online servers;
- the source libraries to copy, with movie and show libraries ticked.

The screen shows each server by name. It does not name the signed-in user, because the Plex client does not keep a user name.

### 2. Scan Plex

Each library is paged with `/library/sections/{id}/all?type=N&includeGuids=1`, using 1 = movies, 2 = shows and 4 = episodes. This reads ids and watched state in bulk, with no per-item requests. The ids come from the `Guid` array, with the legacy scalar `guid` filling gaps, as in `fetchExternalIds`.

The scan keeps every show and episode, watched or not, because unwatched episodes are needed for the per-season episode counts in the numbering check. For movies, only watched ones are kept.

This needs a new read-only method, `PlexClient.fetchSectionRowsWithGuids`.

### 3. Index Jellyfin

Every movie, show and mixed library on the target server is indexed; there is no target library choice. The same title can be in a 4K library and an HD library, and a mixed library can hold movies and shows.

The index pages through `/Items?ParentId={lib}&Recursive=true&IncludeItemTypes=Movie,Series,Episode&Fields=ProviderIds&EnableUserData=true`.

This needs a new read-only method, `JellyfinClient.fetchItemRowsWithProviderIds`.

### 4. Match

All matching is in `migration_matcher.dart`, as pure functions.

- **Movies and shows match by id within their kind.** IDs are tried in the order IMDb, then TMDB, then TVDB, and the first id kind with any match decides. A movie never matches a show, because TMDB movie and TV ids are separate number spaces.
  - When several Jellyfin items share that id (4K and HD copies), all of them are written.
  - When several Plex items map to one Jellyfin item, it is marked watched if any of them was watched, using the latest date.
- **Episodes match only within a matched show pair.** This avoids cross-show mistakes from bad episode ids. Inside the pair, the rules run in order:
  1. The episode's own TVDB or IMDb id.
  2. The same season and episode number, but only for a season that has the same number of episodes on both servers. A season whose counts differ is reported as **Numbering differs**, and its episodes are not written. Anime with absolute order on one server and seasons on the other lands here. A season Jellyfin does not have at all is reported as no match.
  3. **Specials** (season 0) match only by rule 1.
- **Possible matches:** for each Plex movie or show that has something watched but no id match, Plezy suggests up to three unmatched Jellyfin titles of the same kind.
  - A suggestion's normalized title must be similar: case, accents, punctuation and a leading "The", "A" or "An" are ignored, and "&" reads as "and". It must be identical; or one title contains the other as whole words, with the shorter at least half as long ("Office" and "The Office (US)", but not "Alien" and "Aliens vs Predator"); or have a character-bigram similarity of 0.8 or more.
  - Jellyfin titles already matched by id are not suggested.
  - The years must be within one of each other, when both are known.
  - You pick one suggestion or "Not a match". A show you approve is then matched episode by episode, as above.
- **Remembered approvals:** an approval or a "Not a match" is saved per profile and per server pair, so a rerun uses it. An approval whose Jellyfin item is gone is dropped at the next scan. An approval for a Plex title that was not scanned this time (for example, its library was unticked) is kept.

### 5. Plan

| Plex | Jellyfin | Action |
| --- | --- | --- |
| watched | not watched | **mark watched**, with Plex's last-watched date when known |
| watched | watched | none (counted as "already watched") |
| not watched | any | none |

The plan groups:

- **Movies to mark watched.**
- **Movies** have a checkbox each and a "Select all".
- **Episodes to mark watched**, grouped by show, with one checkbox per show.
- **Possible matches**, waiting for your decision.
- **Not copied**: titles with no match, titles you marked "Not a match", and seasons whose numbering differs, each with a reason and a count of watched items.
- **Already watched on Jellyfin**: a count only.

Changing a decision in Possible matches rebuilds the plan straight away. The plan is a pure function of the two scans and your approvals.

### 6. Apply

Writes go out one item at a time, up to four in flight, with `POST /UserPlayedItems/{id}?datePlayed=<Plex date>`. This is Jellyfin's own mark-played route. `markWatched` already uses it, together with its existing rule that clears a resume point left behind.

Before writing, each batch of up to 50 targets is read again with `/Items?Ids=…`. Any item already marked played is skipped as **already watched**, and one Jellyfin no longer has as **gone**. If that read fails, the batch is reported failed and nothing in it is written. You can cancel between items; the rest are reported as cancelled. Errors are reported as a status code or an error type, never a URL.

Writes go to movie and episode rows only. Jellyfin rolls up the season and series state itself.

### 7. Report

The run record keeps the counts and up to 500 titles, failures first. It is saved per profile and per source and target pair, even if the screen was closed during the run. The copy screen shows "Last copy: date" with "N marked watched · K failed · S skipped" for the chosen pair, and opens the saved report.

## Code layout

- `lib/services/server_migration/`:
  - `migration_models.dart`: rows, plans, actions and results.
  - `migration_rows.dart`: parsers from Plex and Jellyfin JSON.
  - `migration_matcher.dart`: matching, similarity and the numbering check.
  - `migration_runner.dart`: scan, plan and apply, with cancel and progress.
  - `migration_store.dart`: approvals and the last run.
- `lib/screens/settings/server_migration_screen.dart`.
- Additive client methods:
  - `PlexClient.fetchSectionRowsWithGuids`.
  - Jellyfin: `fetchItemRowsWithProviderIds`, `fetchPlayedStates` and `markPlayedAt`.
  - `markWatched` now delegates to the same private helper, and its behavior is unchanged.

## Platform scope

- **Android phones and tablets.** The entry is shown when `defaultTargetPlatform == TargetPlatform.android && !PlatformDetector.isTV()`.
- **Android TV and Fire TV:** hidden. The review list is a long touch list, and the decision is pending, together with backfill v1.
- **macOS, Windows, iOS, Linux, tvOS and web:** not included, and they need Cory's approval.
- The client methods are additive, shared Dart code that only the Android-gated screen calls.
- Storage: two new per-profile preference keys, for approvals and the last run. No existing format changes.

## Testing

Run on 2026-12-04, Flutter 3.47.1 on the Mac host, fabricated data only:

- `test/services/server_migration/`:
  - `migration_matcher_test.dart`: the id order, kind scoping, copies and merges, episodes inside show pairs only, the per-season count check, specials, ignored unwatched shows, suggestions, approvals, rejections, stale approvals and title similarity.
  - `migration_rows_test.dart`: the Plex and Jellyfin parsers.
  - `migration_runner_test.dart`: paging, cancel during the scan, target de-duplication, apply with rechecks, already watched, gone, failures, a failed recheck, cancel, and concurrency.
  - `migration_store_test.dart`: approval and run round trips, unreadable data, and the 500-item cap.
  - `migration_client_requests_test.dart`: request shapes for the new client methods against mocked HTTP, and that `markWatched` still sends no date.
- `test/screens/settings/server_migration_screen_test.dart`: the Android-only entry, setup, scan → approve → apply → report, "Not a match", the last copy, and the summary.

Pending, until a Jellyfin server exists:

1. Sign in to Plex and Jellyfin in one profile on the phone.
2. Run the copy.
3. Check the result in Jellyfin's web UI.
4. Rerun and expect an empty plan.
5. Follow it with `scripts/android_logcat.sh 'Migration:'`.

## Later

- Jellyfin → Plex, while both servers are in use.
- Emby as a target.
- Jellyfin as a tracker-backfill source.
- Approving a numbering-differs season by hand, with an offset.
