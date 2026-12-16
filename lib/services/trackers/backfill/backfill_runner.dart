import 'dart:async';
import 'dart:io' show SocketException;

import 'package:http/http.dart' as http;

import '../../../models/trackers/anime_list_snapshot.dart';
import '../../../utils/app_logger.dart';
import '../tracker_constants.dart';
import 'backfill_plan.dart';
import 'backfill_planner.dart';
import 'backfill_scanner.dart';
import 'backfill_series_tracker.dart';

/// Waits [duration], or less when [cancel] fires first.
typedef BackfillDelay = Future<void> Function(Duration duration, BackfillCancelToken? cancel);

Future<void> _defaultDelay(Duration duration, BackfillCancelToken? cancel) {
  final wait = Future<void>.delayed(duration);
  return cancel == null ? wait : Future.any([wait, cancel.whenCancelled]);
}

/// Reads tracker state into a plan, then applies the entries the user selected.
///
/// Every request to the tracker is paced by
/// [BackfillSeriesTracker.backfillRequestInterval]. Every request first checks
/// that the tracker is still bound to the account the plan was read from, so a
/// profile switch or disconnect stops the run.
class BackfillRunner {
  final BackfillSeriesTracker tracker;
  final BackfillDelay _delay;

  BackfillRunner(this.tracker, {BackfillDelay? delay}) : _delay = delay ?? _defaultDelay;

  /// Read the list entry for every scanned source and plan it. Read-only.
  Future<BackfillPlan> plan(
    BackfillScan scan, {
    BackfillCancelToken? cancel,
    void Function(BackfillProgress progress)? onProgress,
  }) async {
    final binding = tracker.accountBinding;
    if (binding == null) throw const BackfillAccountChangedException();

    final ids = [for (final source in scan.sources) source.animeId];
    final snapshots = <int, AnimeListSnapshot>{};
    final errors = <int, Object>{};
    final batchSize = tracker.backfillReadBatchSize < 1 ? 1 : tracker.backfillReadBatchSize;

    for (var start = 0; start < ids.length; start += batchSize) {
      if (cancel?.isCancelled ?? false) throw const BackfillCancelledException();
      onProgress?.call(BackfillProgress('Reading ${tracker.service.name} list', start, ids.length));
      if (start > 0) await _delay(tracker.backfillRequestInterval, cancel);
      if (cancel?.isCancelled ?? false) throw const BackfillCancelledException();
      if (!identical(tracker.accountBinding, binding)) throw const BackfillAccountChangedException();

      final chunk = ids.sublist(start, start + batchSize > ids.length ? ids.length : start + batchSize);
      try {
        try {
          snapshots.addAll(await tracker.readBackfillEntries(chunk));
        } catch (e) {
          // Retry a transport failure once, only during the read-only MAL preview.
          final transportFailure = e is SocketException || e is TimeoutException || e is http.ClientException;
          if (tracker.service != TrackerService.mal || !transportFailure) rethrow;
          await _delay(tracker.backfillRequestInterval * 2, cancel);
          if (cancel?.isCancelled ?? false) throw const BackfillCancelledException();
          if (!identical(tracker.accountBinding, binding)) throw const BackfillAccountChangedException();
          snapshots.addAll(await tracker.readBackfillEntries(chunk));
        }
      } on BackfillCancelledException {
        rethrow;
      } on BackfillAccountChangedException {
        rethrow;
      } catch (e) {
        appLogger.w('Backfill: ${tracker.service.name} read failed for ${chunk.length} entries', error: e);
        for (final id in chunk) {
          errors[id] = e;
        }
      }
    }
    if (!identical(tracker.accountBinding, binding)) throw const BackfillAccountChangedException();

    final entries = [
      for (final source in scan.sources)
        planBackfillEntry(source, snapshots[source.animeId], readError: errors[source.animeId]),
    ]..sort(compareBackfillEntries);
    appLogger.i(
      'Backfill: ${tracker.service.name} plan ready',
      error: {
        for (final action in BackfillAction.values) action.name: entries.where((e) => e.action == action).length,
        'unmatched': scan.unmatched.length,
      },
    );
    return BackfillPlan(service: tracker.service, binding: binding, entries: entries, unmatched: scan.unmatched);
  }

  /// Write [selected] entries of [plan], one at a time. Each write re-reads the
  /// entry and is skipped if it changed since planning. A failed write is
  /// reported, not queued: running the backfill again retries it.
  Future<BackfillReport> apply(
    BackfillPlan plan,
    List<BackfillEntry> selected, {
    BackfillCancelToken? cancel,
    void Function(BackfillProgress progress)? onProgress,
  }) async {
    void checkActive() {
      if (cancel?.isCancelled ?? false) throw const BackfillCancelledException();
      if (!identical(tracker.accountBinding, plan.binding)) throw const BackfillAccountChangedException();
    }

    final results = <BackfillResult>[];
    final writable = selected.where((e) => e.action.writable && e.before != null).toList();
    var stopped = BackfillResultKind.written;

    for (var i = 0; i < writable.length; i++) {
      final entry = writable[i];
      if (stopped != BackfillResultKind.written) {
        results.add(BackfillResult(entry, stopped));
        continue;
      }
      onProgress?.call(BackfillProgress('Writing to ${plan.service.name}', i, writable.length));
      // A guarded write is a read plus a write.
      if (i > 0) await _delay(tracker.backfillRequestInterval * 2, cancel);
      if (cancel?.isCancelled ?? false) {
        stopped = BackfillResultKind.cancelled;
        results.add(BackfillResult(entry, stopped));
        continue;
      }
      if (!identical(tracker.accountBinding, plan.binding)) {
        stopped = BackfillResultKind.accountChanged;
        results.add(BackfillResult(entry, stopped));
        continue;
      }

      try {
        final outcome = await tracker.writeBackfillProgress(
          binding: plan.binding,
          animeId: entry.source.animeId,
          expected: entry.before!,
          progress: entry.progress,
          completed: entry.completes,
          checkActive: plan.service == TrackerService.mal ? checkActive : null,
          waitForNextRead: () => _delay(tracker.backfillRequestInterval, cancel),
        );
        final kind = BackfillResultKind.fromOutcome(outcome);
        results.add(BackfillResult(entry, kind));
        if (kind == BackfillResultKind.accountChanged) stopped = kind;
      } on BackfillCancelledException {
        stopped = BackfillResultKind.cancelled;
        results.add(BackfillResult(entry, stopped));
      } on BackfillAccountChangedException {
        stopped = BackfillResultKind.accountChanged;
        results.add(BackfillResult(entry, stopped));
      } catch (e) {
        appLogger.w('Backfill: ${plan.service.name} write failed (id=${entry.source.animeId})', error: e);
        results.add(BackfillResult(entry, BackfillResultKind.failed, error: '$e'));
      }
    }
    onProgress?.call(BackfillProgress('Writing to ${plan.service.name}', writable.length, writable.length));
    final report = BackfillReport(service: plan.service, results: results);
    appLogger.i(
      'Backfill: ${plan.service.name} applied',
      error: {
        'selected': selected.length,
        for (final kind in BackfillResultKind.values)
          if (report.count(kind) > 0) kind.name: report.count(kind),
      },
    );
    return report;
  }
}
