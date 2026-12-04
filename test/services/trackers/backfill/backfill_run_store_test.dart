import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/base_shared_preferences_service.dart';
import 'package:plezy/services/trackers/backfill/backfill_plan.dart';
import 'package:plezy/services/trackers/backfill/backfill_run_store.dart';
import 'package:plezy/services/trackers/tracker_constants.dart';

import '../../../test_helpers/prefs.dart';

BackfillEntry _entry(int id, {int progress = 3, bool completes = false}) => BackfillEntry(
  source: BackfillSource(animeId: id, title: 'Anime $id', isMovie: false, target: progress, watchedItems: progress),
  before: null,
  reason: BackfillReason.behind,
  progress: progress,
  completes: completes,
);

BackfillReport _report(List<BackfillResult> results, {TrackerService service = TrackerService.mal}) =>
    BackfillReport(service: service, results: results);

void main() {
  setUp(resetSharedPreferencesForTest);

  final at = DateTime.utc(2026, 12, 3, 18, 30);

  test('a record keeps counts and items from the report', () {
    final record = BackfillRunRecord.fromReport(
      _report([
        BackfillResult(_entry(1, progress: 12, completes: true), BackfillResultKind.written),
        BackfillResult(_entry(2), BackfillResultKind.failed, error: 'HTTP 500'),
        BackfillResult(_entry(3), BackfillResultKind.entryChanged),
      ]),
      finishedAt: at,
      username: 'fabricated_user',
    );

    expect(record.count(BackfillResultKind.written), 1);
    expect(record.count(BackfillResultKind.failed), 1);
    expect(record.count(BackfillResultKind.cancelled), 0);
    expect(record.total, 3);
    expect(record.truncated, 0);
    expect(record.hasProblems, isTrue);
    expect(record.items.first.title, 'Anime 1');
    expect(record.items.first.completes, isTrue);
    expect(record.items.first.progress, 12);
    expect(record.items[1].error, 'HTTP 500');
  });

  test('items are capped but counts cover the whole run', () {
    final results = [
      for (var i = 0; i < BackfillRunRecord.maxItems + 20; i++) BackfillResult(_entry(i), BackfillResultKind.written),
    ];
    final record = BackfillRunRecord.fromReport(_report(results), finishedAt: at);

    expect(record.items, hasLength(BackfillRunRecord.maxItems));
    expect(record.count(BackfillResultKind.written), BackfillRunRecord.maxItems + 20);
    expect(record.truncated, 20);
  });

  test('save and load round-trip per profile and tracker', () async {
    const store = BackfillRunStore();
    final record = BackfillRunRecord.fromReport(
      _report([
        BackfillResult(_entry(1), BackfillResultKind.written),
        BackfillResult(_entry(2), BackfillResultKind.cancelled),
      ]),
      finishedAt: at,
      username: 'fabricated_user',
    );
    await store.save('profile-a', record);

    final loaded = await store.load('profile-a', TrackerService.mal);
    expect(loaded, isNotNull);
    expect(loaded!.service, TrackerService.mal);
    expect(loaded.finishedAt.toUtc(), at);
    expect(loaded.username, 'fabricated_user');
    expect(loaded.count(BackfillResultKind.written), 1);
    expect(loaded.count(BackfillResultKind.cancelled), 1);
    expect(loaded.items.map((i) => i.kind), [BackfillResultKind.written, BackfillResultKind.cancelled]);

    expect(await store.load('profile-b', TrackerService.mal), isNull);
    expect(await store.load('profile-a', TrackerService.anilist), isNull);

    final prefs = await BaseSharedPreferencesService.sharedCache();
    expect(prefs.getString(BackfillRunStore.prefsKey('profile-a', TrackerService.mal)), isNotNull);
    expect(BackfillRunStore.prefsKey('profile-a', TrackerService.mal), endsWith('tracker_backfill_last_mal'));
  });

  test('unreadable or unknown data loads as no record', () async {
    const store = BackfillRunStore();
    final prefs = await BaseSharedPreferencesService.sharedCache();

    await prefs.setString(BackfillRunStore.prefsKey('p', TrackerService.mal), 'not json');
    expect(await store.load('p', TrackerService.mal), isNull);

    await prefs.setString(BackfillRunStore.prefsKey('p', TrackerService.mal), jsonEncode({'v': 99}));
    expect(await store.load('p', TrackerService.mal), isNull);

    // A record saved under the wrong tracker's key is not shown for this one.
    final other = BackfillRunRecord.fromReport(_report(const [], service: TrackerService.anilist), finishedAt: at);
    await prefs.setString(BackfillRunStore.prefsKey('p', TrackerService.mal), jsonEncode(other.toJson()));
    expect(await store.load('p', TrackerService.mal), isNull);
  });
}
