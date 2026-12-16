import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../services/playback_coordinator.dart';
import '../utils/app_logger.dart';
import '../utils/platform_detector.dart';
import '../utils/video_player_navigation.dart';
import '../widgets/android_video_mini_player.dart';
import '../widgets/overlay_sheet.dart';

/// Keeps a handheld Android video in the profile scope while its route is
/// removed for browsing. The keyed screen and native player survive the move.
class AndroidVideoSession extends ChangeNotifier {
  AndroidVideoSession(this.host, this.navigator, this.builder);

  final AndroidVideoPlayerHostState host;
  final NavigatorState navigator;
  final WidgetBuilder builder;
  final _screenKey = GlobalKey();
  final _finished = Completer<bool?>();
  bool isMini = false;
  bool isClosed = false;
  VideoPlayerRoute? route;
  ValueListenable<bool>? videoReady;
  Future<void> Function(Rect)? placeVideo;
  Rect? _target;
  double? _scale;
  bool _placed = false;

  // Do not erase Flutter's black backing until Android has laid out this
  // exact window. A rotation or a restore can overtake the reply.
  void _positionVideo(Rect target, double scale, {bool retry = true}) {
    if (_target == target && _scale == scale) return;
    _target = target;
    _scale = scale;
    _placed = false;
    if (target.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!identical(_target, target) || isClosed || !isMini || !host.mounted) return;
      final origin = (host.context.findRenderObject() as RenderBox).localToGlobal(Offset.zero);
      final rect = target.shift(origin);
      final physical = Rect.fromLTRB(
        (rect.left * scale).floorToDouble(),
        (rect.top * scale).floorToDouble(),
        (rect.right * scale).ceilToDouble(),
        (rect.bottom * scale).ceilToDouble(),
      );
      try {
        final place = placeVideo;
        if (place == null) return;
        await place(physical);
      } catch (error) {
        if (!identical(_target, target) || isClosed || !isMini) return;
        appLogger.d('Could not place Android mini video', error: error);
        _target = null;
        if (retry) {
          _positionVideo(target, scale, retry: false);
          WidgetsBinding.instance.scheduleFrame();
        }
        return;
      }
      if (identical(_target, target) && !isClosed && isMini) {
        _placed = true;
        host.refresh();
      }
    });
  }

  Widget get _screen => AndroidVideoSessionScope(
    session: this,
    child: KeyedSubtree(
      key: _screenKey,
      child: Builder(builder: builder),
    ),
  );

  Widget fullscreen(BuildContext context) =>
      ListenableBuilder(listenable: this, builder: (_, _) => isMini || isClosed ? const SizedBox.shrink() : _screen);

  // VOD routes can take part in a room, matching the non-mini launch path.
  VideoPlayerRoute createRoute() =>
      VideoPlayerRoute(builder: fullscreen, androidSession: this, joinsWatchTogether: true);

  Future<bool?> observeRoute(VideoPlayerRoute current, Future<bool?> popped) {
    route = current;
    unawaited(
      popped.then((value) {
        if (!isMini && identical(route, current)) close(value);
      }),
    );
    return _finished.future;
  }

  void minimize() {
    final current = route;
    if (isMini || isClosed || current == null || !current.isCurrent || !host.mounted) return;
    isMini = true;
    notifyListeners();
    host.refresh();
    // Retire the opaque route in the same frame as the keyed screen
    // moves. Otherwise it masks the browse page for one empty frame.
    navigator.removeRoute(current);
  }

  void restore() {
    if (!isMini || isClosed || !navigator.mounted || !host.mounted) return;
    isMini = false;
    _target = null;
    host._rememberBrowseInsets();
    final next = createRoute();
    route = next;
    notifyListeners();
    host.refresh();
    unawaited(next.push(navigator));
  }

  void close([bool? result]) {
    if (isClosed) return;
    isClosed = true;
    if (!_finished.isCompleted) _finished.complete(result);
    notifyListeners();
    host.release(this);
  }
}

/// Any new playback (VOD, Live TV, Watch Together) owns the native channel, so
/// a minimized video must be stopped first; see [stopMinimizedAndroidVideo].
bool hasMinimizedAndroidVideo(BuildContext context) =>
    context.mounted && (androidVideoHostOf(context)?.hasMinimizedVideo ?? false);

/// The handheld Android video host above [context], or null elsewhere. Reads
/// without a dependency, so launch code can capture it before async gaps.
AndroidVideoPlayerHostState? androidVideoHostOf(BuildContext context) => AndroidVideoPlayerHost.enabled(context)
    ? context.getInheritedWidgetOfExactType<_AndroidVideoHostScope>()?.host
    : null;

/// False keeps the minimized video (its owner declined to leave).
Future<bool> stopMinimizedAndroidVideo() => PlaybackCoordinator.instance.stopVideoAndExit();

class AndroidVideoSessionScope extends InheritedNotifier<AndroidVideoSession> {
  const AndroidVideoSessionScope({super.key, required AndroidVideoSession session, required super.child})
    : super(notifier: session);

  static AndroidVideoSession? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AndroidVideoSessionScope>()?.notifier;
}

