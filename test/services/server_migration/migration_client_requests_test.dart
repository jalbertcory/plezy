import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:plezy/database/app_database.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/services/plex_api_cache.dart';
import 'package:plezy/services/server_migration/migration_models.dart';
import 'package:plezy/services/server_migration/migration_runner.dart';

import '../../test_helpers/backend_client_fixtures.dart';
import '../../test_helpers/http_fixtures.dart';
import '../../test_helpers/media_items.dart';

void main() {
  group('Plex source', () {
    late AppDatabase database;

    setUp(() {
      database = AppDatabase.forTesting(NativeDatabase.memory());
      PlexApiCache.initialize(database);
    });

    tearDown(() => database.close());

    test('reads a section page by type with guids and container paging', () async {
      final requests = <Uri>[];
      final client = testPlexClient(
        handler: (request) async {
          requests.add(request.url);
          return jsonResponse({
            'MediaContainer': {
              'totalSize': 3,
              'Metadata': [
                {
                  'ratingKey': '11',
                  'type': 'episode',
                  'title': 'Pilot',
                  'grandparentRatingKey': '10',
                  'parentIndex': 1,
                  'index': 1,
                  'viewCount': 1,
                  'Guid': [
                    {'id': 'tvdb://77'},
                  ],
                },
                {'ratingKey': '12', 'type': 'season'},
              ],
            },
          });
        },
      );

      final page = await PlexMigrationSource(client).fetchPage('5 a', MigrationKind.episode, start: 200, size: 100);

      final url = requests.single;
      expect(url.path, '/library/sections/5%20a/all');
      expect(url.queryParameters['type'], '4');
      expect(url.queryParameters['includeGuids'], '1');
      expect(url.queryParameters['X-Plex-Container-Start'], '200');
      expect(url.queryParameters['X-Plex-Container-Size'], '100');
      expect(page.total, 3);
      expect([for (final r in page.rows) r.id], ['11']);
      expect(page.rows.single.ids.tvdb, 77);
    });
  });

  group('Jellyfin target', () {
    test('indexes a library recursively with provider ids and user data', () async {
      final requests = <Uri>[];
      final client = testJellyfinClient(
        handler: (request) async {
          requests.add(request.url);
          return jsonResponse({
            'TotalRecordCount': 1,
            'Items': [
              {
                'Id': 'm1',
                'Type': 'Movie',
                'Name': 'Alpha',
                'ProviderIds': {'Tmdb': '1'},
                'UserData': {'Played': false},
              },
            ],
          });
        },
      );

      final page = await JellyfinMigrationTarget(client).fetchPage('lib-1', start: 0, size: 200);

      final query = requests.single.queryParameters;
      expect(requests.single.path, '/Items');
      expect(query['userId'], 'user-1');
      expect(query['ParentId'], 'lib-1');
      expect(query['Recursive'], 'true');
      expect(query['IncludeItemTypes'], 'Movie,Series,Episode');
      expect(query['Fields'], 'ProviderIds');
      expect(query['EnableUserData'], 'true');
      expect(query['StartIndex'], '0');
      expect(query['Limit'], '200');
      expect(page.total, 1);
      expect(page.rows.single.ids.tmdb, 1);
    });

    test('rechecks played flags by id; missing ids are left out', () async {
      final requests = <Uri>[];
      final client = testJellyfinClient(
        handler: (request) async {
          requests.add(request.url);
          return jsonResponse({
            'Items': [
              {
                'Id': 'a',
                'UserData': {'Played': true},
              },
              {'Id': 'b'},
            ],
          });
        },
      );

      final states = await JellyfinMigrationTarget(client).playedStates(['a', 'b', 'gone']);

      expect(requests.single.queryParameters['Ids'], 'a,b,gone');
      expect(states, {'a': true, 'b': false});
      expect(await JellyfinMigrationTarget(client).playedStates(const []), isEmpty);
      expect(requests, hasLength(1));
    });

    test('marks played with the Plex date; markWatched still sends no date', () async {
      final requests = <http.Request>[];
      final client = testJellyfinClient(
        handler: (request) async {
          requests.add(request);
          return jsonResponse({'Played': true, 'PlaybackPositionTicks': 0});
        },
      );

      await JellyfinMigrationTarget(client).markPlayed('item-1', DateTime.utc(2024, 3, 2, 1));
      await client.markWatched(
        testMediaItem(id: 'item-2', backend: MediaBackend.jellyfin, kind: MediaKind.movie, serverId: 'srv-1'),
      );

      expect(requests[0].method, 'POST');
      expect(requests[0].url.path, '/UserPlayedItems/item-1');
      expect(requests[0].url.queryParameters['datePlayed'], '2024-03-02T01:00:00.000Z');
      expect(requests[1].url.path, '/UserPlayedItems/item-2');
      expect(requests[1].url.queryParameters.containsKey('datePlayed'), isFalse);
    });
  });
}
