import 'dart:async';

import '../media/catalog_item_ref.dart';
import '../media/ids.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../data/ducet_order.dart';
import '../media/library_first_character.dart';
import '../media/library_query.dart';
import '../media/media_hub.dart';
import '../media/media_item.dart';
import '../media/media_server_client.dart';
import '../media/media_sort.dart';
import '../services/settings_service.dart';
import '../widgets/settings_builder.dart';
import '../widgets/system_bottom_inset.dart';
import '../utils/app_logger.dart';
import '../utils/continuation_pagination_coordinator.dart';
import '../utils/error_message_utils.dart';
import '../utils/platform_detector.dart';
import '../utils/media_server_http_client.dart';
import '../utils/plex_library_section_utils.dart';
import '../utils/provider_extensions.dart';
import '../widgets/focusable_media_card.dart';
import '../widgets/media_card_list_layout.dart';
import '../widgets/media_card_sliver_layout.dart';
import '../widgets/desktop_app_bar.dart';
import '../widgets/loading_indicator_box.dart';
import '../widgets/overlay_sheet.dart';
import '../focus/focusable_action_bar.dart';
import '../focus/key_event_utils.dart';
import '../mixins/grid_focus_node_mixin.dart';
import '../mixins/paginated_item_loader.dart';
import 'libraries/alpha_jump_bar.dart';
import 'libraries/library_alpha_scroll_metrics.dart';
import 'libraries/sort_bottom_sheet.dart';
import 'libraries/content_state_builder.dart';
import '../mixins/refreshable.dart';
import '../i18n/strings.g.dart';
import 'focusable_detail_screen_mixin.dart';

/// Screen to display full content of a recommendation hub
class HubDetailScreen extends StatefulWidget {
  final MediaHub hub;
  final Future<List<MediaItem>> Function()? loadItems;
  final bool isInContinueWatching;
  final bool usesContinueWatchingAction;
  final VoidCallback? onRemoveFromContinueWatching;

  const HubDetailScreen({
    super.key,
    required this.hub,
    this.loadItems,
    this.isInContinueWatching = false,
    bool? usesContinueWatchingAction,
    this.onRemoveFromContinueWatching,
  }) : usesContinueWatchingAction = usesContinueWatchingAction ?? isInContinueWatching;

  @override
  State<HubDetailScreen> createState() => _HubDetailScreenState();
}

