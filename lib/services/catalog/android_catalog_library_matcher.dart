import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../../database/app_database.dart';
import '../../media/ids.dart';
import '../../media/media_item.dart';
import '../../media/media_item_merge.dart';
import '../../media/media_server_client.dart';
import '../../models/catalog/catalog_item.dart';
import '../../providers/multi_server_provider.dart';
import '../../utils/app_logger.dart';
import '../../utils/deletion_notifier.dart';
import '../../utils/library_content_notifier.dart';
import '../data_aggregation_service.dart';
import '../plex_client.dart';
import 'catalog_library_matcher.dart';

String _digest(Object value) => sha256.convert(utf8.encode(jsonEncode(value))).toString();

/// Android Home and Explore share individual library matches, never a saved
/// watchlist. The caller still fetches membership, order and access each time.
class AndroidCatalogLibraryMatcher extends CatalogLibraryMatcher {
  AndroidCatalogLibraryMatcher(
    this.servers,
    this.db,
    this.profileId, {
    required this.libraryIds,
    DateTime Function()? now,
  }) : clock = now ?? DateTime.now,
       super(servers) {
    _changes = LibraryContentNotifier().stream.listen((event) {
      if (event.hasChanges) _invalidate(event.serverId);
    });
    _deletions = DeletionNotifier().stream.listen((event) {
      if (!event.isDownloadOnly) _invalidate(event.serverId);
    });
    unawaited(_prune());
  }

  final MultiServerProvider servers;
  final AppDatabase db;
  final String profileId;
  final Set<String> Function(String serverId) libraryIds;
  final DateTime Function() clock;
  late final StreamSubscription<Object> _changes;
  late final StreamSubscription<Object> _deletions;
  final _epochs = <String, int>{};
  bool _closed = false;
  static const _prefix = 'android-match-v1:';
  static const _retention = Duration(days: 7);

  Future<void> _prune() async {
    try {
      await (db.delete(
        db.apiCache,
      )..where((t) => t.cacheKey.like('$_prefix%') & t.cachedAt.isSmallerThanValue(clock().subtract(_retention)))).go();
    } catch (_) {
      appLogger.d('Home: match cache cleanup unavailable');
    }
  }

  // A library push may omit item ids. Clear just this machine, including
  // cached misses and inactive profiles, and fence its outstanding requests.
  Future<void> _invalidate(String id) async {
    _epochs[id] = (_epochs[id] ?? 0) + 1;
    try {
      await (db.delete(db.apiCache)..where((t) => t.cacheKey.like('$_prefix${_digest(id)}:%'))).go();
    } catch (_) {
      appLogger.d('Home: match cache eviction unavailable');
    }
  }

  String? _scope(String id) {
    final client = servers.getClientForServer(ServerId(id));
    if (_closed || client == null || !servers.onlineServerIds.contains(id) || !servers.expectedServerIds.contains(id)) {
      return null;
    }
    if (client is PlexClient && client.profileScopeId.profileId != profileId) return null;
    final account = client is PlexClient ? client.plexAccountId : null;
    final libraries = libraryIds(id).toList()..sort();
    return '$_prefix${_digest(id)}:${_digest([profileId, client.cacheServerId, account, libraries])}:';
  }

  @override
  Future<LibraryLookupResult> match(CatalogItem item) async {
    if (item.source != CatalogSourceId.plex && item.source != CatalogSourceId.mal) return super.match(item);
    final ids = servers.expectedServerIds.toSet();
    final page = await prepare([item], ids);
    return page[item]!.resolve(ids);
  }

  /// One SQLite read for a whole Home page so cached cards can be painted
  /// before even the first uncached title has finished its server lookup.
  Future<Map<CatalogItem, AndroidMatchPlan>> prepare(List<CatalogItem> entries, Set<String> ids) async {
    final scopes = {for (final id in ids) id: ?_scope(id)};
    final plans = {for (final entry in entries) entry: AndroidMatchPlan._(this, entry, scopes)};
    final keys = {for (final plan in plans.values) ...plan.keys.values};
    if (keys.isEmpty) return plans;
    try {
      final rows = await (db.select(db.apiCache)..where((t) => t.cacheKey.isIn(keys))).get();
      final index = {for (final row in rows) row.cacheKey: row};
      for (final plan in plans.values) {
        for (final id in scopes.keys) {
          final row = index[plan.keys[id]];
          if (row != null && plan._current(id)) plan._read(id, row);
        }
      }
    } catch (_) {
      appLogger.d('Home: match cache read unavailable');
    }
    return plans;
  }

  @override
  void dispose() {
    _closed = true;
    _changes.cancel();
    _deletions.cancel();
    super.dispose();
  }
}

/// A snapshot scoped to the profile and server clients that made the query.
/// Richer detail queries can discover more copies even after a positive
/// sparse lookup. Hash each input separately to recognize a covered subset.
class AndroidMatchPlan {
  AndroidMatchPlan._(this.owner, this.item, this.scopes) {
    final key = _digest([item.source.name, item.entryIdentityKey, item.season?.toJson()]);
    for (final id in scopes.keys) {
      keys[id] = '${scopes[id]}$key';
      epochs[id] = owner._epochs[id] ?? 0;
    }
  }

