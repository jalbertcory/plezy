import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../exceptions/media_server_exceptions.dart';
import '../../i18n/app_locale_utils.dart';
import '../../i18n/strings.g.dart';
import '../../media/ids.dart';
import '../../media/media_backend.dart';
import '../../media/media_kind.dart';
import '../../media/media_library.dart';
import '../../providers/libraries_provider.dart';
import '../../providers/trackers_provider.dart';
import '../../services/jellyfin_client.dart';
import '../../services/plex_client.dart';
import '../../services/server_migration/migration_matcher.dart';
import '../../services/server_migration/migration_models.dart';
import '../../services/server_migration/migration_runner.dart';
import '../../services/server_migration/migration_store.dart';
import '../../utils/app_logger.dart';
import '../../utils/dialogs.dart';
import '../../utils/media_server_http_client.dart';
import '../../utils/platform_detector.dart';
import '../../utils/provider_extensions.dart';
import '../../widgets/app_icon.dart';
import '../../widgets/focusable_list_tile.dart';
import '../../widgets/settings_page.dart';
import '../../widgets/settings_section.dart';

// Fork feature (Android phones and tablets only, see
// SERVER_WATCH_MIGRATION_DESIGN.md and FORK_CHANGES.md). UI text is English
// until it is approved for translation.

/// Whether the Plex → Jellyfin copy is offered: Android, not TV or Fire TV.
bool get serverMigrationAvailable => defaultTargetPlatform == TargetPlatform.android && !PlatformDetector.isTV();

/// The settings entry for the copy, or nothing where it is not offered.
List<Widget> serverMigrationEntry(BuildContext context) {
  if (!serverMigrationAvailable) return const [];
  return [
    FocusableListTile(
      key: const ValueKey('server-migration-entry'),
      leading: const AppIcon(Symbols.sync_alt_rounded, fill: 1),
      title: const Text('Copy watch history between servers'),
      subtitle: const Text('Mark on Jellyfin what you watched on Plex'),
      onTap: () {
        final userUuid = context.read<TrackersProvider>().activeUserUuid;
        unawaited(
          Navigator.of(
            context,
          ).push(MaterialPageRoute<void>(builder: (_) => ServerMigrationScreen(userUuid: userUuid))),
        );
      },
    ),
  ];
}

/// Builds the runner for a Plex → Jellyfin pair, or null when either server
/// is not reachable or is not of the expected kind.
typedef MigrationRunnerFactory =
    MigrationRunner? Function(BuildContext context, String sourceServerId, String targetServerId);

MigrationRunner? _runnerFromClients(BuildContext context, String sourceServerId, String targetServerId) {
  final source = context.tryGetMediaClientForServer(ServerId(sourceServerId));
  final target = context.tryGetMediaClientForServer(ServerId(targetServerId));
  if (source is! PlexClient || target is! JellyfinClient) return null;
  return MigrationRunner(source: PlexMigrationSource(source), target: JellyfinMigrationTarget(target));
}

String _formatTime(BuildContext context, DateTime time) {
  final day = DateFormat.yMMMd(LocaleSettings.currentLocale.intlLocaleName);
  final format = MediaQuery.alwaysUse24HourFormatOf(context) ? day.add_Hm() : day.add_jm();
  return format.format(time.toLocal());
}

