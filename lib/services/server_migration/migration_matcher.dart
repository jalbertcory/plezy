// Fork feature (Android only, see SERVER_WATCH_MIGRATION_DESIGN.md): pure
// matching and planning for the Plex → Jellyfin watched-state copy.

import '../../utils/external_ids.dart';
import 'migration_models.dart';

/// Suggestions shown per unmatched Plex title.
const int maxMigrationSuggestions = 3;

/// Lowest [titleSimilarity] that counts as a possible match.
const double migrationSimilarityThreshold = 0.8;

/// Build the plan from a Plex scan, a Jellyfin index and the saved
/// [decisions] (Plex id → Jellyfin id, or '' for "Not a match").
///
/// Only ever plans "mark watched" for Jellyfin items that are not watched yet.
MigrationPlan buildMigrationPlan(
  MigrationScan source,
  MigrationScan target, {
  Map<String, String> decisions = const {},
}) {
  final targetById = {for (final row in target.rows) row.id: row};
  final targetTitles = _IdIndex(target.rows.where((r) => r.kind != MigrationKind.episode));
  final sourceEpisodesByShow = _groupEpisodes(source.rows);
  final targetEpisodesByShow = _groupEpisodes(target.rows);

  // Plex titles that have something watched: watched movies, and shows with
  // at least one watched episode. Shows with nothing watched are ignored.
  final relevant = <MigrationRow>[
    for (final row in source.rows)
      if (row.kind == MigrationKind.movie && row.watched)
        row
      else if (row.kind == MigrationKind.show && (sourceEpisodesByShow[row.id]?.any((e) => e.watched) ?? false))
        row,
  ];

  final idMatches = <String, List<MigrationRow>>{};
  final unmatched = <MigrationRow>[];
  for (final row in relevant) {
    final matches = targetTitles.lookup(row.kind, row.ids);
    if (matches.isEmpty) {
      unmatched.add(row);
    } else {
      idMatches[row.id] = matches;
    }
  }
  final idMatchedTargets = {for (final list in idMatches.values) ...list.map((r) => r.id)};

  // Only the Jellyfin side can be checked for a gone item: the index covers
  // every target library, while the scan may cover only some Plex libraries.
  final stale = <String>{
    for (final entry in decisions.entries)
      if (entry.value.isNotEmpty && !targetById.containsKey(entry.value)) entry.key,
  };

  final suggestions = <MigrationSuggestion>[];
  final skipped = <MigrationSkip>[];
  final approved = <String, List<MigrationRow>>{};
  for (final row in unmatched) {
    final saved = stale.contains(row.id) ? null : decisions[row.id];
    final chosen = saved == null || saved.isEmpty ? null : targetById[saved];
    final decision = saved == '' ? '' : (chosen?.kind == row.kind ? chosen!.id : null);
    final candidates = _candidates(row, target.rows, exclude: idMatchedTargets);
    if (decision != null && decision.isNotEmpty && !candidates.any((c) => c.id == decision)) {
      candidates.insert(0, chosen!);
    }
    if (candidates.isEmpty) {
      skipped.add(_titleSkip(row, sourceEpisodesByShow, MigrationSkipReason.noMatch));
      continue;
    }
    suggestions.add(MigrationSuggestion(source: row, candidates: candidates, decision: decision));
    if (decision == '') {
      skipped.add(_titleSkip(row, sourceEpisodesByShow, MigrationSkipReason.rejected));
    } else if (decision != null) {
      approved[row.id] = [chosen!];
    }
    // Undecided suggestions stay out of the skip list; the review lists them.
  }

  final pending = <String, _PendingWrite>{};
  void addWrite(MigrationRow target, MigrationRow source, {MigrationRow? sourceShow}) {
    pending.update(
      target.id,
      (existing) => existing.merge(source),
      ifAbsent: () => _PendingWrite(target, source, sourceShow),
    );
  }

  final matched = {...idMatches, ...approved};
  for (final row in relevant) {
    final targets = matched[row.id];
    if (targets == null) continue;
    if (row.kind == MigrationKind.movie) {
      for (final t in targets) {
        addWrite(t, row);
      }
      continue;
    }
    final sourceEpisodes = sourceEpisodesByShow[row.id] ?? const [];
    // A season is reported as not copied only when every Jellyfin copy of the
    // show missed it.
    Map<int?, _Missed>? notCopied;
    for (final targetShow in targets) {
      final result = _matchEpisodes(sourceEpisodes, targetEpisodesByShow[targetShow.id] ?? const []);
      for (final pair in result.pairs) {
        addWrite(pair.$2, pair.$1, sourceShow: row);
      }
      notCopied = notCopied == null
          ? result.missed
          : {
              for (final entry in notCopied.entries)
                if (result.missed.containsKey(entry.key)) entry.key: entry.value,
            };
    }
    for (final entry in (notCopied ?? const <int?, _Missed>{}).entries) {
      final season = switch (entry.key) {
        null => 'unnumbered',
        0 => 'Specials',
        final n => 'Season $n',
      };
      skipped.add(
        MigrationSkip(
          title: '${row.displayTitle} · $season',
          reason: entry.value.reason,
          watchedCount: entry.value.count,
        ),
      );
    }
  }

  var alreadyWatched = 0;
  final writes = <MigrationWrite>[];
  for (final w in pending.values) {
    if (w.target.watched) {
      alreadyWatched++;
    } else {
      writes.add(w.toWrite());
    }
  }
  writes.sort(_writeOrder);

  return MigrationPlan(
    writes: writes,
    suggestions: suggestions,
    skipped: skipped,
    alreadyWatched: alreadyWatched,
    staleDecisions: stale,
  );
}

