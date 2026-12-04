// Fork feature (Android only, see SERVER_WATCH_MIGRATION_DESIGN.md): saved
// approvals and the last run, per profile and per Plex → Jellyfin pair.

import 'dart:convert';

import '../../profiles/profile.dart';
import '../../utils/app_logger.dart';
import '../base_shared_preferences_service.dart';
import 'migration_models.dart';

/// One line of a saved report.
class MigrationRunItem {
  final String title;
  final MigrationResultKind kind;
  final String? error;

  const MigrationRunItem({required this.title, required this.kind, this.error});

  Map<String, Object?> toJson() => {'t': title, 'k': kind.name, if (error != null) 'e': error};

  static MigrationRunItem? fromJson(Object? json) {
    if (json is! Map) return null;
    final title = json['t'];
    final kind = MigrationResultKind.values.asNameMap()[json['k']];
    final error = json['e'];
    if (title is! String || kind == null) return null;
    return MigrationRunItem(title: title, kind: kind, error: error is String ? error : null);
  }
}

/// The saved summary of the last applied copy. Titles and counts only.
class MigrationRunRecord {
  /// Items kept for the reopened report. Counts always cover every item.
  static const int maxItems = 500;

  final DateTime finishedAt;
  final Map<MigrationResultKind, int> counts;

  /// At most [maxItems], problems first.
  final List<MigrationRunItem> items;

  const MigrationRunRecord({required this.finishedAt, required this.counts, required this.items});

  factory MigrationRunRecord.fromReport(MigrationReport report, {required DateTime finishedAt}) {
    // Failures are the lines worth reopening, so they survive the cap first.
    int rank(MigrationResult r) => switch (r.kind) {
      MigrationResultKind.failed => 0,
      MigrationResultKind.cancelled => 1,
      MigrationResultKind.gone => 2,
      MigrationResultKind.written => 3,
      MigrationResultKind.alreadyWatched => 4,
    };
    final ordered = [...report.results]..sort((a, b) => rank(a).compareTo(rank(b)));
    return MigrationRunRecord(
      finishedAt: finishedAt,
      counts: {for (final kind in MigrationResultKind.values) kind: report.count(kind)},
      items: [
        for (final r in ordered.take(maxItems)) MigrationRunItem(title: r.write.title, kind: r.kind, error: r.error),
      ],
    );
  }

  int count(MigrationResultKind kind) => counts[kind] ?? 0;
  int get total => counts.values.fold(0, (a, b) => a + b);
  int get truncated => total - items.length;

  Map<String, Object?> toJson() => {
    'v': 1,
    'at': finishedAt.toUtc().toIso8601String(),
    'n': {for (final e in counts.entries) e.key.name: e.value},
    'i': [for (final item in items) item.toJson()],
  };

  static MigrationRunRecord? fromJson(Object? json) {
    if (json is! Map || json['v'] != 1) return null;
    final at = json['at'] is String ? DateTime.tryParse(json['at'] as String) : null;
    final rawCounts = json['n'];
    final rawItems = json['i'];
    if (at == null || rawCounts is! Map || rawItems is! List) return null;
    return MigrationRunRecord(
      finishedAt: at.toLocal(),
      counts: {
        for (final entry in rawCounts.entries)
          if (MigrationResultKind.values.asNameMap()[entry.key] case final kind? when entry.value is int)
            kind: entry.value as int,
      },
      items: [for (final raw in rawItems) ?MigrationRunItem.fromJson(raw)],
    );
  }
}

/// Approvals ("this Plex title is that Jellyfin title", or "Not a match") and
/// the last run, in the active profile's preferences.
class MigrationStore {
  const MigrationStore();

  static String decisionsKey(String userUuid, String sourceServerId, String targetServerId) =>
      profileScopedPrefsKey(userUuid, 'server_migration_matches_${sourceServerId}_$targetServerId');

  static String lastRunKey(String userUuid, String sourceServerId, String targetServerId) =>
      profileScopedPrefsKey(userUuid, 'server_migration_last_${sourceServerId}_$targetServerId');

  /// Plex id → Jellyfin id, or '' for "Not a match".
  Future<Map<String, String>> loadDecisions(String userUuid, String sourceServerId, String targetServerId) async {
    final raw = await _read(decisionsKey(userUuid, sourceServerId, targetServerId));
    if (raw is! Map) return {};
    return {
      for (final entry in raw.entries)
        if (entry.key is String && entry.value is String) entry.key as String: entry.value as String,
    };
  }

  Future<void> saveDecisions(
    String userUuid,
    String sourceServerId,
    String targetServerId,
    Map<String, String> decisions,
  ) async {
    final prefs = await BaseSharedPreferencesService.sharedCache();
    await prefs.setString(decisionsKey(userUuid, sourceServerId, targetServerId), jsonEncode(decisions));
  }

  Future<MigrationRunRecord?> loadLastRun(String userUuid, String sourceServerId, String targetServerId) async =>
      MigrationRunRecord.fromJson(await _read(lastRunKey(userUuid, sourceServerId, targetServerId)));

  Future<void> saveLastRun(
    String userUuid,
    String sourceServerId,
    String targetServerId,
    MigrationRunRecord record,
  ) async {
    final prefs = await BaseSharedPreferencesService.sharedCache();
    await prefs.setString(lastRunKey(userUuid, sourceServerId, targetServerId), jsonEncode(record.toJson()));
  }

  Future<Object?> _read(String key) async {
    final prefs = await BaseSharedPreferencesService.sharedCache();
    final raw = readTolerantString(prefs, key);
    if (raw == null) return null;
    try {
      return jsonDecode(raw);
    } on FormatException catch (e) {
      appLogger.w('Ignoring unreadable server migration data', error: e.message);
      return null;
    }
  }
}
