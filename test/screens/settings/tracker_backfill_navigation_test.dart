import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:plezy/focus/input_mode_tracker.dart';
import 'package:plezy/media/ids.dart';
import 'package:plezy/media/library_query.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/media_library.dart';
import 'package:plezy/media/media_server_client.dart';
import 'package:plezy/models/trackers/anime_ids.dart';
import 'package:plezy/providers/libraries_provider.dart';
import 'package:plezy/providers/multi_server_provider.dart';
import 'package:plezy/screens/settings/tracker_backfill_screen.dart';
import 'package:plezy/services/trackers/backfill/backfill_plan.dart';
import 'package:plezy/services/trackers/backfill/backfill_run_store.dart';
import 'package:plezy/services/trackers/backfill/backfill_series_tracker.dart';
import 'package:plezy/services/trackers/tracker_constants.dart';
import 'package:plezy/theme/mono_theme.dart';
import 'package:plezy/utils/external_ids.dart';
import 'package:plezy/utils/platform_detector.dart';
import 'package:plezy/widgets/settings_page.dart';
import 'package:provider/provider.dart';

import '../../test_helpers/media_items.dart';

class _Libraries extends LibrariesProvider {
  @override
  List<MediaLibrary> get libraries => const [
    MediaLibrary(id: '1', backend: MediaBackend.plex, title: 'Movies', kind: MediaKind.movie, serverId: 's'),
  ];
}

class _Server extends Fake with ChangeNotifier implements MultiServerProvider, MediaServerClient {
  final ready = Completer<void>();

  @override
  MediaServerClient getClientForServer(ServerId serverId) => this;

  @override
  Future<LibraryPage<MediaItem>> fetchLibraryPagedContent(
    String libraryId, {
    required LibraryQuery query,
    MediaKind? libraryKind,
    Object? abort,
  }) async {
    await ready.future;
    final items = [for (var i = 0; i < 20; i++) testMediaItem(id: '$i', title: 'Movie $i', viewCount: 1)];
    return LibraryPage(items: items, totalCount: items.length, offset: 0);
  }

  @override
  Future<ExternalIds> fetchExternalIds(String itemId) async => const ExternalIds();
}

class _Tracker extends Fake implements BackfillSeriesTracker {
  @override
  TrackerService get service => TrackerService.mal;
  @override
  bool shouldScrobbleForLibrary(String? libraryGlobalKey) => true;
  @override
  int? animeId(AnimeIds? anime) => anime?.mal;
  @override
  Object get accountBinding => this;
  @override
  int get backfillReadBatchSize => 1;
  @override
  Duration get backfillRequestInterval => Duration.zero;
}

class _Store extends Fake implements BackfillRunStore {
  @override
  Future<BackfillRunRecord> load(String userUuid, TrackerService service) async => BackfillRunRecord(
    service: service,
    finishedAt: DateTime(2026, 12, 3),
    username: null,
    counts: const {BackfillResultKind.written: 20, BackfillResultKind.failed: 1},
    items: [
      for (var i = 0; i < 20; i++)
        BackfillRunItem(title: 'Show $i', kind: BackfillResultKind.written, progress: 2, completes: false),
      const BackfillRunItem(title: 'Failed show', kind: BackfillResultKind.failed, progress: 1, completes: false),
    ],
  );
}

void main() {
  setUpAll(() => initializeDateFormatting('en'));
  setUp(() async {
    await TvDetectionService.getInstance(forceTv: true);
    TvDetectionService.setForceTVSync(true);
  });
  tearDown(TvDetectionService.debugReset);

  Future<void> pumpSettings(WidgetTester tester, _Server server) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<LibrariesProvider>(create: (_) => _Libraries()),
          ChangeNotifierProvider<MultiServerProvider>(create: (_) => server),
        ],
        child: InputModeTracker(
          child: MaterialApp(
            theme: monoTheme(MonoPalette.dark),
            shortcuts: {
              ...WidgetsApp.defaultShortcuts,
              const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
              const SingleActivator(LogicalKeyboardKey.goBack): const DismissIntent(),
            },
            home: Builder(
              builder: (context) => SettingsPage(
                title: const Text('Tracker'),
                children: trackerBackfillActions(
                  context,
                  serviceName: 'MAL',
                  tracker: _Tracker(),
                  userUuid: 'test',
                  store: _Store(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  void expectFocus(String label) {
    expect(FocusManager.instance.primaryFocus, isNot(isA<FocusScopeNode>()), reason: label);
    final focused = find.byElementPredicate((e) => e == FocusManager.instance.primaryFocus?.context);
    expect(
      find.descendant(of: focused, matching: find.text(label)),
      findsOneWidget,
      reason: 'Focus on $label',
    );
    expect(find.text(label).hitTestable(), findsOneWidget);
  }

  Future<_Server> startScan(WidgetTester tester) async {
    final server = _Server();
    await pumpSettings(tester, server);
    await press(tester, LogicalKeyboardKey.select);
    await press(tester, LogicalKeyboardKey.arrowDown);
    expectFocus('Scan and build plan');
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expectFocus('Cancel');
    return server;
  }

  testWidgets('cancelling a scan returns D-pad focus to the library picker', (tester) async {
    final server = await startScan(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    server.ready.complete();
    await tester.pumpAndSettle();
    expectFocus('Movies');
  });

  testWidgets('D-pad follows a scan into review and scrolls through unmatched movies', (tester) async {
    final server = await startScan(tester);
    server.ready.complete();
    await tester.pumpAndSettle();
    expectFocus('Show items');
    await press(tester, LogicalKeyboardKey.select);
    expectFocus('Hide items');
    for (var i = 0; i < 20; i++) {
      await press(tester, LogicalKeyboardKey.arrowDown);
      expectFocus('Movie $i');
    }
    await press(tester, LogicalKeyboardKey.select);
    expectFocus('Movie 19');
    expect(find.text('Nothing selected'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.arrowDown);
    expectFocus('Start over');
    await press(tester, LogicalKeyboardKey.arrowUp);
    expectFocus('Movie 19');
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.select);
    expectFocus('Movies');
  });

  testWidgets('D-pad scrolls a saved report across groups and Back returns to settings', (tester) async {
    await pumpSettings(tester, _Server());
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.select);
    expectFocus('Show 0');
    for (var i = 1; i < 20; i++) {
      await press(tester, LogicalKeyboardKey.arrowDown);
      expectFocus('Show $i');
    }
    await press(tester, LogicalKeyboardKey.arrowDown);
    expectFocus('Failed show');
    await tester.sendKeyEvent(LogicalKeyboardKey.goBack, physicalKey: PhysicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Backfill from server'), findsOneWidget);
  });
}
