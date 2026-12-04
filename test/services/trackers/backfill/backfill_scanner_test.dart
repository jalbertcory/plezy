import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/library_query.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_item.dart';
import 'package:plezy/media/media_kind.dart';
import 'package:plezy/media/media_library.dart';
import 'package:plezy/media/media_server_client.dart';
import 'package:plezy/models/trackers/anime_ids.dart';
import 'package:plezy/services/trackers/backfill/backfill_plan.dart';
import 'package:plezy/services/trackers/backfill/backfill_scanner.dart';
import 'package:plezy/services/trackers/tracker_id_resolver.dart';
import 'package:plezy/utils/external_ids.dart';
import '../../../test_helpers/media_items.dart';

class _FakeServer implements MediaServerClient {
  final Map<String, List<MediaItem>> libraries;
  final Map<String, List<MediaItem>> episodesByShow;
  final List<LibraryQuery> queries = [];
  final List<String> descendantCalls = [];

  _FakeServer({this.libraries = const {}, this.episodesByShow = const {}});

  @override
  Future<LibraryPage<MediaItem>> fetchLibraryPagedContent(
    String libraryId, {
    required LibraryQuery query,
    MediaKind? libraryKind,
    Object? abort,
  }) async {
    queries.add(query);
    final all = libraries[libraryId] ?? const [];
    final page = all.skip(query.offset).take(query.limit).toList();
    return LibraryPage(items: page, totalCount: all.length, offset: query.offset);
  }

