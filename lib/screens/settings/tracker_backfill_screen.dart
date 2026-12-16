import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:provider/provider.dart';

import '../../focus/focusable_wrapper.dart';
import '../../media/media_kind.dart';
import '../../media/media_library.dart';
import '../../media/ids.dart';
import '../../models/trackers/anime_list_snapshot.dart';
import '../../providers/libraries_provider.dart';
import '../../services/trackers/backfill/backfill_plan.dart';
import '../../services/trackers/backfill/backfill_run_store.dart';
import '../../services/trackers/backfill/backfill_runner.dart';
import '../../services/trackers/backfill/backfill_scanner.dart';
import '../../services/trackers/backfill/backfill_series_tracker.dart';
import '../../i18n/app_locale_utils.dart';
import '../../i18n/strings.g.dart';
import '../../utils/app_logger.dart';
import '../../utils/dialogs.dart';
import '../../utils/platform_detector.dart';
import '../../utils/provider_extensions.dart';
import '../../widgets/app_icon.dart';
import '../../widgets/focusable_list_tile.dart';
import '../../widgets/settings_page.dart';
import '../../widgets/settings_section.dart';

// Fork feature (Android only, see FORK_CHANGES.md "Tracker backfill"). UI text
// is English until it is approved for translation.

/// The backfill entry point for a tracker's settings screen, with the last
/// run's summary for the active profile ([userUuid]) when one is saved. Empty
/// outside Android: the backfill has not been approved for other platforms.
List<Widget> trackerBackfillActions(
  BuildContext context, {
  required String serviceName,
  required BackfillSeriesTracker tracker,
  required String userUuid,
  String? username,
  BackfillRunStore store = const BackfillRunStore(),
}) {
  if (defaultTargetPlatform != TargetPlatform.android) return const [];
  return [
    _BackfillTiles(
      key: ValueKey('tracker-backfill-${tracker.service.name}'),
      serviceName: serviceName,
      tracker: tracker,
      userUuid: userUuid,
      username: username,
      store: store,
    ),
  ];
}

class _BackfillTiles extends StatefulWidget {
  final String serviceName;
  final BackfillSeriesTracker tracker;
  final String userUuid;
  final String? username;
  final BackfillRunStore store;

  const _BackfillTiles({
    super.key,
    required this.serviceName,
    required this.tracker,
    required this.userUuid,
    required this.username,
    required this.store,
  });

  @override
  State<_BackfillTiles> createState() => _BackfillTilesState();
}

class _BackfillTilesState extends State<_BackfillTiles> {
  BackfillRunRecord? _last;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(_BackfillTiles oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userUuid != widget.userUuid) {
      _last = null;
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final generation = ++_generation;
    BackfillRunRecord? record;
    try {
      record = await widget.store.load(widget.userUuid, widget.tracker.service);
    } catch (e) {
      appLogger.w('Could not read the last backfill summary', error: e);
    }
    if (mounted && generation == _generation) setState(() => _last = record);
  }

  void _recorded(String userUuid, BackfillRunRecord record) {
    if (!mounted || userUuid != widget.userUuid) return;
    _generation++;
    setState(() => _last = record);
  }

