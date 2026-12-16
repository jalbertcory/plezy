import '../../../models/trackers/anime_ids.dart';
import '../../../models/trackers/anime_list_snapshot.dart';
import '../tracker.dart';

/// Result of a guarded backfill write.
enum BackfillWriteOutcome {
  written,

  /// MAL may have accepted the write but did not confirm it.
  unconfirmed,

  /// The target violates a write guard even though the entry is unchanged.
  unsafeTarget,

  /// The entry changed after planning, so the write was skipped.
  entryChanged,

  /// The tracker's account was disconnected or switched after planning.
  accountChanged,

  /// The service no longer returns the anime.
  notFound,
}

/// A series-progress tracker (MAL, AniList) the tracker backfill can read and
/// write. Backfill writes only add or raise progress, and only when the list
/// entry still matches what the plan was built from. Live scrobbling never
/// calls these methods.
abstract interface class BackfillSeriesTracker implements Tracker {
  /// The tracker's entry id for [anime], or null when the mapping has none.
  int? animeId(AnimeIds? anime);

  /// Anime per read request; 1 when the service has no batch read.
  int get backfillReadBatchSize;

  /// Minimum spacing between requests the backfill sends to this service.
  Duration get backfillRequestInterval;

  /// Fresh (uncached) list entries for [animeIds], at most
  /// [backfillReadBatchSize] per call. An id missing from the result is one the
  /// service does not know. Throws when a request fails or no account is bound.
  Future<Map<int, AnimeListSnapshot>> readBackfillEntries(List<int> animeIds);

  /// Re-read [animeId] and write [progress] and the matching status (completed
  /// or watching) only when the account is still [binding] and the entry still
  /// matches [expected] in status, progress and rewatch state. No other entry
  /// field changes. MAL uses [waitForNextRead] between list pages and
  /// [checkActive] to stop on cancellation or account changes before sending.
  /// A write that may have landed returns [BackfillWriteOutcome.unconfirmed].
  Future<BackfillWriteOutcome> writeBackfillProgress({
    required Object binding,
    required int animeId,
    required AnimeListSnapshot expected,
    required int progress,
    required bool completed,
    void Function()? checkActive,
    Future<void> Function()? waitForNextRead,
  });
}

/// Whether two snapshots describe the same list entry state for the backfill's
/// precondition check. The episode total is not part of the entry.
bool sameBackfillEntry(AnimeListSnapshot a, AnimeListSnapshot b) =>
    a.status == b.status && a.progress == b.progress && a.rewatching == b.rewatching;
