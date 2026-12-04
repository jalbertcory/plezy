import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/exceptions/media_server_exceptions.dart';
import 'package:plezy/services/server_migration/migration_models.dart';
import 'package:plezy/services/server_migration/migration_runner.dart';
import 'package:plezy/utils/media_server_http_client.dart';

MigrationRow _row(String id, MigrationKind kind, {bool watched = false}) =>
    MigrationRow(id: id, kind: kind, title: id, watched: watched);

MigrationWrite _write(String id) =>
    MigrationWrite(target: _row(id, MigrationKind.movie), title: 'Plex $id', watchedAt: DateTime.utc(2024));

class _FakeSource implements MigrationSourceServer {
  final Map<(String, MigrationKind), List<MigrationRow>> rows;
  final calls = <(String, MigrationKind, int, int)>[];

  _FakeSource(this.rows);

  @override
  Future<MigrationPage> fetchPage(
    String libraryId,
    MigrationKind kind, {
    required int start,
    required int size,
    AbortController? abort,
  }) async {
    calls.add((libraryId, kind, start, size));
    final all = rows[(libraryId, kind)] ?? const [];
    return MigrationPage(all.skip(start).take(size).toList(), all.length);
  }
}

class _FakeTarget implements MigrationTargetServer {
  final Map<String, List<MigrationRow>> libraries;
  final Map<String, bool> played;
  final Set<String> failWrites;
  final bool failRecheck;
  final marked = <(String, DateTime?)>[];
  void Function(String id)? onMark;

  _FakeTarget({
    this.libraries = const {},
    Map<String, bool>? played,
    this.failWrites = const {},
    this.failRecheck = false,
  }) : played = played ?? {};

  @override
  Future<MigrationPage> fetchPage(
    String libraryId, {
    required int start,
    required int size,
    AbortController? abort,
  }) async {
    final all = libraries[libraryId] ?? const [];
    return MigrationPage(all.skip(start).take(size).toList(), all.length);
  }

  @override
  Future<Map<String, bool>> playedStates(List<String> ids) async {
    if (failRecheck) {
      throw MediaServerHttpException(type: MediaServerHttpErrorType.connectionError, message: 'secret url');
    }
    return {for (final id in ids) id: ?played[id]};
  }

  @override
  Future<void> markPlayed(String id, DateTime? at) async {
    await Future<void>.delayed(Duration.zero);
    onMark?.call(id);
    if (failWrites.contains(id)) {
      throw MediaServerHttpException(type: MediaServerHttpErrorType.unknown, statusCode: 500, message: 'x');
    }
    marked.add((id, at));
    played[id] = true;
  }
}