  @override
  Future<List<MediaItem>> fetchPlayableDescendants(String parentId) async {
    descendantCalls.add(parentId);
    return episodesByShow[parentId] ?? const [];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Resolves ids from fixed tables: movies by item id, episodes by
/// "show:season:episode" to an anime id plus an optional mapped episode.
class _FakeResolver implements TrackerIdResolver {
  final Map<String, int> movies;
  final Map<String, ({int mal, int? mapped})> episodes;
  final List<bool> includeAnimeProgressArgs = [];

  _FakeResolver({this.movies = const {}, this.episodes = const {}});

  @override
  Future<TrackerIds?> resolveForMovie(String itemId) async {
    final mal = movies[itemId];
    if (mal == null) return null;
    return TrackerIds(
      external: const ExternalIds(),
      anime: AnimeIds(mal: mal),
    );
  }

  @override
  Future<TrackerIds?> resolveShowForEpisode(
    MediaItem episode, {
    bool includeAnimeProgress = true,
    bool includeCurrentEpisode = true,
  }) async {
    includeAnimeProgressArgs.add(includeAnimeProgress);
    final hit = episodes['${episode.grandparentId}:${episode.parentIndex}:${episode.index}'];
    if (hit == null) return const TrackerIds(external: ExternalIds(), anime: null);
    return TrackerIds(
      external: const ExternalIds(),
      anime: AnimeIds(mal: hit.mal),
      animeEpisodeNumber: hit.mapped,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _movies = MediaLibrary(id: 'm', backend: MediaBackend.plex, title: 'Movies', kind: MediaKind.movie);
const _shows = MediaLibrary(id: 's', backend: MediaBackend.plex, title: 'Anime', kind: MediaKind.show);
const _music = MediaLibrary(id: 'a', backend: MediaBackend.plex, title: 'Music', kind: MediaKind.artist);

MediaItem _movie(String id, {bool watched = true}) =>
    testMediaItem(id: id, kind: MediaKind.movie, title: 'Movie $id', viewCount: watched ? 1 : 0);

MediaItem _show(String id, {int viewed = 1}) =>
    testMediaItem(id: id, kind: MediaKind.show, title: 'Show $id', leafCount: 50, viewedLeafCount: viewed);

MediaItem _ep(String show, int season, int number, {bool watched = true}) => testMediaItem(
  id: '$show-$season-$number',
  kind: MediaKind.episode,
  grandparentId: show,
  grandparentTitle: 'Show $show',
  parentIndex: season,
  index: number,
  viewCount: watched ? 1 : 0,
);

BackfillScanner _scanner(_FakeServer server, _FakeResolver resolver) =>
    BackfillScanner(server, entryId: (anime) => anime?.mal, resolver: resolver);

void main() {
  test('watched movies map to one-unit sources; unwatched and unmapped are handled', () async {
    final server = _FakeServer(
      libraries: {
        'm': [_movie('1'), _movie('2', watched: false), _movie('3')],
      },
    );
    final scan = await _scanner(server, _FakeResolver(movies: {'1': 100})).scan([_movies]);

    expect(scan.watchedItems, 2);
    expect(scan.sources, hasLength(1));
    expect(scan.sources.single.animeId, 100);
    expect(scan.sources.single.isMovie, isTrue);
    expect(scan.sources.single.target, 1);
    expect(scan.unmatched.map((u) => u.title), ['Movie 3']);
    expect(server.queries.single.kind, MediaKind.movie);
  });

  test('a show uses the highest mapped episode number over the count', () async {
    final server = _FakeServer(
      libraries: {
        's': [_show('a')],
      },
      episodesByShow: {
        'a': [_ep('a', 1, 1), _ep('a', 1, 2), _ep('a', 1, 3, watched: false), _ep('a', 1, 14)],
      },
    );
    final resolver = _FakeResolver(
      episodes: {
        'a:1:1': (mal: 7, mapped: 1),
        'a:1:2': (mal: 7, mapped: 2),
        'a:1:3': (mal: 7, mapped: 3),
        'a:1:14': (mal: 7, mapped: 14),
      },
    );
    final scan = await _scanner(server, resolver).scan([_shows]);

    final source = scan.sources.single;
    expect(source.animeId, 7);
    expect(source.target, 14);
    expect(source.watchedItems, 3);
    expect(source.title, 'Show a');
    expect(scan.watchedItems, 3);
    // The backfill never asks the per-episode progress resolver.
    expect(resolver.includeAnimeProgressArgs, everyElement(isFalse));
  });

  test('without episode mappings the target is the watched count', () async {
    final server = _FakeServer(
      libraries: {
        's': [_show('b')],
      },
      episodesByShow: {
        'b': [_ep('b', 1, 4), _ep('b', 1, 5)],
      },
    );
    final scan = await _scanner(
      server,
      _FakeResolver(episodes: {'b:1:4': (mal: 9, mapped: null), 'b:1:5': (mal: 9, mapped: null)}),
    ).scan([_shows]);
    expect(scan.sources.single.target, 2);
  });

  test('seasons mapping to separate entries become separate sources', () async {
    final server = _FakeServer(
      libraries: {
        's': [_show('c')],
      },
      episodesByShow: {
        'c': [_ep('c', 1, 1), _ep('c', 2, 1), _ep('c', 2, 2), _ep('c', 0, 1)],
      },
    );
    final scan = await _scanner(
      server,
      _FakeResolver(
        episodes: {
          'c:1:1': (mal: 1, mapped: 1),
          'c:2:1': (mal: 2, mapped: 1),
          'c:2:2': (mal: 2, mapped: 2),
          'c:0:1': (mal: 3, mapped: null),
        },
      ),
    ).scan([_shows]);

    final byId = {for (final s in scan.sources) s.animeId: s};
    expect(byId[1]!.title, 'Show c');
    expect(byId[2]!.title, 'Show c (S2)');
    expect(byId[2]!.target, 2);
    expect(byId[3]!.title, 'Show c (Specials)');
  });

  test('a show with watched but unmapped episodes is reported unmatched', () async {
    final server = _FakeServer(
      libraries: {
        's': [_show('d'), _show('e', viewed: 0)],
      },
      episodesByShow: {
        'd': [_ep('d', 1, 1)],
      },
    );
    final scan = await _scanner(server, _FakeResolver()).scan([_shows]);
    expect(scan.sources, isEmpty);
    expect(scan.unmatched.map((u) => u.title), ['Show d']);
    // Unwatched shows are never expanded.
    expect(server.descendantCalls, ['d']);
  });

  test('other library kinds are ignored', () async {
    final server = _FakeServer();
    final scan = await _scanner(server, _FakeResolver()).scan([_music]);
    expect(scan.sources, isEmpty);
    expect(server.queries, isEmpty);
  });

  test('a cancelled token stops the scan', () async {
    final server = _FakeServer(
      libraries: {
        'm': [_movie('1')],
      },
    );
    final cancel = BackfillCancelToken()..cancel();
    await expectLater(
      _scanner(server, _FakeResolver(movies: {'1': 1})).scan([_movies], cancel: cancel),
      throwsA(isA<BackfillCancelledException>()),
    );
  });
}
