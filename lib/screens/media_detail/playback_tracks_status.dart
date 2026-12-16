part of '../media_detail_screen.dart';

/// The action row's trailing status: what Play will do with this item's
/// picture, audio, and subtitles, computed by the player's own selection
/// ladder ([previewPlaybackTracks]) plus any explicit Android TV episode pick.
extension _MediaDetailPlaybackTracksStatus on _MediaDetailScreenState {
  bool get _androidTvEpisodeTracks =>
      androidTvTrackMenus && !widget.isOffline && (_metadata.isShow || _metadata.isSeason);

  Future<bool?> _playDetailItem(BuildContext context, MediaItem item, VoidCallback onRefresh) {
    final tracks = _trackChoices[item.globalKey];
    return navigateToVideoPlayerWithRefresh(
      context,
      metadata: item,
      isOffline: widget.isOffline,
      preferredAudioTrack: tracks?.preferredAudio,
      selectedAudioStreamId: tracks?.audio?.id,
      preferredSubtitleTrack: tracks?.preferredSubtitle,
      onRefresh: onRefresh,
      isLaunchCurrent: () => _canUseDetail,
    );
  }

  TvTrackMenu? _trackMenuFor(MediaItem item) {
    final key = item.globalKey;
    if (!item.isEpisode || _tvDetailFocusedEpisode.value?.globalKey != key) return null;
    return (
      changes: _playbackStatusRevision,
      choice: () => _trackChoices[key],
      read: () {
        final probed = _playbackSources[key];
        final generation = _playbackProbeGeneration;
        return tvTrackActions(
          contextForPicker: () => _tvDetailRailKey.currentContext,
          item: probed?.item ?? item,
          source: probed?.source,
          choice: _trackChoices[key],
          current: () =>
              _canUseDetail &&
              generation == _playbackProbeGeneration &&
              _tvDetailFocusedEpisode.value?.globalKey == key &&
              identical(probed?.source, _playbackSources[key]?.source),
          onPicked: (choice) {
            _trackChoices[key] = choice;
            _playbackStatusRevision.value++;
          },
        );
      },
    );
  }

  /// The item Play would start: the hero's episode for a show, the first
  /// episode for a season, the item itself otherwise. Null while a show has
  /// not resolved any episode yet.
  MediaItem? _playbackTargetItem(MediaItem metadata) {
    if (!_canUseDetail) return null;
    final MediaItem? target;
    if (metadata.isShow) {
      target = _showPlayEpisode();
    } else if (metadata.isSeason) {
      final focused = _androidTvEpisodeTracks ? _tvDetailFocusedEpisode.value : null;
      target = focused ?? _episodes.firstOrNull;
    } else {
      target = metadata;
    }
    return target;
  }

  Future<void> _listenForPlaybackVersionChanges() async {
    final settings = await SettingsService.getInstance();
    if (!_canUseDetail) return;
    bindListenable(settings.listenableOf(SettingsService.mediaVersionPreferences), _onPlaybackVersionChanged);
  }

  void _onPlaybackVersionChanged() {
    if (!_canUseDetail) return;
    _invalidatePlaybackProbes(refreshItems: false);
  }

  void _invalidatePlaybackProbes({required bool refreshItems}) {
    _playbackProbeGeneration++;
    _playbackProbeTimer?.cancel();
    _playbackProbeRequests.clear();
    _playbackSources.clear();
    _trackChoices.clear();
    if (refreshItems) _probedPlaybackItems.clear();
    _playbackStatusRevision.value++;
  }

  /// Fetch metadata once, then resolve the saved selection independently.
  /// Rendering never starts PlaybackInfo or a transcode. Offline only reads
  /// the completed download's identity, never a server or track probe.
  void _scheduleTargetProbe(BuildContext context, MediaItem target) {
    if (!_canUseDetail) return;
    final key = target.globalKey;
    if (_playbackSources.containsKey(key) || _playbackProbeRequests.containsKey(key)) return;
    final client = widget.isOffline ? null : _getMediaClientForMetadata(context);
    if (!widget.isOffline && client == null) return;
    final downloads = widget.isOffline || _androidTvEpisodeTracks || _trackChoices.containsKey(key)
        ? context.read<DownloadProvider?>()
        : null;
    _playbackProbeTimer?.cancel();
    final generation = _playbackProbeGeneration;
    _playbackProbeTimer = Timer(const Duration(milliseconds: 350), () {
      if (!mounted || generation != _playbackProbeGeneration || _playbackProbeRequests.containsKey(key)) return;
      unawaited(_probeTarget(client, downloads, target, generation));
    });
  }

