import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/services/server_migration/migration_matcher.dart';
import 'package:plezy/services/server_migration/migration_models.dart';
import 'package:plezy/utils/external_ids.dart';

MigrationRow _movie(
  String id,
  String title, {
  int? year = 2001,
  ExternalIds ids = const ExternalIds(),
  bool watched = true,
  DateTime? at,
}) => MigrationRow(
  id: id,
  kind: MigrationKind.movie,
  title: title,
  year: year,
  ids: ids,
  watched: watched,
  lastWatchedAt: at,
);

MigrationRow _show(String id, String title, {int? year = 2010, ExternalIds ids = const ExternalIds()}) =>
    MigrationRow(id: id, kind: MigrationKind.show, title: title, year: year, ids: ids);

MigrationRow _ep(
  String id,
  String showId,
  int? season,
  int? episode, {
  bool watched = false,
  ExternalIds ids = const ExternalIds(),
  DateTime? at,
}) => MigrationRow(
  id: id,
  kind: MigrationKind.episode,
  title: 'Episode $episode',
  ids: ids,
  showId: showId,
  showTitle: 'Show $showId',
  season: season,
  episode: episode,
  watched: watched,
  lastWatchedAt: at,
);

MigrationPlan _plan(List<MigrationRow> source, List<MigrationRow> target, [Map<String, String> decisions = const {}]) =>
    buildMigrationPlan(MigrationScan(source), MigrationScan(target), decisions: decisions);

List<String> _written(MigrationPlan plan) => [for (final w in plan.writes) w.target.id];

