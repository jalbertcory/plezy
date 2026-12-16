import '../../models/trackers/anime_ids.dart';
import '../../models/trackers/anime_list_snapshot.dart';
import '../../models/trackers/tracker_context.dart';
import '../../utils/app_logger.dart';
import 'backfill/backfill_series_tracker.dart';
import 'future_coalescer.dart';
import 'tracker.dart';
import 'tracker_id_resolver.dart';

mixin AnimeListTrackerBase<TClient extends DisposableTrackerClient> on TrackerBase, ClientBackedTracker<TClient>
    implements TrackerRatingSource, SeriesProgressTracker, BackfillSeriesTracker {
  final KeyedFutureCache<int, AnimeListSnapshot?> _listSnapshotLoads = KeyedFutureCache();

  @override
  bool get needsFribb => true;

  String get logLabel;

  @override
  int? animeId(AnimeIds? anime);
  Future<AnimeListSnapshot?> loadAnimeListSnapshot(TClient client, int animeId);

  /// Both the Android backfill preview and its pre-write check use this read.
  Future<AnimeListSnapshot?> loadBackfillSnapshot(
    TClient client,
    int animeId, {
    Future<void> Function()? beforeNextRead,
  }) => loadAnimeListSnapshot(client, animeId);

  /// Write watched progress to the service.
  ///
  /// [rewatching] means the write must represent an in-progress rewatch
  /// instead of a first watch. [rewatchCount] is the absolute finished-rewatch
  /// count to record and is non-null only when this write completes a rewatch.
  Future<void> saveAnimeProgress(
    TClient client, {
    required int animeId,
    required int progress,
    required bool completed,
    required bool rewatching,
    int? rewatchCount,
  });
  Future<void> setAnimeRating(TClient client, int animeId, int score);
  Future<int?> loadAnimeRating(TClient client, int animeId);

  void clearAnimeListTrackerCache() {
    _listSnapshotLoads.clear();
  }

  @override
  Object? seriesEntryId(TrackerContext ctx) => animeId(ctx.anime);

  /// A movie entry is a single unit; an episode claims the mapped anime progress
  /// when Fribb defined that scope, else its own episode number.
  @override
  int? seriesProgress(TrackerContext ctx) => ctx.isMovie ? 1 : (ctx.animeProgress ?? ctx.episodeNumber);

  /// [watchedAt] is ignored: a list entry stores a progress counter, not dated
  /// plays, so a replayed write is indistinguishable from a fresh one.
  ///
  /// Rewatch state is preserved rather than stomped back to watching (issue
  /// #2026): an entry the user set to rewatching stays a rewatch until it
  /// completes, and new progress on a completed entry starts a rewatch.
  /// Completing a rewatch records the bumped rewatch count as an absolute
  /// value from the snapshot, so a replayed completion writes the same count
  /// instead of incrementing again.
  @override
  Future<void> markWatched(TrackerContext ctx, {DateTime? watchedAt}) async {
    final activeClient = client;
    final id = animeId(ctx.anime);
    if (activeClient == null || id == null) return;

    final progress = seriesProgress(ctx);
    if (progress == null || progress <= 0) return;

    final snapshot = await _listSnapshot(activeClient, id);
    // The total is only comparable when Fribb mapped this playback into the
    // anime's own episode space; a local episode number says nothing about
    // the mapped entry's total. Movies complete in a single unit.
    final total = ctx.isMovie || ctx.animeProgress == null ? null : snapshot?.episodeCount;
    final watched = total != null && progress > total ? total : progress;
    final completed = ctx.isMovie || (total != null && progress >= total);

    final rewatching = !completed && snapshot != null && (snapshot.rewatching || snapshot.completed);
    final rewatchCount = completed && (snapshot?.rewatching ?? false) ? snapshot!.rewatchCount + 1 : null;

    await saveAnimeProgress(
      activeClient,
      animeId: id,
      progress: watched,
      completed: completed,
      rewatching: rewatching,
      rewatchCount: rewatchCount,
    );
    // The write changed the very fields the snapshot feeds back into the next
    // write (status, rewatching, rewatch count), so keeping it would replay
    // this decision on stale state — e.g. bumping the rewatch count again. A
    // failed write throws above this line and keeps the snapshot for a retry.
    _listSnapshotLoads.remove(id);
  }

  /// Unwatching is a progress write, never a removal: the list entry carries
  /// dates, score, tags and rewatch history that Plezy cannot restore (issue
  /// #2424). A completed entry is left alone — it is a finished record, and new
  /// progress on it becomes a rewatch through [markWatched]. An in-progress
  /// entry goes back to zero and keeps its rewatch flag.
  ///
  /// Skipped entirely when the snapshot is unavailable: a blind reset is the
  /// one write that could destroy state, so a failed read means no write.
  @override
  Future<void> markUnwatched(TrackerContext ctx) async {
    final activeClient = client;
    final id = animeId(ctx.anime);
    if (activeClient == null || id == null) return;

    final snapshot = await _listSnapshot(activeClient, id);
    if (snapshot == null || snapshot.progress == 0) return;
    // MAL keeps status=completed through a rewatch and flags is_rewatching, so
    // the flag decides whether the entry is a finished record or in progress.
    if (snapshot.completed && !snapshot.rewatching) return;

    await saveAnimeProgress(activeClient, animeId: id, progress: 0, completed: false, rewatching: snapshot.rewatching);
    // Same keep-on-failure contract as [markWatched]. Ratings skip this: the
    // snapshot carries no rating field, so [setAnimeRating] changes nothing
    // the cache mirrors.
    _listSnapshotLoads.remove(id);
  }

  /// One snapshot request per anime. Services with a batch read override this
  /// together with [backfillReadBatchSize].
  @override
  Future<Map<int, AnimeListSnapshot>> readBackfillEntries(List<int> animeIds) async {
    final activeClient = client;
    if (activeClient == null) throw StateError('$logLabel: no account bound');
    final out = <int, AnimeListSnapshot>{};
    for (final id in animeIds) {
      final snapshot = await loadBackfillSnapshot(activeClient, id);
      if (snapshot != null) out[id] = snapshot;
    }
    return out;
  }

  /// The backfill's guarded write. Unlike [markWatched] it never starts or
  /// finishes a rewatch and never lowers progress: the planner only asks for a
  /// raise, and the fresh read here rejects the write if anything moved since.
  @override
  Future<BackfillWriteOutcome> writeBackfillProgress({
    required Object binding,
    required int animeId,
    required AnimeListSnapshot expected,
    required int progress,
    required bool completed,
    void Function()? checkActive,
    Future<void> Function()? waitForNextRead,
  }) async {
    final activeClient = client;
    if (activeClient == null || !identical(activeClient, binding)) return BackfillWriteOutcome.accountChanged;

    Future<void> beforeNextRead() async {
      checkActive?.call();
      await (waitForNextRead?.call() ?? Future<void>.delayed(backfillRequestInterval));
      checkActive?.call();
    }

    final current = await loadBackfillSnapshot(
      activeClient,
      animeId,
      beforeNextRead: expected.isOnList ? null : beforeNextRead,
    );
    checkActive?.call();
    if (!identical(client, binding)) return BackfillWriteOutcome.accountChanged;
    if (current == null) return BackfillWriteOutcome.notFound;
    if (!sameBackfillEntry(current, expected)) return BackfillWriteOutcome.entryChanged;

    final blocked = blockedBackfillReason(current, expected, progress);
    if (blocked != null) return blocked;
    final outcome = await saveBackfillProgress(activeClient, animeId, progress, completed);
    _listSnapshotLoads.remove(animeId);
    return outcome;
  }

  BackfillWriteOutcome? blockedBackfillReason(AnimeListSnapshot current, AnimeListSnapshot expected, int progress) =>
      null;

  Future<BackfillWriteOutcome> saveBackfillProgress(TClient client, int animeId, int progress, bool completed) async {
    await saveAnimeProgress(client, animeId: animeId, progress: progress, completed: completed, rewatching: false);
    return BackfillWriteOutcome.written;
  }

  @override
  Future<void> rate(TrackerRatingContext ctx, int score) async {
    final (activeClient, id) = _ratingTarget(ctx);
    await setAnimeRating(activeClient, id, score.clamp(1, 10).toInt());
  }

  @override
  Future<void> clearRating(TrackerRatingContext ctx) async {
    final (activeClient, id) = _ratingTarget(ctx);
    await setAnimeRating(activeClient, id, 0);
  }

  @override
  Future<int?> getRating(TrackerRatingContext ctx) async {
    final (activeClient, id) = _ratingTarget(ctx);
    return loadAnimeRating(activeClient, id);
  }

  (TClient, int) _ratingTarget(TrackerRatingContext ctx) {
    final activeClient = client;
    final id = animeId(ctx.ids.anime);
    if (activeClient == null || id == null) throw TrackerRatingUnavailableException(logLabel);
    return (activeClient, id);
  }

  Future<AnimeListSnapshot?> _listSnapshot(TClient activeClient, int id) => _listSnapshotLoads
      .run(
        id,
        () => loadAnimeListSnapshot(activeClient, id),
        onError: (e) => appLogger.d('$logLabel: failed to fetch anime list snapshot ($name=$id)', error: e),
      )
      .catchError((Object _) => null);
}