  final AndroidCatalogLibraryMatcher owner;
  final CatalogItem item;
  final Map<String, String> scopes;
  final keys = <String, String>{};
  final epochs = <String, int>{};
  final _fresh = <String>{};
  final _cached = <String, List<MediaItem>>{};
  late final _titles = CatalogLibraryMatcher.lookupTitles(item);
  late final _coverage = {
    for (final id in item.ids.allKeys) _digest(['id', id]),
    for (final title in _titles) _digest(['title', title]),
    _digest(['year', item.year]),
  };

  bool _canPersist(String id, List<MediaItem> copies) {
    final libraries = owner.libraryIds(id);
    return libraries.isNotEmpty && copies.every((copy) => libraries.contains(copy.libraryId));
  }

  bool _current(String id) =>
      scopes.containsKey(id) && scopes[id] == owner._scope(id) && epochs[id] == (owner._epochs[id] ?? 0);

  void _read(String id, ApiCacheData row) {
    try {
      final age = owner.clock().difference(row.cachedAt);
      if (age.isNegative || age >= AndroidCatalogLibraryMatcher._retention) return;
      final json = jsonDecode(row.data) as Map<String, dynamic>;
      final copies = (json['cards'] as List).cast<Map<String, dynamic>>().map(MediaItem.fromJson).toList();
      if (copies.any((c) => c.serverId != id || c.id.isEmpty)) return;
      if (!_canPersist(id, copies)) return;
      final coverage = (json['coverage'] as List).cast<String>().toSet();
      if (!coverage.containsAll(_coverage)) return;
      _cached[id] = copies;
      if (age < (copies.isEmpty ? const Duration(minutes: 30) : const Duration(hours: 24))) _fresh.add(id);
    } catch (_) {
      // One malformed entry is just a miss.
    }
  }

  List<MediaItem> get preview => [
    for (final id in _cached.keys)
      if (_current(id)) ..._cached[id]!,
  ]..sort(compareLibraryCopies);

  Future<LibraryLookupResult> resolve(Set<String> allowed) async {
    final targets = allowed.where(_current).toSet().difference(_fresh);
    final result = targets.isEmpty
        ? null
        : await CatalogLibraryMatcher.lookup(item, owner.servers.aggregationService, targets, _titles);
    final succeeded = {..._fresh, ...?result?.succeededServerIds}..removeWhere((id) => !_current(id));
    if (result != null) {
      for (final id in result.succeededServerIds.where(_current)) {
        final copies = result.items.where((copy) => copy.serverId == id).toList();
        _cached[id] = copies;
        if (!_canPersist(id, copies)) continue;
        try {
          // The other surface may have completed a richer query while
          // this one waited for the network. Serialize this check and write.
          final db = owner.db;
          final key = keys[id]!;
          await db.transaction(() async {
            final latest = await (db.select(db.apiCache)..where((t) => t.cacheKey.equals(key))).getSingleOrNull();
            if (!_current(id)) return;
            if (latest != null) {
              _read(id, latest);
              if (_fresh.contains(id) && _cached[id]!.isNotEmpty) return;
              _cached[id] = copies;
            }
            await db
                .into(db.apiCache)
                .insertOnConflictUpdate(
                  ApiCacheCompanion(
                    cacheKey: Value(key),
                    cachedAt: Value(owner.clock()),
                    data: Value(jsonEncode({'coverage': _coverage.toList(), 'cards': copies.map(_card).toList()})),
                  ),
                );
          });
        } catch (_) {
          appLogger.d('Home: match cache write unavailable');
        }
      }
    }
    final failed = result?.failedServerIds ?? <String>{};
    final cancelled = result?.cancelledServerIds ?? <String>{};
    return (
      items: preview,
      succeededServerIds: succeeded,
      failedServerIds: failed,
      cancelledServerIds: cancelled,
      unqueriedServerIds: allowed.difference({...succeeded, ...failed, ...cancelled}),
    );
  }

  // Store display fields only. Raw responses, file parts and signed URLs
  // do not belong in a persistent match record.
  static Map<String, dynamic> _card(MediaItem item) {
    const fields = {
      'backend',
      'id',
      'kind',
      'title',
      'year',
      'summary',
      'contentRating',
      'libraryId',
      'libraryTitle',
      'serverId',
      'serverName',
      'durationMs',
      'viewCount',
      'viewOffsetMs',
      'leafCount',
      'viewedLeafCount',
      'rating',
      'editionTitle',
    };
    final json = item.toJson()..removeWhere((key, _) => !fields.contains(key));
    for (final path in {'thumbPath': item.thumbPath, 'artPath': item.artPath}.entries) {
      if (path.value?.startsWith('/') == true && !path.value!.contains('?')) json[path.key] = path.value;
    }
    if (item.mediaVersions case final versions?) {
      json['mediaVersions'] = [
        for (final version in versions)
          {
            'height': version.height,
            'width': version.width,
            'videoResolution': version.videoResolution,
            'videoCodec': version.videoCodec,
            'container': version.container,
            'bitrate': version.bitrate,
          },
      ];
    }
    return json;
  }
}