int _writeOrder(MigrationWrite a, MigrationWrite b) {
  final group = (a.groupTitle ?? '').toLowerCase().compareTo((b.groupTitle ?? '').toLowerCase());
  if (group != 0) return group;
  final sa = a.target.season ?? 0, sb = b.target.season ?? 0;
  if (sa != sb) return sa.compareTo(sb);
  final ea = a.target.episode ?? 0, eb = b.target.episode ?? 0;
  if (ea != eb) return ea.compareTo(eb);
  return a.title.toLowerCase().compareTo(b.title.toLowerCase());
}

MigrationSkip _titleSkip(
  MigrationRow row,
  Map<String, List<MigrationRow>> episodesByShow,
  MigrationSkipReason reason,
) => MigrationSkip(
  title: row.displayTitle,
  reason: reason,
  watchedCount: row.kind == MigrationKind.movie
      ? 1
      : (episodesByShow[row.id] ?? const []).where((e) => e.watched).length,
);

Map<String, List<MigrationRow>> _groupEpisodes(List<MigrationRow> rows) {
  final groups = <String, List<MigrationRow>>{};
  for (final row in rows) {
    if (row.kind == MigrationKind.episode && row.showId != null) {
      (groups[row.showId!] ??= []).add(row);
    }
  }
  return groups;
}

class _PendingWrite {
  final MigrationRow target;
  final MigrationRow? sourceShow;
  final List<MigrationRow> sources;

  _PendingWrite(this.target, MigrationRow source, this.sourceShow) : sources = [source];

  _PendingWrite merge(MigrationRow source) {
    sources.add(source);
    return this;
  }

  MigrationWrite toWrite() {
    DateTime? latest;
    for (final s in sources) {
      final at = s.lastWatchedAt;
      if (at != null && (latest == null || at.isAfter(latest))) latest = at;
    }
    final titles = {for (final s in sources) s.displayTitle}.toList();
    return MigrationWrite(
      target: target,
      title: titles.join(' / '),
      watchedAt: latest,
      groupId: sourceShow?.id,
      groupTitle: sourceShow?.displayTitle,
    );
  }
}

