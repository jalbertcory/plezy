import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../i18n/strings.g.dart';
import '../media/media_item.dart';
import '../media/media_source_info.dart';
import '../providers/account_preferences_controller.dart';
import '../services/playback_track_preview.dart';
import '../utils/platform_detector.dart';
import 'app_menu.dart';

const tvTrackMenuHint = 'Hold OK for details';

bool get androidTvTrackMenus =>
    defaultTargetPlatform == TargetPlatform.android && PlatformDetector.isTV() && !PlatformDetector.isAppleTV();

/// Rebuild labels and actions together when a pending source probe completes.
typedef TvTrackActions = ({
  String subtitleLabel,
  String audioLabel,
  Future<void> Function()? onSubtitles,
  Future<void> Function()? onAudio,
});
typedef TvTrackMenu = ({Listenable changes, TvTrackActions Function() read, TvTrackChoice? Function() choice});

/// Both Home and episode details open the picker under their rail's sheet
/// host. The first sheet has closed by the time a track action runs.
TvTrackActions tvTrackActions({
  required BuildContext? Function() contextForPicker,
  required MediaItem item,
  required MediaSourceInfo? source,
  required TvTrackChoice? choice,
  required bool Function() current,
  required ValueChanged<TvTrackChoice> onPicked,
}) {
  if (source == null || !mediaSourceHasTrackRows(source)) {
    return (
      subtitleLabel: 'Subtitle info unavailable',
      audioLabel: 'Audio info unavailable',
      onAudio: null,
      onSubtitles: null,
    );
  }

  // The menu summary and the picker checkmarks describe the same Play action.
  final preview = previewPlaybackTracks(
    item,
    source,
    preferredAudioTrack: choice?.preferredAudio,
    profile: contextForPicker()?.read<AccountPreferencesController?>()?.activePreferences,
  );
  final selectedAudio = preview?.audio;
  final selectedSubtitle = choice?.off == true ? null : choice?.subtitle ?? preview?.subtitle;

  Future<void> pick({required bool audio}) async {
    final railContext = contextForPicker();
    if (railContext == null || !current()) return;
    final selected = audio ? selectedAudio?.id : selectedSubtitle?.id;
    final rows = audio
        ? [for (final row in source.audioTracks) (id: row.id, label: row.label)]
        : [for (final row in source.subtitleTracks) (id: row.id, label: row.label)];
    final index = await showAdaptiveAppMenu<int>(
      railContext,
      title: '${audio ? t.videoControls.audioLabel : t.settings.subtitles} · ${item.displayTitle}',
      focusFirstItem: true,
      isScrollControlled: true,
      entries: [
        if (!audio) AppMenuItem(value: -1, label: t.common.off, selected: selected == null),
        for (var i = 0; i < rows.length; i++)
          AppMenuItem(
            value: i,
            label: rows[i].label.primary,
            subtitle: rows[i].label.secondary,
            selected: rows[i].id == selected,
          ),
      ],
    );
    if (index == null || !current()) return;
    onPicked(
      TvTrackChoice(
        item,
        source,
        audio: audio ? source.audioTracks[index] : choice?.audio,
        subtitle: audio
            ? choice?.subtitle
            : index < 0
            ? null
            : source.subtitleTracks[index],
        off: audio ? choice?.off ?? false : index < 0,
      ),
    );
  }

  return (
    subtitleLabel: source.subtitleTracks.isEmpty
        ? 'No subtitles'
        : '${t.settings.subtitles} (${selectedSubtitle?.label.primary ?? t.common.off})',
    audioLabel: selectedAudio == null ? 'No audio' : '${t.videoControls.audioLabel} (${selectedAudio.label.primary})',
    onAudio: source.audioTracks.isEmpty ? null : () => pick(audio: true),
    onSubtitles: source.subtitleTracks.isEmpty ? null : () => pick(audio: false),
  );
}