  Future<void> _probeTarget(
    MediaServerClient? client,
    DownloadProvider? downloads,
    MediaItem target,
    int generation,
  ) async {
    final key = target.globalKey;
    final request = Object();
    _playbackProbeRequests[key] = request;
    bool current() => _canUseDetail && generation == _playbackProbeGeneration && _playbackProbeRequests[key] == request;
    try {
      MediaItem item;
      MediaSourceInfo? source;
      int? mediaIndex;
      if (widget.isOffline) {
        final downloaded = await downloads!.getCompletedDownload(key);
        if (!current()) return;
        item = target;
        if (downloaded != null) {
          final versions = item.mediaVersions;
          final byId = downloaded.mediaSourceId == null
              ? -1
              : versions?.indexWhere((version) => version.id == downloaded.mediaSourceId) ?? -1;
          mediaIndex = byId >= 0 ? byId : downloaded.mediaIndex;
          if (versions == null || mediaIndex < 0 || mediaIndex >= versions.length) mediaIndex = null;
        }
      } else {
        final fetched = _probedPlaybackItems[key] ?? await client!.fetchItem(target.id);
        if (!current() || fetched == null) return;
        item = fetched.copyWith(
          serverId: target.serverId ?? fetched.serverId,
          serverName: target.serverName ?? fetched.serverName,
        );
        _probedPlaybackItems[key] = item;
        _recordProbedRatings(key, item.ratings);
        final resolved = await resolvePlaybackPreviewSource(client!, item, downloads, current);
        if (!current() || resolved == null) return;
        source = resolved.source;
        mediaIndex = resolved.index;
        if (_trackChoices[key]?.matches(source) == false) _trackChoices.remove(key);
      }
      if (!current()) return;
      _playbackSources[key] = (item: item, source: source, mediaIndex: mediaIndex);
      // Only the status repaints: do not rebuild the rail or replace its
      // focused item with a cached probe snapshot.
      _playbackStatusRevision.value++;
    } catch (e, stackTrace) {
      appLogger.d('Playback track probe failed for ${target.id}', error: e, stackTrace: stackTrace);
    } finally {
      if (_playbackProbeRequests[key] == request) _playbackProbeRequests.remove(key);
    }
  }

  /// Repaints the TV hero only when the scores are new for the episode it
  /// shows; a re-probe after a refresh returns the same scores.
  void _recordProbedRatings(String key, List<MediaRatingSource>? ratings) {
    if (ratings == null || ratings.isEmpty) return;
    final isNew = !_probedRatings.containsKey(key);
    _probedRatings[key] = ratings;
    if (isNew && _tvDetailFocusedEpisode.value?.globalKey == key) _focusedEpisodeRatingsRevision.value++;
  }

  /// The listener stays mounted while a source is resolving, without adding
  /// a semantic or focus target when there is nothing to predict.
  Widget _buildPlaybackTracksStatus(
    BuildContext context,
    MediaItem metadata, {
    required bool isTv,
    required double tvScale,
    required double maxWidth,
  }) {
    return ValueListenableBuilder<int>(
      valueListenable: _playbackStatusRevision,
      builder: (context, _, _) =>
          _playbackTracksStatus(context, metadata, isTv: isTv, tvScale: tvScale, maxWidth: maxWidth) ??
          const SizedBox.shrink(),
    );
  }