Widget _note(BuildContext context, String text) {
  final theme = Theme.of(context);
  return Padding(
    padding: const EdgeInsets.fromLTRB(28, 8, 28, 8),
    child: Text(text, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
  );
}

/// One-line counts for a saved run, such as "12 marked watched · 1 failed".
@visibleForTesting
String migrationRunSummary(MigrationRunRecord record) {
  final skipped = record.count(MigrationResultKind.alreadyWatched) + record.count(MigrationResultKind.gone);
  final failed = record.count(MigrationResultKind.failed);
  final cancelled = record.count(MigrationResultKind.cancelled);
  return [
    '${record.count(MigrationResultKind.written)} marked watched',
    if (failed > 0) '$failed failed',
    if (skipped > 0) '$skipped skipped',
    if (cancelled > 0) '$cancelled cancelled',
  ].join(' · ');
}

const _resultTitles = {
  MigrationResultKind.failed: 'Failed',
  MigrationResultKind.cancelled: 'Cancelled before writing',
  MigrationResultKind.gone: 'Skipped: no longer on Jellyfin',
  MigrationResultKind.written: 'Marked watched',
  MigrationResultKind.alreadyWatched: 'Skipped: already watched on Jellyfin',
};

List<Widget> _reportBody(BuildContext context, MigrationRunRecord record) => [
  _note(
    context,
    record.count(MigrationResultKind.failed) + record.count(MigrationResultKind.cancelled) > 0
        ? 'Run the copy again to retry. It plans only what is still unwatched on Jellyfin.'
        : 'Done. Running the copy again plans only what is still unwatched on Jellyfin.',
  ),
  if (record.truncated > 0)
    _note(context, 'Showing ${record.items.length} of ${record.total} items. The counts cover all of them.'),
  for (final kind in _resultTitles.keys)
    if (record.count(kind) > 0)
      SettingsGroup(
        title: '${_resultTitles[kind]} (${record.count(kind)})',
        children: [
          for (final item in record.items.where((i) => i.kind == kind))
            ListTile(title: Text(item.title), subtitle: item.error == null ? null : Text(item.error!)),
        ],
      ),
];

class _MigrationRunReportScreen extends StatelessWidget {
  final MigrationRunRecord record;

  const _MigrationRunReportScreen({required this.record});

  @override
  Widget build(BuildContext context) {
    return SettingsPage(
      title: const Text('Last copy'),
      children: [
        _note(context, 'Applied ${_formatTime(context, record.finishedAt)}.'),
        ..._reportBody(context, record),
        const SizedBox(height: 24),
      ],
    );
  }
}

enum _Phase { setup, scanning, review, applying, report }

/// Select → scan → review → apply for the Plex → Jellyfin watched-state copy.
/// Plex is only read. Nothing is written to Jellyfin before Apply.
class ServerMigrationScreen extends StatefulWidget {
  /// The profile approvals and the last run are saved under.
  final String userUuid;
  final MigrationStore store;

  /// Overrides the profile's libraries, for tests.
  final List<MediaLibrary>? libraries;
  final MigrationRunnerFactory runnerFor;

  const ServerMigrationScreen({
    super.key,
    required this.userUuid,
    this.store = const MigrationStore(),
    this.libraries,
    this.runnerFor = _runnerFromClients,
  });

  @override
  State<ServerMigrationScreen> createState() => _ServerMigrationScreenState();
}

class _ServerMigrationScreenState extends State<ServerMigrationScreen> {
  static const _moviesGroup = '';

  _Phase _phase = _Phase.setup;
  String? _sourceId;
  String? _targetId;
  Set<String>? _libraryKeys;
  MigrationRunRecord? _lastRun;
  String? _lastRunPair;
  AbortController? _abort;
  MigrationProgress? _progress;
  String? _message;

  MigrationRunner? _runner;
  MigrationScan? _source;
  MigrationScan? _target;
  Map<String, String> _decisions = {};
  MigrationPlan? _plan;

  /// Jellyfin ids the user unticked in the review.
  final Set<String> _deselected = {};
  final Set<String> _expanded = {'matches'};
  MigrationRunRecord? _record;

  @override
  void dispose() {
    _abort?.abort();
    super.dispose();
  }

  bool get _busy => _phase == _Phase.scanning || _phase == _Phase.applying;

  void _onProgress(MigrationProgress progress) {
    if (mounted) setState(() => _progress = progress);
  }

  Future<void> _loadLastRun(String sourceId, String targetId) async {
    final pair = '$sourceId→$targetId';
    if (_lastRunPair == pair) return;
    _lastRunPair = pair;
    MigrationRunRecord? record;
    try {
      record = await widget.store.loadLastRun(widget.userUuid, sourceId, targetId);
    } catch (e) {
      appLogger.w('Could not read the last server migration summary', error: e);
    }
    if (mounted && _lastRunPair == pair) setState(() => _lastRun = record);
  }

  Future<void> _scan(List<MediaLibrary> sourceLibraries, List<MediaLibrary> targetLibraries) async {
    final sourceId = _sourceId!, targetId = _targetId!;
    final runner = widget.runnerFor(context, sourceId, targetId);
    if (runner == null) {
      setState(() => _message = 'One of the servers is not reachable right now.');
      return;
    }
    final abort = AbortController();
    setState(() {
      _phase = _Phase.scanning;
      _abort = abort;
      _progress = null;
      _message = null;
    });
    try {
      final source = await runner.scanSource(
        [
          for (final lib in sourceLibraries)
            MigrationLibrary(
              id: lib.id,
              title: lib.title,
              kind: lib.kind == MediaKind.movie ? MigrationKind.movie : MigrationKind.show,
            ),
        ],
        abort: abort,
        onProgress: _onProgress,
      );
      final target = await runner.indexTarget(
        {for (final lib in targetLibraries) lib.id: lib.title},
        abort: abort,
        onProgress: _onProgress,
      );
      final decisions = await widget.store.loadDecisions(widget.userUuid, sourceId, targetId);
      if (!mounted) return;
      _runner = runner;
      _source = source;
      _target = target;
      _decisions = decisions;
      _deselected.clear();
      _replan();
      final stale = _plan!.staleDecisions;
      if (stale.isNotEmpty) {
        _decisions.removeWhere((key, _) => stale.contains(key));
        await _saveDecisions();
      }
      if (mounted) setState(() => _phase = _Phase.review);
    } catch (e) {
      if (!mounted) return;
      final cancelled = e is MediaServerHttpException && e.type == MediaServerHttpErrorType.cancelled;
      if (!cancelled) appLogger.w('Migration: scan failed', error: {'error': migrationErrorText(e)});
      setState(() {
        _phase = _Phase.setup;
        _message = cancelled ? null : 'Scan failed (${migrationErrorText(e)}). Nothing was written.';
      });
    } finally {
      _abort = null;
    }
  }

  void _replan() {
    _plan = buildMigrationPlan(_source!, _target!, decisions: _decisions);
  }

  Future<void> _saveDecisions() async {
    try {
      await widget.store.saveDecisions(widget.userUuid, _sourceId!, _targetId!, _decisions);
    } catch (e) {
      appLogger.w('Could not save server migration approvals', error: e);
    }
  }

  void _decide(MigrationSuggestion suggestion, String decision) {
    setState(() {
      _decisions[suggestion.source.id] = decision;
      _replan();
    });
    unawaited(_saveDecisions());
  }

  List<MigrationWrite> get _selectedWrites =>
      _plan?.writes.where((w) => !_deselected.contains(w.target.id)).toList() ?? const [];

  Future<void> _apply() async {
    final writes = _selectedWrites;
    final confirmed = await showConfirmDialog(
      context,
      title: 'Mark ${writes.length} items watched on Jellyfin?',
      message:
          'Plex is not changed. Each item is checked again right before it is written, and skipped if it '
          'is already watched. Items already marked are not undone if you cancel.',
      confirmText: 'Apply',
    );
    if (!confirmed || !mounted) return;
    final sourceId = _sourceId!, targetId = _targetId!;

    final abort = AbortController();
    setState(() {
      _phase = _Phase.applying;
      _abort = abort;
      _progress = null;
    });
    final report = await _runner!.apply(writes, abort: abort, onProgress: _onProgress);
    _abort = null;
    final record = MigrationRunRecord.fromReport(report, finishedAt: DateTime.now());
    if (mounted) {
      setState(() {
        _record = record;
        _lastRun = record;
        _phase = _Phase.report;
      });
    }
    // Saved even when the screen was closed mid-run: earlier writes happened.
    try {
      await widget.store.saveLastRun(widget.userUuid, sourceId, targetId, record);
    } catch (e) {
      appLogger.w('Could not save the server migration summary', error: e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final children = switch (_phase) {
      _Phase.setup => _buildSetup(context),
      _Phase.scanning || _Phase.applying => _buildBusy(context),
      _Phase.review => _buildReview(context),
      _Phase.report => _buildReport(context),
    };
    return PopScope(
      canPop: !_busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _abort?.abort();
      },
      child: SettingsPage(title: const Text('Copy watch history'), children: [...children, const SizedBox(height: 24)]),
    );
  }

  Widget _radio(String label, bool selected, VoidCallback onTap, {Key? key, String? subtitle}) => FocusableListTile(
    key: key,
    leading: AppIcon(selected ? Symbols.radio_button_checked_rounded : Symbols.radio_button_unchecked_rounded),
    title: Text(label),
    subtitle: subtitle == null ? null : Text(subtitle),
    onTap: onTap,
  );

  List<Widget> _buildSetup(BuildContext context) {
    final all = widget.libraries ?? context.watch<LibrariesProvider>().libraries;
    final plexLibraries = all
        .where(
          (l) =>
              l.serverId != null &&
              l.backend == MediaBackend.plex &&
              (l.kind == MediaKind.movie || l.kind == MediaKind.show),
        )
        .toList();
    // Mixed Jellyfin libraries can hold movies and shows too.
    final jellyfinLibraries = all
        .where(
          (l) =>
              l.serverId != null &&
              l.backend == MediaBackend.jellyfin &&
              (l.kind == MediaKind.movie || l.kind == MediaKind.show || l.kind == MediaKind.unknown),
        )
        .toList();
    Map<String, String> servers(List<MediaLibrary> libs) => {
      for (final lib in libs) lib.serverId!: lib.serverName ?? lib.serverId!,
    };
    final plexServers = servers(plexLibraries), jellyfinServers = servers(jellyfinLibraries);
    if (_sourceId == null || !plexServers.containsKey(_sourceId)) {
      _sourceId = plexServers.keys.firstOrNull;
      _libraryKeys = null;
    }
    if (_targetId == null || !jellyfinServers.containsKey(_targetId)) _targetId = jellyfinServers.keys.firstOrNull;

    final widgets = <Widget>[
      _note(
        context,
        'Marks movies and episodes watched on Jellyfin when you watched them on Plex. Plex is only read. '
        'Nothing is written until you review the plan and choose Apply, and nothing is ever marked unwatched.',
      ),
      if (_message != null) _note(context, _message!),
    ];
    if (plexServers.isEmpty || jellyfinServers.isEmpty) {
      widgets.add(
        SettingsGroup(
          children: [
            ListTile(
              title: Text(plexServers.isEmpty ? 'No Plex movie or show libraries' : 'No Jellyfin server'),
              subtitle: const Text('Sign in to a Plex server and a Jellyfin server in this profile first.'),
            ),
          ],
        ),
      );
      return widgets;
    }

    final sourceId = _sourceId!, targetId = _targetId!;
    unawaited(_loadLastRun(sourceId, targetId));
    final sourceLibraries = plexLibraries.where((l) => l.serverId == sourceId).toList();
    final targetLibraries = jellyfinLibraries.where((l) => l.serverId == targetId).toList();
    final keys = _libraryKeys ??= {for (final lib in sourceLibraries) lib.globalKey};
    final chosen = sourceLibraries.where((l) => keys.contains(l.globalKey)).toList();
    final last = _lastRunPair == '$sourceId→$targetId' ? _lastRun : null;

    widgets.addAll([
      SettingsGroup(
        title: 'From Plex',
        children: [
          for (final entry in plexServers.entries)
            _radio(
              entry.value,
              entry.key == sourceId,
              () => setState(() {
                _sourceId = entry.key;
                _libraryKeys = null;
              }),
            ),
        ],
      ),
      SettingsGroup(
        title: 'To Jellyfin',
        children: [
          for (final entry in jellyfinServers.entries)
            _radio(entry.value, entry.key == targetId, () => setState(() => _targetId = entry.key)),
        ],
      ),
      SettingsGroup(
        title: 'Plex libraries to copy',
        children: [
          for (final lib in sourceLibraries)
            FocusableCheckboxListTile(
              key: ValueKey('server-migration-library-${lib.globalKey}'),
              title: Text(lib.title),
              subtitle: Text(lib.kind == MediaKind.movie ? 'Movies' : 'Shows'),
              value: keys.contains(lib.globalKey),
              onChanged: (v) => setState(() => v == true ? keys.add(lib.globalKey) : keys.remove(lib.globalKey)),
            ),
        ],
      ),
      SettingsGroup(
        children: [
          FocusableListTile(
            key: const ValueKey('server-migration-scan'),
            leading: const AppIcon(Symbols.manage_search_rounded, fill: 1),
            title: const Text('Scan both servers'),
            subtitle: Text(
              chosen.isEmpty
                  ? 'Choose at least one library'
                  : '${chosen.length} Plex libraries, ${targetLibraries.length} Jellyfin libraries · reads only',
            ),
            enabled: chosen.isNotEmpty,
            onTap: () => unawaited(_scan(chosen, targetLibraries)),
          ),
          if (last != null)
            FocusableListTile(
              key: const ValueKey('server-migration-last-run'),
              leading: AppIcon(
                last.count(MigrationResultKind.failed) > 0 ? Symbols.error_rounded : Symbols.task_alt_rounded,
                fill: 1,
              ),
              title: Text('Last copy: ${_formatTime(context, last.finishedAt)}'),
              subtitle: Text(migrationRunSummary(last)),
              onTap: () => unawaited(
                Navigator.of(
                  context,
                ).push(MaterialPageRoute<void>(builder: (_) => _MigrationRunReportScreen(record: last))),
              ),
            ),
        ],
      ),
    ]);
    return widgets;
  }

  List<Widget> _buildBusy(BuildContext context) {
    final progress = _progress;
    return [
      _note(
        context,
        _phase == _Phase.scanning
            ? 'Reading both servers. Nothing is written in this step.'
            : 'Marking items watched on Jellyfin.',
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 8),
        child: LinearProgressIndicator(value: progress?.fraction),
      ),
      if (progress != null)
        _note(
          context,
          progress.total == null ? progress.label : '${progress.label}: ${progress.done} of ${progress.total}',
        ),
      SettingsGroup(
        children: [
          FocusableListTile(
            leading: const AppIcon(Symbols.cancel_rounded, fill: 1),
            title: const Text('Cancel'),
            subtitle: Text(_phase == _Phase.applying ? 'Stops before the next item' : 'Stops the scan'),
            autofocus: true,
            onTap: () => _abort?.abort(),
          ),
        ],
      ),
    ];
  }

  Widget _expander(String key, String title, String subtitle) {
    final open = _expanded.contains(key);
    return FocusableListTile(
      key: ValueKey('server-migration-expand-$key'),
      leading: AppIcon(open ? Symbols.expand_less_rounded : Symbols.expand_more_rounded),
      title: Text(title),
      subtitle: Text(subtitle),
      onTap: () => setState(() => open ? _expanded.remove(key) : _expanded.add(key)),
    );
  }

  void _setSelected(Iterable<MigrationWrite> writes, bool selected) {
    final ids = writes.map((w) => w.target.id);
    setState(() => selected ? _deselected.removeAll(ids) : _deselected.addAll(ids));
  }

  static String _watchedOn(MigrationWrite w) =>
      w.watchedAt == null ? 'Watched on Plex' : 'Watched on Plex ${DateFormat.yMMMd().format(w.watchedAt!.toLocal())}';

  String _suggestionSubtitle(MigrationSuggestion s) {
    if (s.source.kind == MigrationKind.movie) return 'Movie watched on Plex';
    final episodes = _source!.rows.where((r) => r.showId == s.source.id && r.watched).length;
    return 'Show · $episodes episodes watched on Plex';
  }

  List<Widget> _buildReview(BuildContext context) {
    final plan = _plan!;
    final movies = plan.movieWrites.toList();
    final shows = <String, List<MigrationWrite>>{};
    for (final w in plan.episodeWrites) {
      (shows[w.groupId ?? _moviesGroup] ??= []).add(w);
    }
    final selectedCount = _selectedWrites.length;

    final widgets = <Widget>[
      _note(context, 'Nothing has been written yet. Apply is the only step that writes to Jellyfin.'),
      _note(
        context,
        '${plan.writes.length} to mark watched · ${plan.alreadyWatched} already watched on Jellyfin'
        '${plan.pendingSuggestions > 0 ? ' · ${plan.pendingSuggestions} possible matches to review' : ''}',
      ),
    ];

    if (plan.suggestions.isNotEmpty) {
      final open = _expanded.contains('matches');
      widgets.add(
        SettingsGroup(
          title: 'Possible matches (${plan.suggestions.length})',
          children: [
            _expander(
              'matches',
              open ? 'Hide' : 'Show',
              'No shared id, but a similar title on Jellyfin. Your choices are remembered for these two servers.',
            ),
            if (open)
              for (final s in plan.suggestions) ...[
                ListTile(
                  title: Text(s.source.displayTitle, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(_suggestionSubtitle(s)),
                ),
                for (final c in s.candidates)
                  _radio(
                    'Same as ${c.displayTitle}',
                    s.decision == c.id,
                    () => _decide(s, c.id),
                    key: ValueKey('server-migration-pick-${s.source.id}-${c.id}'),
                  ),
                _radio(
                  'Not a match',
                  s.decision == '',
                  () => _decide(s, ''),
                  key: ValueKey('server-migration-reject-${s.source.id}'),
                ),
              ],
          ],
        ),
      );
    }

    if (movies.isNotEmpty) {
      final open = _expanded.contains('movies');
      final picked = movies.where((w) => !_deselected.contains(w.target.id)).length;
      widgets.add(
        SettingsGroup(
          title: 'Movies to mark watched (${movies.length})',
          children: [
            _expander('movies', open ? 'Hide movies' : 'Show movies', '$picked selected'),
            if (open) ...[
              FocusableCheckboxListTile(
                title: const Text('Select all'),
                value: picked == movies.length,
                onChanged: (v) => _setSelected(movies, v == true),
              ),
              for (final w in movies)
                FocusableCheckboxListTile(
                  title: Text(w.title),
                  subtitle: Text(_watchedOn(w)),
                  value: !_deselected.contains(w.target.id),
                  onChanged: (v) => _setSelected([w], v == true),
                ),
            ],
          ],
        ),
      );
    }

    if (shows.isNotEmpty) {
      final open = _expanded.contains('shows');
      final episodeCount = shows.values.fold(0, (n, list) => n + list.length);
      widgets.add(
        SettingsGroup(
          title: 'Episodes to mark watched ($episodeCount in ${shows.length} shows)',
          children: [
            _expander('shows', open ? 'Hide shows' : 'Show shows', 'Untick a show to leave its episodes alone.'),
            if (open)
              for (final group in shows.values)
                FocusableCheckboxListTile(
                  key: ValueKey('server-migration-show-${group.first.groupId}'),
                  title: Text(group.first.groupTitle ?? 'Unknown show'),
                  subtitle: Text('${group.length} episodes'),
                  value: group.every((w) => !_deselected.contains(w.target.id)),
                  onChanged: (v) => _setSelected(group, v == true),
                ),
          ],
        ),
      );
    }

    if (plan.skipped.isNotEmpty) {
      final open = _expanded.contains('skipped');
      widgets.add(
        SettingsGroup(
          title: 'Not copied (${plan.skipped.length})',
          children: [
            _expander('skipped', open ? 'Hide' : 'Show', 'Watched on Plex, but nothing will be written for these.'),
            if (open)
              for (final skip in plan.skipped)
                ListTile(
                  title: Text(skip.title),
                  subtitle: Text(
                    '${skip.reasonText} · ${skip.watchedCount} watched ${skip.watchedCount == 1 ? 'item' : 'items'}',
                  ),
                ),
          ],
        ),
      );
    }

    widgets.add(
      SettingsGroup(
        children: [
          FocusableListTile(
            key: const ValueKey('server-migration-apply'),
            leading: const AppIcon(Symbols.cloud_upload_rounded, fill: 1),
            title: Text(selectedCount == 0 ? 'Nothing to mark watched' : 'Mark $selectedCount items watched'),
            subtitle: const Text('Writes to Jellyfin only'),
            enabled: selectedCount > 0,
            onTap: () => unawaited(_apply()),
          ),
          FocusableListTile(
            leading: const AppIcon(Symbols.close_rounded, fill: 1),
            title: const Text('Start over'),
            onTap: () => setState(() {
              _plan = null;
              _phase = _Phase.setup;
            }),
          ),
        ],
      ),
    );
    return widgets;
  }

  List<Widget> _buildReport(BuildContext context) => [
    ..._reportBody(context, _record!),
    SettingsGroup(
      children: [
        FocusableListTile(
          leading: const AppIcon(Symbols.check_rounded, fill: 1),
          title: const Text('Done'),
          autofocus: true,
          onTap: () => Navigator.of(context).pop(),
        ),
      ],
    ),
  ];
}
