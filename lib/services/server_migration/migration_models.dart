// Fork feature (Android only, see SERVER_WATCH_MIGRATION_DESIGN.md): copies
// watched state from a Plex server to a Jellyfin server.

import '../../utils/external_ids.dart';

enum MigrationKind { movie, show, episode }

/// One movie, show or episode as either server reported it, reduced to what
/// matching and planning need.
class MigrationRow {
  /// The server's own item id (Plex rating key, Jellyfin item id).
  final String id;
  final MigrationKind kind;
  final String title;
  final int? year;
  final ExternalIds ids;

  /// For episodes: the parent show's id and title on the same server.
  final String? showId;
  final String? showTitle;
  final int? season;
  final int? episode;

  final bool watched;
  final DateTime? lastWatchedAt;

  const MigrationRow({
    required this.id,
    required this.kind,
    required this.title,
    this.year,
    this.ids = const ExternalIds(),
    this.showId,
    this.showTitle,
    this.season,
    this.episode,
    this.watched = false,
    this.lastWatchedAt,
  });

  /// "Title (2001)" for movies and shows, "Show · S01E02" for episodes.
  String get displayTitle {
    if (kind == MigrationKind.episode) {
      final code = season != null && episode != null ? 'S${_two(season!)}E${_two(episode!)}' : title;
      return '${showTitle ?? 'Unknown show'} · $code';
    }
    return year == null ? title : '$title ($year)';
  }

  static String _two(int n) => n.toString().padLeft(2, '0');
}

/// One page of rows read from a server.
class MigrationPage {
  final List<MigrationRow> rows;
  final int total;

  const MigrationPage(this.rows, this.total);
}

/// Everything read from one server. Source scans keep watched movies and
/// every show and episode; target indexes keep every row.
class MigrationScan {
  final List<MigrationRow> rows;

  const MigrationScan(this.rows);
}

/// A Jellyfin item to mark watched.
class MigrationWrite {
  final MigrationRow target;

  /// The Plex title(s) behind this write, for display.
  final String title;

  /// Latest Plex last-watched date among the merged sources, when known.
  final DateTime? watchedAt;

  /// Groups episode writes by source show; null for movies.
  final String? groupId;
  final String? groupTitle;

  const MigrationWrite({required this.target, required this.title, this.watchedAt, this.groupId, this.groupTitle});
}

/// A Plex movie or show with watch history that no id matched, and the
/// similarly named Jellyfin titles you can pick from.
class MigrationSuggestion {
  final MigrationRow source;
  final List<MigrationRow> candidates;

  /// The saved choice: null when undecided, '' for "Not a match", else the
  /// approved Jellyfin id (always one of [candidates]).
  final String? decision;

  const MigrationSuggestion({required this.source, required this.candidates, this.decision});

  bool get isPending => decision == null;
}

enum MigrationSkipReason { noMatch, rejected, numberingDiffers }

/// Watched Plex items that will not be copied, aggregated for the report:
/// a title with no match, or one season of a show.
class MigrationSkip {
  final String title;
  final MigrationSkipReason reason;

  /// Watched Plex items this line covers (1 for a movie).
  final int watchedCount;

  const MigrationSkip({required this.title, required this.reason, required this.watchedCount});

  String get reasonText => switch (reason) {
    MigrationSkipReason.noMatch => 'No match on Jellyfin',
    MigrationSkipReason.rejected => 'You chose "Not a match"',
    MigrationSkipReason.numberingDiffers => 'Numbering differs',
  };
}

class MigrationPlan {
  final List<MigrationWrite> writes;
  final List<MigrationSuggestion> suggestions;
  final List<MigrationSkip> skipped;

  /// Jellyfin items that would have been written but are already watched.
  final int alreadyWatched;

  /// Saved decisions whose Plex or Jellyfin item no longer exists.
  final Set<String> staleDecisions;

  const MigrationPlan({
    required this.writes,
    required this.suggestions,
    required this.skipped,
    required this.alreadyWatched,
    this.staleDecisions = const {},
  });

  Iterable<MigrationWrite> get movieWrites => writes.where((w) => w.target.kind == MigrationKind.movie);
  Iterable<MigrationWrite> get episodeWrites => writes.where((w) => w.target.kind == MigrationKind.episode);
  int get pendingSuggestions => suggestions.where((s) => s.isPending).length;
}

enum MigrationResultKind { written, alreadyWatched, gone, failed, cancelled }

class MigrationResult {
  final MigrationWrite write;
  final MigrationResultKind kind;
  final String? error;

  const MigrationResult(this.write, this.kind, [this.error]);
}

class MigrationReport {
  final List<MigrationResult> results;

  const MigrationReport(this.results);

  int count(MigrationResultKind kind) => results.where((r) => r.kind == kind).length;
}

/// Progress of a scan or apply, for the screen's progress bar.
class MigrationProgress {
  final String label;
  final int done;

  /// Null while the size is still unknown.
  final int? total;

  const MigrationProgress(this.label, this.done, this.total);

  double? get fraction => total == null || total == 0 ? null : (done / total!).clamp(0.0, 1.0);
}
