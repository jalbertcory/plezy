import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:plezy/services/plex_api_cache.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plezy/database/app_database.dart';
import 'package:plezy/i18n/strings.g.dart';
import 'package:plezy/media/ids.dart';
import 'package:plezy/media/media_backend.dart';
import 'package:plezy/media/media_server_client.dart';
import 'package:plezy/media/server_capabilities.dart';
import 'package:plezy/models/download_models.dart';
import 'package:plezy/models/transcode_quality_preset.dart';
import 'package:plezy/mpv/mpv.dart';
import 'package:plezy/providers/account_preferences_controller.dart';
import 'package:plezy/providers/multi_server_provider.dart';
import 'package:plezy/providers/offline_mode_provider.dart';
import 'package:plezy/providers/playback_state_provider.dart';
import 'package:plezy/screens/video_player_screen.dart';
import 'package:plezy/services/download_storage_service.dart';
import 'package:plezy/services/music/music_playback_service.dart';
import 'package:plezy/services/offline_watch_sync_service.dart';
import 'package:plezy/services/playback_coordinator.dart';
import 'package:plezy/services/playback_initialization_types.dart';
import 'package:plezy/services/saf_storage_service.dart';
import 'package:plezy/services/settings_service.dart';
import 'package:plezy/utils/video_player_navigation.dart';
import 'package:plezy/widgets/video_controls/video_controls.dart';
import 'package:provider/provider.dart';

import '../../test_helpers/backend_client_fixtures.dart';
import '../../test_helpers/io_fakes.dart';
import '../../test_helpers/media_items.dart';
import '../../test_helpers/mock_player_channels.dart';
import '../../test_helpers/multi_server_fixtures.dart';
import '../../test_helpers/playback_report_fakes.dart';
import '../../test_helpers/prefs.dart';
import '../../test_helpers/saf_fakes.dart';
import '../../test_helpers/stub_music_playback_service.dart';
import '../../test_helpers/watch_together_fakes.dart';

