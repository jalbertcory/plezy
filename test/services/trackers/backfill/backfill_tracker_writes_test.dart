import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plezy/models/trackers/anime_list_snapshot.dart';
import 'package:plezy/services/trackers/anilist/anilist_client.dart';
import 'package:plezy/services/trackers/anilist/anilist_tracker.dart';
import 'package:plezy/services/trackers/backfill/backfill_plan.dart';
import 'package:plezy/services/trackers/backfill/backfill_planner.dart';
import 'package:plezy/services/trackers/backfill/backfill_series_tracker.dart';
import 'package:plezy/services/trackers/mal/mal_client.dart';
import 'package:plezy/services/trackers/mal/mal_tracker.dart';
import 'package:plezy/services/trackers/tracker_session.dart';

// Fabricated session; no real account is involved.
TrackerSession _session() {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  return TrackerSession(
    accessToken: 'fake-token',
    refreshToken: 'fake-refresh',
    expiresAt: now + 86400,
    createdAt: now,
  );
}

const _watchingAt2 = AnimeListSnapshot(episodeCount: 12, status: AnimeListStatus.watching, progress: 2);

void main() {
  group('list status parsing', () {
    test('MAL', () {
      expect(malListStatus('plan_to_watch'), AnimeListStatus.planning);
      expect(malListStatus('watching'), AnimeListStatus.watching);
      expect(malListStatus('completed'), AnimeListStatus.completed);
      expect(malListStatus('on_hold'), AnimeListStatus.onHold);
      expect(malListStatus('dropped'), AnimeListStatus.dropped);
      expect(malListStatus('something_new'), AnimeListStatus.other);
      expect(malListStatus(null), AnimeListStatus.other);
    });

    test('AniList', () {
      expect(anilistListStatus('PLANNING'), AnimeListStatus.planning);
      expect(anilistListStatus('CURRENT'), AnimeListStatus.watching);
      expect(anilistListStatus('REPEATING'), AnimeListStatus.watching);
      expect(anilistListStatus('COMPLETED'), AnimeListStatus.completed);
      expect(anilistListStatus('PAUSED'), AnimeListStatus.onHold);
      expect(anilistListStatus('DROPPED'), AnimeListStatus.dropped);
      expect(anilistListStatus('SOMETHING_NEW'), AnimeListStatus.other);
    });
  });

  group('MAL backfill', () {
    final tracker = MalTracker.instance;
    tearDown(() => tracker.rebindSession(null, onSessionInvalidated: () {}));

    MockClient malServer(Map<String, dynamic>? listStatus, List<http.Request> requests) => MockClient((request) async {
      requests.add(request);
      if (request.method == 'GET') {
        return http.Response(json.encode({'num_episodes': 12, 'my_list_status': ?listStatus}), 200);
      }
      if (request.method == 'PUT') return http.Response('{}', 200);
      fail('Unexpected ${request.method} ${request.url}');
    });

    test('reads status, absence and progress', () async {
      final requests = <http.Request>[];
      tracker.rebindSession(
        _session(),
        onSessionInvalidated: () {},
        httpClient: malServer({'status': 'on_hold', 'num_episodes_watched': 4}, requests),
      );
      final entries = await tracker.readBackfillEntries([21]);
      expect(entries[21]!.status, AnimeListStatus.onHold);
      expect(entries[21]!.progress, 4);

      tracker.rebindSession(_session(), onSessionInvalidated: () {}, httpClient: malServer(null, requests));
      expect((await tracker.readBackfillEntries([21]))[21]!.isOnList, isFalse);
    });

    test('11 of 12 already watched is skipped, even when the server is behind', () async {
      final requests = <http.Request>[];
      tracker.rebindSession(
        _session(),
        onSessionInvalidated: () {},
        httpClient: malServer({'status': 'watching', 'num_episodes_watched': 11}, requests),
      );
      final snapshot = (await tracker.readBackfillEntries([21]))[21]!;
      expect(snapshot.progress, 11);
      for (final target in [11, 9]) {
        final source = BackfillSource(
          animeId: 21,
          title: 'Series',
          isMovie: false,
          target: target,
          watchedItems: target,
        );
        expect(planBackfillEntry(source, snapshot).action, BackfillAction.skip);
      }
    });

    test('explicit zero is valid progress', () async {
      tracker.rebindSession(
        _session(),
        onSessionInvalidated: () {},
        httpClient: malServer({'status': 'watching', 'num_episodes_watched': 0}, []),
      );
      expect((await tracker.readBackfillEntries([21]))[21]!.progress, 0);
    });

    test('missing or invalid progress blocks both planning and the pre-write check', () async {
      final requests = <http.Request>[];
      for (final value in [null, -1, 1.5, 'invalid']) {
        tracker.rebindSession(
          _session(),
          onSessionInvalidated: () {},
          httpClient: malServer({'status': 'watching', 'num_episodes_watched': ?value}, requests),
        );
        await expectLater(tracker.readBackfillEntries([21]), throwsFormatException);
        await expectLater(
          tracker.writeBackfillProgress(
            binding: tracker.accountBinding!,
            animeId: 21,
            expected: const AnimeListSnapshot(episodeCount: 12, status: AnimeListStatus.watching, progress: 0),
            progress: 11,
            completed: false,
          ),
          throwsFormatException,
        );
      }
      expect(requests.every((request) => request.method == 'GET'), isTrue);
    });

    test('an unchanged entry gets only progress and status', () async {
      final requests = <http.Request>[];
      tracker.rebindSession(
        _session(),
        onSessionInvalidated: () {},
        httpClient: malServer({'status': 'watching', 'num_episodes_watched': 2}, requests),
      );
      final outcome = await tracker.writeBackfillProgress(
        binding: tracker.accountBinding!,
        animeId: 21,
        expected: _watchingAt2,
        progress: 12,
        completed: true,
      );
      expect(outcome, BackfillWriteOutcome.written);
      final put = requests.singleWhere((r) => r.method == 'PUT');
      expect(put.url.path, '/v2/anime/21/my_list_status');
      expect(Uri.splitQueryString(put.body), {'num_watched_episodes': '12', 'status': 'completed'});
    });

    test('an entry changed since planning is not written', () async {
      final requests = <http.Request>[];
      tracker.rebindSession(
        _session(),
        onSessionInvalidated: () {},
        httpClient: malServer({'status': 'watching', 'num_episodes_watched': 5}, requests),
      );
      final outcome = await tracker.writeBackfillProgress(
        binding: tracker.accountBinding!,
        animeId: 21,
        expected: _watchingAt2,
        progress: 4,
        completed: false,
      );
      expect(outcome, BackfillWriteOutcome.entryChanged);
      expect(requests.where((r) => r.method == 'PUT'), isEmpty);
    });

    test('a rebound account is not written', () async {
      final requests = <http.Request>[];
      tracker.rebindSession(
        _session(),
        onSessionInvalidated: () {},
        httpClient: malServer({'status': 'watching', 'num_episodes_watched': 2}, requests),
      );
      final planned = tracker.accountBinding!;
      tracker.rebindSession(
        _session(),
        onSessionInvalidated: () {},
        httpClient: malServer({'status': 'watching', 'num_episodes_watched': 2}, requests),
      );
      final outcome = await tracker.writeBackfillProgress(
        binding: planned,
        animeId: 21,
        expected: _watchingAt2,
        progress: 4,
        completed: false,
      );
      expect(outcome, BackfillWriteOutcome.accountChanged);
      expect(requests, isEmpty);
    });
  });

  group('AniList backfill', () {
    final tracker = AnilistTracker.instance;
    tearDown(() => tracker.rebindSession(null, onSessionInvalidated: () {}));

    MockClient anilistServer({
      required List<Map<String, dynamic>> page,
      Map<String, dynamic>? single,
      List<Map<String, dynamic>>? saved,
      List<String>? queries,
    }) => MockClient((request) async {
      final body = json.decode(request.body) as Map<String, dynamic>;
      final query = body['query'] as String;
      queries?.add(query);
      if (query.contains('Page(')) {
        return http.Response(
          json.encode({
            'data': {
              'Page': {'media': page},
            },
          }),
          200,
        );
      }
      if (query.contains('Media(id:')) {
        return http.Response(
          json.encode({
            'data': {'Media': single},
          }),
          200,
        );
      }
      if (query.contains('SaveMediaListEntry')) {
        saved?.add((body['variables'] as Map).cast<String, dynamic>());
        return http.Response(
          json.encode({
            'data': {
              'SaveMediaListEntry': {'id': 1},
            },
          }),
          200,
        );
      }
      fail('Unexpected AniList query: $query');
    });

    test('reads a batch in one request; absent media are left out', () async {
      final queries = <String>[];
      tracker.rebindSession(
        _session(),
        onSessionInvalidated: () {},
        httpClient: anilistServer(
          queries: queries,
          page: [
            {
              'id': 1,
              'episodes': 12,
              'mediaListEntry': {'status': 'PAUSED', 'progress': 3, 'repeat': 0},
            },
            {'id': 2, 'episodes': 24, 'mediaListEntry': null},
          ],
        ),
      );
      final entries = await tracker.readBackfillEntries([1, 2, 3]);
      expect(queries, hasLength(1));
      expect(entries[1]!.status, AnimeListStatus.onHold);
      expect(entries[1]!.progress, 3);
      expect(entries[2]!.isOnList, isFalse);
      expect(entries.containsKey(3), isFalse);
    });

    test('a batch over 50 ids is rejected before any request', () async {
      final client = AnilistClient(
        _session(),
        onSessionInvalidated: () {},
        httpClient: anilistServer(page: const []),
      );
      expect(() => client.getAnimeListSnapshots(List.generate(51, (i) => i)), throwsArgumentError);
    });

    test('an unchanged entry gets progress and status without a repeat count', () async {
      final saved = <Map<String, dynamic>>[];
      tracker.rebindSession(
        _session(),
        onSessionInvalidated: () {},
        httpClient: anilistServer(
          page: const [],
          saved: saved,
          single: {
            'episodes': 12,
            'mediaListEntry': {'status': 'CURRENT', 'progress': 2, 'repeat': 1},
          },
        ),
      );
      final outcome = await tracker.writeBackfillProgress(
        binding: tracker.accountBinding!,
        animeId: 9,
        expected: _watchingAt2,
        progress: 7,
        completed: false,
      );
      expect(outcome, BackfillWriteOutcome.written);
      expect(saved, [
        {'mediaId': 9, 'progress': 7, 'status': 'CURRENT'},
      ]);
    });

    test('a status changed since planning is not written', () async {
      final saved = <Map<String, dynamic>>[];
      tracker.rebindSession(
        _session(),
        onSessionInvalidated: () {},
        httpClient: anilistServer(
          page: const [],
          saved: saved,
          single: {
            'episodes': 12,
            'mediaListEntry': {'status': 'DROPPED', 'progress': 2},
          },
        ),
      );
      final outcome = await tracker.writeBackfillProgress(
        binding: tracker.accountBinding!,
        animeId: 9,
        expected: _watchingAt2,
        progress: 7,
        completed: false,
      );
      expect(outcome, BackfillWriteOutcome.entryChanged);
      expect(saved, isEmpty);
    });
  });
}
