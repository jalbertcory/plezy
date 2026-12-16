import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/models/trackers/anime_ids.dart';
import 'package:plezy/models/trackers/anime_list_snapshot.dart';
import 'package:plezy/services/trackers/backfill/backfill_plan.dart';
import 'package:plezy/services/trackers/backfill/backfill_runner.dart';
import 'package:plezy/services/trackers/backfill/backfill_scanner.dart';
import 'package:plezy/services/trackers/backfill/backfill_series_tracker.dart';
import 'package:plezy/services/trackers/tracker_constants.dart';

class _FakeTracker implements BackfillSeriesTracker {
  Object? binding = Object();
  final Map<int, AnimeListSnapshot> list;
  final int batchSize;
  final List<List<int>> reads = [];
  final List<({int id, int progress, bool completed})> writes = [];
  Set<int> failReads = {};
  Set<int> failWrites = {};
  Map<int, BackfillWriteOutcome> outcomes = {};
  void Function(int id)? beforeWrite;

  _FakeTracker(this.list, {this.batchSize = 1});

  @override
  TrackerService get service => TrackerService.mal;
  @override
  Object? get accountBinding => binding;
  @override
  int? animeId(AnimeIds? anime) => anime?.mal;
  @override
  int get backfillReadBatchSize => batchSize;
  @override
  Duration get backfillRequestInterval => const Duration(seconds: 1);

