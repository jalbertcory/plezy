import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/models/trackers/anime_list_snapshot.dart';
import 'package:plezy/services/trackers/backfill/backfill_plan.dart';
import 'package:plezy/services/trackers/backfill/backfill_planner.dart';

BackfillSource _series(int target) =>
    BackfillSource(animeId: 1, title: 'Show', isMovie: false, target: target, watchedItems: target);

const _movie = BackfillSource(animeId: 2, title: 'Movie', isMovie: true, target: 1, watchedItems: 1);

AnimeListSnapshot _entry(AnimeListStatus? status, {int progress = 0, int? total = 12, bool rewatching = false}) =>
    AnimeListSnapshot(
      episodeCount: total,
      status: status,
      progress: progress,
      rewatching: rewatching,
      completed: status == AnimeListStatus.completed,
    );

void main() {
  group('planBackfillEntry series rules', () {
    final cases =
        <({String name, int target, AnimeListSnapshot snapshot, BackfillReason reason, int progress, bool completes})>[
          (
            name: 'absent, partial',
            target: 5,
            snapshot: _entry(null),
            reason: BackfillReason.notOnList,
            progress: 5,
            completes: false,
          ),
          (
            name: 'absent, all watched',
            target: 12,
            snapshot: _entry(null),
            reason: BackfillReason.notOnList,
            progress: 12,
            completes: true,
          ),
          (
            name: 'plan to watch',
            target: 3,
            snapshot: _entry(AnimeListStatus.planning),
            reason: BackfillReason.planned,
            progress: 3,
            completes: false,
          ),
          (
            name: 'watching behind',
            target: 8,
            snapshot: _entry(AnimeListStatus.watching, progress: 4),
            reason: BackfillReason.behind,
            progress: 8,
            completes: false,
          ),
          (
            name: 'watching equal',
            target: 4,
            snapshot: _entry(AnimeListStatus.watching, progress: 4),
            reason: BackfillReason.upToDate,
            progress: 4,
            completes: false,
          ),
          (
            name: 'watching ahead',
            target: 4,
            snapshot: _entry(AnimeListStatus.watching, progress: 9),
            reason: BackfillReason.upToDate,
            progress: 4,
            completes: false,
          ),
          (
            name: 'watching at total completes',
            target: 12,
            snapshot: _entry(AnimeListStatus.watching, progress: 12),
            reason: BackfillReason.completes,
            progress: 12,
            completes: true,
          ),
          (
            name: 'target past total is capped',
            target: 30,
            snapshot: _entry(AnimeListStatus.watching, progress: 2),
            reason: BackfillReason.behind,
            progress: 12,
            completes: true,
          ),
          (
            name: 'unknown total never completes',
            target: 30,
            snapshot: _entry(AnimeListStatus.watching, progress: 2, total: null),
            reason: BackfillReason.behind,
            progress: 30,
            completes: false,
          ),
          (
            name: 'completed',
            target: 3,
            snapshot: _entry(AnimeListStatus.completed, progress: 12),
            reason: BackfillReason.alreadyCompleted,
            progress: 3,
            completes: false,
          ),
          (
            name: 'rewatching',
            target: 10,
            snapshot: _entry(AnimeListStatus.completed, progress: 2, rewatching: true),
            reason: BackfillReason.rewatching,
            progress: 10,
            completes: false,
          ),
          (
            name: 'AniList REPEATING',
            target: 10,
            snapshot: _entry(AnimeListStatus.watching, progress: 2, rewatching: true),
            reason: BackfillReason.rewatching,
            progress: 10,
            completes: false,
          ),
          (
            name: 'on hold behind',
            target: 6,
            snapshot: _entry(AnimeListStatus.onHold, progress: 2),
            reason: BackfillReason.onHold,
            progress: 6,
            completes: false,
          ),
          (
            name: 'on hold ahead',
            target: 2,
            snapshot: _entry(AnimeListStatus.onHold, progress: 6),
            reason: BackfillReason.upToDate,
            progress: 2,
            completes: false,
          ),
          (
            name: 'dropped behind',
            target: 6,
            snapshot: _entry(AnimeListStatus.dropped, progress: 2),
            reason: BackfillReason.dropped,
            progress: 6,
            completes: false,
          ),
          (
            name: 'dropped equal',
            target: 2,
            snapshot: _entry(AnimeListStatus.dropped, progress: 2),
            reason: BackfillReason.upToDate,
            progress: 2,
            completes: false,
          ),
          (
            name: 'plan to watch with more progress',
            target: 2,
            snapshot: _entry(AnimeListStatus.planning, progress: 5),
            reason: BackfillReason.upToDate,
            progress: 2,
            completes: false,
          ),
          (
            name: 'unrecognized status',
            target: 6,
            snapshot: _entry(AnimeListStatus.other, progress: 2),
            reason: BackfillReason.unknownStatus,
            progress: 6,
            completes: false,
          ),
        ];

    for (final c in cases) {
      test(c.name, () {
        final entry = planBackfillEntry(_series(c.target), c.snapshot);
        expect(entry.reason, c.reason);
        expect(entry.progress, c.progress);
        expect(entry.completes, c.completes);
        expect(entry.before, same(c.snapshot));
      });
    }
  });

  group('planBackfillEntry defaults and failures', () {
    test('only updates are selected by default', () {
      expect(planBackfillEntry(_series(5), _entry(AnimeListStatus.watching, progress: 1)).selectedByDefault, isTrue);
      expect(planBackfillEntry(_series(5), _entry(null)).selectedByDefault, isFalse);
      expect(planBackfillEntry(_series(5), _entry(AnimeListStatus.dropped)).selectedByDefault, isFalse);
      expect(planBackfillEntry(_series(5), _entry(AnimeListStatus.completed)).selectedByDefault, isFalse);
    });

    test('a movie writes one completed unit whatever the total', () {
      final entry = planBackfillEntry(_movie, _entry(AnimeListStatus.planning, total: 3));
      expect(entry.reason, BackfillReason.planned);
      expect(entry.progress, 1);
      expect(entry.completes, isTrue);
    });

    test('a missing anime is an error and not writable', () {
      final entry = planBackfillEntry(_series(5), null);
      expect(entry.reason, BackfillReason.notFound);
      expect(entry.action.writable, isFalse);
    });

    test('a read failure is an error with its message', () {
      final entry = planBackfillEntry(_series(5), null, readError: StateError('boom'));
      expect(entry.reason, BackfillReason.readFailed);
      expect(entry.error, contains('boom'));
      expect(entry.action.writable, isFalse);
    });
  });
}