void main() {
  group('scanSource', () {
    test('pages through each library, keeping watched movies and every show and episode', () async {
      final source = _FakeSource({
        ('m', MigrationKind.movie): [for (var i = 0; i < 5; i++) _row('m$i', MigrationKind.movie, watched: i.isEven)],
        ('s', MigrationKind.show): [_row('show', MigrationKind.show)],
        ('s', MigrationKind.episode): [
          _row('e1', MigrationKind.episode, watched: true),
          _row('e2', MigrationKind.episode),
        ],
      });
      final progress = <MigrationProgress>[];
      final runner = MigrationRunner(source: source, target: _FakeTarget(), pageSize: 2);
      final scan = await runner.scanSource(const [
        MigrationLibrary(id: 'm', title: 'Movies', kind: MigrationKind.movie),
        MigrationLibrary(id: 's', title: 'TV', kind: MigrationKind.show),
      ], onProgress: progress.add);
      expect([for (final r in scan.rows) r.id], ['m0', 'm2', 'm4', 'show', 'e1', 'e2']);
      expect(
        [
          for (final c in source.calls)
            if (c.$1 == 'm') c.$3,
        ],
        [0, 2, 4],
      );
      expect(progress.first.label, 'Reading Movies on Plex');
      expect(progress.last.done, progress.last.total);
    });

    test('stops before the next page once cancelled', () async {
      final abort = AbortController();
      final source = _FakeSource({
        ('m', MigrationKind.movie): [for (var i = 0; i < 10; i++) _row('m$i', MigrationKind.movie, watched: true)],
      });
      final runner = MigrationRunner(source: source, target: _FakeTarget(), pageSize: 2);
      final future = runner.scanSource(
        const [MigrationLibrary(id: 'm', title: 'Movies', kind: MigrationKind.movie)],
        abort: abort,
        onProgress: (_) => abort.abort(),
      );
      await expectLater(
        future,
        throwsA(isA<MediaServerHttpException>().having((e) => e.type, 'type', MediaServerHttpErrorType.cancelled)),
      );
      expect(source.calls, hasLength(1));
    });
  });

  test('indexTarget reads every library once per item', () async {
    final target = _FakeTarget(
      libraries: {
        'a': [_row('x', MigrationKind.movie), _row('y', MigrationKind.movie)],
        'b': [_row('y', MigrationKind.movie), _row('z', MigrationKind.show)],
      },
    );
    final runner = MigrationRunner(source: _FakeSource({}), target: target, pageSize: 1);
    final scan = await runner.indexTarget({'a': 'Films', 'b': 'Mixed'});
    expect([for (final r in scan.rows) r.id], unorderedEquals(['x', 'y', 'z']));
  });

  group('apply', () {
    test('rechecks first: written, already watched, gone and failed, in the original order', () async {
      final target = _FakeTarget(played: {'new': false, 'seen': true, 'bad': false}, failWrites: {'bad'});
      final runner = MigrationRunner(source: _FakeSource({}), target: target);
      final report = await runner.apply([_write('new'), _write('seen'), _write('missing'), _write('bad')]);
      expect(
        [for (final r in report.results) r.kind],
        [
          MigrationResultKind.written,
          MigrationResultKind.alreadyWatched,
          MigrationResultKind.gone,
          MigrationResultKind.failed,
        ],
      );
      expect(report.results.last.error, 'HTTP 500');
      expect(target.marked, [('new', DateTime.utc(2024))]);
    });

    test('a failed recheck fails that batch without writing, and the error hides the URL', () async {
      final target = _FakeTarget(played: {'a': false}, failRecheck: true);
      final runner = MigrationRunner(source: _FakeSource({}), target: target);
      final report = await runner.apply([_write('a')]);
      expect(report.results.single.kind, MigrationResultKind.failed);
      expect(report.results.single.error, 'connectionError');
      expect(target.marked, isEmpty);
    });

    test('cancelling marks the rest cancelled and stops writing', () async {
      final ids = [for (var i = 0; i < 12; i++) 'i$i'];
      final target = _FakeTarget(played: {for (final id in ids) id: false});
      final abort = AbortController();
      target.onMark = (id) {
        if (id == 'i2') abort.abort();
      };
      final runner = MigrationRunner(source: _FakeSource({}), target: target, batchSize: 5, concurrency: 1);
      final progress = <int>[];
      final report = await runner.apply(
        [for (final id in ids) _write(id)],
        abort: abort,
        onProgress: (p) => progress.add(p.done),
      );
      expect(report.count(MigrationResultKind.written), 3);
      expect(report.count(MigrationResultKind.cancelled), 9);
      expect(progress.last, 12);
    });

    test('runs writes concurrently within a batch', () async {
      final ids = [for (var i = 0; i < 8; i++) 'i$i'];
      var inFlight = 0, peak = 0;
      final gate = Completer<void>();
      final target = _ConcurrencyTarget(ids, () async {
        inFlight++;
        peak = inFlight > peak ? inFlight : peak;
        if (inFlight == 4 && !gate.isCompleted) gate.complete();
        await gate.future;
        inFlight--;
      });
      final runner = MigrationRunner(source: _FakeSource({}), target: target, concurrency: 4);
      final report = await runner.apply([for (final id in ids) _write(id)]);
      expect(report.count(MigrationResultKind.written), 8);
      expect(peak, 4);
    });
  });

  test('migrationErrorText never includes a URL or message', () {
    expect(
      migrationErrorText(
        MediaServerHttpException(
          type: MediaServerHttpErrorType.unknown,
          statusCode: 401,
          message: 'https://host/secret',
        ),
      ),
      'HTTP 401',
    );
    expect(migrationErrorText(StateError('https://host')), 'StateError');
  });
}

class _ConcurrencyTarget implements MigrationTargetServer {
  final List<String> ids;
  final Future<void> Function() onMark;

  _ConcurrencyTarget(this.ids, this.onMark);

  @override
  Future<MigrationPage> fetchPage(String libraryId, {required int start, required int size, AbortController? abort}) =>
      throw UnimplementedError();

  @override
  Future<Map<String, bool>> playedStates(List<String> ids) async => {for (final id in ids) id: false};

  @override
  Future<void> markPlayed(String id, DateTime? at) => onMark();
}
