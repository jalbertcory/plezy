import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';

import '../i18n/strings.g.dart';
import '../media/ids.dart';
import '../media/media_hub.dart';
import '../media/media_item.dart';
import '../models/catalog/catalog_item.dart';
import '../services/catalog/catalog_library_matcher.dart';
import '../services/catalog/android_catalog_library_matcher.dart';
import '../services/catalog/catalog_source.dart';
import '../utils/app_logger.dart';
import '../utils/global_key_utils.dart';
import 'catalog_sources_provider.dart';
import 'hidden_libraries_provider.dart';
import 'multi_server_provider.dart';

/// Profile-owned previews. Only actual library copies enter Home, so cards
/// follow normal server navigation, playback and context-menu paths.
class AndroidHomeWatchlists {
  AndroidHomeWatchlists(
    this.sources,
    this.servers,
    this.hidden,
    this.isBinding,
    this.isBlocked,
    this.onChanged, {
    this.matcher,
  }) {
    sources.addListener(_sync);
    servers.addListener(_sync);
    hidden.addListener(_sync);
  }

  final AndroidCatalogLibraryMatcher? matcher;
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
  Set<(String, String)> _libraries = {};
  bool _started = false;
  bool _disposed = false;

  List<MediaHub> get hubs => [for (final id in _order) ?_rows[id]?.hub];

  /// Capture the exact profile-bound source from the Home row, not the
  /// active Explore source. An open route must not read a replacement account.
  Future<List<MediaItem>> Function()? fullWatchlistLoader(MediaHub hub) {
    final id = _order.firstWhereOrNull((id) => hub.id == _hubId(id));
    if (id == null) return null;
    final row = _rows[id];
    if (row == null || !identical(row.hub, hub)) return null;
    // Local library changes rebuild the preview row, but the open catalog
    // remains valid for the lifetime of this profile's connected source.
    final source = row.source;
    return () => _loadFullWatchlist(source);
  }

  static String _hubId(CatalogSourceId id) => 'home.watchlist.${id.name}';

  Future<List<MediaItem>> _loadFullWatchlist(CatalogSource source) async {
    void verifySource() {
      if (_disposed ||
          isBinding() ||
          !sources.connectedSources.any((value) => identical(value, source)) ||
          (source.id == CatalogSourceId.plex && !sources.allowPlexHomePreview)) {
        throw StateError('The watchlist source changed. Reopen the watchlist.');
      }
    }

    // Match the existing connector snapshot safety limits. The full list
    // includes unmatched entries and never runs the Home library matcher.
    final (pageSize, pageLimit) = source.id == CatalogSourceId.plex ? (100, 50) : (500, 4);
    final cards = <String, MediaItem>{};
    for (var page = 1; page <= pageLimit; page++) {
      verifySource();
      final result = await source.fetchRow(CatalogRowId.watchlist, page: page, limit: pageSize);
      verifySource();
      final previousLength = cards.length;
      for (final item in result.items) {
        if (item.source != source.id) continue;
        final key = item.entryIdentityKey;
        // Distinct MAL seasons can share canonical IMDb/TMDB identifiers.
        cards.putIfAbsent(key, () => item.toMediaItem().copyWith(id: 'catalog:${source.id.name}:$key'));
      }
      if (!result.hasMore) return cards.values.toList(growable: false);
      if (cards.length == previousLength && result.items.isNotEmpty) {
        throw StateError('The watchlist repeated a page before it finished loading.');
      }
    }
    throw StateError('The watchlist exceeded the supported page limit.');
  }

  void refresh() {
    _started = true;
    _sync(force: true);
  }

  // A late server inventory can arrive mid-page. Reconcile even when
  // no regular hubs have loaded yet. Library reordering is a no-op here.
  void onLibrariesChanged() => _sync();

