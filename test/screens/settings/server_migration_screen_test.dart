import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/media_library.dart';
import 'package:plezy/screens/settings/server_migration_screen.dart';
import 'package:plezy/services/server_migration/migration_models.dart';
import 'package:plezy/services/server_migration/migration_runner.dart';
import 'package:plezy/services/server_migration/migration_store.dart';
import 'package:plezy/theme/mono_theme.dart';
import 'package:plezy/utils/external_ids.dart';
import 'package:plezy/utils/media_server_http_client.dart';

// Fabricated servers and titles only.

class _FakeStore extends MigrationStore {
  Map<String, String> decisions = {};
  MigrationRunRecord? lastRun;
  final saves = <String>[];

  _FakeStore({this.lastRun});

  @override
  Future<Map<String, String>> loadDecisions(String userUuid, String sourceServerId, String targetServerId) async =>
      Map.of(decisions);

  @override
  Future<void> saveDecisions(
    String userUuid,
    String sourceServerId,
    String targetServerId,
    Map<String, String> d,
  ) async {
    saves.add('$userUuid/$sourceServerId/$targetServerId');
    decisions = Map.of(d);
  }

  @override
  Future<MigrationRunRecord?> loadLastRun(String userUuid, String sourceServerId, String targetServerId) async =>
      lastRun;

  @override
  Future<void> saveLastRun(String userUuid, String sourceServerId, String targetServerId, MigrationRunRecord r) async =>
      lastRun = r;
}

class _Source implements MigrationSourceServer {
  final Map<String, List<MigrationRow>> byLibrary;

  _Source(this.byLibrary);

  @override
  Future<MigrationPage> fetchPage(
    String libraryId,
    MigrationKind kind, {
    required int start,
    required int size,
    AbortController? abort,
  }) async {
    final rows = [
      for (final r in byLibrary[libraryId] ?? const <MigrationRow>[])
        if (r.kind == kind) r,
    ];
    return MigrationPage(rows, rows.length);
  }
}

class _Target implements MigrationTargetServer {
  final List<MigrationRow> rows;
  final marked = <String>[];

  _Target(this.rows);

  @override
  Future<MigrationPage> fetchPage(
    String libraryId, {
    required int start,
    required int size,
    AbortController? abort,
  }) async => MigrationPage(rows, rows.length);

  @override
  Future<Map<String, bool>> playedStates(List<String> ids) async => {
    for (final r in rows)
      if (ids.contains(r.id)) r.id: marked.contains(r.id),
  };

  @override
  Future<void> markPlayed(String id, DateTime? at) async => marked.add(id);
}

const _libraries = [
  MediaLibrary(
    id: 'm',
    backend: MediaBackend.plex,
    title: 'Films',
    kind: MediaKind.movie,
    serverId: 'plex-1',
    serverName: 'Fabricated Plex',
  ),
  MediaLibrary(
    id: 'jm',
    backend: MediaBackend.jellyfin,
    title: 'Mixed',
    serverId: 'jf-1',
    serverName: 'Fabricated Jellyfin',
  ),
  // Music is never offered.
  MediaLibrary(id: 'mu', backend: MediaBackend.plex, title: 'Music', kind: MediaKind.artist, serverId: 'plex-1'),
];

final _plexRows = {
  'm': [
    const MigrationRow(
      id: 'p1',
      kind: MigrationKind.movie,
      title: 'Alpha',
      year: 2001,
      ids: ExternalIds(tmdb: 1),
      watched: true,
    ),
    const MigrationRow(id: 'p2', kind: MigrationKind.movie, title: 'The Matrix', year: 1999, watched: true),
    const MigrationRow(id: 'p3', kind: MigrationKind.movie, title: 'Unwatched', year: 2001, ids: ExternalIds(tmdb: 3)),
  ],
};

List<MigrationRow> _jellyfinRows() => const [
  MigrationRow(id: 'j1', kind: MigrationKind.movie, title: 'Alpha', year: 2001, ids: ExternalIds(tmdb: 1)),
  MigrationRow(id: 'j2', kind: MigrationKind.movie, title: 'Matrix', year: 1999),
  MigrationRow(id: 'j3', kind: MigrationKind.movie, title: 'Unwatched', year: 2001, ids: ExternalIds(tmdb: 3)),
];

final _android = TargetPlatformVariant.only(TargetPlatform.android);

