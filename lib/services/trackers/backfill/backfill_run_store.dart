import 'dart:convert';

import '../../../profiles/profile.dart';
import '../../../utils/app_logger.dart';
import '../../base_shared_preferences_service.dart';
import '../tracker_constants.dart';
import 'backfill_plan.dart';

/// One line of a saved backfill report.
class BackfillRunItem {
  final String title;
  final BackfillResultKind kind;
  final int progress;
  final bool completes;
  final String? error;

  const BackfillRunItem({
    required this.title,
    required this.kind,
    required this.progress,
    required this.completes,
    this.error,
  });

  Map<String, Object?> toJson() => {
    't': title,
    'k': kind.name,
    'p': progress,
    'c': completes,
    if (error != null) 'e': error,
  };

  static BackfillRunItem? fromJson(Object? json) {
    if (json is! Map) return null;
    final title = json['t'];
    final kind = BackfillResultKind.values.asNameMap()[json['k']];
    final progress = json['p'];
    final completes = json['c'];
    final error = json['e'];
    if (title is! String || kind == null || progress is! int || completes is! bool) return null;
    return BackfillRunItem(
      title: title,
      kind: kind,
      progress: progress,
      completes: completes,
      error: error is String ? error : null,
    );
  }
}

/// The saved summary of the last applied backfill for one tracker and
/// profile. Titles and counts only; no account data beyond the username shown
/// in settings.
class BackfillRunRecord {
  /// Items kept for the reopened report. Counts always cover every item.
  static const int maxItems = 500;

  final TrackerService service;
  final DateTime finishedAt;

  /// The tracker account the run wrote to, when known.
  final String? username;
  final Map<BackfillResultKind, int> counts;

  /// At most [maxItems], in report order.
  final List<BackfillRunItem> items;

  const BackfillRunRecord({
    required this.service,
    required this.finishedAt,
    required this.username,
    required this.counts,
    required this.items,
  });

  factory BackfillRunRecord.fromReport(BackfillReport report, {required DateTime finishedAt, String? username}) {
    final counts = {
      for (final kind in BackfillResultKind.values)
        if (report.service == TrackerService.mal ||
            (kind != BackfillResultKind.unconfirmed && kind != BackfillResultKind.unsafeTarget))
          kind: report.count(kind),
    };
    final items = [
      for (final result in report.results.take(maxItems))
        BackfillRunItem(
          title: result.entry.source.title,
          kind: result.kind,
          progress: result.entry.progress,
          completes: result.entry.completes,
          error: result.error,
        ),
    ];
    return BackfillRunRecord(
      service: report.service,
      finishedAt: finishedAt,
      username: username,
      counts: counts,
      items: items,
    );
  }

  int count(BackfillResultKind kind) => counts[kind] ?? 0;
  int get total => counts.values.fold(0, (a, b) => a + b);

  /// Items left out of [items] because of [maxItems].
  int get truncated => total - items.length;

  bool get hasProblems =>
      count(BackfillResultKind.failed) > 0 ||
      count(BackfillResultKind.unconfirmed) > 0 ||
      count(BackfillResultKind.cancelled) > 0;

  Map<String, Object?> toJson() => {
    'v': 1,
    's': service.name,
    'at': finishedAt.toUtc().toIso8601String(),
    if (username != null) 'u': username,
    'n': {for (final e in counts.entries) e.key.name: e.value},
    'i': [for (final item in items) item.toJson()],
  };

  static BackfillRunRecord? fromJson(Object? json) {
    if (json is! Map || json['v'] != 1) return null;
    final service = TrackerService.values.asNameMap()[json['s']];
    final at = json['at'] is String ? DateTime.tryParse(json['at'] as String) : null;
    final rawCounts = json['n'];
    final rawItems = json['i'];
    if (service == null || at == null || rawCounts is! Map || rawItems is! List) return null;
    final counts = <BackfillResultKind, int>{};
    for (final entry in rawCounts.entries) {
      final kind = BackfillResultKind.values.asNameMap()[entry.key];
      if (kind != null && entry.value is int) counts[kind] = entry.value as int;
    }
    final username = json['u'];
    return BackfillRunRecord(
      service: service,
      finishedAt: at.toLocal(),
      username: username is String ? username : null,
      counts: counts,
      items: [for (final raw in rawItems) ?BackfillRunItem.fromJson(raw)],
    );
  }
}

/// Keeps the last applied backfill per tracker in the active profile's
/// preferences, so the settings screen can show when it ran and reopen the
/// report.
class BackfillRunStore {
  const BackfillRunStore();

  static String prefsKey(String userUuid, TrackerService service) =>
      profileScopedPrefsKey(userUuid, 'tracker_backfill_last_${service.name}');

  Future<BackfillRunRecord?> load(String userUuid, TrackerService service) async {
    final prefs = await BaseSharedPreferencesService.sharedCache();
    final raw = readTolerantString(prefs, prefsKey(userUuid, service));
    if (raw == null) return null;
    try {
      final record = BackfillRunRecord.fromJson(jsonDecode(raw));
      return record?.service == service ? record : null;
    } on FormatException catch (e) {
      appLogger.w('Ignoring unreadable backfill summary', error: e);
      return null;
    }
  }

  Future<void> save(String userUuid, BackfillRunRecord record) async {
    final prefs = await BaseSharedPreferencesService.sharedCache();
    await prefs.setString(prefsKey(userUuid, record.service), jsonEncode(record.toJson()));
  }
}