/// Movies and shows on the target, indexed by each id kind.
class _IdIndex {
  final _imdb = <(MigrationKind, String), List<MigrationRow>>{};
  final _tmdb = <(MigrationKind, int), List<MigrationRow>>{};
  final _tvdb = <(MigrationKind, int), List<MigrationRow>>{};

  _IdIndex(Iterable<MigrationRow> rows) {
    for (final row in rows) {
      if (row.ids.imdb case final imdb?) (_imdb[(row.kind, imdb)] ??= []).add(row);
      if (row.ids.tmdb case final tmdb?) (_tmdb[(row.kind, tmdb)] ??= []).add(row);
      if (row.ids.tvdb case final tvdb?) (_tvdb[(row.kind, tvdb)] ??= []).add(row);
    }
  }

  /// Every target of [kind] sharing the first id kind (IMDb, TMDB, TVDB) that
  /// has any match. Within one kind, so a TMDB movie id never hits a show.
  List<MigrationRow> lookup(MigrationKind kind, ExternalIds ids) {
    if (ids.imdb case final imdb? when _imdb.containsKey((kind, imdb))) return [..._imdb[(kind, imdb)]!];
    if (ids.tmdb case final tmdb? when _tmdb.containsKey((kind, tmdb))) return [..._tmdb[(kind, tmdb)]!];
    if (ids.tvdb case final tvdb? when _tvdb.containsKey((kind, tvdb))) return [..._tvdb[(kind, tvdb)]!];
    return const [];
  }
}

class _Missed {
  final MigrationSkipReason reason;
  final int count;

  const _Missed(this.reason, this.count);
}

class _EpisodeMatch {
  final List<(MigrationRow, MigrationRow)> pairs;

  /// Watched source episodes left unmatched, per season.
  final Map<int?, _Missed> missed;

  const _EpisodeMatch(this.pairs, this.missed);
}

/// Pair the watched [source] episodes of one show with [target] episodes of
/// one matched show: by episode TVDB/IMDb id first, then by season and
/// episode number where that season has the same episode count on both
/// sides. Specials (season 0) pair by id only.
_EpisodeMatch _matchEpisodes(List<MigrationRow> source, List<MigrationRow> target) {
  final byTvdb = <int, MigrationRow>{};
  final byImdb = <String, MigrationRow>{};
  final byNumber = <(int, int), MigrationRow>{};
  final targetCounts = <int, int>{};
  for (final ep in target) {
    if (ep.ids.tvdb case final tvdb?) byTvdb[tvdb] = ep;
    if (ep.ids.imdb case final imdb?) byImdb[imdb] = ep;
    if (ep.season case final s?) {
      targetCounts[s] = (targetCounts[s] ?? 0) + 1;
      if (ep.episode case final e?) byNumber[(s, e)] = ep;
    }
  }
  final sourceCounts = <int, int>{};
  for (final ep in source) {
    if (ep.season case final s?) sourceCounts[s] = (sourceCounts[s] ?? 0) + 1;
  }

  final pairs = <(MigrationRow, MigrationRow)>[];
  final missed = <int?, _Missed>{};
  void miss(int? season, MigrationSkipReason reason) {
    final prior = missed[season];
    // "Numbering differs" explains a season better than a stray miss.
    final keep = prior?.reason == MigrationSkipReason.numberingDiffers ? prior!.reason : reason;
    missed[season] = _Missed(keep, (prior?.count ?? 0) + 1);
  }

  for (final ep in source) {
    if (!ep.watched) continue;
    final byId =
        (ep.ids.tvdb != null ? byTvdb[ep.ids.tvdb] : null) ?? (ep.ids.imdb != null ? byImdb[ep.ids.imdb] : null);
    if (byId != null) {
      pairs.add((ep, byId));
      continue;
    }
    final season = ep.season, number = ep.episode;
    if (season == null || number == null || season == 0) {
      miss(season, MigrationSkipReason.noMatch);
      continue;
    }
    final targetCount = targetCounts[season];
    if (targetCount == null) {
      miss(season, MigrationSkipReason.noMatch);
      continue;
    }
    if (sourceCounts[season] != targetCount) {
      miss(season, MigrationSkipReason.numberingDiffers);
      continue;
    }
    final hit = byNumber[(season, number)];
    if (hit == null) {
      miss(season, MigrationSkipReason.noMatch);
    } else {
      pairs.add((ep, hit));
    }
  }
  return _EpisodeMatch(pairs, missed);
}

