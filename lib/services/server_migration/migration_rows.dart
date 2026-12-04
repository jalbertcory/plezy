// Fork feature (Android only, see SERVER_WATCH_MIGRATION_DESIGN.md): parsers
// from raw Plex and Jellyfin JSON rows to [MigrationRow].

import '../../utils/external_ids.dart';
import '../../utils/json_utils.dart';
import 'migration_models.dart';

/// A row from Plex's `/library/sections/{id}/all?includeGuids=1`, or null for
/// a row without a rating key or of a type the migration does not copy.
MigrationRow? plexMigrationRow(Map<String, dynamic> row) {
  final id = row['ratingKey']?.toString();
  final kind = switch (row['type']) {
    'movie' => MigrationKind.movie,
    'show' => MigrationKind.show,
    'episode' => MigrationKind.episode,
    _ => null,
  };
  if (id == null || id.isEmpty || kind == null) return null;

  final guids = row['Guid'];
  final ids = ExternalIds.fromGuids(
    guids is List ? guids : const [],
  ).fillFrom(ExternalIds.fromLegacyPlexGuid(row['guid']));
  final viewedAt = flexibleInt(row['lastViewedAt']);
  return MigrationRow(
    id: id,
    kind: kind,
    title: row['title'] is String ? row['title'] as String : '',
    year: flexibleInt(row['year']),
    ids: ids,
    showId: kind == MigrationKind.episode ? row['grandparentRatingKey']?.toString() : null,
    showTitle: kind == MigrationKind.episode && row['grandparentTitle'] is String
        ? row['grandparentTitle'] as String
        : null,
    season: kind == MigrationKind.episode ? flexibleInt(row['parentIndex']) : null,
    episode: kind == MigrationKind.episode ? flexibleInt(row['index']) : null,
    watched: (flexibleInt(row['viewCount']) ?? 0) > 0,
    lastWatchedAt: viewedAt == null || viewedAt <= 0
        ? null
        : DateTime.fromMillisecondsSinceEpoch(viewedAt * 1000, isUtc: true),
  );
}

/// A Jellyfin `BaseItemDto` read with `Fields=ProviderIds&EnableUserData=true`,
/// or null for an item without an id or of a type the migration does not copy.
MigrationRow? jellyfinMigrationRow(Map<String, dynamic> row) {
  final id = row['Id'];
  final kind = switch (row['Type']) {
    'Movie' => MigrationKind.movie,
    'Series' => MigrationKind.show,
    'Episode' => MigrationKind.episode,
    _ => null,
  };
  if (id is! String || id.isEmpty || kind == null) return null;

  final providerIds = row['ProviderIds'];
  final userData = row['UserData'];
  final lastPlayed = userData is Map ? userData['LastPlayedDate'] : null;
  return MigrationRow(
    id: id,
    kind: kind,
    title: row['Name'] is String ? row['Name'] as String : '',
    year: flexibleInt(row['ProductionYear']),
    ids: providerIds is Map
        ? ExternalIds.fromJellyfinProviderIds(providerIds.cast<String, Object?>())
        : const ExternalIds(),
    showId: kind == MigrationKind.episode && row['SeriesId'] is String ? row['SeriesId'] as String : null,
    showTitle: kind == MigrationKind.episode && row['SeriesName'] is String ? row['SeriesName'] as String : null,
    season: kind == MigrationKind.episode ? flexibleInt(row['ParentIndexNumber']) : null,
    episode: kind == MigrationKind.episode ? flexibleInt(row['IndexNumber']) : null,
    watched: userData is Map && userData['Played'] == true,
    lastWatchedAt: lastPlayed is String ? DateTime.tryParse(lastPlayed) : null,
  );
}
