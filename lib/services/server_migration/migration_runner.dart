// Fork feature (Android only, see SERVER_WATCH_MIGRATION_DESIGN.md): reads
// both servers and applies a plan, with progress and cancel.

import '../../exceptions/media_server_exceptions.dart';
import '../../utils/app_logger.dart';
import '../../utils/media_server_http_client.dart';
import '../jellyfin_client.dart';
import '../plex_client.dart';
import 'migration_models.dart';
import 'migration_rows.dart';

/// The read-only side of the copy.
abstract interface class MigrationSourceServer {
  /// One page of [kind] rows from library [libraryId].
  Future<MigrationPage> fetchPage(
    String libraryId,
    MigrationKind kind, {
    required int start,
    required int size,
    AbortController? abort,
  });
}

/// The side that gets marked watched.
abstract interface class MigrationTargetServer {
  /// One page of every movie, show and episode under [libraryId].
  Future<MigrationPage> fetchPage(String libraryId, {required int start, required int size, AbortController? abort});

  /// The current played flag of each id the server still has.
  Future<Map<String, bool>> playedStates(List<String> ids);

  Future<void> markPlayed(String id, DateTime? at);
}

class PlexMigrationSource implements MigrationSourceServer {
  final PlexClient client;

  const PlexMigrationSource(this.client);

  @override
  Future<MigrationPage> fetchPage(
    String libraryId,
    MigrationKind kind, {
    required int start,
    required int size,
    AbortController? abort,
  }) async {
    final type = switch (kind) {
      MigrationKind.movie => 1,
      MigrationKind.show => 2,
      MigrationKind.episode => 4,
    };
    final page = await client.fetchSectionRowsWithGuids(libraryId, type: type, start: start, size: size, abort: abort);
    return MigrationPage([for (final raw in page.rows) ?plexMigrationRow(raw)], page.total);
  }
}

class JellyfinMigrationTarget implements MigrationTargetServer {
  final JellyfinClient client;

  const JellyfinMigrationTarget(this.client);

  @override
  Future<MigrationPage> fetchPage(
    String libraryId, {
    required int start,
    required int size,
    AbortController? abort,
  }) async {
    final page = await client.fetchItemRowsWithProviderIds(
      libraryId,
      itemTypes: const ['Movie', 'Series', 'Episode'],
      start: start,
      size: size,
      abort: abort,
    );
    return MigrationPage([for (final raw in page.rows) ?jellyfinMigrationRow(raw)], page.total);
  }

  @override
  Future<Map<String, bool>> playedStates(List<String> ids) => client.fetchPlayedStates(ids);

  @override
  Future<void> markPlayed(String id, DateTime? at) => client.markPlayedAt(id, datePlayed: at);
}

/// A source library to copy, with what it holds.
class MigrationLibrary {
  final String id;
  final String title;

  /// [MigrationKind.movie] or [MigrationKind.show].
  final MigrationKind kind;

  const MigrationLibrary({required this.id, required this.title, required this.kind});
}

/// Error text for the report and the log: the status code or the error type,
/// never a URL, a response body or a header.
String migrationErrorText(Object error) => switch (error) {
  MediaServerHttpException(:final statusCode?) => 'HTTP $statusCode',
  MediaServerHttpException(:final type) => type.name,
  _ => error.runtimeType.toString(),
};

class MigrationRunner {
  final MigrationSourceServer source;
  final MigrationTargetServer target;
  final int pageSize;
  final int batchSize;
  final int concurrency;

  const MigrationRunner({
    required this.source,
    required this.target,
    this.pageSize = 200,
    this.batchSize = 50,
    this.concurrency = 4,
  });

  /// Read the Plex [libraries]: watched movies, and every show and episode.
  /// Throws a cancelled [MediaServerHttpException] when [abort] fires.
  Future<MigrationScan> scanSource(
    List<MigrationLibrary> libraries, {
    AbortController? abort,
    void Function(MigrationProgress)? onProgress,
  }) async {
    final rows = <MigrationRow>[];
    for (final library in libraries) {
      final kinds = library.kind == MigrationKind.movie
          ? const [MigrationKind.movie]
          : const [MigrationKind.show, MigrationKind.episode];
      for (final kind in kinds) {
        final label = 'Reading ${library.title} on Plex';
        final read = await _pages(
          (start) => source.fetchPage(library.id, kind, start: start, size: pageSize, abort: abort),
          abort: abort,
          onProgress: (done, total) => onProgress?.call(MigrationProgress(label, done, total)),
        );
        rows.addAll(kind == MigrationKind.movie ? read.where((r) => r.watched) : read);
      }
    }
    appLogger.i('Migration: read Plex', error: {'libraries': libraries.length, 'rows': rows.length});
    return MigrationScan(rows);
  }