  Widget? _playbackTracksStatus(
    BuildContext context,
    MediaItem metadata, {
    required bool isTv,
    required double tvScale,
    required double maxWidth,
  }) {
    final target = _playbackTargetItem(metadata);
    if (target == null) return null;
    if (_playbackStatusTarget != target.globalKey) {
      _playbackStatusTarget = target.globalKey;
      final cached = _playbackSources[target.globalKey]?.source;
      if (!widget.isOffline && cached != null && !mediaSourceHasTrackRows(cached)) {
        _playbackSources.remove(target.globalKey);
      }
    }

    // Profile-scoped in the app; nullable so a bare detail screen (widget
    // tests) still previews with the ladder's non-profile tiers.
    final probed = _playbackSources[target.globalKey];
    final source = probed?.source;
    final choice = _trackChoices[target.globalKey];
    final preview = source == null
        ? null
        : previewPlaybackTracks(
            probed!.item,
            source,
            preferredAudioTrack: choice?.preferredAudio,
            profile: context.watch<AccountPreferencesController?>()?.activePreferences,
          );
    final videoLabels = probed?.mediaIndex == null
        ? const <String>[]
        : buildMediaVideoLabels(probed!.item, versionIndex: probed.mediaIndex!, partIndex: source?.partIndex);
    if (probed == null) _scheduleTargetProbe(context, target);

    final audioLabel = preview?.audio?.label;
    final tvEpisode = isTv && _androidTvEpisodeTracks && target.isEpisode;
    final subtitleLabel = choice?.preferredSubtitle != null ? choice?.subtitle?.label : preview?.subtitle?.label;
    // A missing preview (including an unprobed, rowless source) says
    // nothing about availability. Only label an actual track catalog.
    final count = tvEpisode || choice != null ? preview?.source.subtitleTracks.length : null;
    final subtitleStatus = switch (count) {
      null => t.common.off,
      0 => 'No subtitles',
      _ => '${t.common.off} · $count available',
    };
    const hint = tvTrackMenuHint;
    final showHint = tvEpisode && _tvDetailFocusedEpisode.value?.globalKey == target.globalKey;
    if (preview == null && videoLabels.isEmpty && !showHint) return null;
    final parts = <MetadataLinePart>[
      // Shed order on a tight row: the long codec details first (subtitle's,
      // then audio's — the details sheet has them in full), then the short
      // picture labels, then the audio track; the subtitle decision always
      // stays.
      for (final label in videoLabels) MetadataLineText(label, dropPriority: 2),
      if (audioLabel != null)
        MetadataLineIconText(
          Symbols.volume_up_rounded,
          audioLabel.primary,
          detail: audioLabel.secondary,
          dropPriority: 1,
          detailDropPriority: 3,
        ),
      if (preview != null)
        MetadataLineIconText(
          Symbols.subtitles_rounded,
          subtitleLabel?.primary ?? subtitleStatus,
          detail: subtitleLabel?.secondary,
          dropPriority: 0,
          detailDropPriority: 3,
        ),
    ];
    final semanticsLabel =
        '${t.videoControls.tracksButton}: ${[for (final part in parts) switch (part) {
            MetadataLineText(:final text) => text,
            MetadataLineIconText(:final text, :final detail) => detail == null ? text : '$text${MetadataLineIconText.detailSeparator}$detail',
            MetadataLineRatings() => '',
          }].join(', ')}';

    // Same ink as the hero's metadata line, one step lighter in weight and
    // size so it reads as a footnote to the buttons rather than a sixth one.
    final textStyle = TextStyle(
      color: isTv ? _tvDetailForegroundColor(context) : Theme.of(context).colorScheme.onSurface,
      fontSize: isTv ? 15 * tvScale : 12.5,
      fontWeight: .w600,
      letterSpacing: 0.1,
      height: 1.2,
    );

    if (parts.isEmpty) {
      return FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(hint, style: textStyle),
      );
    }
    final line = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: FittedMetadataLine(textStyle: textStyle, parts: parts, ratingIconSize: textStyle.fontSize! * 1.15),
    );
    return Semantics(
      key: const ValueKey('detail_playback_tracks'),
      label: showHint ? '$semanticsLabel. $hint' : semanticsLabel,
      excludeSemantics: true,
      child: showHint
          ? FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  line,
                  Text(hint, style: textStyle),
                ],
              ),
            )
          : line,
    );
  }
}