/// Up to [maxMigrationSuggestions] target titles of [row]'s kind, not already
/// matched by id, with a similar title and a year within one.
List<MigrationRow> _candidates(MigrationRow row, List<MigrationRow> target, {required Set<String> exclude}) {
  final scored = <(MigrationRow, double)>[];
  for (final t in target) {
    if (t.kind != row.kind || exclude.contains(t.id)) continue;
    if (row.year != null && t.year != null && (row.year! - t.year!).abs() > 1) continue;
    final score = titleSimilarity(row.title, t.title);
    if (score >= migrationSimilarityThreshold) scored.add((t, score));
  }
  scored.sort((a, b) {
    final byScore = b.$2.compareTo(a.$2);
    if (byScore != 0) return byScore;
    final yearA = row.year == null || a.$1.year == null ? 1 : (row.year! - a.$1.year!).abs();
    final yearB = row.year == null || b.$1.year == null ? 1 : (row.year! - b.$1.year!).abs();
    return yearA.compareTo(yearB);
  });
  return [for (final s in scored.take(maxMigrationSuggestions)) s.$1];
}

const Map<String, String> _foldedLetters = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'ā': 'a', //
  'ç': 'c', 'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e', 'ē': 'e', //
  'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ī': 'i', 'ñ': 'n', //
  'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', 'ō': 'o', //
  'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ū': 'u', 'ý': 'y', 'ÿ': 'y', 'ß': 'ss',
};
final RegExp _nonWord = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final RegExp _leadingArticle = RegExp(r'^(the|a|an) ');

/// Lower case, common accents folded, punctuation dropped, "&" read as "and",
/// and a leading "the", "a" or "an" removed.
String normalizeMigrationTitle(String title) {
  final lower = title.toLowerCase().replaceAll('&', ' and ');
  final folded = StringBuffer();
  for (final rune in lower.runes) {
    final char = String.fromCharCode(rune);
    folded.write(_foldedLetters[char] ?? char);
  }
  return folded.toString().replaceAll(_nonWord, ' ').trim().replaceFirst(_leadingArticle, '');
}

/// 1.0 for equal normalized titles, 0.9 when one contains the other as whole
/// words, else the Dice coefficient of character bigrams.
double titleSimilarity(String a, String b) {
  final na = normalizeMigrationTitle(a), nb = normalizeMigrationTitle(b);
  if (na.isEmpty || nb.isEmpty) return 0;
  if (na == nb) return 1;
  // Whole words only, and the shorter must be at least half the longer:
  // "office" ~ "office us", but not "alien" ~ "aliens vs predator".
  final (short, long) = na.length <= nb.length ? (na, nb) : (nb, na);
  if (short.length >= 4 && short.length * 2 >= long.length && ' $long '.contains(' $short ')) return 0.9;
  final ba = _bigrams(na.replaceAll(' ', '')), bb = _bigrams(nb.replaceAll(' ', ''));
  if (ba.isEmpty || bb.isEmpty) return 0;
  final counts = <String, int>{};
  for (final g in ba) {
    counts[g] = (counts[g] ?? 0) + 1;
  }
  var shared = 0;
  for (final g in bb) {
    final n = counts[g] ?? 0;
    if (n > 0) {
      shared++;
      counts[g] = n - 1;
    }
  }
  return 2 * shared / (ba.length + bb.length);
}

List<String> _bigrams(String s) => [for (var i = 0; i < s.length - 1; i++) s.substring(i, i + 2)];
