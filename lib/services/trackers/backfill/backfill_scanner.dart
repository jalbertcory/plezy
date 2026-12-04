import '../../../media/library_query.dart';
import '../../../media/media_item.dart';
import '../../../media/media_kind.dart';
import '../../../media/media_library.dart';
import '../../../media/media_server_client.dart';
import '../../../models/trackers/anime_ids.dart';
import '../../../utils/app_logger.dart';
import '../tracker_id_resolver.dart';
import 'backfill_plan.dart';

/// The server side of a backfill: every watched movie and episode in the
/// chosen libraries, grouped by the tracker list entry it maps to.
class BackfillScan {
  final List<BackfillSource> sources;
  final List<BackfillUnmatched> unmatched;

  /// Watched movies and episodes found, matched or not.
  final int watchedItems;

  const BackfillScan({required this.sources, required this.unmatched, required this.watchedItems});
}

/// Reads watch state from a media server. Read-only: it never writes to the
/// server or to a tracker.
class BackfillScanner {
  static const int _pageSize = 200;

  final MediaServerClient _client;
  final TrackerIdResolver _resolver;

  /// Picks the tracker's own id from the resolved anime ids, such as
  /// MAL's or AniList's.
  final int? Function(AnimeIds? anime) entryId;

  BackfillScanner(MediaServerClient client, {required this.entryId, TrackerIdResolver? resolver})
    : _client = client,
      _resolver = resolver ?? TrackerIdResolver(client);

  Future<BackfillScan> scan(
    List<MediaLibrary> libraries, {
    BackfillCancelToken? cancel,
    void Function(BackfillProgress progress)? onProgress,
  }) async {
    final groups = <int, _SourceGroup>{};
    final unmatched = <BackfillUnmatched>[];
    var watchedItems = 0;

    void checkCancelled() {
      if (cancel?.isCancelled ?? false) throw const BackfillCancelledException();
    }

    for (final library in libraries) {
      final kind = switch (library.kind) {
        MediaKind.movie => MediaKind.movie,
        MediaKind.show => MediaKind.show,
        _ => null,
      };
      if (kind == null) continue;

      checkCancelled();
      onProgress?.call(BackfillProgress('Listing ${library.title}', 0));
      final items = await drainPages(
        (start, size) => _client.fetchLibraryPagedContent(
          library.id,
          query: LibraryQuery(kind: kind, offset: start, limit: size),
          libraryKind: library.kind,
        ),
        pageSize: _pageSize,
      );

      final watched = kind == MediaKind.movie
          ? items.where((item) => item.kind == MediaKind.movie && item.isWatched).toList()
          : items.where((item) => item.kind == MediaKind.show && (item.viewedLeafCount ?? 0) > 0).toList();

      for (var i = 0; i < watched.length; i++) {
        checkCancelled();
        final item = watched[i];
        onProgress?.call(BackfillProgress('Matching ${library.title}', i, watched.length));
        if (kind == MediaKind.movie) {
          watchedItems++;
          final ids = await _resolver.resolveForMovie(item.id);
          final id = ids == null ? null : entryId(ids.anime);
          if (id == null) {
            unmatched.add(BackfillUnmatched(title: item.displayTitle, isMovie: true));
          } else {
            (groups[id] ??= _SourceGroup(id, item.displayTitle, isMovie: true)).addMovie();
          }
        } else {
          watchedItems += await _scanShow(item, groups, unmatched, checkCancelled);
        }
      }
    }

    final sources = [for (final group in groups.values) group.toSource()];
    appLogger.i(
      'Backfill: scan finished',
      error: {
        'libraries': libraries.length,
        'watchedItems': watchedItems,
        'matched': sources.length,
        'unmatched': unmatched.length,
      },
    );
    return BackfillScan(sources: sources, unmatched: unmatched, watchedItems: watchedItems);
  }

  /// Returns the number of watched episodes found.
  Future<int> _scanShow(
    MediaItem show,
    Map<int, _SourceGroup> groups,
    List<BackfillUnmatched> unmatched,
    void Function() checkCancelled,
  ) async {
    final episodes = await _client.fetchPlayableDescendants(show.id);
    var watched = 0;
    var matched = 0;
    for (final episode in episodes) {
      if (episode.kind != MediaKind.episode || !episode.isWatched) continue;
      final season = episode.parentIndex;
      final number = episode.index;
      if (season == null || number == null) continue;
      checkCancelled();
      watched++;
      // The same id resolution as marking a show watched: no per-episode
      // progress lookups, but the Anime-Lists episode number when one exists.
      final ids = await _resolver.resolveShowForEpisode(episode, includeAnimeProgress: false);
      final id = ids == null ? null : entryId(ids.anime);
      if (id == null) continue;
      matched++;
      final title = episode.grandparentTitle ?? show.displayTitle;
      (groups[id] ??= _SourceGroup(id, title, isMovie: false)).addEpisode(season, ids!.animeEpisodeNumber);
    }
    if (watched > 0 && matched == 0) unmatched.add(BackfillUnmatched(title: show.displayTitle, isMovie: false));
    return watched;
  }
}

/// Mirrors the coordinator's container rule: the highest mapped anime episode
/// number wins; without any mapping, the count of watched episodes.
class _SourceGroup {
  final int animeId;
  final String title;
  final bool isMovie;
  final Set<int> _seasons = {};
  int _count = 0;
  int? _maxMapped;

  _SourceGroup(this.animeId, this.title, {required this.isMovie});

  void addMovie() => _count++;

  void addEpisode(int season, int? mappedEpisode) {
    _count++;
    _seasons.add(season);
    if (mappedEpisode != null && (_maxMapped == null || mappedEpisode > _maxMapped!)) _maxMapped = mappedEpisode;
  }

  BackfillSource toSource() {
    // Seasons of one show can map to separate entries; name them apart.
    final seasons = _seasons.toList()..sort();
    final label = isMovie || (seasons.length == 1 && seasons.single == 1) || seasons.isEmpty
        ? title
        : '$title (${seasons.map((s) => s == 0 ? 'Specials' : 'S$s').join(', ')})';
    return BackfillSource(
      animeId: animeId,
      title: label,
      isMovie: isMovie,
      target: isMovie ? 1 : (_maxMapped ?? _count),
      watchedItems: _count,
    );
  }
}
