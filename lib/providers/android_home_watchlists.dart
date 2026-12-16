import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';

import '../i18n/strings.g.dart';
import '../media/ids.dart';
import '../media/media_hub.dart';
import '../media/media_item.dart';
import '../models/catalog/catalog_item.dart';
import '../services/catalog/catalog_library_matcher.dart';
import '../services/catalog/catalog_source.dart';
import '../utils/app_logger.dart';
import '../utils/global_key_utils.dart';
import 'catalog_sources_provider.dart';
import 'hidden_libraries_provider.dart';
import 'multi_server_provider.dart';

/// Profile-owned previews. Only actual library copies enter Home, so cards
/// follow normal server navigation, playback and context-menu paths.
class AndroidHomeWatchlists {
  AndroidHomeWatchlists(this.sources, this.servers, this.hidden, this.isBinding, this.isBlocked, this.onChanged) {
    sources.addListener(_sync);
    servers.addListener(_sync);
    hidden.addListener(_sync);
  }

  final CatalogSourcesProvider sources;
  final MultiServerProvider servers;
  final HiddenLibrariesProvider hidden;
  final bool Function() isBinding;
  final bool Function() isBlocked;
  final VoidCallback onChanged;

  static const _order = [CatalogSourceId.plex, CatalogSourceId.mal];
  static const _previewSize = 20;
  // A single match can cost several server searches. Bound work even if
  // neither source has enough available entries to fill the preview.
  static const _pageSize = 25;
  static const _pageLimit = 4;
  final _rows = <CatalogSourceId, _Row>{};
  Set<String> _online = {};
  Set<String> _hidden = {};
  bool _started = false;

  List<MediaHub> get hubs => [for (final id in _order) ?_rows[id]?.hub];

  void refresh() {
    _started = true;
    _sync(force: true);
  }

  void _sync({bool force = false}) {
    if (!_started) return;
    // Automatic checks can reveal titles to the server operator. A shared
    // library visible to this profile isn't permission to send it the list.
    final expected = servers.expectedServerIds.toSet();
    final online = {
      for (final id in servers.onlineServerIds)
        if (expected.contains(id) && servers.serverManager.isOwnerOrAdmin(ServerId(id))) id,
    };
    final hiddenKeys = hidden.hiddenLibraryKeys;
    final hiddenChanged = !setEquals(hiddenKeys, _hidden);
    final scopeChanged = !setEquals(online, _online) || hiddenChanged;
    _online = online;
    _hidden = hiddenKeys;
    final connected = sources.connectedSources;
    var changed = false;
    for (final id in _order) {
      final source = id == CatalogSourceId.plex && !sources.allowPlexHomePreview
          ? null
          : connected.firstWhereOrNull((s) => s.id == id);
      final previous = _rows[id];
      if (scopeChanged || previous?.source != source) {
        if (previous?.hub != null) changed = true;
        _rows.remove(id)?.dispose();
      }
      // Hidden-library changes already schedule a full Home load. Drop
      // inaccessible rows immediately and let that load rebuild them.
      if (source == null || online.isEmpty || isBinding() || (hiddenChanged && !force)) continue;
      if (!force && _rows.containsKey(id)) continue;
      final row = _rows.putIfAbsent(id, () => _Row(source, _load));
      row.refresh();
    }
    if (changed) onChanged();
  }

