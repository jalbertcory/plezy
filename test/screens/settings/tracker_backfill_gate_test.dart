import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:plezy/screens/settings/tracker_backfill_screen.dart';
import 'package:plezy/services/trackers/backfill/backfill_plan.dart';
import 'package:plezy/services/trackers/backfill/backfill_run_store.dart';
import 'package:plezy/services/trackers/mal/mal_tracker.dart';
import 'package:plezy/services/trackers/tracker_constants.dart';
import 'package:plezy/theme/mono_theme.dart';

class _FakeStore extends BackfillRunStore {
  final BackfillRunRecord? record;
  final List<String> loads = [];

  _FakeStore(this.record);

  @override
  Future<BackfillRunRecord?> load(String userUuid, TrackerService service) async {
    loads.add('$userUuid/${service.name}');
    return record;
  }

  @override
  Future<void> save(String userUuid, BackfillRunRecord record) async {}
}

BackfillRunRecord _record({String? username = 'fabricated_user'}) => BackfillRunRecord(
  service: TrackerService.mal,
  finishedAt: DateTime(2026, 12, 3, 18, 30),
  username: username,
  counts: const {
    BackfillResultKind.written: 3,
    BackfillResultKind.failed: 1,
    BackfillResultKind.entryChanged: 1,
    BackfillResultKind.notFound: 1,
  },
  items: const [
    BackfillRunItem(title: 'Fabricated Show', kind: BackfillResultKind.written, progress: 12, completes: true),
    BackfillRunItem(
      title: 'Fabricated Movie',
      kind: BackfillResultKind.failed,
      progress: 1,
      completes: true,
      error: 'HTTP 500',
    ),
  ],
);

final _android = TargetPlatformVariant.only(TargetPlatform.android);

void main() {
  setUpAll(() => initializeDateFormatting('en'));

  Future<List<Widget>> actionsOn(WidgetTester tester, TargetPlatform platform) async {
    debugDefaultTargetPlatformOverride = platform;
    late List<Widget> actions;
    await tester.pumpWidget(
      Builder(
        builder: (context) {
          actions = trackerBackfillActions(
            context,
            serviceName: 'MAL',
            tracker: MalTracker.instance,
            userUuid: 'profile-a',
            store: _FakeStore(null),
          );
          return const SizedBox();
        },
      ),
    );
    debugDefaultTargetPlatformOverride = null;
    return actions;
  }

  testWidgets('the backfill entry point is offered on Android only', (tester) async {
    expect(await actionsOn(tester, TargetPlatform.android), hasLength(1));
    for (final platform in [
      TargetPlatform.iOS,
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
      TargetPlatform.fuchsia,
    ]) {
      expect(await actionsOn(tester, platform), isEmpty, reason: '$platform');
    }
  });

  Future<void> pumpTiles(WidgetTester tester, _FakeStore store, {String? username = 'fabricated_user'}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: monoTheme(MonoPalette.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => ListView(
              children: trackerBackfillActions(
                context,
                serviceName: 'MAL',
                tracker: MalTracker.instance,
                userUuid: 'profile-a',
                username: username,
                store: store,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('no summary tile before the first run', (tester) async {
    final store = _FakeStore(null);
    await pumpTiles(tester, store);

    expect(store.loads, ['profile-a/mal']);
    expect(find.text('Backfill from server'), findsOneWidget);
    expect(find.textContaining('Last backfill'), findsNothing);
  }, variant: _android);

  testWidgets('the last run shows its date and counts and reopens its report', (tester) async {
    await pumpTiles(tester, _FakeStore(_record()));

    expect(find.textContaining('Last backfill: Dec 3, 2026'), findsOneWidget);
    expect(find.text('3 written · 1 failed · 2 skipped'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('tracker-backfill-last-run')));
    await tester.pumpAndSettle();

    expect(find.text('Last MAL backfill'), findsOneWidget);
    expect(find.textContaining('to fabricated_user'), findsOneWidget);
    expect(find.text('Written (3)'), findsOneWidget);
    expect(find.text('Failed (1)'), findsOneWidget);
    expect(find.text('Fabricated Movie'), findsOneWidget);
    expect(find.text('HTTP 500'), findsOneWidget);
    expect(find.text('completed, 12'), findsOneWidget);
  }, variant: _android);

  testWidgets('reopened MAL report distinguishes unconfirmed writes and refused targets', (tester) async {
    final record = BackfillRunRecord(
      service: TrackerService.mal,
      finishedAt: DateTime(2026, 12, 3),
      username: null,
      counts: const {BackfillResultKind.unconfirmed: 1, BackfillResultKind.unsafeTarget: 1},
      items: const [],
    );
    await pumpTiles(tester, _FakeStore(BackfillRunRecord.fromJson(record.toJson())));
    expect(find.text('0 written · 1 unconfirmed · 1 skipped'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tracker-backfill-last-run')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Scan again before retrying'), findsOneWidget);
    expect(find.text('Unconfirmed writes (1)'), findsOneWidget);
    expect(find.text('Skipped to protect existing progress (1)'), findsOneWidget);
  }, variant: _android);

  test('the summary names the account only when it differs', () {
    expect(backfillRunSummary(_record(), currentUsername: 'fabricated_user'), '3 written · 1 failed · 2 skipped');
    expect(
      backfillRunSummary(_record(), currentUsername: 'someone_else'),
      '3 written · 1 failed · 2 skipped · account fabricated_user',
    );
    expect(backfillRunSummary(_record(username: null)), '3 written · 1 failed · 2 skipped');
  });
}
