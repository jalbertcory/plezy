import '../../../models/trackers/anime_list_snapshot.dart';
import 'backfill_plan.dart';

/// Decide what the backfill does with one list entry. Pure: no I/O.
///
/// The backfill only adds or raises. It never lowers progress, never starts or
/// ends a rewatch, never touches a completed entry, and leaves on-hold and
/// dropped entries as conflicts for the user to opt into.
///
/// [snapshot] is the entry as read at planning; null when the service did not
/// return the anime. [readError] marks a failed read.
BackfillEntry planBackfillEntry(BackfillSource source, AnimeListSnapshot? snapshot, {Object? readError}) {
  if (readError != null) {
    return BackfillEntry(
      source: source,
      before: null,
      reason: BackfillReason.readFailed,
      progress: 0,
      completes: false,
      error: '$readError',
    );
  }
  if (snapshot == null) {
    return BackfillEntry(source: source, before: null, reason: BackfillReason.notFound, progress: 0, completes: false);
  }

  // A movie is one unit. For a series, the total is the mapped entry's own
  // episode count; progress past it is capped there, and reaching it completes.
  final total = source.isMovie ? null : snapshot.episodeCount;
  final progress = source.isMovie ? 1 : (total != null && source.target > total ? total : source.target);
  final completes = source.isMovie || (total != null && progress >= total);

  BackfillEntry entry(BackfillReason reason) =>
      BackfillEntry(source: source, before: snapshot, reason: reason, progress: progress, completes: completes);

  final status = snapshot.status;
  if (status == null) return entry(BackfillReason.notOnList);
  if (snapshot.rewatching) return entry(BackfillReason.rewatching);
  if (status == AnimeListStatus.completed) return entry(BackfillReason.alreadyCompleted);
  if (status == AnimeListStatus.other) return entry(BackfillReason.unknownStatus);
  // Writing would lower the entry's progress.
  if (progress < snapshot.progress) return entry(BackfillReason.upToDate);

  final raisesProgress = progress > snapshot.progress;
  final raises = raisesProgress || completes;
  return switch (status) {
    AnimeListStatus.planning => entry(BackfillReason.planned),
    AnimeListStatus.watching =>
      raisesProgress
          ? entry(BackfillReason.behind)
          : completes
          ? entry(BackfillReason.completes)
          : entry(BackfillReason.upToDate),
    AnimeListStatus.onHold => entry(raises ? BackfillReason.onHold : BackfillReason.upToDate),
    AnimeListStatus.dropped => entry(raises ? BackfillReason.dropped : BackfillReason.upToDate),
    AnimeListStatus.completed || AnimeListStatus.other => entry(BackfillReason.upToDate),
  };
}

/// Order for review: writable groups first, then by title.
int compareBackfillEntries(BackfillEntry a, BackfillEntry b) {
  final byAction = a.action.index.compareTo(b.action.index);
  if (byAction != 0) return byAction;
  return a.source.title.toLowerCase().compareTo(b.source.title.toLowerCase());
}