class _HubDetailScreenState extends State<HubDetailScreen>
    with Refreshable, GridFocusNodeMixin, FocusableDetailScreenMixin, PaginatedItemLoader<MediaItem, HubDetailScreen> {
  static const int _pageSize = 200;
  static const double _alphaEdgeInset = 6;
  static const double _alphaLaneWidth = 36;
  static const double _itemsPadding = 8;

  final _alphaFocus = FocusNode(debugLabel: 'watchlist_alpha_jump');
  final _currentLetter = ValueNotifier<String>('');
  List<LibraryFirstCharacter> _firstCharacters = const [];
  LibraryAlphaScrollMetrics _alphaMetrics = LibraryAlphaScrollMetrics.empty;
  int? _alphaTargetIndex;
  bool _alphaIsJumping = false;

  // Only these Android Home shelves are watchlists; other Catalog/Discover
  // detail screens keep their current order, preview and navigation.
  bool get _isAndroidWatchlist =>
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android &&
      (widget.hub.id == 'home.watchlist.plex' || widget.hub.id == 'home.watchlist.mal');

  MediaSort get _titleSort => MediaSort(key: 'titleSort', title: t.hubDetail.title, defaultDirection: 'asc');

  bool get _usesAlphaSort => _isAndroidWatchlist && (_selectedSort == null || _selectedSort?.key == 'titleSort');
  bool get _showAlphaBar => _usesAlphaSort && _firstCharacters.isNotEmpty && _errorMessage == null;

  List<MediaItem> _items = [];
  List<MediaItem> _filteredItems = [];
  List<MediaSort> _sortOptions = [];
  MediaSort? _selectedSort;
  bool _isSortDescending = false;
  bool _isLoading = false;
  String? _errorMessage;
  bool _replaceContinuationItems = false;
  bool _usesPaginatedLoader = false;
  bool _nextHubPageCheckScheduled = false;

  late final ContinuationPaginationCoordinator<MediaItem> _continuation = ContinuationPaginationCoordinator<MediaItem>(
    loadPage: _fetchContinuationPage,
    onPage: _applyContinuationPage,
    onStateChanged: _handleContinuationStateChanged,
    onError: (error, stackTrace) =>
        appLogger.w('Failed to finish loading hub content', error: error, stackTrace: stackTrace),
  );

  /// Key for getting a context below OverlaySheetHost
  final GlobalKey _overlayChildKey = GlobalKey();
  final FocusNode _continuationRetryFocusNode = FocusNode(debugLabel: 'hub_continuation_retry');

  @override
  bool get hasItems => _filteredItems.isNotEmpty;

  @override
  List<FocusableAction> getAppBarActions() {
    return [
      FocusableAction(icon: Symbols.swap_vert_rounded, tooltip: t.libraries.sort, onPressed: _showSortBottomSheet),
    ];
  }

  FocusNode _focusNodeForIndex(int index) => focusNodeForIndex(
    index,
    firstItemFocusNode,
    prefix: 'hub_detail_item',
    itemIdentity: _filteredItems[index].globalKey,
  );

  @override
  void initState() {
    super.initState();
    scrollController.addListener(_scheduleNextHubPageCheck);
    if (_isAndroidWatchlist) {
      _selectedSort = _titleSort;
      scrollController.addListener(_onAlphaScroll);
      // Home previews only show matched library copies. Do not present them
      // as the full catalog or briefly mix their server identities with it.
    } else {
      _items = widget.hub.items;
      _filteredItems = widget.hub.items;
    }
    if (widget.hub.more) {
      _loadMoreItems();
    }
    _loadSorts();
    autoFocusFirstItemAfterLoad();
  }

  @override
  void dispose() {
    scrollController.removeListener(_scheduleNextHubPageCheck);
    scrollController.removeListener(_onAlphaScroll);
    _alphaFocus.dispose();
    _currentLetter.dispose();
    disposePagination();
    _continuation.dispose();
    _continuationRetryFocusNode.dispose();
    disposeFocusResources();
    super.dispose();
  }

  Future<void> _loadSorts() async {
    List<MediaSort> sorts = const [];
    try {
      // Hub ids can have various formats:
      // - /hubs/sections/1/... (Plex)
      // - /library/sections/1/all?... (Plex)
      // - /hubs/home/recentlyAdded?type=2&sectionID=1 (Plex home hubs — id in query)
      // - home.recent / library.<id>.continue (Jellyfin synthesized)
      // - continue_watching / explore:… (aggregated and catalog rows; no server)
      // Only a Plex library-scoped key names a section whose sort options can
      // be fetched; every other shape falls back to the default sorts by design.
      final hubKey = widget.hub.id;
      final sectionId = plexLibrarySectionIdFromString(hubKey);
      final serverId = widget.hub.serverId;
      if (sectionId == null) {
        appLogger.d('Hub $hubKey has no library section; using default sort options');
      } else if (serverId == null) {
        appLogger.w('Hub $hubKey names section $sectionId but has no serverId; using default sort options');
      } else {
        final client = context.tryGetMediaClientForServer(ServerId(serverId));
        sorts = client == null ? const <MediaSort>[] : await client.fetchSortOptions('$sectionId');
        appLogger.d('Loaded ${sorts.length} sorts for section $sectionId');
      }
    } catch (e, stackTrace) {
      appLogger.e('Failed to load sorts', error: e, stackTrace: stackTrace);
    }
    if (!mounted) return;
    // Sorting runs client-side over the loaded items, so offer only the
    // section sorts it can honor instead of ones that would silently fall
    // back to title order.
    final supported = [
      for (final sort in sorts)
        if (_comparatorFor(sort.key) != null) sort,
    ];
    setState(() {
      _sortOptions = supported.isNotEmpty ? supported : _getDefaultSortOptions();
    });
  }

  /// Catalog hubs (Explore View All) hold synthesized items with no library
  /// timestamps, so a Date Added sort would silently no-op — offer only the
  /// fields those items carry.
  bool get _isCatalogHub => _isAndroidWatchlist || (widget.hub.items.firstOrNull?.isCatalogItem ?? false);

  List<MediaSort> _getDefaultSortOptions() {
    return [
      _titleSort,
      MediaSort(key: 'year', descKey: 'year:desc', title: t.hubDetail.releaseYear, defaultDirection: 'desc'),
      if (!_isCatalogHub)
        MediaSort(key: 'addedAt', descKey: 'addedAt:desc', title: t.hubDetail.dateAdded, defaultDirection: 'desc'),
      MediaSort(key: 'rating', descKey: 'rating:desc', title: t.hubDetail.rating, defaultDirection: 'desc'),
    ];
  }

  /// Orders items by the field a sort [key] names — the default sorts' keys
  /// and the Plex section sort keys alike — or null for a key naming nothing
  /// the items carry (Plex's resolution, bitrate, random or latest-episode
  /// sorts), which [_loadSorts] leaves out of the options.
  static Comparator<MediaItem>? _comparatorFor(String key) {
    Comparator<MediaItem> by(Comparable<Object> Function(MediaItem item) value) =>
        (a, b) => value(a).compareTo(value(b));
    return switch (key) {
      'titleSort' || 'title' => by((item) => (item.titleSort ?? item.title ?? '').toLowerCase()),
      'addedAt' => by((item) => item.addedAt ?? 0),
      'year' => by((item) => item.year ?? 0),
      // ISO dates order lexically; an undated item sorts by its year.
      'originallyAvailableAt' => by((item) => item.originallyAvailableAt ?? '${item.year ?? ''}'),
      'rating' => by((item) => item.rating ?? 0),
      'userRating' => by((item) => item.userRating ?? 0),
      'contentRating' => by((item) => item.contentRating ?? ''),
      'duration' => by((item) => item.durationMs ?? 0),
      'viewOffset' => by((item) => item.viewOffsetMs ?? 0),
      'viewCount' => by((item) => item.viewCount ?? 0),
      'lastViewedAt' => by((item) => item.lastViewedAt ?? 0),
      'unviewedLeafCount' => by((item) => item.unwatchedCount ?? 0),
      _ => null,
    };
  }

  void _applySort() {
    setState(() {
      _filteredItems = List.from(_items);

      final selectedSort = _selectedSort;
      if (_usesAlphaSort) {
        _filteredItems.sort(_compareWatchlistTitles);
        if (_isSortDescending) _filteredItems = _filteredItems.reversed.toList();
        final counts = <String, int>{};
        for (final item in _filteredItems) {
          final letter = _watchlistLetter(item);
          counts.update(letter, (count) => count + 1, ifAbsent: () => 1);
        }
        _firstCharacters = [
          for (final MapEntry(:key, :value) in counts.entries) LibraryFirstCharacter(key: key, title: key, size: value),
        ];
        _alphaTargetIndex = null;
      } else if (selectedSort != null) {
        final compare = _comparatorFor(selectedSort.key) ?? _comparatorFor('titleSort')!;
        _filteredItems.sort((a, b) => _isSortDescending ? compare(b, a) : compare(a, b));
      }
    });
    _remapFocusToFocusedItem();
    if (_usesAlphaSort) _onAlphaScroll();
  }

  // Bucket order must match AlphaJumpHelper's cumulative index order. A
  // non-letter initial (including numbers and punctuation) belongs to #.
  static final _letterInitial = RegExp(r'^\p{L}', unicode: true);
  static String _watchlistTitle(MediaItem item) => (item.titleSort ?? item.title ?? '').trim();
  static String _watchlistLetter(MediaItem item) {
    final match = _letterInitial.firstMatch(_watchlistTitle(item));
    if (match == null) return '#';
    return String.fromCharCode(match.group(0)!.toUpperCase().runes.first);
  }

  static int _compareWatchlistTitles(MediaItem a, MediaItem b) {
    final aLetter = _watchlistLetter(a);
    final bLetter = _watchlistLetter(b);
    final bucketOrder = ducetCompare(aLetter, bLetter);
    if (bucketOrder != 0) return bucketOrder;
    // A collation-equivalent but distinct bucket still needs to stay
    // contiguous, in the same stable order the jump helper sees.
    final tie = aLetter.compareTo(bLetter);
    if (tie != 0) return tie;
    final titleOrder = _watchlistTitle(a).toLowerCase().compareTo(_watchlistTitle(b).toLowerCase());
    return titleOrder != 0 ? titleOrder : a.globalKey.compareTo(b.globalKey);
  }

  void _onAlphaScroll() {
    if (!_showAlphaBar || _filteredItems.isEmpty) return;
    if (!_alphaIsJumping) _alphaTargetIndex = null;
    final index = _alphaTargetIndex ?? _firstVisibleAlphaIndex();
    _currentLetter.value = _watchlistLetter(_filteredItems[index]);
  }

  int _firstVisibleAlphaIndex() => scrollController.hasClients
      ? _alphaMetrics.itemIndexFromScrollOffset(
          scrollController.offset,
          contentStartOffset: _itemsPadding,
          totalSize: _filteredItems.length,
        )
      : 0;

  void _jumpToAlphaIndex(int index) {
    if (!scrollController.hasClients || !_alphaMetrics.isUsable || index >= _filteredItems.length) return;
    final position = scrollController.position;
    if (!position.hasContentDimensions) return;
    _alphaTargetIndex = index;
    _alphaIsJumping = true;
    try {
      position.jumpTo(
        _alphaMetrics
            .scrollOffsetForItemIndex(index, contentStartOffset: _itemsPadding)
            .clamp(position.minScrollExtent, position.maxScrollExtent),
      );
      _onAlphaScroll();
    } finally {
      _alphaIsJumping = false;
    }
  }

  void _focusAlphaFrom(int index) {
    _alphaTargetIndex = index;
    _currentLetter.value = _watchlistLetter(_filteredItems[index]);
    _alphaFocus.requestFocus();
  }

  void _focusGridFromAlpha() {
    if (_filteredItems.isEmpty) return;
    final index = _alphaTargetIndex ?? _firstVisibleAlphaIndex();
    final selectedKey = _filteredItems[index].globalKey;
    if (gridItemFocusNodes[index]?.context?.mounted ?? false) {
      _focusNodeForIndex(index).requestFocus();
      return;
    }
    _jumpToAlphaIndex(index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_alphaFocus.hasFocus || index >= _filteredItems.length) return;
      if (_filteredItems[index].globalKey == selectedKey) _focusNodeForIndex(index).requestFocus();
    });
  }

  void _showSortBottomSheet() {
    final overlayContext = _overlayChildKey.currentContext ?? context;
    MediaSort? pendingSort = _selectedSort;
    bool pendingDescending = _isSortDescending;
    bool pendingCleared = false;
    OverlaySheetController.of(overlayContext)
        .show(
          builder: (context) => SortBottomSheet(
            sortOptions: _sortOptions,
            selectedSort: _selectedSort,
            isSortDescending: _isSortDescending,
            onSortChanged: (sort, descending) {
              pendingSort = sort;
              pendingDescending = descending;
              pendingCleared = false;
            },
            onClear: () {
              pendingSort = null;
              pendingDescending = false;
              pendingCleared = true;
            },
          ),
        )
        .then((_) {
          if (!mounted) return;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            if (pendingCleared) {
              _selectedSort = _isAndroidWatchlist ? _titleSort : null;
              _isSortDescending = false;
              _applySort();
            } else if (pendingSort != null &&
                (pendingSort!.key != _selectedSort?.key || pendingDescending != _isSortDescending)) {
              _selectedSort = pendingSort;
              _isSortDescending = pendingDescending;
              _applySort();
            }
          });
        });
  }

  bool _shouldUsePaginatedLoader(MediaServerClient client) =>
      client.backend.usesMediaBrowserApi && widget.hub.id.endsWith('.recent');

  @override
  Future<LibraryPage<MediaItem>> fetchPage(int start, int size, AbortController? abort) async {
    final serverId = widget.hub.serverId;
    final client = serverId == null ? null : context.tryGetMediaClientForServer(ServerId(serverId));
    if (client == null) throw StateError('No media client available for paginated hub');
    return client.fetchMoreHubItemsPage(widget.hub.id, start: start, size: size, abort: abort);
  }

  @override
  void onPageLoaded(int start, List<MediaItem> items) {
    if (!_usesPaginatedLoader || start == 0 || !mounted) return;
    _replaceItems(List.of(_items)..addAll(items));
    _scheduleNextHubPageCheck();
  }

  @override
  void onPaginationStateChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _loadMoreItems() async {
    if (_isLoading) return;
    final initialWatchlistLoad = _isAndroidWatchlist && _items.isEmpty;

    final serverId = widget.hub.serverId;
    final loader = widget.loadItems;
    if (loader == null && serverId == null) {
      appLogger.w('Hub has no serverId; cannot load more items for ${widget.hub.id}');
      return;
    }

    final client = serverId == null ? null : context.tryGetMediaClientForServer(ServerId(serverId));
    final usesCustomLoader = loader != null;
    _usesPaginatedLoader = !usesCustomLoader && client != null && _shouldUsePaginatedLoader(client);

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      if (_usesPaginatedLoader) resetPaginationState();
    });

    try {
      List<MediaItem> items = const [];
      var totalCount = 0;
      var loadedCount = 0;
      var initialPageApplied = true;
      final applied = await _continuation.runNewGeneration(() async {
        if (_usesPaginatedLoader) {
          final result = await loadInitialPageWithStatus(_pageSize);
          initialPageApplied = result.applied;
          if (!result.applied) return;
          items = result.page.items;
          totalCount = result.page.totalCount;
          loadedCount = result.page.items.length;
        } else if (loader == null) {
          final page = client == null
              ? const LibraryPage<MediaItem>(items: [], totalCount: 0)
              : await client.fetchMoreHubItemsPage(widget.hub.id, start: 0, size: _pageSize);
          items = _applySectionFilter(page.items);
          totalCount = page.totalCount;
          loadedCount = page.items.length;
        } else {
          items = _applySectionFilter(await loader());
          totalCount = items.length;
          loadedCount = items.length;
        }
      });

      if (!mounted || !applied || !initialPageApplied) return;
      setState(() {
        _items = List.of(items);
        _filteredItems = List.of(items);
        _isLoading = false;
      });

      _applySort();
      if (initialWatchlistLoad) autoFocusFirstItemAfterLoad();
      if (!usesCustomLoader && !_usesPaginatedLoader && client != null && loadedCount < totalCount) {
        _replaceContinuationItems = !client.backend.usesMediaBrowserApi;
        if (_replaceContinuationItems) {
          _continuation.setContinuation(startIndex: 0, totalCount: 1);
        } else {
          _continuation.setContinuation(startIndex: loadedCount, totalCount: totalCount);
        }
        unawaited(_continuation.loadRemaining());
      } else if (_usesPaginatedLoader && loadedCount < totalCount) {
        _scheduleNextHubPageCheck();
      }

      appLogger.d('Loaded ${items.length} items for hub: ${widget.hub.title}');
    } catch (e, stackTrace) {
      final message = localizedLoadErrorMessage(e, stackTrace, context: widget.hub.title);
      if (!mounted) return;
      setState(() {
        _errorMessage = message;
        _isLoading = false;
      });
    }
  }

  Future<ContinuationPage<MediaItem>> _fetchContinuationPage(int startIndex) async {
    final serverId = widget.hub.serverId;
    final client = serverId == null ? null : context.tryGetMediaClientForServer(ServerId(serverId));
    if (client == null) throw StateError('No media client available for hub continuation');

    if (_replaceContinuationItems) {
      final items = _applySectionFilter(await client.fetchMoreHubItems(widget.hub.id));
      if (items.isEmpty && _items.isNotEmpty) {
        throw StateError('Hub continuation returned no items');
      }
      return ContinuationPage(items: items, totalCount: 1, consumedCount: 1);
    }

    final page = await client.fetchMoreHubItemsPage(widget.hub.id, start: startIndex, size: _pageSize);
    return ContinuationPage(
      items: _applySectionFilter(page.items),
      totalCount: page.totalCount,
      consumedCount: page.items.length,
    );
  }

  void _applyContinuationPage(ContinuationPage<MediaItem> page) {
    if (!mounted) return;
    _replaceItems(_replaceContinuationItems ? List.of(page.items) : (List.of(_items)..addAll(page.items)));
  }

  /// Swap in the merged item list and re-derive the sorted view from it.
  void _replaceItems(List<MediaItem> items) {
    setState(() {
      _items = items;
      _filteredItems = List.of(_items);
    });
    _applySort();
  }

  /// Checks for the next page once this frame is laid out. The scroll position
  /// can move before layout catches up with freshly appended items (a fling
  /// tick at the start of a frame, a drag while a page lands); measuring the
  /// extent then reads the previous end and fetches a page the user has not
  /// reached.
  void _scheduleNextHubPageCheck() {
    if (_nextHubPageCheckScheduled) return;
    _nextHubPageCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _nextHubPageCheckScheduled = false;
      if (mounted) _maybeLoadNextHubPage();
    });
  }

  /// Whether the offset-paged loader has another page to request.
  bool get _canRequestNextHubPage =>
      _usesPaginatedLoader && loadedItems.length < totalSize && !isPaginationLoading && paginationError == null;

  void _maybeLoadNextHubPage() {
    if (!_canRequestNextHubPage || !scrollController.hasClients) return;
    final position = scrollController.position;
    if (position.extentAfter <= position.viewportDimension) {
      _requestNextHubPage();
    }
  }

  void _requestNextHubPage() {
    if (!_canRequestNextHubPage) return;
    ensureIndexLoaded(loadedItems.length, pageSize: _pageSize);
  }

  void _handleGridItemFocusChange(int index, bool hasFocus, {required bool isLastRow}) {
    trackGridItemFocus(index, hasFocus);
    if (hasFocus && isLastRow) _requestNextHubPage();
  }

  /// Reconcile all realized items, including references captured under a cover.
  void _remapFocusToFocusedItem() {
    final indices = <String, int>{for (var i = 0; i < _filteredItems.length; i++) _filteredItems[i].globalKey: i};
    reconcileGridFocusNodes(indices);
  }

  void _handleContinuationStateChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _retryHubContinuation() {
    if (_usesPaginatedLoader) {
      ensureIndexLoaded(loadedItems.length, pageSize: _pageSize);
    } else {
      unawaited(_continuation.retry());
    }
  }

  List<MediaItem> _applySectionFilter(List<MediaItem> items) {
    final sectionFilter = int.tryParse(widget.hub.libraryId ?? '');
    if (sectionFilter == null) return items;
    return items.where((item) => int.tryParse(item.libraryId ?? '') == sectionFilter).toList();
  }

  Future<void> _handleItemRefresh(MediaItem source) async {
    final serverId = source.serverId;
    if (serverId == null) return;

    try {
      final updated = await context.tryGetMediaClientForServer(ServerId(serverId))?.fetchItem(source.id);
      if (updated == null || !mounted) return;
      setState(() {
        final currentItemIndex = _items.indexWhere((item) => item.globalKey == source.globalKey);
        if (currentItemIndex != -1) _items[currentItemIndex] = updated;
        final currentFilteredIndex = _filteredItems.indexWhere((item) => item.globalKey == source.globalKey);
        if (currentFilteredIndex != -1) _filteredItems[currentFilteredIndex] = updated;
      });
      if (_selectedSort != null) _applySort();
    } catch (e) {
      appLogger.d('Item refresh skipped for: ${source.globalKey}', error: e);
    }
  }

  void _handleRemoveFromContinueWatching() {
    widget.onRemoveFromContinueWatching?.call();
    unawaited(_loadMoreItems());
  }

  Object? get _pageLoadError => _usesPaginatedLoader ? paginationError : _continuation.error;
  bool get _isLoadingPage => _usesPaginatedLoader ? isPaginationLoading : _continuation.isLoading;

  @override
  void refresh() {
    _loadMoreItems();
  }

  Widget _withWatchlistAlphaBar(Widget scrollable) {
    if (!_isAndroidWatchlist) return scrollable;
    final padding = MediaQuery.paddingOf(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        scrollable,
        if (_showAlphaBar)
          Positioned(
            top: padding.top + kToolbarHeight + _itemsPadding,
            right: _alphaEdgeInset,
            bottom: padding.bottom + _itemsPadding,
            child: ValueListenableBuilder<String>(
              valueListenable: _currentLetter,
              builder: (context, letter, _) => AlphaJumpBar(
                firstCharacters: _firstCharacters,
                currentLetter: letter,
                descending: _isSortDescending,
                onJump: _jumpToAlphaIndex,
                cancelPendingJumpOnBlur: true,
                focusNode: _alphaFocus,
                onNavigateLeft: _focusGridFromAlpha,
                onBack: _focusGridFromAlpha,
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return PrimaryScrollController(
      controller: scrollController,
      child: OverlaySheetHost(
        // Host owns sheet + system back: a back with a sheet open closes it;
        // otherwise focus the app bar first, then pop (handleBackNavigation).
        // canPop preserves the iOS interactive swipe-back.
        canPop: PlatformDetector.isHandheldIOS(context),
        onSystemBack: () {
          if (BackKeyCoordinator.consumeIfHandled()) return;
          if (_showAlphaBar && _alphaFocus.hasFocus) {
            _focusGridFromAlpha();
            return;
          }
          if (handleBackNavigation() && mounted) Navigator.pop(context);
        },
        child: Scaffold(
          key: _overlayChildKey,
          // Horizontal-only SafeArea: the grid clears a landscape notch or
          // iPhone Duo's portrait sensor column.
          body: SafeArea(
            top: false,
            bottom: false,
            child: _withWatchlistAlphaBar(
              CustomScrollView(
                primary: true,
                clipBehavior: Clip.none,
                slivers: [
                  CustomAppBar(
                    title: Text(widget.hub.title),
                    pinned: true,
                    actions: buildFocusableAppBarActions(),
                    onBackPressed: popFromAppBar,
                  ),
                  if (_errorMessage != null)
                    SliverErrorState(message: _errorMessage!, onRetry: _loadMoreItems)
                  else if (_filteredItems.isEmpty && _isLoading)
                    LoadingIndicatorBox.sliver
                  else if (_filteredItems.isEmpty)
                    SliverFillRemaining(child: Center(child: Text(t.hubDetail.noItemsFound)))
                  else
                    SettingsBuilder(
                      prefs: const [
                        SettingsService.viewMode,
                        SettingsService.episodePosterMode,
                        SettingsService.libraryDensity,
                        SettingsService.tvFullCardLayout,
                      ],
                      builder: (context) {
                        final svc = SettingsService.instance;
                        final viewMode = svc.read(SettingsService.viewMode);
                        final episodePosterMode = svc.read(SettingsService.episodePosterMode);
                        final libraryDensity = svc.read(SettingsService.libraryDensity);
                        final fullCardLayout = PlatformDetector.isTV() && svc.read(SettingsService.tvFullCardLayout);

                        final hasEpisodes = _filteredItems.any((item) => item.usesWideAspectRatio(episodePosterMode));
                        final hasNonEpisodes = _filteredItems.any(
                          (item) => !item.usesWideAspectRatio(episodePosterMode),
                        );

                        final isMixedHub = hasEpisodes && hasNonEpisodes;

                        final isEpisodeOnlyHub = hasEpisodes && !hasNonEpisodes;

                        final useWideLayout =
                            episodePosterMode == EpisodePosterMode.episodeThumbnail && (isEpisodeOnlyHub || isMixedHub);

                        final isSquareHub =
                            _filteredItems.isNotEmpty &&
                            _filteredItems.every((item) => item.cardShape(episodePosterMode) == CardShape.square);

                        final shape = isSquareHub ? CardShape.square : null;
                        final listExtent = _showAlphaBar && viewMode == ViewMode.list
                            ? MediaCardListLayout.catalogRowHeight(context, libraryDensity)
                            : null;
                        if (listExtent != null) {
                          _alphaMetrics = LibraryAlphaScrollMetrics(
                            columnCount: 1,
                            rowHeight: listExtent,
                            itemWidth: 0,
                            itemHeight: 0,
                          );
                        }

                        return MediaCardSliverLayout(
                          viewMode: viewMode,
                          listItemExtent: listExtent,
                          itemCount: _filteredItems.length,
                          findChildIndexCallback: (key) {
                            final id = (key as ValueKey<String>).value;
                            final index = _filteredItems.indexWhere((item) => item.globalKey == id);
                            return index < 0 ? null : index;
                          },
                          density: libraryDensity,
                          padding: EdgeInsets.fromLTRB(
                            _itemsPadding,
                            _itemsPadding,
                            _showAlphaBar ? _alphaLaneWidth : _itemsPadding,
                            _itemsPadding,
                          ),
                          onGridGeometry: !_showAlphaBar
                              ? null
                              : (geometry) {
                                  _alphaMetrics = LibraryAlphaScrollMetrics(
                                    columnCount: geometry.columnCount,
                                    rowHeight: geometry.itemHeight + geometry.spacing,
                                    itemWidth: geometry.itemWidth,
                                    itemHeight: geometry.itemHeight,
                                  );
                                },
                          useWideAspectRatio: useWideLayout,
                          fullBleedImage: fullCardLayout,
                          shape: shape,
                          itemBuilder: (context, position) {
                            final index = position.index;
                            final item = _filteredItems[index];
                            final focusNode = _focusNodeForIndex(index);

                            return FocusableMediaCard(
                              // Keyed by item, not by slot: a re-sort must move
                              // the element with its item instead of silently
                              // updating it with a different one. Aggregated
                              // hubs mix servers, so the id alone can collide.
                              key: Key(item.globalKey),
                              focusNode: focusNode,
                              item: item,
                              disableScale: position.disableScale,
                              onRefresh: _handleItemRefresh,
                              onRemoveFromContinueWatching: widget.isInContinueWatching
                                  ? _handleRemoveFromContinueWatching
                                  : null,
                              isInContinueWatching: widget.isInContinueWatching,
                              usesContinueWatchingAction: widget.usesContinueWatchingAction,
                              onNavigateUp: position.isFirstRow ? navigateToAppBar : null,
                              onNavigateDown:
                                  _pageLoadError != null && position.index >= position.itemCount - position.columnCount
                                  ? _continuationRetryFocusNode.requestFocus
                                  : null,
                              onNavigateLeft: position.isGrid && position.isFirstColumn ? () {} : null,
                              onNavigateRight:
                                  _showAlphaBar && (position.isLastColumn || index == position.itemCount - 1)
                                  ? () => _focusAlphaFrom(index)
                                  : null,
                              onBack: handleBackFromContent,
                              onFocusChange: (hasFocus) => _handleGridItemFocusChange(
                                index,
                                hasFocus,
                                isLastRow: position.index >= position.itemCount - position.columnCount,
                              ),
                              mixedHubContext: isMixedHub,
                              fullBleedImage: fullCardLayout && position.isGrid,
                            );
                          },
                        );
                      },
                    ),
                  if (_filteredItems.isNotEmpty && (_isLoadingPage || _pageLoadError != null))
                    ContinuationStatusSliver(
                      error: _pageLoadError,
                      onRetry: _retryHubContinuation,
                      retryFocusNode: _continuationRetryFocusNode,
                      errorContext: widget.hub.title,
                      onNavigateUp: () => _focusNodeForIndex(_filteredItems.length - 1).requestFocus(),
                      onBack: handleBackFromContent,
                    ),
                  const SliverSystemBottomInset(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