void main() {
  group('movies', () {
    test('match by the first id kind that has a hit, in IMDb, TMDB, TVDB order', () {
      final plan = _plan(
        [
          _movie('p1', 'Alpha', ids: const ExternalIds(imdb: 'tt1', tmdb: 10)),
          _movie('p2', 'Beta', ids: const ExternalIds(imdb: 'tt-missing', tmdb: 20)),
        ],
        [
          _movie('j1', 'Alpha', watched: false, ids: const ExternalIds(imdb: 'tt1')),
          // Would match p1 by TMDB, but IMDb already decided.
          _movie('j1-tmdb', 'Alpha other', watched: false, ids: const ExternalIds(tmdb: 10)),
          _movie('j2', 'Beta', watched: false, ids: const ExternalIds(tmdb: 20)),
        ],
      );
      expect(_written(plan), unorderedEquals(['j1', 'j2']));
    });

    test('a TMDB movie id never matches a show with the same number', () {
      final plan = _plan(
        [_movie('p1', 'Alpha', ids: const ExternalIds(tmdb: 5))],
        [_show('j-show', 'Something else', ids: const ExternalIds(tmdb: 5))],
      );
      expect(plan.writes, isEmpty);
      expect(plan.skipped.single.reason, MigrationSkipReason.noMatch);
    });

    test('every Jellyfin copy of a movie is written, and several Plex copies merge into one write', () {
      final early = DateTime.utc(2020, 1, 1), late = DateTime.utc(2024, 6, 1);
      final plan = _plan(
        [
          _movie('p1', 'Alpha', ids: const ExternalIds(tmdb: 1), at: early),
          _movie('p1-4k', 'Alpha', ids: const ExternalIds(tmdb: 1), at: late),
        ],
        [
          _movie('j-hd', 'Alpha', watched: false, ids: const ExternalIds(tmdb: 1)),
          _movie('j-4k', 'Alpha', watched: false, ids: const ExternalIds(tmdb: 1)),
        ],
      );
      expect(_written(plan), unorderedEquals(['j-hd', 'j-4k']));
      expect(plan.writes.every((w) => w.watchedAt == late), isTrue);
    });

    test('already watched on Jellyfin is counted, not written; unwatched on Plex is ignored', () {
      final plan = _plan(
        [
          _movie('p1', 'Alpha', ids: const ExternalIds(tmdb: 1)),
          _movie('p2', 'Beta', ids: const ExternalIds(tmdb: 2), watched: false),
        ],
        [
          _movie('j1', 'Alpha', watched: true, ids: const ExternalIds(tmdb: 1)),
          _movie('j2', 'Beta', watched: false, ids: const ExternalIds(tmdb: 2)),
        ],
      );
      expect(plan.writes, isEmpty);
      expect(plan.alreadyWatched, 1);
      expect(plan.skipped, isEmpty);
    });
  });

  group('episodes', () {
    final plexShow = _show('ps', 'Show', ids: const ExternalIds(tvdb: 100));
    final jfShow = _show('js', 'Show', ids: const ExternalIds(tvdb: 100));

    test('match by episode id first, then by number where season counts agree', () {
      final plan = _plan(
        [
          plexShow,
          _ep('p-e1', 'ps', 1, 1, watched: true, ids: const ExternalIds(tvdb: 9001)),
          _ep('p-e2', 'ps', 1, 2, watched: true),
          _ep('p-e3', 'ps', 1, 3),
        ],
        [
          jfShow,
          // Numbered differently, but the TVDB id pairs it.
          _ep('j-e1', 'js', 1, 7, ids: const ExternalIds(tvdb: 9001)),
          _ep('j-e2', 'js', 1, 2),
          _ep('j-e3', 'js', 1, 3),
        ],
      );
      expect(_written(plan), unorderedEquals(['j-e1', 'j-e2']));
      expect(plan.writes.first.groupTitle, 'Show (2010)');
    });

    test('a season with different episode counts is reported as numbering differs', () {
      final plan = _plan(
        [plexShow, _ep('p-e1', 'ps', 1, 1, watched: true), _ep('p-e2', 'ps', 1, 2, watched: true)],
        [jfShow, _ep('j-e1', 'js', 1, 1), _ep('j-e2', 'js', 1, 2), _ep('j-e3', 'js', 1, 3)],
      );
      expect(plan.writes, isEmpty);
      final skip = plan.skipped.single;
      expect(skip.reason, MigrationSkipReason.numberingDiffers);
      expect(skip.title, 'Show (2010) · Season 1');
      expect(skip.watchedCount, 2);
    });

    test('specials match by id only', () {
      final plan = _plan(
        [
          plexShow,
          _ep('p-s1', 'ps', 0, 1, watched: true),
          _ep('p-s2', 'ps', 0, 2, watched: true, ids: const ExternalIds(imdb: 'tt-sp')),
        ],
        [jfShow, _ep('j-s1', 'js', 0, 1), _ep('j-s2', 'js', 0, 2, ids: const ExternalIds(imdb: 'tt-sp'))],
      );
      expect(_written(plan), ['j-s2']);
      expect(plan.skipped.single.title, 'Show (2010) · Specials');
      expect(plan.skipped.single.reason, MigrationSkipReason.noMatch);
    });

    test('episode ids never pair across shows', () {
      final plan = _plan(
        [plexShow, _ep('p-e1', 'ps', 1, 1, watched: true, ids: const ExternalIds(tvdb: 55))],
        [
          jfShow,
          _show('other', 'Other', ids: const ExternalIds(tvdb: 200)),
          _ep('j-other', 'other', 1, 1, ids: const ExternalIds(tvdb: 55)),
        ],
      );
      expect(plan.writes, isEmpty);
      expect(plan.skipped.single.reason, MigrationSkipReason.noMatch);
    });

    test('shows with nothing watched are ignored entirely', () {
      final plan = _plan([plexShow, _ep('p-e1', 'ps', 1, 1)], [jfShow, _ep('j-e1', 'js', 1, 1)]);
      expect(plan.writes, isEmpty);
      expect(plan.skipped, isEmpty);
      expect(plan.suggestions, isEmpty);
    });
  });

  group('possible matches', () {
    test('a similar title of the same kind within a year is suggested, not written', () {
      final plan = _plan(
        [_movie('p1', 'The Matrix', year: 1999)],
        [
          _movie('j1', 'Matrix', year: 1999, watched: false),
          _movie('j-far', 'Matrix', year: 2005, watched: false),
          _show('j-show', 'The Matrix', year: 1999),
        ],
      );
      expect(plan.writes, isEmpty);
      final suggestion = plan.suggestions.single;
      expect(suggestion.isPending, isTrue);
      expect([for (final c in suggestion.candidates) c.id], ['j1']);
      expect(plan.skipped, isEmpty);
    });

    test('an approval makes the pair a match, and a show approval pairs its episodes', () {
      final plan = _plan(
        [_show('ps', 'Shingeki no Kyojin'), _ep('p-e1', 'ps', 1, 1, watched: true), _ep('p-e2', 'ps', 1, 2)],
        [_show('js', 'Shingeki no Kyojin (TV)'), _ep('j-e1', 'js', 1, 1), _ep('j-e2', 'js', 1, 2)],
        {'ps': 'js'},
      );
      expect(_written(plan), ['j-e1']);
      expect(plan.suggestions.single.decision, 'js');
      expect(plan.pendingSuggestions, 0);
    });

    test('"Not a match" is remembered and reported, and nothing is written', () {
      final plan = _plan([_movie('p1', 'Alpha')], [_movie('j1', 'Alpha', watched: false)], {'p1': ''});
      expect(plan.writes, isEmpty);
      expect(plan.suggestions.single.decision, '');
      expect(plan.skipped.single.reason, MigrationSkipReason.rejected);
    });

    test('an approval whose Jellyfin item is gone is stale and ignored', () {
      final plan = _plan([_movie('p1', 'Alpha')], [_movie('j2', 'Alpha', watched: false)], {'p1': 'j-gone'});
      expect(plan.staleDecisions, {'p1'});
      expect(plan.suggestions.single.isPending, isTrue);
      expect(plan.writes, isEmpty);
    });

    test('titles already matched by id are not offered to other Plex titles', () {
      final plan = _plan(
        [_movie('p1', 'Alpha', ids: const ExternalIds(tmdb: 1)), _movie('p2', 'Alpha')],
        [_movie('j1', 'Alpha', watched: false, ids: const ExternalIds(tmdb: 1))],
      );
      expect(_written(plan), ['j1']);
      expect(plan.suggestions, isEmpty);
      expect(plan.skipped.single.title, 'Alpha (2001)');
    });

    test('at most three suggestions, best first', () {
      final plan = _plan(
        [_movie('p1', 'Alpha Beta')],
        [
          for (final (id, title) in [
            ('a', 'Alpha Betas'),
            ('b', 'Alpha Beta'),
            ('c', 'Alpha Beta Gamma'),
            ('d', 'The Alpha Beta Extended'),
            ('e', 'Alpha-Beta!'),
          ])
            _movie(id, title, watched: false),
        ],
      );
      final ids = [for (final c in plan.suggestions.single.candidates) c.id];
      expect(ids, hasLength(maxMigrationSuggestions));
      expect(ids.take(2), unorderedEquals(['b', 'e']));
    });
  });

  group('titles', () {
    test('normalization drops case, accents, punctuation and a leading article', () {
      expect(normalizeMigrationTitle('The Amélie: Café & Co.'), 'amelie cafe and co');
      expect(normalizeMigrationTitle('A Quiet Place'), 'quiet place');
    });

    test('similarity: equal, contained, close and different', () {
      expect(titleSimilarity('The Office', 'office'), 1);
      expect(titleSimilarity('Office', 'The Office (US)'), 0.9);
      expect(titleSimilarity('Spirited Away', 'Spirited Awayy'), greaterThanOrEqualTo(migrationSimilarityThreshold));
      expect(titleSimilarity('Alien', 'Aliens vs Predator'), lessThan(migrationSimilarityThreshold));
      expect(titleSimilarity('Up', 'Cars'), lessThan(migrationSimilarityThreshold));
    });
  });
}