  @override
  Widget build(BuildContext context) {
    final last = _last;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        FocusableListTile(
          leading: const AppIcon(Symbols.history_rounded, fill: 1),
          title: const Text('Backfill from server'),
          subtitle: Text('Copy watched history from your media server to ${widget.serviceName}'),
          onTap: () {
            final userUuid = widget.userUuid;
            unawaited(
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => TrackerBackfillScreen(
                    serviceName: widget.serviceName,
                    tracker: widget.tracker,
                    userUuid: userUuid,
                    username: widget.username,
                    store: widget.store,
                    onRecorded: (record) => _recorded(userUuid, record),
                  ),
                ),
              ),
            );
          },
        ),
        if (last != null)
          FocusableListTile(
            key: const ValueKey('tracker-backfill-last-run'),
            leading: AppIcon(last.hasProblems ? Symbols.error_rounded : Symbols.task_alt_rounded, fill: 1),
            title: Text('Last backfill: ${_formatRunTime(context, last.finishedAt)}'),
            subtitle: Text(backfillRunSummary(last, currentUsername: widget.username)),
            onTap: () => unawaited(
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => _BackfillRunReportScreen(serviceName: widget.serviceName, record: last),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

String _formatRunTime(BuildContext context, DateTime time) {
  final day = DateFormat.yMMMd(LocaleSettings.currentLocale.intlLocaleName);
  final format = MediaQuery.alwaysUse24HourFormatOf(context) ? day.add_Hm() : day.add_jm();
  return format.format(time);
}

/// One-line counts for a saved run, such as "12 written · 1 failed".
@visibleForTesting
String backfillRunSummary(BackfillRunRecord record, {String? currentUsername}) {
  final skipped =
      record.count(BackfillResultKind.unsafeTarget) +
      record.count(BackfillResultKind.entryChanged) +
      record.count(BackfillResultKind.accountChanged) +
      record.count(BackfillResultKind.notFound);
  final unconfirmed = record.count(BackfillResultKind.unconfirmed);
  final failed = record.count(BackfillResultKind.failed);
  final cancelled = record.count(BackfillResultKind.cancelled);
  final parts = [
    '${record.count(BackfillResultKind.written)} written',
    if (unconfirmed > 0) '$unconfirmed unconfirmed',
    if (failed > 0) '$failed failed',
    if (skipped > 0) '$skipped skipped',
    if (cancelled > 0) '$cancelled cancelled',
  ];
  final account = record.username;
  if (account != null && account != currentUsername) parts.add('account $account');
  return parts.join(' · ');
}

Widget _note(BuildContext context, String text) {
  final theme = Theme.of(context);
  return Padding(
    padding: const EdgeInsets.fromLTRB(28, 8, 28, 8),
    child: Text(text, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
  );
}

const _resultTitles = {
  BackfillResultKind.written: 'Written',
  BackfillResultKind.unconfirmed: 'Unconfirmed writes',
  BackfillResultKind.unsafeTarget: 'Skipped to protect existing progress',
  BackfillResultKind.entryChanged: 'Skipped: entry changed since the plan',
  BackfillResultKind.accountChanged: 'Skipped: account changed',
  BackfillResultKind.notFound: 'Skipped: no longer found',
  BackfillResultKind.failed: 'Failed',
  BackfillResultKind.cancelled: 'Cancelled before writing',
};

/// Give the remote a scroll target without making a read-only row tappable.
Widget _resultRow(String title, String subtitle) {
  final tile = ListTile(title: Text(title), subtitle: Text(subtitle));
  if (!PlatformDetector.isTV()) return tile;
  return FocusableWrapper(useBackgroundFocus: true, disableScale: true, child: tile);
}

/// The report body shared by the live report and the reopened last run.
List<Widget> _reportBody(BuildContext context, BackfillRunRecord record) => [
  _note(
    context,
    record.count(BackfillResultKind.unconfirmed) > 0
        ? 'MyAnimeList may have saved unconfirmed changes. Scan again before retrying.'
        : record.hasProblems
        ? 'Run the backfill again to retry. It plans only what is still missing.'
        : 'Done. Running it again plans only what is still missing.',
  ),
  if (record.truncated > 0)
    _note(
      context,
      'Showing the first ${record.items.length} of ${record.total} entries. The counts cover all of them.',
    ),
  for (final kind in BackfillResultKind.values)
    if (record.count(kind) > 0)
      SettingsGroup(
        title: '${_resultTitles[kind]} (${record.count(kind)})',
        children: [
          for (final item in record.items.where((i) => i.kind == kind))
            _resultRow(item.title, item.error ?? '${item.completes ? 'completed' : 'watching'}, ${item.progress}'),
        ],
      ),
];

/// The saved report of the last applied run, reopened from settings.
class _BackfillRunReportScreen extends StatelessWidget {
  final String serviceName;
  final BackfillRunRecord record;

  const _BackfillRunReportScreen({required this.serviceName, required this.record});

  @override
  Widget build(BuildContext context) {
    final account = record.username == null ? '' : ' to ${record.username}';
    return SettingsPage(
      title: Text('Last $serviceName backfill'),
      children: [
        _note(context, 'Applied ${_formatRunTime(context, record.finishedAt)}$account.'),
        ..._reportBody(context, record),
        const SizedBox(height: 24),
      ],
    );
  }
}

enum _Phase { setup, planning, review, applying, report }

/// Scan → review → apply flow for one series tracker (MAL or AniList).
/// Nothing is written to the tracker before the user confirms Apply.
class TrackerBackfillScreen extends StatefulWidget {
  final String serviceName;
  final BackfillSeriesTracker tracker;

  /// The profile the run's summary is saved under.
  final String userUuid;

  /// The tracker account shown in settings when the run started.
  final String? username;
  final BackfillRunStore store;

  /// Called after an applied run's summary is saved.
  final void Function(BackfillRunRecord record)? onRecorded;

  const TrackerBackfillScreen({
    super.key,
    required this.serviceName,
    required this.tracker,
    required this.userUuid,
    this.username,
    this.store = const BackfillRunStore(),
    this.onRecorded,
  });

  @override
  State<TrackerBackfillScreen> createState() => _TrackerBackfillScreenState();
}

class _TrackerBackfillScreenState extends State<TrackerBackfillScreen> {
  _Phase _phase = _Phase.setup;
  String? _serverId;
  Set<String>? _libraryKeys;
  BackfillCancelToken? _cancel;
  BackfillProgress? _progress;
  String? _message;
  BackfillPlan? _plan;
  final Set<BackfillEntry> _selected = {};
  final Set<BackfillAction> _expanded = {BackfillAction.update, BackfillAction.add, BackfillAction.conflict};
  bool _unmatchedExpanded = false;
  BackfillRunRecord? _record;

  String get _name => widget.serviceName;

  @override
  void dispose() {
    _cancel?.cancel();
    super.dispose();
  }

  bool get _busy => _phase == _Phase.planning || _phase == _Phase.applying;

  void _onProgress(BackfillProgress progress) {
    if (mounted) setState(() => _progress = progress);
  }

  static List<MediaLibrary> _videoLibraries(List<MediaLibrary> all) =>
      all.where((l) => l.serverId != null && (l.kind == MediaKind.movie || l.kind == MediaKind.show)).toList();

  Future<void> _scan(List<MediaLibrary> libraries) async {
    final serverId = _serverId;
    final client = serverId == null ? null : context.tryGetMediaClientForServer(ServerId(serverId));
    if (client == null) {
      setState(() => _message = 'That server is not reachable right now.');
      return;
    }
    final cancel = BackfillCancelToken();
    setState(() {
      _phase = _Phase.planning;
      _cancel = cancel;
      _progress = null;
      _message = null;
    });
    try {
      final scan = await BackfillScanner(
        client,
        entryId: widget.tracker.animeId,
      ).scan(libraries, cancel: cancel, onProgress: _onProgress);
      final plan = await BackfillRunner(widget.tracker).plan(scan, cancel: cancel, onProgress: _onProgress);
      if (!mounted) return;
      setState(() {
        _plan = plan;
        _selected
          ..clear()
          ..addAll(plan.entries.where((e) => e.selectedByDefault));
        _phase = _Phase.review;
      });
    } on BackfillCancelledException {
      if (mounted) setState(() => _phase = _Phase.setup);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.setup;
        _message = e is BackfillAccountChangedException
            ? 'The $_name account changed during the scan. Nothing was written.'
            : 'Scan failed: $e. Nothing was written.';
      });
    } finally {
      _cancel = null;
    }
  }

  Future<void> _apply() async {
    final plan = _plan;
    if (plan == null) return;
    final selected = plan.entries.where(_selected.contains).toList();
    final confirmed = await showConfirmDialog(
      context,
      title: 'Write ${selected.length} changes to $_name?',
      message:
          'Each entry is checked again right before it is written and skipped if it changed. '
          'Writes already sent are not undone if you cancel.',
      confirmText: 'Apply',
    );
    if (!confirmed || !mounted) return;

    final cancel = BackfillCancelToken();
    setState(() {
      _phase = _Phase.applying;
      _cancel = cancel;
      _progress = null;
    });
    final report = await BackfillRunner(widget.tracker).apply(plan, selected, cancel: cancel, onProgress: _onProgress);
    _cancel = null;
    final record = BackfillRunRecord.fromReport(report, finishedAt: DateTime.now(), username: widget.username);
    if (mounted) {
      setState(() {
        _record = record;
        _phase = _Phase.report;
      });
    }
    // Saved even when the screen was closed mid-run: earlier writes happened.
    try {
      await widget.store.save(widget.userUuid, record);
      widget.onRecorded?.call(record);
    } catch (e) {
      appLogger.w('Could not save the backfill summary', error: e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = Text('Backfill $_name');
    final children = switch (_phase) {
      _Phase.setup => _buildSetup(context),
      _Phase.planning || _Phase.applying => _buildBusy(context),
      _Phase.review => _buildReview(context),
      _Phase.report => _buildReport(context),
    };
    return PopScope(
      canPop: !_busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _cancel?.cancel();
      },
      child: SettingsPage(
        // SettingsPage assigns initial focus once. Start a fresh scope when
        // Cancel disappears, but keep focus through selections and expansion.
        key: PlatformDetector.isTV() ? ValueKey(_phase) : null,
        title: title,
        children: [...children, const SizedBox(height: 24)],
      ),
    );
  }

  List<Widget> _buildSetup(BuildContext context) {
    final libraries = _videoLibraries(context.watch<LibrariesProvider>().libraries);
    final servers = <String, String>{};
    for (final lib in libraries) {
      servers.putIfAbsent(lib.serverId!, () => lib.serverName ?? lib.serverId!);
    }
    if (_serverId == null || !servers.containsKey(_serverId)) {
      _serverId = servers.keys.firstOrNull;
      _libraryKeys = null;
    }
    final serverLibraries = libraries.where((l) => l.serverId == _serverId).toList();
    final keys = _libraryKeys ??= {
      for (final lib in serverLibraries)
        if (widget.tracker.shouldScrobbleForLibrary(lib.globalKey)) lib.globalKey,
    };
    final chosen = serverLibraries.where((l) => keys.contains(l.globalKey)).toList();

    return [
      _note(
        context,
        'Reads the watched movies and episodes on your server and compares them with your $_name list. '
        'Nothing is written until you review the plan and choose Apply. Entries are only added to or raised, '
        'never lowered or removed.',
      ),
      if (_message != null) _note(context, _message!),
      if (servers.isEmpty)
        SettingsGroup(children: [const ListTile(title: Text('No movie or show libraries are available.'))]),
      if (servers.length > 1)
        SettingsGroup(
          title: 'Server',
          children: [
            for (final entry in servers.entries)
              FocusableListTile(
                leading: AppIcon(
                  entry.key == _serverId
                      ? Symbols.radio_button_checked_rounded
                      : Symbols.radio_button_unchecked_rounded,
                ),
                title: Text(entry.value),
                onTap: () => setState(() {
                  _serverId = entry.key;
                  _libraryKeys = null;
                }),
              ),
          ],
        ),
      if (serverLibraries.isNotEmpty)
        SettingsGroup(
          title: 'Libraries',
          children: [
            for (final lib in serverLibraries)
              FocusableCheckboxListTile(
                key: ValueKey('tracker-backfill-library-${lib.globalKey}'),
                title: Text(lib.title),
                value: keys.contains(lib.globalKey),
                onChanged: (v) => setState(() => v == true ? keys.add(lib.globalKey) : keys.remove(lib.globalKey)),
              ),
          ],
        ),
      if (serverLibraries.isNotEmpty)
        SettingsGroup(
          children: [
            FocusableListTile(
              leading: const AppIcon(Symbols.manage_search_rounded, fill: 1),
              title: const Text('Scan and build plan'),
              subtitle: Text(
                chosen.isEmpty ? 'Choose at least one library' : '${chosen.length} libraries · reads only',
              ),
              enabled: chosen.isNotEmpty,
              onTap: () => unawaited(_scan(chosen)),
            ),
          ],
        ),
    ];
  }

  List<Widget> _buildBusy(BuildContext context) {
    final progress = _progress;
    final total = progress?.total;
    final value = total != null && total > 0 ? progress!.done / total : null;
    return [
      _note(
        context,
        _phase == _Phase.planning
            ? 'Scanning. Nothing is written to $_name in this step.'
            : 'Writing to $_name, paced to stay within its rate limit.',
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 8),
        child: LinearProgressIndicator(value: value),
      ),
      if (progress != null)
        _note(context, total != null ? '${progress.stage}: ${progress.done} of $total' : progress.stage),
      SettingsGroup(
        children: [
          FocusableListTile(
            leading: const AppIcon(Symbols.cancel_rounded, fill: 1),
            title: const Text('Cancel'),
            subtitle: Text(_phase == _Phase.applying ? 'Stops before the next write' : 'Stops the scan'),
            autofocus: true,
            onTap: () => _cancel?.cancel(),
          ),
        ],
      ),
    ];
  }

  static String _statusLabel(AnimeListSnapshot? s) {
    if (s == null) return 'unknown';
    final status = switch (s.status) {
      null => 'not on list',
      AnimeListStatus.planning => 'plan to watch',
      AnimeListStatus.watching => 'watching',
      AnimeListStatus.completed => 'completed',
      AnimeListStatus.onHold => 'on hold',
      AnimeListStatus.dropped => 'dropped',
      AnimeListStatus.other => 'other status',
    };
    if (s.status == null) return status;
    return '$status, ${s.progress}${s.episodeCount != null ? '/${s.episodeCount}' : ''}${s.rewatching ? ', rewatching' : ''}';
  }

  static String _reasonLabel(BackfillEntry e) => switch (e.reason) {
    BackfillReason.notOnList => 'Not on your list',
    BackfillReason.planned => 'On plan to watch',
    BackfillReason.behind => 'List is behind the server',
    BackfillReason.completes => 'Server has every episode watched',
    BackfillReason.upToDate => 'List is already at or past the server',
    BackfillReason.alreadyCompleted => 'Already completed',
    BackfillReason.rewatching => 'Rewatch in progress',
    BackfillReason.unknownStatus => 'Unrecognized list status',
    BackfillReason.onHold => 'You put this on hold',
    BackfillReason.dropped => 'You dropped this',
    BackfillReason.notFound => 'Not found on the tracker',
    BackfillReason.readFailed => 'Could not read the entry: ${e.error}',
  };

  static String _entrySubtitle(BackfillEntry e) {
    final source = e.source.isMovie
        ? 'Movie watched'
        : 'Server: ${e.source.watchedItems} watched, target ${e.source.target}';
    if (!e.action.writable) return '$source · ${_reasonLabel(e)} (${_statusLabel(e.before)})';
    final to = '${e.completes ? 'completed' : 'watching'}, ${e.progress}';
    return '$source · ${_statusLabel(e.before)} → $to · ${_reasonLabel(e)}';
  }

  static const _groupTitles = {
    BackfillAction.update: 'Update',
    BackfillAction.add: 'Add to list',
    BackfillAction.conflict: 'On hold or dropped',
    BackfillAction.skip: 'Skip',
    BackfillAction.error: 'Errors',
  };

  static const _groupHints = {
    BackfillAction.update: 'Selected by default.',
    BackfillAction.add: 'Not on your list. Off by default, because a missing entry may be deliberate.',
    BackfillAction.conflict: 'Off by default. Applying one changes its status to watching or completed.',
    BackfillAction.skip: 'Nothing to write.',
    BackfillAction.error: 'Nothing will be written for these.',
  };

  List<Widget> _buildReview(BuildContext context) {
    final plan = _plan!;
    final widgets = <Widget>[
      _note(context, 'Nothing has been written yet. Apply is the only step that writes to $_name.'),
    ];

    for (final action in BackfillAction.values) {
      final entries = plan.withAction(action);
      if (entries.isEmpty) continue;
      final expanded = _expanded.contains(action);
      final selectedCount = entries.where(_selected.contains).length;
      widgets.add(
        SettingsGroup(
          title: '${_groupTitles[action]} (${entries.length})',
          children: [
            FocusableListTile(
              leading: AppIcon(expanded ? Symbols.expand_less_rounded : Symbols.expand_more_rounded),
              title: Text(expanded ? 'Hide items' : 'Show items'),
              subtitle: Text(
                action.writable ? '$selectedCount selected. ${_groupHints[action]}' : _groupHints[action]!,
              ),
              onTap: () => setState(() => expanded ? _expanded.remove(action) : _expanded.add(action)),
            ),
            if (expanded && action.writable)
              FocusableCheckboxListTile(
                title: const Text('Select all'),
                value: selectedCount == entries.length,
                onChanged: (v) => setState(() => v == true ? _selected.addAll(entries) : _selected.removeAll(entries)),
              ),
            if (expanded)
              for (final entry in entries)
                action.writable
                    ? FocusableCheckboxListTile(
                        title: Text(entry.source.title),
                        subtitle: Text(_entrySubtitle(entry)),
                        value: _selected.contains(entry),
                        onChanged: (v) => setState(() => v == true ? _selected.add(entry) : _selected.remove(entry)),
                      )
                    : _resultRow(entry.source.title, _entrySubtitle(entry)),
          ],
        ),
      );
    }

    if (plan.unmatched.isNotEmpty) {
      widgets.add(
        SettingsGroup(
          title: 'Unmatched (${plan.unmatched.length})',
          children: [
            FocusableListTile(
              leading: AppIcon(_unmatchedExpanded ? Symbols.expand_less_rounded : Symbols.expand_more_rounded),
              title: Text(_unmatchedExpanded ? 'Hide items' : 'Show items'),
              subtitle: Text('Watched on the server but not mapped to a $_name entry.'),
              onTap: () => setState(() => _unmatchedExpanded = !_unmatchedExpanded),
            ),
            if (_unmatchedExpanded)
              for (final item in plan.unmatched) _resultRow(item.title, item.isMovie ? 'Movie' : 'Show'),
          ],
        ),
      );
    }

    final count = plan.entries.where(_selected.contains).length;
    widgets.add(
      SettingsGroup(
        children: [
          FocusableListTile(
            leading: const AppIcon(Symbols.cloud_upload_rounded, fill: 1),
            title: Text(count == 0 ? 'Nothing selected' : 'Apply $count changes'),
            subtitle: Text('Writes to $_name, about ${_estimate(count)}'),
            enabled: count > 0,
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

  String _estimate(int count) {
    final seconds = count * widget.tracker.backfillRequestInterval.inSeconds * 2;
    if (seconds < 60) return '$seconds seconds';
    return '${(seconds / 60).ceil()} minutes';
  }

  List<Widget> _buildReport(BuildContext context) {
    return [
      ..._reportBody(context, _record!),
      SettingsGroup(
        children: [
          FocusableListTile(
            leading: const AppIcon(Symbols.check_rounded, fill: 1),
            title: const Text('Done'),
            autofocus: !PlatformDetector.isTV(),
            onTap: () => Navigator.of(context).pop(),
          ),
        ],
      ),
    ];
  }
}
