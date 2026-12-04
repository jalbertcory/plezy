import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/server_migration/migration_models.dart';
import 'package:plezy/services/server_migration/migration_rows.dart';

void main() {
  group('plexMigrationRow', () {
    test('reads an episode with new-style guids, numbers and last-viewed time', () {
      final row = plexMigrationRow({
        'ratingKey': 42,
        'type': 'episode',
        'title': 'Pilot',
        'grandparentRatingKey': '7',
        'grandparentTitle': 'Show',
        'parentIndex': '1',
        'index': 2,
        'viewCount': 3,
        'lastViewedAt': 1700000000,
        'Guid': [
          {'id': 'imdb://tt0001'},
          {'id': 'tvdb://555'},
        ],
      })!;
      expect(row.id, '42');
      expect(row.kind, MigrationKind.episode);
      expect(row.showId, '7');
      expect(row.showTitle, 'Show');
      expect((row.season, row.episode), (1, 2));
      expect(row.watched, isTrue);
      expect(row.lastWatchedAt, DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000, isUtc: true));
      expect(row.ids.imdb, 'tt0001');
      expect(row.ids.tvdb, 555);
      expect(row.displayTitle, 'Show · S01E02');
    });

    test('reads a movie from a legacy agent guid and keeps show fields empty', () {
      final row = plexMigrationRow({
        'ratingKey': '9',
        'type': 'movie',
        'title': 'Alpha',
        'year': 2001,
        'guid': 'com.plexapp.agents.themoviedb://603?lang=en',
        'grandparentRatingKey': 'ignored',
      })!;
      expect(row.kind, MigrationKind.movie);
      expect(row.ids.tmdb, 603);
      expect(row.watched, isFalse);
      expect(row.lastWatchedAt, isNull);
      expect(row.showId, isNull);
      expect(row.displayTitle, 'Alpha (2001)');
    });

    test('skips rows without a rating key or of another type', () {
      expect(plexMigrationRow({'type': 'movie', 'title': 'x'}), isNull);
      expect(plexMigrationRow({'ratingKey': '1', 'type': 'season'}), isNull);
    });
  });

  group('jellyfinMigrationRow', () {
    test('reads an episode with provider ids and user data', () {
      final row = jellyfinMigrationRow({
        'Id': 'abc',
        'Type': 'Episode',
        'Name': 'Pilot',
        'SeriesId': 'series-1',
        'SeriesName': 'Show',
        'ParentIndexNumber': 1,
        'IndexNumber': 2,
        'ProviderIds': {'Tvdb': '555', 'Imdb': 'tt0001'},
        'UserData': {'Played': true, 'LastPlayedDate': '2024-05-01T10:00:00.0000000Z'},
      })!;
      expect(row.kind, MigrationKind.episode);
      expect(row.showId, 'series-1');
      expect((row.season, row.episode), (1, 2));
      expect(row.ids.tvdb, 555);
      expect(row.watched, isTrue);
      expect(row.lastWatchedAt, DateTime.utc(2024, 5, 1, 10));
    });

    test('reads a series without user data as unwatched', () {
      final row = jellyfinMigrationRow({
        'Id': 's',
        'Type': 'Series',
        'Name': 'Show',
        'ProductionYear': 2010,
        'ProviderIds': {'Tmdb': '1399'},
      })!;
      expect(row.kind, MigrationKind.show);
      expect(row.ids.tmdb, 1399);
      expect(row.watched, isFalse);
      expect(row.season, isNull);
    });

    test('skips folders, seasons and rows without an id', () {
      expect(jellyfinMigrationRow({'Id': 'x', 'Type': 'Season'}), isNull);
      expect(jellyfinMigrationRow({'Type': 'Movie', 'Name': 'x'}), isNull);
    });
  });
}
