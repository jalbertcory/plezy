/// The viewer's list status for an anime entry, normalized across MAL and
/// AniList. A rewatch keeps the underlying status (MAL keeps `completed`,
/// AniList's `REPEATING` maps to [watching]) and is flagged separately by
/// [AnimeListSnapshot.rewatching].
enum AnimeListStatus {
  planning,
  watching,
  completed,
  onHold,
  dropped,

  /// A status this build does not recognize. Treated as "leave alone".
  other,
}

/// Pre-write snapshot of the viewer's list entry for one anime on a
/// series-progress tracker (MAL, AniList), fetched in the same request as the
/// episode count so preserving rewatch state costs no extra call (issue #2026).
class AnimeListSnapshot {
  /// Total episodes when the service knows it; null while airing or unknown.
  final int? episodeCount;

  /// The entry is an in-progress rewatch (AniList `REPEATING`,
  /// MAL `is_rewatching`).
  final bool rewatching;

  /// The entry's list status is completed (AniList `COMPLETED`,
  /// MAL `completed`).
  final bool completed;

  /// Finished rewatch count (AniList `repeat`, MAL `num_times_rewatched`).
  /// Zero when the entry is absent or the service omitted the field.
  final int rewatchCount;

  /// MAL backfill entry revision. The default detail response can omit
  /// num_times_rewatched even when it supplies updated_at.
  final String? updatedAt;

  /// Episodes the entry currently counts as watched (AniList `progress`,
  /// MAL backfill `num_episodes_watched`). Zero when the entry is absent.
  final int progress;

  /// The entry's list status; null when the anime is not on the viewer's list.
  /// Only the tracker backfill reads it; live scrobbling uses [completed] and
  /// [rewatching].
  final AnimeListStatus? status;

  const AnimeListSnapshot({
    this.episodeCount,
    this.rewatching = false,
    this.completed = false,
    this.rewatchCount = 0,
    this.updatedAt,
    this.progress = 0,
    this.status,
  });

  bool get isOnList => status != null;
}
