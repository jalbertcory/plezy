import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plezy/models/trackers/anime_list_snapshot.dart';
import 'package:plezy/services/trackers/anilist/anilist_client.dart';
import 'package:plezy/services/trackers/anilist/anilist_tracker.dart';
import 'package:plezy/services/trackers/backfill/backfill_plan.dart';
import 'package:plezy/services/trackers/backfill/backfill_planner.dart';
import 'package:plezy/services/trackers/backfill/backfill_runner.dart';
import 'package:plezy/services/trackers/backfill/backfill_scanner.dart';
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

const _watchingAt2 = AnimeListSnapshot(
  updatedAt: '2026-12-01T12:00:00+00:00',
  episodeCount: 12,
  status: AnimeListStatus.watching,
  progress: 2,
);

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

    http.Response detail(Map<String, dynamic>? status, {int total = 12}) => http.Response(
      jsonEncode({
        'id': 21,
        'title': 'Fixture',
        'num_episodes': total,
        if (status != null)
          'my_list_status': {'score': 0, 'is_rewatching': false, 'updated_at': '2026-12-01T12:00:00+00:00', ...status},
      }),
      200,
    );

    const scan = BackfillScan(
      sources: [BackfillSource(animeId: 21, title: 'Fixture', isMovie: false, target: 6, watchedItems: 6)],
      unmatched: [],
      watchedItems: 6,
    );
    final runner = BackfillRunner(tracker, delay: (_, _) async {});

    MockClient malServer(Map<String, dynamic>? listStatus, List<http.Request> requests) => MockClient((request) async {
      requests.add(request);
      if (request.method == 'GET') {
        if (request.url.path.endsWith('/animelist')) return http.Response('{"data":[],"paging":{}}', 200);
        return detail(listStatus);
      }
      if (request.method == 'PUT') {
        final fields = request.bodyFields;
        return http.Response(
          jsonEncode({
            'status': fields['status'],
            'num_episodes_watched': int.parse(fields['num_watched_episodes']!),
            'is_rewatching': false,
          }),
          200,
        );
      }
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

    for (final (title, watched, total) in [
      ('Aoashi Season 2', 11, 12),
      ('Fairy Tail', 16, 102),
      ('The Apothecary Diaries Season 3', 11, 12),
    ]) {
      test('$title preserves $watched/$total when local is equal or behind', () async {
        tracker.rebindSession(
          _session(),
          onSessionInvalidated: () {},
          httpClient: MockClient((request) async {
            expect(request.method, 'GET');
            expect(request.url.path, '/v2/anime/21');
            expect(request.url.queryParameters['fields'], 'id,num_episodes,my_list_status');
            return detail({'status': 'watching', 'num_episodes_watched': watched}, total: total);
          }),
        );
        final snapshot = (await tracker.readBackfillEntries([21]))[21]!;
        expect(snapshot.progress, watched);
        expect(snapshot.episodeCount, total);
        for (final target in [watched, watched - 2]) {
          final source = BackfillSource(
            animeId: 21,
            title: title,
            isMovie: false,
            target: target,
            watchedItems: target,
          );
          expect(planBackfillEntry(source, snapshot).action, BackfillAction.skip);
        }
      });
    }

    test('one DNS retry recovers without sending a write', () async {
      var calls = 0;
      tracker.rebindSession(
        _session(),
        onSessionInvalidated: () {},
        httpClient: MockClient((request) async {
          expect(request.method, 'GET');
          if (++calls == 1) throw http.ClientException('Failed host lookup: api.myanimelist.net');
          return detail({'status': 'watching', 'num_episodes_watched': 2});
        }),
      );
      final plan = await runner.plan(scan);
      expect(plan.entries.single.before!.progress, 2);
      expect(calls, 2);
    });

    test('persistent failures and malformed reads never become selectable', () async {
      for (final response in <Object>[
        TimeoutException('timeout'),
        http.ClientException('Failed host lookup'),
        http.Response('', 403),
        http.Response('', 429),
        http.Response('', 503),
        http.Response('{}', 200),
        http.Response('oops', 200),
        http.Response('{"id":22,"num_episodes":12}', 200),
        detail({'status': 'watching', 'num_watched_episodes': 2}),
        detail({'status': 'watching', 'num_episodes_watched': 2, 'is_rewatching': null}),
      ]) {
        final requests = <String>[];
        tracker.rebindSession(
          _session(),
          onSessionInvalidated: () {},
          httpClient: MockClient((request) async {
            requests.add(request.method);
            if (response is Exception) throw response;
            return response as http.Response;
          }),
        );
        final plan = await runner.plan(scan);
        expect(plan.entries.single.action, BackfillAction.error);
        expect(plan.entries.single.selectedByDefault, isFalse);
        expect((await runner.apply(plan, plan.entries)).results, isEmpty);
        expect(requests, response is Exception ? ['GET', 'GET'] : ['GET']);
      }
    });

    test('an opted-in add checks the authenticated list before a fresh GET', () async {
      final requests = <http.Request>[];
      tracker.rebindSession(_session(), onSessionInvalidated: () {}, httpClient: malServer(null, requests));
      final plan = await runner.plan(scan);
      expect(plan.entries.single.action, BackfillAction.add);
      expect(plan.entries.single.selectedByDefault, isFalse);
      expect((await runner.apply(plan, plan.entries)).results.single.kind, BackfillResultKind.written);
      expect(requests.map((r) => r.method), ['GET', 'GET', 'GET', 'PUT']);
      expect(requests[1].url.path, '/v2/users/@me/animelist');
    });

    test('an add follows verified offsets and never forwards credentials to the supplied host', () async {
      for (final found in [false, true]) {
        final requests = <http.Request>[];
        tracker.rebindSession(
          _session(),
          onSessionInvalidated: () {},
          httpClient: MockClient((request) async {
            requests.add(request);
            if (request.url.path.endsWith('/animelist')) {
              final first = request.url.queryParameters['offset'] == '0';
              return http.Response(
                jsonEncode({
                  'data': [
                    {
                      'node': {
                        'id': first
                            ? 20
                            : found
                            ? 21
                            : 22,
                      },
                    },
                  ],
                  'paging': {if (first) 'next': 'https://example.invalid/v2/users/@me/animelist?offset=1&limit=1000'},
                }),
                200,
              );
            }
            if (request.method == 'PUT') {
              return http.Response('{"status":"watching","num_episodes_watched":6,"is_rewatching":false}', 200);
            }
            return detail(null);
          }),
        );
        final plan = await runner.plan(scan);
        final result = (await runner.apply(plan, plan.entries)).results.single;
        expect(result.kind, found ? BackfillResultKind.failed : BackfillResultKind.written);
        expect(requests.map((r) => r.url.host), everyElement('api.myanimelist.net'));
        expect(requests[2].url.queryParameters['offset'], '1');
        expect(requests.map((r) => r.method), found ? ['GET', 'GET', 'GET'] : ['GET', 'GET', 'GET', 'GET', 'PUT']);
      }
    });

    test('malformed pagination blocks additions before another request', () async {
      for (final rows in [
        [],
        [
          {
            'node': {'id': 20},
          },
        ],
      ]) {
        final methods = <String>[];
        tracker.rebindSession(
          _session(),
          onSessionInvalidated: () {},
          httpClient: MockClient((request) async {
            methods.add(request.method);
            if (methods.length == 1) return detail(null);
            return http.Response(
              jsonEncode({
                'data': rows,
                'paging': {'next': 'https://api.myanimelist.net/v2/users/@me/animelist?offset=0'},
              }),
              200,
            );
          }),
        );
        final plan = await runner.plan(scan);
        expect((await runner.apply(plan, plan.entries)).results.single.kind, BackfillResultKind.failed);
        expect(methods, ['GET', 'GET']);
      }
    });

    test('cancellation or rebind during list pacing stops the next request', () async {
      for (final rebind in [false, true]) {
        final requests = <http.Request>[];
        final cancel = BackfillCancelToken();
        tracker.rebindSession(_session(), onSessionInvalidated: () {}, httpClient: malServer(null, requests));
        final plan = await runner.plan(scan);
        final paced = BackfillRunner(
          tracker,
          delay: (duration, token) async {
            expect(duration, tracker.backfillRequestInterval);
            if (rebind) {
              tracker.rebindSession(null, onSessionInvalidated: () {});
            } else {
              token!.cancel();
            }
          },
        );
        final result = (await paced.apply(plan, plan.entries, cancel: cancel)).results.single;
        expect(result.kind, rebind ? BackfillResultKind.accountChanged : BackfillResultKind.cancelled);
        expect(requests.map((r) => r.method), ['GET', 'GET']);
      }
    });

    test('cancelling during the final GET prevents the PUT', () async {
      final cancel = BackfillCancelToken();
      final methods = <String>[];
      tracker.rebindSession(
        _session(),
        onSessionInvalidated: () {},
        httpClient: MockClient((request) async {
          methods.add(request.method);
          if (methods.length == 2) cancel.cancel();
          return detail({'status': 'watching', 'num_episodes_watched': 2});
        }),
      );
      final plan = await runner.plan(scan);
      expect(
        (await runner.apply(plan, plan.entries, cancel: cancel)).results.single.kind,
        BackfillResultKind.cancelled,
      );
      expect(methods, ['GET', 'GET']);
    });

    test('missing detail status cannot overwrite a listed anime', () async {
      final methods = <String>[];
      tracker.rebindSession(
        _session(),
        onSessionInvalidated: () {},
        httpClient: MockClient((request) async {
          methods.add(request.method);
          return request.url.path.endsWith('/animelist')
              ? http.Response('{"data":[{"node":{"id":21}}],"paging":{}}', 200)
              : detail(null);
        }),
      );
      final plan = await runner.plan(scan);
      expect((await runner.apply(plan, plan.entries)).results.single.kind, BackfillResultKind.failed);
      expect(methods, ['GET', 'GET']);
    });

    test('changed status, total, rewatch or failed final read blocks PUT', () async {
      for (final response in [
        // The default MAL detail example omits the finished rewatch count.
        detail({'status': 'watching', 'num_episodes_watched': 2, 'updated_at': '2026-12-02T12:00:00+00:00'}),
        detail({'status': 'watching', 'num_episodes_watched': 2, 'num_times_rewatched': 1}),
        detail({'status': 'on_hold', 'num_episodes_watched': 2}),
        detail({'status': 'watching', 'num_episodes_watched': 2}, total: 24),
        detail({'status': 'watching', 'num_episodes_watched': 2, 'is_rewatching': true}),
        http.Response('', 403),
        http.Response('', 500),
      ]) {
        final methods = <String>[];
        tracker.rebindSession(
          _session(),
          onSessionInvalidated: () {},
          httpClient: MockClient((request) async {
            methods.add(request.method);
            return methods.length == 1 ? detail({'status': 'watching', 'num_episodes_watched': 2}) : response;
          }),
        );
        final plan = await runner.plan(scan);
        expect((await runner.apply(plan, plan.entries)).results.single.kind, isNot(BackfillResultKind.written));
        expect(methods, ['GET', 'GET']);
      }
    });

    test('a lower target is refused even if preview and current match', () async {
      final requests = <http.Request>[];
      tracker.rebindSession(
        _session(),
        onSessionInvalidated: () {},
        httpClient: malServer({'status': 'watching', 'num_episodes_watched': 2}, requests),
      );
      expect(
        await tracker.writeBackfillProgress(
          binding: tracker.accountBinding!,
          animeId: 21,
          expected: _watchingAt2,
          progress: 1,
          completed: false,
        ),
        BackfillWriteOutcome.unsafeTarget,
      );
      expect(requests.single.method, 'GET');
    });

    test('distinguish unauthorized and unconfirmed PUT without replay', () async {
      for (final code in [401, 200, 503, 204, null]) {
        final methods = <String>[];
        tracker.rebindSession(
          _session(),
          onSessionInvalidated: () {},
          httpClient: MockClient((request) async {
            methods.add(request.method);
            if (request.method == 'PUT') {
              if (code == null) throw TimeoutException('No response');
              return http.Response('{}', code);
            }
            return detail({'status': 'watching', 'num_episodes_watched': 2});
          }),
        );
        final plan = await runner.plan(scan);
        expect(
          (await runner.apply(plan, plan.entries)).results.single.kind,
          code == 401 ? BackfillResultKind.failed : BackfillResultKind.unconfirmed,
        );
        expect(methods, ['GET', 'GET', 'PUT']);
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
