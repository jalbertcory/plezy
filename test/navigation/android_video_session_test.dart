import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/navigation/android_video_session.dart';
import 'package:plezy/utils/platform_detector.dart';
import 'package:plezy/widgets/android_video_mini_player.dart';
import 'package:plezy/widgets/overlay_sheet.dart';

void main() {
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TvDetectionService.debugReset();
  });

  testWidgets('minimize, browse, and restore retain one screen and pending session future', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    late BuildContext browseContext;
    var starts = 0;
    var disposals = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: AndroidVideoPlayerHost(
          child: Navigator(
            key: navigator,
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => Builder(
                builder: (context) {
                  browseContext = context;
                  return const Scaffold(body: Text('Episodes'));
                },
              ),
            ),
          ),
        ),
      ),
    );
    final host = AndroidVideoPlayerHost.maybeOf(browseContext)!;
    final session = host.createSession(
      navigator.currentState!,
      (_) => _TestPlayer(onStart: () => starts++, onDispose: () => disposals++),
    );
    var finished = false;
    final result = session.createRoute().push(navigator.currentState!);
    unawaited(result.then((_) => finished = true));
    await tester.pumpAndSettle();
    expect(starts, 1);
    expect(hasMinimizedAndroidVideo(browseContext), isFalse);
    await tester.tap(find.text('Minimize'));
    await tester.pumpAndSettle();
    expect(hasMinimizedAndroidVideo(browseContext), isTrue);
    expect(find.text('Episodes'), findsOneWidget);
    expect(find.byType(AndroidVideoMiniPlayer), findsOneWidget);
    expect(starts, 1);
    expect(disposals, 0);
    expect(finished, isFalse);

    final sheet = OverlaySheetController.showAdaptive<void>(
      browseContext,
      builder: (_) => const SizedBox(height: 160, child: Text('Episode actions')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Episode actions'), findsOneWidget);
    expect(find.byType(AndroidVideoMiniPlayer), findsNothing);
    expect(starts, 1);
    expect(disposals, 0);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await sheet;
    expect(find.byType(AndroidVideoMiniPlayer), findsOneWidget);
    expect(starts, 1);

    unawaited(
      navigator.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Another show')))),
    );
    await tester.pumpAndSettle();
    expect(find.text('Another show'), findsOneWidget);
    expect(find.byType(AndroidVideoMiniPlayer), findsOneWidget);
    await tester.drag(find.byType(AndroidVideoMiniPlayer), const Offset(0, -80));
    await tester.pumpAndSettle();
    expect(find.text('Minimize'), findsOneWidget);
    expect(hasMinimizedAndroidVideo(browseContext), isFalse);
    expect(starts, 1);
    expect(disposals, 0);
    expect(finished, isFalse);
    navigator.currentState!.pop(true);
    await tester.pumpAndSettle();
    expect(await result, isTrue);
    expect(disposals, 1);
    expect(find.text('Another show'), findsOneWidget);
  });

  testWidgets('other platforms never see a minimized Android video host', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: AndroidVideoPlayerHost(
          child: Builder(
            builder: (inner) {
              context = inner;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    expect(androidVideoHostOf(context), isNull);
    expect(hasMinimizedAndroidVideo(context), isFalse);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('closing a mini player completes and disposes exactly once', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    late BuildContext browseContext;
    var disposed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: AndroidVideoPlayerHost(
          child: Navigator(
            key: navigator,
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => Builder(
                builder: (context) {
                  browseContext = context;
                  return const Scaffold();
                },
              ),
            ),
          ),
        ),
      ),
    );
    final host = AndroidVideoPlayerHost.maybeOf(browseContext)!;
    final session = host.createSession(
      navigator.currentState!,
      (_) => _TestPlayer(onStart: () {}, onDispose: () => disposed++),
    );
    final result = session.createRoute().push(navigator.currentState!);
    await tester.pumpAndSettle();
    session.minimize();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Close video'));
    await tester.pumpAndSettle();
    expect(await result, isTrue);
    expect(disposed, 1);
    expect(host.session, isNull);
    expect(find.byType(AndroidVideoMiniPlayer), findsNothing);
  });

  testWidgets('phone picture and bottom buttons stay put while immersive insets return', (tester) async {
    tester.view.devicePixelRatio = 2.5;
    tester.view.physicalSize = const Size(900, 2000);
    addTearDown(tester.view.reset);

    void setBottom(double bottom) {
      tester.view.viewPadding = tester.view.padding = FakeViewPadding(bottom: bottom * 2.5);
    }

    setBottom(48);
    final navigator = GlobalKey<NavigatorState>();
    const buttons = ValueKey('browse buttons');
    await tester.pumpWidget(
      MaterialApp(
        home: AndroidVideoPlayerHost(
          child: Navigator(
            key: navigator,
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => const Scaffold(
                bottomNavigationBar: SafeArea(top: false, child: SizedBox(key: buttons, height: 80)),
              ),
            ),
          ),
        ),
      ),
    );
    final host = AndroidVideoPlayerHost.maybeOf(navigator.currentContext!)!;
    final session = host.createSession(navigator.currentState!, (_) => _TestPlayer(onStart: () {}, onDispose: () {}));
    final requests = <Rect>[];
    session.placeVideo = (rect) async => requests.add(rect);
    unawaited(session.createRoute().push(navigator.currentState!));
    await tester.pumpAndSettle();
    setBottom(0);
    await tester.pump();
    session.minimize();
    await tester.pump();
    final video = find.byKey(const ValueKey('video'));
    final first = tester.getRect(video);
    final close = tester.getRect(find.byTooltip('Close video'));
    expect(first, const Rect.fromLTWH(13, 502.625, 278, 156.375));
    expect(requests.single, const Rect.fromLTRB(32, 1256, 728, 1648));
    expect(tester.getRect(find.byKey(buttons)).top, first.bottom + 13);
    expect(find.byTooltip('Pause video'), findsOneWidget);
    expect(close.left, greaterThanOrEqualTo(first.right));
    for (final inset in [12.0, 32.0, 48.0]) {
      setBottom(inset);
      await tester.pump();
      expect(tester.getRect(video), first);
      expect(tester.getRect(find.byTooltip('Close video')), close);
      expect(tester.getRect(find.byKey(buttons)).top, first.bottom + 13);
    }
    expect(requests, hasLength(1));

    // A later, genuine navigation-mode change must still be honored.
    setBottom(24);
    await tester.pump();
    expect(tester.getRect(video).bottom, first.bottom + 24);
    expect(requests, hasLength(2));
    await tester.tapAt(tester.getCenter(video));
    await tester.pumpAndSettle();
    expect(find.text('Minimize'), findsOneWidget);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
  });

  testWidgets('a separately composited library cannot paint into the first mini window', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    final library = GlobalKey();
    final ready = ValueNotifier(true);
    addTearDown(ready.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: AndroidVideoPlayerHost(
          child: Navigator(
            key: navigator,
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: RepaintBoundary(
                  key: library,
                  child: const ColoredBox(color: Colors.green, child: SizedBox.expand()),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final session = AndroidVideoPlayerHost.maybeOf(
      navigator.currentContext!,
    )!.createSession(navigator.currentState!, (_) => _TestPlayer(onStart: () {}, onDispose: () {}));
    session.videoReady = ready;
    session.placeVideo = (_) async {};
    unawaited(session.createRoute().push(navigator.currentState!));
    await tester.pumpAndSettle();
    session.minimize();
    await tester.pumpAndSettle();
    final video = find.byKey(const ValueKey('video'));
    final center = tester.getCenter(video);

    // A flattened screenshot can pass even when a cached library layer
    // still paints the posters. Check the layer submitted to the compositor.
    bool libraryClippedAt(Offset point) {
      final boundary = library.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      for (Layer? layer = boundary.debugLayer; layer != null; layer = layer.parent) {
        if (layer is ClipPathLayer && !layer.clipPath!.contains(point)) return true;
      }
      return false;
    }

    final picture = tester.getRect(video);
    expect(libraryClippedAt(center), isTrue);
    expect(libraryClippedAt(picture.topLeft + const Offset(1, 1)), isFalse);
    expect(libraryClippedAt(picture.bottomLeft + const Offset(1, -1)), isFalse);
    expect(libraryClippedAt(picture.topRight + const Offset(-1, 1)), isTrue);
    expect(libraryClippedAt(const Offset(10, 10)), isFalse);
    await tester.tapAt(center);
    await tester.pumpAndSettle();
    expect(find.text('Minimize'), findsOneWidget);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(libraryClippedAt(center), isFalse);
  });

  testWidgets('only a placed, ready video reveals the surface, including after rotation', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    final painted = GlobalKey();
    final ready = ValueNotifier(true);
    addTearDown(ready.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: painted,
          child: AndroidVideoPlayerHost(
            child: Navigator(
              key: navigator,
              onGenerateRoute: (_) =>
                  MaterialPageRoute<void>(builder: (_) => const Scaffold(backgroundColor: Colors.green)),
            ),
          ),
        ),
      ),
    );
    final session = AndroidVideoPlayerHost.maybeOf(
      navigator.currentContext!,
    )!.createSession(navigator.currentState!, (_) => _TestPlayer(onStart: () {}, onDispose: () {}));
    final requests = <Completer<void>>[];
    session.videoReady = ready;
    session.placeVideo = (_) {
      final request = Completer<void>();
      requests.add(request);
      return request.future;
    };
    unawaited(session.createRoute().push(navigator.currentState!));
    await tester.pumpAndSettle();

    Future<void> checkPicture({required bool visible}) async {
      final rect = tester.getRect(find.byKey(const ValueKey('video')));
      final boundary = painted.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final frame = tester.getRect(find.byType(AndroidVideoMiniPlayer));
      const scale = 3;
      final image = await tester.runAsync(() => boundary.toImage(pixelRatio: scale.toDouble()));
      final bytes = await tester.runAsync(() => image!.toByteData(format: ui.ImageByteFormat.rawRgba));
      int pixel(Offset point) =>
          bytes!.getUint32(((point.dy * scale).floor() * image!.width + (point.dx * scale).floor()) * 4);
      expect(pixel(Offset.zero), 0x4caf50ff, reason: 'the green browse page is visible immediately');
      expect(pixel(rect.center), visible ? 0 : 0x000000ff);
      expect(pixel(rect.bottomRight - const Offset(2, 2)), visible ? 0 : 0x000000ff);
      expect(pixel(rect.centerRight + const Offset(4, 0)) & 0xff, 255, reason: 'controls stay opaque');
      // The same grey line surrounds both halves, even before the first frame.
      final outline = pixel(frame.centerRight - const Offset(0.5, 0));
      expect(outline, isNot(0x000000ff));
      expect(outline & 0xff, 255);
      expect(pixel(frame.centerLeft + const Offset(0.5, 0)), outline);
      expect(pixel(rect.topCenter - const Offset(0, 0.5)), outline);
      expect(pixel(rect.bottomCenter + const Offset(0, 0.5)), outline);
      expect(pixel(rect.topLeft + const Offset(1, 1)) & 0xff, 255);
      expect(pixel(rect.bottomLeft + const Offset(1, -1)) & 0xff, 255);
      image!.dispose();
    }

    session.minimize();
    await tester.pump();
    await checkPicture(visible: false);
    tester.view.physicalSize = const Size(800, 360);
    tester.view.viewPadding = const FakeViewPadding(right: 32);
    await tester.pump();
    final landscape = tester.getRect(find.byType(AndroidVideoMiniPlayer));
    expect(landscape.right, 800 - 32 - 12);
    expect(landscape.bottom, 360 - 12);
    expect(landscape.height, lessThanOrEqualTo(360 * 0.45));
    expect(requests, hasLength(2));
    requests.first.complete();
    await tester.pump();
    await checkPicture(visible: false);
    requests.last.completeError(StateError('layout unavailable'));
    await tester.pumpAndSettle();
    await checkPicture(visible: false);
    expect(requests, hasLength(3), reason: 'retry a missed placement');
    ready.value = false;
    requests.last.complete();
    await tester.pumpAndSettle();
    await checkPicture(visible: false);
    ready.value = true;
    await tester.pump();
    await checkPicture(visible: true);
    ready.value = false;
    await tester.pump();
    await checkPicture(visible: false);
    session.close();
    await tester.pumpAndSettle();
  });

  testWidgets('mini player is limited to Android handhelds', (tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (value) {
            context = value;
            return const SizedBox();
          },
        ),
      ),
    );
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(AndroidVideoPlayerHost.enabled(context), isFalse);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(AndroidVideoPlayerHost.enabled(context), isTrue);
    TvDetectionService.debugSetAppleTVOverride(true);
    expect(AndroidVideoPlayerHost.enabled(context), isFalse);
    TvDetectionService.debugSetAppleTVOverride(false);
    TvDetectionService.debugSetAutomotiveOverride(true);
    expect(AndroidVideoPlayerHost.enabled(context), isFalse);
    debugDefaultTargetPlatformOverride = null;
  });
}

class _TestPlayer extends StatefulWidget {
  const _TestPlayer({required this.onStart, required this.onDispose});
  final VoidCallback onStart;
  final VoidCallback onDispose;
  @override
  State<_TestPlayer> createState() => _TestPlayerState();
}

class _TestPlayerState extends State<_TestPlayer> {
  @override
  void initState() {
    super.initState();
    widget.onStart();
  }

  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = AndroidVideoSessionScope.maybeOf(context)!;
    if (session.isMini) {
      return AndroidVideoMiniPlayer(
        video: const SizedBox.expand(key: ValueKey('video')),
        playing: true,
        onPlayPause: () {},
        onClose: () => session.close(true),
        onRestore: session.restore,
      );
    }
    return Scaffold(
      body: TextButton(onPressed: session.minimize, child: const Text('Minimize')),
    );
  }
}