  Future<void> _load(_Row row, int generation) async {
    bool current() => row.generation == generation && !isBinding();
    if (!current()) return;
    final source = row.source;
    final seen = <String>{};
    final matches = <String, MediaItem>{};
    final hiddenServers = {for (final key in _hidden) ?parseGlobalKey(key)?.serverId};
    final pendingServers = {..._online};

    Future<MediaItem?> match(CatalogItem item) async {
      final result = await CatalogLibraryMatcher.lookup(
        item,
        servers.aggregationService,
        pendingServers,
        CatalogLibraryMatcher.lookupTitles(item),
      );
      // A server that timed out should not receive the rest of a long
      // watchlist. Give it another chance on the next refresh.
      pendingServers.removeAll(result.failedServerIds);
      pendingServers.removeAll(result.cancelledServerIds);
      return result.items.firstWhereOrNull(
        (copy) =>
            _online.contains(copy.serverId) &&
            result.succeededServerIds.contains(copy.serverId) &&
            (copy.libraryGlobalKey == null
                ? !hiddenServers.contains(copy.serverId)
                : !_hidden.contains(copy.libraryGlobalKey)),
      );
    }

    bool ready() {
      if (!current() || pendingServers.isEmpty) return false;
      if (!isBlocked()) return true;
      row.defer(delay: const Duration(seconds: 15));
      return false;
    }

    try {
      for (var page = 1; page <= _pageLimit && ready(); page++) {
        final fetched = await source.fetchRow(CatalogRowId.watchlist, page: page, limit: _pageSize);
        if (!current()) return;
        final entries = fetched.items.take(_pageSize).where((item) => seen.add(item.entryIdentityKey)).toList();
        if (entries.isEmpty) break;
        // Each lookup can issue several searches per server. Bound concurrency
        // and retain source order even when requests complete out of order.
        for (final batch in entries.slices(2)) {
          if (!ready()) return;
          final copies = await Future.wait(batch.map(match));
          if (!current()) return;
          for (final copy in copies.nonNulls) {
            matches[copy.globalKey] = copy;
            if (matches.length == _previewSize) break;
          }
          if (pendingServers.isEmpty || matches.length == _previewSize) break;
        }
        if (pendingServers.isEmpty || !fetched.hasMore || page == _pageLimit || matches.length == _previewSize) break;
        // Make early matches usable while checking later pages. Avoid
        // shrinking an existing row (and clamping TV focus) mid-refresh.
        if (matches.length > (row.hub?.size ?? 0)) {
          row.publish(matches.values.toList());
          onChanged();
        }
      }
      if (!current()) return;
      if (matches.isEmpty && (row.hub == null || pendingServers.isEmpty)) return;
      row.publish(matches.values.toList());
      onChanged();
    } catch (e) {
      if (current()) appLogger.w('Home: ${source.id.name} watchlist refresh failed', error: e);
    }
  }

  void updateItem(String key, MediaItem item) {
    for (final row in _rows.values) {
      final hub = row.hub;
      if (hub == null) continue;
      final index = hub.items.indexWhere((copy) => copy.globalKey == key);
      if (index != -1) row.hub = hub.copyWith(items: List.of(hub.items)..[index] = item);
    }
  }

  void removeWhere(bool Function(MediaItem) affected) {
    var changed = false;
    for (final row in _rows.values) {
      final hub = row.hub;
      if (hub == null) continue;
      final items = hub.items.whereNot(affected).toList();
      if (items.length == hub.items.length) continue;
      row.publish(items);
      row.defer();
      changed = true;
    }
    if (changed) onChanged();
  }

  void dispose() {
    sources.removeListener(_sync);
    servers.removeListener(_sync);
    hidden.removeListener(_sync);
    for (final row in _rows.values) {
      row.dispose();
    }
  }
}

/// Source replacement, optimistic mutations and disconnects invalidate only
/// their own outstanding requests. Coalesce the optimistic and final signals.
class _Row {
  _Row(this.source, this.load) {
    source.watchlistChanges.addListener(defer);
  }

  final CatalogSource source;
  final Future<void> Function(_Row, int) load;
  MediaHub? hub;
  int generation = 0;
  Timer? _timer;

  void refresh() {
    _timer?.cancel();
    unawaited(load(this, ++generation));
  }

  void publish(List<MediaItem> items) {
    hub = items.isEmpty
        ? null
        : MediaHub(
            id: 'home.watchlist.${source.id.name}',
            title: '${source.displayName} ${t.explore.rows.watchlist}',
            type: 'mixed',
            items: items,
            size: items.length,
          );
  }

  void defer({Duration delay = const Duration(seconds: 1)}) {
    generation++;
    _timer?.cancel();
    _timer = Timer(delay, refresh);
  }

  void dispose() {
    generation++;
    _timer?.cancel();
    source.watchlistChanges.removeListener(defer);
  }
}
