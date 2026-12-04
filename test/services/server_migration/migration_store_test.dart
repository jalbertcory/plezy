import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/base_shared_preferences_service.dart';
import 'package:plezy/services/server_migration/migration_models.dart';
import 'package:plezy/services/server_migration/migration_store.dart';

import '../../test_helpers/prefs.dart';

MigrationResult _result(String title, MigrationResultKind kind, [String? error]) => MigrationResult(
  MigrationWrite(
    target: MigrationRow(id: title, kind: MigrationKind.movie, title: title),
    title: title,
  ),
  kind,
  error,
);

void main() {
  setUp(resetSharedPreferencesForTest);

  const store = MigrationStore();

  test('decisions round-trip per profile and server pair', () async {
    await store.saveDecisions('user-a', 'plex-1', 'jf-1', {'p1': 'j1', 'p2': ''});
    expect(await store.loadDecisions('user-a', 'plex-1', 'jf-1'), {'p1': 'j1', 'p2': ''});
    expect(await store.loadDecisions('user-b', 'plex-1', 'jf-1'), isEmpty);
    expect(await store.loadDecisions('user-a', 'plex-1', 'jf-2'), isEmpty);
  });

  test('unreadable saved data is ignored', () async {
    final prefs = await BaseSharedPreferencesService.sharedCache();
    await prefs.setString(MigrationStore.decisionsKey('user-a', 'plex-1', 'jf-1'), '{not json');
    await prefs.setString(MigrationStore.lastRunKey('user-a', 'plex-1', 'jf-1'), '{"v":2}');
    expect(await store.loadDecisions('user-a', 'plex-1', 'jf-1'), isEmpty);
    expect(await store.loadLastRun('user-a', 'plex-1', 'jf-1'), isNull);
  });

  test('the last run keeps counts, the time and items, problems first', () async {
    final at = DateTime.utc(2026, 12, 1, 8);
    final record = MigrationRunRecord.fromReport(
      MigrationReport([
        _result('ok', MigrationResultKind.written),
        _result('seen', MigrationResultKind.alreadyWatched),
        _result('bad', MigrationResultKind.failed, 'HTTP 500'),
        _result('gone', MigrationResultKind.gone),
      ]),
      finishedAt: at,
    );
    await store.saveLastRun('user-a', 'plex-1', 'jf-1', record);

    final loaded = (await store.loadLastRun('user-a', 'plex-1', 'jf-1'))!;
    expect(loaded.finishedAt.toUtc(), at);
    expect(loaded.count(MigrationResultKind.written), 1);
    expect(loaded.count(MigrationResultKind.failed), 1);
    expect(loaded.total, 4);
    expect([for (final i in loaded.items) i.title], ['bad', 'gone', 'ok', 'seen']);
    expect(loaded.items.first.error, 'HTTP 500');
    expect(loaded.truncated, 0);
  });

  test('a large run keeps every count but only the first items, failures surviving the cap', () {
    final results = [
      for (var i = 0; i < MigrationRunRecord.maxItems + 20; i++) _result('w$i', MigrationResultKind.written),
      _result('late failure', MigrationResultKind.failed, 'timeout'),
    ];
    final record = MigrationRunRecord.fromReport(MigrationReport(results), finishedAt: DateTime.utc(2026));
    expect(record.items, hasLength(MigrationRunRecord.maxItems));
    expect(record.items.first.title, 'late failure');
    expect(record.total, MigrationRunRecord.maxItems + 21);
    expect(record.truncated, 21);
  });
}
