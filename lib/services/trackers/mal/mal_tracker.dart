import 'package:http/http.dart' as http;

import '../../../models/trackers/anime_ids.dart';
import '../../../models/trackers/anime_list_snapshot.dart';
import '../../../utils/app_logger.dart';
import '../anime_list_tracker_base.dart';
import '../backfill/backfill_series_tracker.dart';
import '../tracker.dart';
import '../tracker_constants.dart';
import '../tracker_session.dart';
import 'mal_client.dart';

/// MyAnimeList scrobble tracker. Marks `num_watched_episodes` on the user's
/// list entry once playback crosses the watched threshold.
///
/// MAL is anime-only: no-op when [TrackerContext.anime] is null.
///
/// For anime episodes, MAL receives watched progress in the mapped anime entry
/// when Fribb can define that scope, otherwise local episode progress.
class MalTracker extends TrackerBase with ClientBackedTracker<MalClient>, AnimeListTrackerBase<MalClient> {
  static MalTracker? _instance;
  static MalTracker get instance => _instance ??= MalTracker._();
  MalTracker._();

  @override
  String get name => 'mal';

  @override
  TrackerService get service => TrackerService.mal;

  @override
  String get logLabel => 'MAL';

  void rebindSession(
    TrackerSession? session, {
    required void Function() onSessionInvalidated,
    void Function(TrackerSession)? onSessionUpdated,
    http.Client? httpClient,
  }) {
    rebindTrackerClient(
      session,
      onBeforeBind: clearAnimeListTrackerCache,
      createClient: (session) => MalClient(
        session,
        onSessionInvalidated: onSessionInvalidated,
        onSessionUpdated: onSessionUpdated,
        httpClient: httpClient,
      ),
    );
  }

  @override
  int? animeId(AnimeIds? anime) => anime?.mal;

  /// MAL publishes no rate limit; one request per second stays well clear of
  /// the throttling users report.
  @override
  int get backfillReadBatchSize => 1;

  @override
  Duration get backfillRequestInterval => const Duration(seconds: 1);

  @override
  Future<AnimeListSnapshot?> loadAnimeListSnapshot(MalClient client, int malId) => client.getAnimeListSnapshot(malId);

  @override
  Future<AnimeListSnapshot?> loadBackfillSnapshot(
    MalClient client,
    int animeId, {
    Future<void> Function()? beforeNextRead,
  }) async {
    if (beforeNextRead != null) {
      await client.confirmBackfillAbsence(animeId, beforeNextRead);
      await beforeNextRead();
    }
    return client.getAnimeListSnapshot(animeId, forBackfill: true);
  }

  @override
  BackfillWriteOutcome? blockedBackfillReason(AnimeListSnapshot current, AnimeListSnapshot expected, int progress) {
    if (current.episodeCount != expected.episodeCount ||
        current.updatedAt != expected.updatedAt ||
        current.rewatchCount != expected.rewatchCount) {
      return BackfillWriteOutcome.entryChanged;
    }
    if (current.completed ||
        current.rewatching ||
        current.status == AnimeListStatus.other ||
        progress <= 0 ||
        progress < current.progress ||
        (current.episodeCount != null && progress > current.episodeCount!)) {
      return BackfillWriteOutcome.unsafeTarget;
    }
    return null;
  }

  @override
  Future<BackfillWriteOutcome> saveBackfillProgress(MalClient client, int animeId, int progress, bool completed) async {
    final confirmed = await client.updateBackfillProgress(animeId, progress, completed);
    return confirmed ? BackfillWriteOutcome.written : BackfillWriteOutcome.unconfirmed;
  }

  @override
  Future<void> saveAnimeProgress(
    MalClient client, {
    required int animeId,
    required int progress,
    required bool completed,
    required bool rewatching,
    int? rewatchCount,
  }) async {
    final fields = {'num_watched_episodes': '$progress'};
    if (rewatching) {
      // MAL models a rewatch as the existing status (normally completed) plus
      // is_rewatching, so writing status=watching here would yank the show out
      // of the completed list (issue #2026). Omitted form fields are untouched.
      fields['is_rewatching'] = 'true';
    } else {
      fields['status'] = completed ? 'completed' : 'watching';
      if (rewatchCount != null) {
        // Finishing a rewatch: land back on completed with the counter bumped.
        fields['is_rewatching'] = 'false';
        fields['num_times_rewatched'] = '$rewatchCount';
      }
    }
    await client.updateMyListStatus(animeId, fields);
    appLogger.d('MAL: updated list status (mal=$animeId, fields=$fields)');
  }

  @override
  Future<void> setAnimeRating(MalClient client, int malId, int score) async {
    await client.updateMyListStatus(malId, {'score': '$score'});
    appLogger.d(score == 0 ? 'MAL: cleared score (mal=$malId)' : 'MAL: updated score (mal=$malId, score=$score)');
  }

  @override
  Future<int?> loadAnimeRating(MalClient client, int malId) => client.getMyListScore(malId);
}