class _AndroidVideoHostScope extends InheritedWidget {
  const _AndroidVideoHostScope({required this.host, required super.child});
  final AndroidVideoPlayerHostState host;

  @override
  bool updateShouldNotify(_AndroidVideoHostScope oldWidget) => host != oldWidget.host;
}

class AndroidVideoPlayerHost extends StatefulWidget {
  const AndroidVideoPlayerHost({super.key, required this.child});
  final Widget child;

  static AndroidVideoPlayerHostState? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_AndroidVideoHostScope>()?.host;

  static bool enabled(BuildContext context) =>
      defaultTargetPlatform == TargetPlatform.android && !PlatformDetector.isTV() && !PlatformDetector.isAutomotive();

  @override
  State<AndroidVideoPlayerHost> createState() => AndroidVideoPlayerHostState();
}

class AndroidVideoPlayerHostState extends State<AndroidVideoPlayerHost> {
  AndroidVideoSession? session;

  bool get hasMinimizedVideo {
    final current = session;
    return mounted && current != null && current.isMini && !current.isClosed;
  }

  Size? _browseSize;
  EdgeInsets _browsePadding = EdgeInsets.zero;

  void _rememberBrowseInsets() {
    final media = context.getInheritedWidgetOfExactType<MediaQuery>()!.data;
    if (media.size == _browseSize) return;
    _browseSize = media.size;
    _browsePadding = media.viewPadding;
  }

  // The immersive-mode request completes before the bars return. Use the
  // pre-playback safe area for both the page and the mini player until then.
  // Never reuse it for a different window size or an onscreen keyboard.
  MediaQueryData _browseMedia(MediaQueryData media) {
    if (media.size != _browseSize || media.viewInsets != EdgeInsets.zero) return media;
    final padding = media.viewPadding.clamp(_browsePadding, const EdgeInsets.all(double.infinity)) as EdgeInsets;
    if (padding == media.viewPadding) {
      _browseSize = null;
      return media;
    }
    return media.copyWith(viewPadding: padding, padding: padding);
  }

  AndroidVideoSession createSession(NavigatorState navigator, WidgetBuilder builder) {
    if (session == null) _rememberBrowseInsets();
    final next = AndroidVideoSession(this, navigator, builder);
    session = next;
    return next;
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  void release(AndroidVideoSession old) {
    if (!identical(session, old)) return;
    session = null;
    _browseSize = null;
    refresh();
  }

  @override
  void dispose() {
    final old = session;
    session = null;
    old?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mini = session;
    return _AndroidVideoHostScope(
      host: this,
      child: ValueListenableBuilder<int>(
        valueListenable: OverlaySheetController.openSheetCount,
        builder: (context, openSheets, _) => LayoutBuilder(
          builder: (context, constraints) {
            if (!AndroidVideoPlayerHost.enabled(context)) {
              return CustomPaint(child: Stack(children: [widget.child]));
            }
            final showMini = mini != null && mini.isMini && !mini.isClosed;
            final media = MediaQuery.of(context);
            final page = showMini ? _browseMedia(media) : media;
            final layout = AndroidVideoMiniPlayer.layout(constraints.biggest, page.viewPadding);
            if (showMini) mini._positionVideo(layout.video, media.devicePixelRatio);
            // A foreground clear can erase just the black backing and
            // reveal a separately composited library layer. Clip the whole
            // Flutter subtree so every layer leaves the native video clear.
            return _VideoWindow(
              clipper: showMini && mini._placed && openSheets == 0
                  ? _VideoWindowClipper(layout.video, mini.videoReady)
                  : null,
              child: Stack(
                children: [
                  MediaQuery(data: page, child: widget.child),
                  if (showMini)
                    Positioned.fromRect(
                      rect: layout.frame,
                      child: Offstage(offstage: openSheets > 0, child: mini._screen),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _VideoWindow extends ClipPath {
  const _VideoWindow({required super.clipper, required super.child})
    : super(clipBehavior: clipper == null ? Clip.none : Clip.antiAlias);

  @override
  RenderClipPath createRenderObject(BuildContext context) =>
      _RenderVideoWindow(clipper: clipper, clipBehavior: clipBehavior);
}

class _RenderVideoWindow extends RenderClipPath {
  _RenderVideoWindow({super.clipper, super.clipBehavior});

  // Only paint is clipped. Taps and upward swipes on the picture still
  // belong to the mini player, just as they do while it is loading.
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      size.contains(position) && hitTestChildren(result, position: position);
}

class _VideoWindowClipper extends CustomClipper<Path> {
  _VideoWindowClipper(this.rect, this.ready) : super(reclip: ready);
  final Rect rect;
  final ValueListenable<bool>? ready;

  @override
  Path getClip(Size size) {
    final path = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size);
    if (ready?.value == true) path.addRRect(AndroidVideoMiniPlayer.videoCorners.toRRect(rect));
    return path;
  }

  @override
  bool shouldReclip(_VideoWindowClipper oldClipper) => rect != oldClipper.rect || ready != oldClipper.ready;
}