  @override
  Future<Map<int, AnimeListSnapshot>> readBackfillEntries(List<int> animeIds) async {
    reads.add(animeIds);
    if (animeIds.any(failReads.contains)) throw StateError('read failed');
    return {
      for (final id in animeIds)
        if (list[id] != null) id: list[id]!,
    };
  }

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
    beforeWrite?.call(animeId);
    if (failWrites.contains(animeId)) throw StateError('write failed');
    final outcome = outcomes[animeId] ?? BackfillWriteOutcome.written;
    if (outcome == BackfillWriteOutcome.written) writes.add((id: animeId, progress: progress, completed: completed));
    return outcome;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

AnimeListSnapshot _watching(int progress) =>
    AnimeListSnapshot(episodeCount: 12, status: AnimeListStatus.watching, progress: progress, rewatching: false);

BackfillSource _source(int id, int target) =>
    BackfillSource(animeId: id, title: 'Anime $id', isMovie: false, target: target, watchedItems: target);

BackfillScan _scan(List<BackfillSource> sources) =>
    BackfillScan(sources: sources, unmatched: const [], watchedItems: sources.length);

void main() {
  late List<Duration> delays;
  BackfillRunner runner(_FakeTracker tracker) => BackfillRunner(
    tracker,
    delay: (duration, cancel) async {
      delays.add(duration);
    },
  );

  setUp(() => delays = []);

  group('plan', () {
    test('reads in batches, paced, and plans each source', () async {
      final tracker = _FakeTracker({1: _watching(2), 2: _watching(5), 3: _watching(0)}, batchSize: 2);
      final plan = await runner(tracker).plan(_scan([_source(1, 4), _source(2, 5), _source(3, 1)]));

      expect(tracker.reads, [
        [1, 2],
        [3],
      ]);
      expect(delays, [const Duration(seconds: 1)]);
      expect(plan.binding, same(tracker.binding));
      expect(plan.withAction(BackfillAction.update).map((e) => e.source.animeId), unorderedEquals([1, 3]));
      expect(plan.withAction(BackfillAction.skip).single.source.animeId, 2);
    });

    test('a failed read marks only that batch as errors', () async {
      final tracker = _FakeTracker({1: _watching(0), 2: _watching(0)})..failReads = {2};
      final plan = await runner(tracker).plan(_scan([_source(1, 3), _source(2, 3)]));
      final errors = plan.withAction(BackfillAction.error);
      expect(errors.single.source.animeId, 2);
      expect(errors.single.reason, BackfillReason.readFailed);
      expect(plan.withAction(BackfillAction.update).single.source.animeId, 1);
    });

    test('an unbound tracker cannot plan', () async {
      final tracker = _FakeTracker({})..binding = null;
      await expectLater(runner(tracker).plan(_scan([_source(1, 1)])), throwsA(isA<BackfillAccountChangedException>()));
    });

    test('an account switch mid-read aborts the plan', () async {
      final tracker = _FakeTracker({1: _watching(0), 2: _watching(0)});
      final r = BackfillRunner(
        tracker,
        delay: (duration, cancel) async {
          tracker.binding = Object();
        },
      );
      await expectLater(r.plan(_scan([_source(1, 1), _source(2, 1)])), throwsA(isA<BackfillAccountChangedException>()));
      expect(tracker.reads, [
        [1],
      ]);
    });

    test('cancellation stops reading', () async {
      final tracker = _FakeTracker({1: _watching(0)});
      final cancel = BackfillCancelToken()..cancel();
      await expectLater(
        runner(tracker).plan(_scan([_source(1, 1)]), cancel: cancel),
        throwsA(isA<BackfillCancelledException>()),
      );
      expect(tracker.reads, isEmpty);
    });
  });

  group('apply', () {
    Future<BackfillPlan> planFor(_FakeTracker tracker, List<BackfillSource> sources) =>
        runner(tracker).plan(_scan(sources));

    test('writes only selected writable entries, paced per guarded write', () async {
      final tracker = _FakeTracker({1: _watching(1), 2: _watching(1), 3: _watching(9)});
      final plan = await planFor(tracker, [_source(1, 4), _source(2, 12), _source(3, 2)]);
      delays.clear();

      final report = await runner(tracker).apply(plan, plan.entries);

      expect(tracker.writes, [(id: 1, progress: 4, completed: false), (id: 2, progress: 12, completed: true)]);
      expect(report.count(BackfillResultKind.written), 2);
      // The skipped entry (3) is not attempted at all.
      expect(report.results, hasLength(2));
      expect(delays, [const Duration(seconds: 2)]);
    });

    test('a changed entry, a missing anime and a failed write are reported; the run continues', () async {
      final tracker = _FakeTracker({1: _watching(0), 2: _watching(0), 3: _watching(0), 4: _watching(0)})
        ..outcomes = {1: BackfillWriteOutcome.entryChanged, 2: BackfillWriteOutcome.notFound}
        ..failWrites = {3};
      final plan = await planFor(tracker, [_source(1, 1), _source(2, 1), _source(3, 1), _source(4, 1)]);
      final report = await runner(tracker).apply(plan, plan.entries);

      final byId = {for (final r in report.results) r.entry.source.animeId: r};
      expect(byId[1]!.kind, BackfillResultKind.entryChanged);
      expect(byId[2]!.kind, BackfillResultKind.notFound);
      expect(byId[3]!.kind, BackfillResultKind.failed);
      expect(byId[3]!.error, contains('write failed'));
      expect(byId[4]!.kind, BackfillResultKind.written);
      expect(tracker.writes.map((w) => w.id), [4]);
    });

    test('an account switch stops every later write', () async {
      final tracker = _FakeTracker({1: _watching(0), 2: _watching(0), 3: _watching(0)});
      final plan = await planFor(tracker, [_source(1, 1), _source(2, 1), _source(3, 1)]);
      tracker.beforeWrite = (id) {
        if (id == 1) tracker.binding = Object();
      };
      final report = await runner(tracker).apply(plan, plan.entries);

      expect(tracker.writes.map((w) => w.id), [1]);
      expect(report.results.skip(1).map((r) => r.kind), everyElement(BackfillResultKind.accountChanged));
    });

    test('a guarded write reporting a switched account stops the run', () async {
      final tracker = _FakeTracker({1: _watching(0), 2: _watching(0)})
        ..outcomes = {1: BackfillWriteOutcome.accountChanged};
      final plan = await planFor(tracker, [_source(1, 1), _source(2, 1)]);
      final report = await runner(tracker).apply(plan, plan.entries);
      expect(report.results.map((r) => r.kind), [BackfillResultKind.accountChanged, BackfillResultKind.accountChanged]);
      expect(tracker.writes, isEmpty);
    });

    test('cancellation marks the remaining entries cancelled', () async {
      final tracker = _FakeTracker({1: _watching(0), 2: _watching(0), 3: _watching(0)});
      final plan = await planFor(tracker, [_source(1, 1), _source(2, 1), _source(3, 1)]);
      final cancel = BackfillCancelToken();
      tracker.beforeWrite = (_) => cancel.cancel();
      final report = await runner(tracker).apply(plan, plan.entries, cancel: cancel);

      expect(tracker.writes, hasLength(1));
      expect(report.count(BackfillResultKind.written), 1);
      expect(report.count(BackfillResultKind.cancelled), 2);
    });
  });
}