  void _sync({bool force = false}) {
    if (!_started) return;
    // A shared server sees every automatically searched title. A Plex Home
    // member can also use machines independently verified as parent-owned,
    // but only through their own visible, bound server client.
    final expected = servers.expectedServerIds.toSet();
    final online = <String>{};
    for (final id in servers.onlineServerIds.where(expected.contains)) {
      final server = ServerId(id);
      if (servers.serverManager.isOwnerOrAdmin(server)) {
        online.add(id);
        continue;
      }
      final account = servers.getPlexClientForServer(server)?.plexAccountId;
      if (account == null) continue;
      if (sources.isHouseholdServer(id, account)) {
        if (!_online.contains(id)) appLogger.i('Home watchlist: household verified');
        online.add(id);
      } else if (!isBinding()) {
        unawaited(sources.checkHousehold());
      }
    }
    final hiddenKeys = hidden.hiddenLibraryKeys;
    final hiddenChanged = !setEquals(hiddenKeys, _hidden);
    final libraries = <(String, String)>{
      if (matcher case final cache?)
        for (final id in online)
          for (final library in cache.libraryIds(id)) (id, library),
    };
    final scopeChanged = !setEquals(online, _online) || hiddenChanged || !setEquals(libraries, _libraries);
    _libraries = libraries;
    _online = online;
    _hidden = hiddenKeys;
    final connected = sources.connectedSources;
    if (force && online.isEmpty) appLogger.i('Home watchlist: awaiting eligible server');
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

    MediaItem? visible(List<MediaItem> items) => items.firstWhereOrNull(
      (copy) =>
          _online.contains(copy.serverId) &&
          (copy.libraryGlobalKey == null
              ? !hiddenServers.contains(copy.serverId)
              : !_hidden.contains(copy.libraryGlobalKey)),
    );

    Future<MediaItem?> match(CatalogItem item, AndroidMatchPlan? plan) async {
      final result = plan != null
          ? await plan.resolve(pendingServers)
          : await CatalogLibraryMatcher.lookup(
              item,
              servers.aggregationService,
              pendingServers,
              CatalogLibraryMatcher.lookupTitles(item),
            );
      pendingServers.removeAll(result.failedServerIds);
      pendingServers.removeAll(result.cancelledServerIds);
      return visible(result.items);
    }

    void publishGrowth(Iterable<MediaItem> items) {
      final cards = <String, MediaItem>{};
      for (final item in items) {
        cards[item.globalKey] = item;
        if (cards.length == _previewSize) break;
      }
      if (cards.length <= (row.hub?.size ?? 0)) return;
      if (row.hub == null) appLogger.i('Home watchlist: ${source.id.name} first cards');
      row.publish(cards.values.toList());
      onChanged();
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
        final plans = await matcher?.prepare(entries, pendingServers);
        if (!current()) return;
        final cached = {
          if (plans != null)
            for (final entry in entries) entry: ?visible(plans[entry]!.preview),
        };
        if (cached.isNotEmpty) {
          publishGrowth([...matches.values, ...cached.values]);
          appLogger.i('Home watchlist: ${source.id.name} cached cards ready');
        }
        // Show each completed batch without letting a slow title hold up
        // cached cards further down the page. Keep source order throughout.
        for (final batch in entries.slices(2)) {
          if (!ready()) return;
          final copies = await Future.wait([for (final entry in batch) match(entry, plans?[entry])]);
          if (!current()) return;
          batch.forEach(cached.remove);
          for (final copy in copies.nonNulls) {
            matches[copy.globalKey] = copy;
            if (matches.length == _previewSize) break;
          }
          publishGrowth([...matches.values, ...cached.values]);
          if (pendingServers.isEmpty || matches.length == _previewSize) break;
        }
        if (pendingServers.isEmpty) {
          for (final item in cached.values) {
            if (matches.length == _previewSize) break;
            matches[item.globalKey] = item;
          }
          break;
        }
        if (matches.length == _previewSize || !fetched.hasMore) break;
      }
      if (!current()) return;
      if (matches.isEmpty && (row.hub == null || pendingServers.isEmpty)) {
        appLogger.i('Home watchlist: ${source.id.name} no confirmed matches');
        return;
      }
      row.publish(matches.values.toList());
      if (matches.isNotEmpty) appLogger.i('Home watchlist: ${source.id.name} row ready');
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
    _disposed = true;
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
            id: AndroidHomeWatchlists._hubId(source.id),
            title: '${source.displayName} ${t.explore.rows.watchlist}',
            type: 'mixed',
            items: items,
            size: items.length,
            more: true,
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
