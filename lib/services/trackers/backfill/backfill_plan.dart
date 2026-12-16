import 'dart:async';

import '../../../models/trackers/anime_list_snapshot.dart';
import '../tracker_constants.dart';
import 'backfill_series_tracker.dart';

/// What applying a plan entry would do.
enum BackfillAction {
  /// Raise progress or status on an entry already on the list. Selected by
  /// default.
  update,

  /// Create a list entry. Opt-in per item: a missing entry may mean "not
  /// tracked on purpose".
  add,

  /// Raise an entry the user put on hold or dropped. Opt-in per item.
  conflict,

  /// Nothing to write.
  skip,

  /// The entry could not be read, so nothing will be written.
  error;

  bool get writable => this == update || this == add || this == conflict;
}

/// Why the planner chose an entry's [BackfillAction].
enum BackfillReason {
  notOnList(BackfillAction.add),
  planned(BackfillAction.update),
  behind(BackfillAction.update),
  completes(BackfillAction.update),
  upToDate(BackfillAction.skip),
  alreadyCompleted(BackfillAction.skip),
  rewatching(BackfillAction.skip),
  unknownStatus(BackfillAction.skip),
  onHold(BackfillAction.conflict),
  dropped(BackfillAction.conflict),
  notFound(BackfillAction.error),
  readFailed(BackfillAction.error);

  final BackfillAction action;
  const BackfillReason(this.action);
}

/// The server's watch history for one tracker list entry, aggregated across
/// every movie or episode that maps to it.
class BackfillSource {
  final int animeId;
  final String title;
  final bool isMovie;

  /// Target progress: the highest mapped anime episode number, else the count
  /// of watched episodes (the same rule as marking a show watched). 1 for a
  /// movie.
  final int target;

  /// Watched server items that map to this entry.
  final int watchedItems;

  const BackfillSource({
    required this.animeId,
    required this.title,
    required this.isMovie,
    required this.target,
    required this.watchedItems,
  });
}

/// One planned tracker write, or the reason there is none.
class BackfillEntry {
  final BackfillSource source;

  /// The list entry seen at planning; null when it could not be read. The
  /// write is skipped unless the entry still matches this.
  final AnimeListSnapshot? before;
  final BackfillReason reason;

  /// Progress to write, capped at the known episode total.
  final int progress;

  /// Whether the write marks the entry completed.
  final bool completes;

  /// Read error text for [BackfillReason.readFailed].
  final String? error;

  const BackfillEntry({
    required this.source,
    required this.before,
    required this.reason,
    required this.progress,
    required this.completes,
    this.error,
  });

  BackfillAction get action => reason.action;
  bool get selectedByDefault => action == BackfillAction.update;
}

/// A server item that mapped to no entry on the tracker.
class BackfillUnmatched {
  final String title;
  final bool isMovie;

  const BackfillUnmatched({required this.title, required this.isMovie});
}

/// The reviewed plan for one tracker. Nothing has been written while a plan
/// exists; only `BackfillRunner.apply` writes.
class BackfillPlan {
  final TrackerService service;

  /// The tracker account the plan was read from. Apply stops when it changes.
  final Object binding;
  final List<BackfillEntry> entries;
  final List<BackfillUnmatched> unmatched;

  const BackfillPlan({required this.service, required this.binding, required this.entries, required this.unmatched});

  List<BackfillEntry> withAction(BackfillAction action) => entries.where((e) => e.action == action).toList();
}

enum BackfillResultKind {
  written,
  unconfirmed,
  unsafeTarget,
  entryChanged,
  accountChanged,
  notFound,
  failed,
  cancelled;

  static BackfillResultKind fromOutcome(BackfillWriteOutcome outcome) => switch (outcome) {
    BackfillWriteOutcome.written => written,
    BackfillWriteOutcome.unconfirmed => unconfirmed,
    BackfillWriteOutcome.unsafeTarget => unsafeTarget,
    BackfillWriteOutcome.entryChanged => entryChanged,
    BackfillWriteOutcome.accountChanged => accountChanged,
    BackfillWriteOutcome.notFound => notFound,
  };
}

class BackfillResult {
  final BackfillEntry entry;
  final BackfillResultKind kind;
  final String? error;

  const BackfillResult(this.entry, this.kind, {this.error});
}

class BackfillReport {
  final TrackerService service;
  final List<BackfillResult> results;

  const BackfillReport({required this.service, required this.results});

  int count(BackfillResultKind kind) => results.where((r) => r.kind == kind).length;
}

/// Progress of a long backfill step, for the screen.
class BackfillProgress {
  final String stage;
  final int done;

  /// Null while the total is not known yet.
  final int? total;

  const BackfillProgress(this.stage, this.done, [this.total]);
}

/// Stops a scan, plan read or apply between requests. Requests already sent
/// are not recalled.
class BackfillCancelToken {
  final Completer<void> _cancelled = Completer<void>();

  bool get isCancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;

  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
  }
}

class BackfillCancelledException implements Exception {
  const BackfillCancelledException();

  @override
  String toString() => 'Backfill cancelled';
}

class BackfillAccountChangedException implements Exception {
  const BackfillAccountChangedException();

  @override
  String toString() => 'Tracker account changed';
}