/// An in-place quality switch commits its replacement session on the
/// `loadfile` reply, before mpv has tried the URL, so the transcode that then
/// fails to open lands on the screen's error handler with the failed session
/// already committed. The viewer gets the failure view and Retry restores the
/// stream that was playing before the switch. Music-session arbitration holds
/// native creation so a deterministic player owns the opens.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmpRoot;
  late PathProviderPlatform previousPathProvider;
  late AppDatabase db;

  setUp(() async {
    resetSharedPreferencesForTest();
    SettingsService.resetForTesting();
    DownloadStorageService.resetForTesting();
    await SettingsService.getInstance();
    tmpRoot = await Directory.systemTemp.createTemp('playback_source_switch_failure_test_');
    previousPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = FakePathProvider(tmpRoot);
    await DownloadStorageService.instance.initialize(SettingsService.instance);
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    DownloadStorageService.resetForTesting();
    SettingsService.resetForTesting();
    PathProviderPlatform.instance = previousPathProvider;
    if (await tmpRoot.exists()) {
      await tmpRoot.delete(recursive: true);
    }
  });

  Future<PlaybackSourceChangeOutcome> switchSource(
    WidgetTester tester,
    GlobalKey<VideoPlayerScreenState> key, {
    int? newAudioStreamId,
    TranscodeQualityPreset? newPreset,
  }) async {
    PlaybackSourceChangeOutcome? outcome;
    final switching = key.currentState!
        .debugSwitchPlaybackSourceForTesting(newAudioStreamId: newAudioStreamId, newPreset: newPreset)
        .then((value) => outcome = value);
    // Drift/database work needs real-event-loop yields.
    for (var i = 0; i < 400 && outcome == null; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (outcome == null) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
      }
    }
    await switching;
    return outcome!;
  }

  testWidgets('a quality switch the backend fails shows the failure view and Retry restores the previous stream', (
    tester,
  ) async {
    final fakePlayer = _SwitchPlayer();
    await withMockPlayerChannels(
      methodChannelName: 'com.plezy/mpv_player',
      eventChannelName: 'com.plezy/mpv_player/events',
      testBody: () async {
        final key = await _pushScreen(tester, db: db, fakePlayer: fakePlayer);

        // A proven stream: this is what a failed switch must fall back to.
        expect(await switchSource(tester, key, newAudioStreamId: 2), PlaybackSourceChangeOutcome.applied);
        expect(fakePlayer.openedUrls, ['https://example.invalid/switch/original/audio-2']);

        fakePlayer.failNextOpen = true;
        final outcome = await switchSource(tester, key, newPreset: TranscodeQualityPreset.p720_2mbps);
        expect(outcome, isNot(PlaybackSourceChangeOutcome.applied));
        expect(fakePlayer.openedUrls.last, 'https://example.invalid/switch/p720_2mbps/audio-2');

        final failureMessage = t.messages.playbackFailedDetail(error: 'Failed to open stream');
        expect(find.text(failureMessage), findsOneWidget, reason: 'the failed switch must not be silent');
        final retry = find.widgetWithText(FilledButton, t.common.retry);
        expect(retry, findsOneWidget);
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'PlayerInitializationErrorAction');

        await tester.tap(retry);
        for (var i = 0; i < 400 && fakePlayer.openedUrls.length < 3; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
        }
        expect(fakePlayer.openedUrls, [
          'https://example.invalid/switch/original/audio-2',
          'https://example.invalid/switch/p720_2mbps/audio-2',
          'https://example.invalid/switch/original/audio-2',
        ], reason: 'Retry restores the request that was playing before the switch');
        await tester.pump();
        expect(find.text(failureMessage), findsNothing);
        expect(find.widgetWithText(FilledButton, t.common.retry), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });

  testWidgets('Android reopens a proven transcode once at the playhead after a 404 and EOF', (tester) async {
    final fakePlayer = _SwitchPlayer();
    await withMockPlayerChannels(
      methodChannelName: 'com.plezy/mpv_player',
      eventChannelName: 'com.plezy/mpv_player/events',
      testBody: () async {
        final key = await _pushScreen(tester, db: db, fakePlayer: fakePlayer);
        expect(
          await switchSource(tester, key, newPreset: TranscodeQualityPreset.p720_2mbps),
          PlaybackSourceChangeOutcome.applied,
        );
        fakePlayer.emitPlaybackRestart();
        await tester.pump();
        fakePlayer.setPosition(const Duration(minutes: 7));
        fakePlayer._errorController.add(const PlayerError('expired', cause: PlayerError.serverHttp404));
        fakePlayer._completedController.add(true);
        for (var i = 0; i < 100 && fakePlayer.openedUrls.length < 2; i++) {
          await tester.pump(const Duration(milliseconds: 50));
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
        }
        await tester.pump();
        expect(fakePlayer.openedUrls, [fakePlayer.openedUrls.first, fakePlayer.openedUrls.first]);
        expect(fakePlayer.state.position, const Duration(minutes: 7));
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  for (final startsOn in [true, false]) {
    testWidgets('Plex audio switches follow the server on Android (initial subtitle on: $startsOn)', (tester) async {
      PlexApiCache.initialize(db);
      await SettingsService.instance.write(SettingsService.rememberTrackSelections, true);
      final player = _SwitchPlayer();
      var audioId = 1;
      final writes = <String>[];
      final subtitles = <String?>[];
      final client = testPlexClient(
        serverId: ServerId('srv-1'),
        handler: (request) async {
          final query = request.url.queryParameters;
          final container = <String, dynamic>{};
          if (request.url.path == '/library/parts/99' && request.method == 'PUT') {
            writes.add(query['audioStreamID'] ?? 'subtitle');
            audioId = int.tryParse(writes.last) ?? audioId;
          } else if (request.url.path == '/library/metadata/switch') {
            container['Metadata'] = [
              {
                'ratingKey': 'switch',
                'type': 'movie',
                'title': 'Movie',
                'Media': [
                  {
                    'id': 7,
                    'container': 'mkv',
                    'Part': [
                      {
                        'id': 99,
                        'key': '/library/parts/99/file.mkv',
                        'Stream': [
                          {'streamType': 1, 'id': 300, 'codec': 'h264'},
                          for (final id in [1, 2])
                            {'streamType': 2, 'id': id, 'codec': 'aac', 'selected': audioId == id},
                          {'streamType': 3, 'id': 401, 'codec': 'ass', 'selected': audioId == (startsOn ? 1 : 2)},
                        ],
                      },
                    ],
                  },
                ],
              },
            ];
          } else if (request.url.path == '/video/:/transcode/universal/decision') {
            subtitles.add(query['subtitles']);
            container.addAll({
              'generalDecisionCode': 1001,
              'transcodeDecisionCode': 1001,
              'Metadata': [
                {
                  'Media': [
                    {'container': 'mp4', 'protocol': 'hls', 'selected': true},
                  ],
                },
              ],
            });
          }
          return http.Response(
            jsonEncode({'MediaContainer': container}),
            200,
            headers: {'content-type': 'application/json'},
          );
        },
      );
      await withMockPlayerChannels(
        methodChannelName: 'com.plezy/mpv_player',
        eventChannelName: 'com.plezy/mpv_player/events',
        testBody: () async {
          final key = await _pushScreen(tester, db: db, fakePlayer: player, playbackClient: client);
          expect(
            await switchSource(tester, key, newPreset: TranscodeQualityPreset.p720_2mbps),
            PlaybackSourceChangeOutcome.applied,
          );
          expect(await switchSource(tester, key, newAudioStreamId: 2), PlaybackSourceChangeOutcome.applied);
          expect(await switchSource(tester, key, newAudioStreamId: 1), PlaybackSourceChangeOutcome.applied);
          final android = defaultTargetPlatform == TargetPlatform.android;
          final initial = startsOn ? 'burn' : 'none';
          final switched = startsOn ? 'none' : 'burn';
          expect(subtitles, [initial, android ? switched : initial, initial]);
          if (android) {
            if (startsOn) {
              // The renderer sees no native subtitle when Plex burns it into the video.
              player.nativeSubtitleOff = true;
              player.emitPlaybackRestart();
              await tester.pump();
              player._errorController.add(const PlayerError('expired', cause: PlayerError.serverHttp404));
              for (var i = 0; i < 100 && player.openedUrls.length < 4; i++) {
                await tester.pump(const Duration(milliseconds: 50));
                await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
              }
              expect(subtitles, ['burn', 'none', 'burn', 'burn']);
            }
            expect(writes, ['2', '1']);
          } else {
            expect(writes, startsOn ? ['subtitle', '2', 'subtitle', '1', 'subtitle'] : ['2', '1']);
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );
    }, variant: TargetPlatformVariant(const {TargetPlatform.android, TargetPlatform.linux}));
  }

  group('a downloaded copy of the playing item (issue #2466)', () {
    const localCopy = 'content://sdcard/switch.mkv';

    setUp(() async {
      SafStorageService.setOpsForTesting(FakeSafStorage());
      await db
          .into(db.downloadedMedia)
          .insert(
            DownloadedMediaCompanion.insert(
              serverId: ServerId('srv-1'),
              ratingKey: 'switch',
              globalKey: 'srv-1:switch',
              type: 'movie',
              status: DownloadStatus.completed.index,
              videoFilePath: const Value(localCopy),
            ),
          );
    });

    tearDown(() => SafStorageService.setOpsForTesting(null));

    testWidgets('outranks the saved default quality when the source reloads', (tester) async {
      await SettingsService.instance.write(SettingsService.defaultQualityPreset, TranscodeQualityPreset.p720_2mbps);
      final fakePlayer = _SwitchPlayer();
      await withMockPlayerChannels(
        methodChannelName: 'com.plezy/mpv_player',
        eventChannelName: 'com.plezy/mpv_player/events',
        testBody: () async {
          final key = await _pushScreen(tester, db: db, fakePlayer: fakePlayer, selectedQualityPreset: null);

          expect(await switchSource(tester, key, newAudioStreamId: 2), PlaybackSourceChangeOutcome.applied);
          expect(fakePlayer.openedUrls, [localCopy]);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );
    });

    testWidgets('yields to a quality picked in the player for the rest of the session', (tester) async {
      final fakePlayer = _SwitchPlayer();
      await withMockPlayerChannels(
        methodChannelName: 'com.plezy/mpv_player',
        eventChannelName: 'com.plezy/mpv_player/events',
        testBody: () async {
          final key = await _pushScreen(tester, db: db, fakePlayer: fakePlayer, selectedQualityPreset: null);

          expect(
            await switchSource(tester, key, newPreset: TranscodeQualityPreset.p720_2mbps),
            PlaybackSourceChangeOutcome.applied,
          );
          // A later reload carries the picked quality and must not fall back
          // to the download.
          expect(await switchSource(tester, key, newAudioStreamId: 2), PlaybackSourceChangeOutcome.applied);
          // Picking Original plays the download again.
          expect(
            await switchSource(tester, key, newPreset: TranscodeQualityPreset.original),
            PlaybackSourceChangeOutcome.applied,
          );
          expect(fakePlayer.openedUrls, [
            'https://example.invalid/switch/p720_2mbps/audio-1',
            'https://example.invalid/switch/p720_2mbps/audio-2',
            localCopy,
          ]);

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        },
      );
    });
  });
}

Future<GlobalKey<VideoPlayerScreenState>> _pushScreen(
  WidgetTester tester, {
  required AppDatabase db,
  required _SwitchPlayer fakePlayer,
  MediaServerClient? playbackClient,
  TranscodeQualityPreset? selectedQualityPreset = TranscodeQualityPreset.original,
}) async {
  final client = playbackClient ?? _SwitchClient();
  final multi = testMultiServer(clients: [client]);
  final offlineWatch = OfflineWatchSyncService(database: db, serverManager: multi.manager);
  final offlineMode = OfflineModeProvider(multi.manager, multiServerProvider: multi.provider);
  final accountPreferences = AccountPreferencesController();
  final initializationHold = Completer<void>();
  Future<void> holdInitialization() => initializationHold.future;
  PlaybackCoordinator.instance.registerMusicSession(stopAndDispose: holdInitialization);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    PlaybackCoordinator.instance.unregisterMusicSession(holdInitialization);
    initializationHold.complete();
    await tester.pump();
    offlineWatch.dispose();
    offlineMode.dispose();
    accountPreferences.dispose();
    await fakePlayer.dispose();
  });
  final navigator = GlobalKey<NavigatorState>();
  final key = GlobalKey<VideoPlayerScreenState>();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => PlaybackStateProvider()),
        ChangeNotifierProvider<MultiServerProvider>.value(value: multi.provider),
        ChangeNotifierProvider<OfflineWatchSyncService>.value(value: offlineWatch),
        ChangeNotifierProvider<OfflineModeProvider>.value(value: offlineMode),
        ChangeNotifierProvider<AccountPreferencesController>.value(value: accountPreferences),
        ChangeNotifierProvider<MusicPlaybackService>(create: (_) => StubMusicPlaybackService()),
        Provider<AppDatabase>.value(value: db),
      ],
      child: MaterialApp(
        navigatorKey: navigator,
        home: const Scaffold(body: Text('Browse')),
      ),
    ),
  );
  unawaited(
    VideoPlayerRoute(
      builder: (_) => VideoPlayerScreen(
        key: key,
        metadata: testMediaItem(id: 'switch', serverId: 'srv-1', backend: client.backend),
        selectedQualityPreset: selectedQualityPreset,
        selectedAudioStreamId: 1,
      ),
    ).push(navigator.currentState!),
  );
  await tester.pump();
  key.currentState!.player = fakePlayer;
  await key.currentState!.debugWirePlayerStreamsForTesting();
  fakePlayer.emitPlaybackRestart();
  await tester.pump();
  return key;
}

class _SwitchPlayer extends FakeSyncPlayer {
  _SwitchPlayer() : super(playing: true, position: const Duration(seconds: 121), duration: const Duration(minutes: 40));

  final openedUrls = <String>[];
  bool nativeSubtitleOff = false;

  @override
  PlayerState get state =>
      nativeSubtitleOff ? super.state.copyWith(track: const TrackSelection(subtitle: SubtitleTrack.off)) : super.state;

  /// The next open is accepted and then fails the way a refused transcode
  /// does: the backend reports the error after the open call returned.
  bool failNextOpen = false;

  final _completedController = StreamController<bool>.broadcast();
  final _errorController = StreamController<PlayerError>.broadcast();

  @override
  PlayerStreams get streams {
    final base = super.streams;
    return PlayerStreams(
      playing: base.playing,
      completed: _completedController.stream,
      buffering: base.buffering,
      position: base.position,
      duration: base.duration,
      seekable: base.seekable,
      buffer: base.buffer,
      volume: base.volume,
      rate: base.rate,
      tracks: base.tracks,
      track: base.track,
      log: base.log,
      error: _errorController.stream,
      audioDevice: base.audioDevice,
      audioDevices: base.audioDevices,
      bufferRanges: base.bufferRanges,
      playbackRestart: base.playbackRestart,
      fileStarted: base.fileStarted,
      backendSwitched: base.backendSwitched,
    );
  }

  @override
  Future<void> stop() async {
    setPosition(Duration.zero);
    emitPlaying(false);
  }

  @override
  bool get needsDecoderRefreshAfterDisplaySwitch => false;

  @override
  Future<String?> getProperty(String name) async => null;

  @override
  Future<void> updateFrame() async {}

  @override
  Future<void> awaitDisplayModeSwitch({int extraDelayMs = 0}) async {}

  @override
  Future<bool> requestAudioFocus() async => true;

  @override
  Future<void> open(
    Media media, {
    bool play = true,
    bool isLive = false,
    List<SubtitleTrack>? externalSubtitles,
    Duration? timelineDuration,
    Duration timelineOffset = Duration.zero,
  }) async {
    openedUrls.add(media.uri);
    setPosition(media.start ?? Duration.zero);
    setCompleted(false);
    _completedController.add(false);
    if (failNextOpen) {
      failNextOpen = false;
      scheduleMicrotask(() => _errorController.add(const PlayerError('Failed to open stream')));
      return;
    }
    emitPlaying(play);
    emitFileStarted();
    emitPlaybackRestart();
  }

  @override
  Future<void> selectSubtitleTrack(SubtitleTrack track) async {}

  @override
  Future<void> dispose({bool preserveDisplayMode = false}) async {
    if (disposed) return;
    await super.dispose(preserveDisplayMode: preserveDisplayMode);
    await _completedController.close();
    await _errorController.close();
  }
}

/// Names the requested preset and audio stream in the URL so the opens the
/// player receives say which request produced them.
class _SwitchClient with PlaybackReportRecorder implements MediaServerClient {
  @override
  ServerId get serverId => ServerId('srv-1');
  @override
  String get serverName => 'Server';
  @override
  MediaBackend get backend => MediaBackend.jellyfin;
  @override
  ServerCapabilities get capabilities => ServerCapabilities.jellyfin;
  @override
  double get watchedThreshold => 0.9;
  @override
  bool get marksWatchedOnPlaybackStopped => true;
  @override
  Map<String, String> get streamHeaders => const {};

  @override
  Future<PlaybackInitializationResult> getPlaybackInitialization(PlaybackInitializationOptions options) async =>
      PlaybackInitializationResult(
        availableVersions: const [],
        activeAudioStreamId: options.selectedAudioStreamId,
        isTranscoding: !options.qualityPreset.isOriginal,
        videoUrl:
            'https://example.invalid/${options.metadata.id}/${options.qualityPreset.name}'
            '/audio-${options.selectedAudioStreamId}',
      );

  @override
  Future<void> onPlaybackReport(PlaybackReportCall call) async {}

  @override
  void close() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