void main() {
  setUpAll(() => initializeDateFormatting('en'));

  testWidgets('the settings entry is offered on Android only', (tester) async {
    Future<int> entriesOn(TargetPlatform platform) async {
      debugDefaultTargetPlatformOverride = platform;
      late int count;
      await tester.pumpWidget(
        Builder(
          builder: (context) {
            count = serverMigrationEntry(context).length;
            return const SizedBox();
          },
        ),
      );
      debugDefaultTargetPlatformOverride = null;
      return count;
    }

    expect(await entriesOn(TargetPlatform.android), 1);
    for (final platform in [
      TargetPlatform.iOS,
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
      TargetPlatform.fuchsia,
    ]) {
      expect(await entriesOn(platform), 0, reason: '$platform');
    }
  });

  Future<(_FakeStore, _Target)> pumpScreen(WidgetTester tester, {_FakeStore? store}) async {
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fakeStore = store ?? _FakeStore();
    final target = _Target(_jellyfinRows());
    await tester.pumpWidget(
      MaterialApp(
        theme: monoTheme(MonoPalette.light),
        home: ServerMigrationScreen(
          userUuid: 'profile-a',
          store: fakeStore,
          libraries: _libraries,
          runnerFor: (context, source, targetId) => MigrationRunner(source: _Source(_plexRows), target: target),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (fakeStore, target);
  }

  testWidgets('setup lists the Plex movie library and both servers', (tester) async {
    await pumpScreen(tester);
    expect(find.text('Fabricated Plex'), findsOneWidget);
    expect(find.text('Fabricated Jellyfin'), findsOneWidget);
    expect(find.byKey(const ValueKey('server-migration-library-plex-1:m')), findsOneWidget);
    expect(find.text('Music'), findsNothing);
    expect(find.text('1 Plex libraries, 1 Jellyfin libraries · reads only'), findsOneWidget);
    expect(find.byKey(const ValueKey('server-migration-last-run')), findsNothing);
  }, variant: _android);

  testWidgets('scan, approve a possible match, apply, and see the report', (tester) async {
    final (store, target) = await pumpScreen(tester);

    await tester.tap(find.byKey(const ValueKey('server-migration-scan')));
    await tester.pumpAndSettle();

    expect(
      find.text('1 to mark watched · 0 already watched on Jellyfin · 1 possible matches to review'),
      findsOneWidget,
    );
    expect(find.text('The Matrix (1999)'), findsOneWidget);
    expect(target.marked, isEmpty, reason: 'scanning never writes');

    await tester.tap(find.byKey(const ValueKey('server-migration-pick-p2-j2')));
    await tester.pumpAndSettle();

    expect(find.text('2 to mark watched · 0 already watched on Jellyfin'), findsOneWidget);
    expect(store.decisions, {'p2': 'j2'});
    expect(store.saves, ['profile-a/plex-1/jf-1']);

    await tester.tap(find.byKey(const ValueKey('server-migration-apply')));
    await tester.pumpAndSettle();
    expect(find.text('Mark 2 items watched on Jellyfin?'), findsOneWidget);
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(target.marked, unorderedEquals(['j1', 'j2']));
    expect(find.text('Marked watched (2)'), findsOneWidget);
    expect(store.lastRun?.count(MigrationResultKind.written), 2);
  }, variant: _android);

  testWidgets('"Not a match" is saved and moves the title to Not copied', (tester) async {
    final (store, _) = await pumpScreen(tester);
    await tester.tap(find.byKey(const ValueKey('server-migration-scan')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('server-migration-reject-p2')));
    await tester.pumpAndSettle();

    expect(store.decisions, {'p2': ''});
    expect(find.text('Not copied (1)'), findsOneWidget);
    expect(find.text('Mark 1 items watched'), findsOneWidget);
  }, variant: _android);

  testWidgets('the last copy for the pair is shown and reopens', (tester) async {
    final record = MigrationRunRecord(
      finishedAt: DateTime(2026, 12, 3, 18, 30),
      counts: const {MigrationResultKind.written: 4, MigrationResultKind.failed: 1},
      items: const [MigrationRunItem(title: 'Fabricated Movie', kind: MigrationResultKind.failed, error: 'HTTP 500')],
    );
    await pumpScreen(tester, store: _FakeStore(lastRun: record));

    expect(find.textContaining('Last copy: Dec 3, 2026'), findsOneWidget);
    expect(find.text('4 marked watched · 1 failed'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('server-migration-last-run')));
    await tester.pumpAndSettle();
    expect(find.text('Fabricated Movie'), findsOneWidget);
    expect(find.text('HTTP 500'), findsOneWidget);
  }, variant: _android);

  test('the run summary lists only non-zero problems', () {
    MigrationRunRecord record(Map<MigrationResultKind, int> counts) =>
        MigrationRunRecord(finishedAt: DateTime(2026), counts: counts, items: const []);
    expect(migrationRunSummary(record({MigrationResultKind.written: 3})), '3 marked watched');
    expect(
      migrationRunSummary(
        record({
          MigrationResultKind.written: 3,
          MigrationResultKind.alreadyWatched: 2,
          MigrationResultKind.gone: 1,
          MigrationResultKind.cancelled: 4,
        }),
      ),
      '3 marked watched · 3 skipped · 4 cancelled',
    );
  });
}