  /// Index every Jellyfin library in [libraries] (id → title).
  Future<MigrationScan> indexTarget(
    Map<String, String> libraries, {
    AbortController? abort,
    void Function(MigrationProgress)? onProgress,
  }) async {
    final byId = <String, MigrationRow>{};
    for (final library in libraries.entries) {
      final label = 'Reading ${library.value} on Jellyfin';
      final read = await _pages(
        (start) => target.fetchPage(library.key, start: start, size: pageSize, abort: abort),
        abort: abort,
        onProgress: (done, total) => onProgress?.call(MigrationProgress(label, done, total)),
      );
      for (final row in read) {
        byId[row.id] = row;
      }
    }
    appLogger.i('Migration: read Jellyfin', error: {'libraries': libraries.length, 'rows': byId.length});
    return MigrationScan(byId.values.toList());
  }

  Future<List<MigrationRow>> _pages(
    Future<MigrationPage> Function(int start) fetch, {
    AbortController? abort,
    void Function(int done, int total)? onProgress,
  }) async {
    final rows = <MigrationRow>[];
    var start = 0;
    while (true) {
      abort?.throwIfAborted();
      final page = await fetch(start);
      rows.addAll(page.rows);
      start += pageSize;
      onProgress?.call(start.clamp(0, page.total), page.total);
      // A short page ends the read even if the server's total disagrees.
      if (start >= page.total || page.rows.length < pageSize) return rows;
    }
  }

  /// Mark each of [writes] watched. Every batch is read again first so an
  /// item watched meanwhile is counted as already watched, and one the server
  /// no longer has as gone. Cancelling stops between items.
  Future<MigrationReport> apply(
    List<MigrationWrite> writes, {
    AbortController? abort,
    void Function(MigrationProgress)? onProgress,
  }) async {
    final results = List<MigrationResult?>.filled(writes.length, null);
    var done = 0;
    void finish(int index, MigrationResult result) {
      results[index] = result;
      done++;
      onProgress?.call(MigrationProgress('Marking watched on Jellyfin', done, writes.length));
    }

    for (var start = 0; start < writes.length; start += batchSize) {
      final end = (start + batchSize).clamp(0, writes.length);
      if (abort?.isAborted ?? false) {
        for (var i = start; i < end; i++) {
          finish(i, MigrationResult(writes[i], MigrationResultKind.cancelled));
        }
        continue;
      }

      Map<String, bool> states;
      try {
        states = await target.playedStates([for (var i = start; i < end; i++) writes[i].target.id]);
      } catch (e) {
        final text = migrationErrorText(e);
        appLogger.w('Migration: recheck failed', error: {'items': end - start, 'error': text});
        for (var i = start; i < end; i++) {
          finish(i, MigrationResult(writes[i], MigrationResultKind.failed, text));
        }
        continue;
      }

      var next = start;
      Future<void> worker() async {
        while (next < end) {
          final index = next++;
          final write = writes[index];
          final played = states[write.target.id];
          if (abort?.isAborted ?? false) {
            finish(index, MigrationResult(write, MigrationResultKind.cancelled));
          } else if (played == null) {
            finish(index, MigrationResult(write, MigrationResultKind.gone));
          } else if (played) {
            finish(index, MigrationResult(write, MigrationResultKind.alreadyWatched));
          } else {
            try {
              await target.markPlayed(write.target.id, write.watchedAt);
              finish(index, MigrationResult(write, MigrationResultKind.written));
            } catch (e) {
              final text = migrationErrorText(e);
              appLogger.w('Migration: write failed', error: {'item': write.target.id, 'error': text});
              finish(index, MigrationResult(write, MigrationResultKind.failed, text));
            }
          }
        }
      }

      await Future.wait([for (var w = 0; w < concurrency; w++) worker()]);
    }

    final report = MigrationReport([for (final r in results) r!]);
    appLogger.i(
      'Migration: applied',
      error: {for (final kind in MigrationResultKind.values) kind.name: report.count(kind)},
    );
    return report;
  }
}
