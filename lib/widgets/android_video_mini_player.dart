import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import 'app_icon.dart';

class AndroidVideoMiniPlayer extends StatefulWidget {
  const AndroidVideoMiniPlayer({
    super.key,
    required this.video,
    required this.playing,
    required this.onPlayPause,
    required this.onClose,
    required this.onRestore,
  });

  static const _controlsWidth = 56.0;
  static const _borderWidth = 1.0;
  static const _cornerRadius = 8.0;
  static const videoCorners = BorderRadius.horizontal(left: Radius.circular(_cornerRadius - _borderWidth));

  // Reserve the outline outside the 16:9 picture. The controls meet the
  // picture at a straight seam inside the same frame.
  static ({Rect frame, Rect video}) layout(Size size, EdgeInsets padding) {
    const margin = 12.0;
    const aspectRatio = 16 / 9;
    final bottom = padding.bottom + margin + (size.height >= size.width ? 80 : 0);
    final maxHeight = math.min(size.height * 0.45, size.height - padding.top - bottom - margin);
    final maxWidth = math.min(420.0, size.width - padding.horizontal - 2 * margin);
    final videoHeight = math.max(
      0.0,
      math.min((maxWidth - _controlsWidth - 2 * _borderWidth) / aspectRatio, maxHeight - 2 * _borderWidth),
    );
    final right = size.width - padding.right - margin;
    final frame = Rect.fromLTRB(
      right - videoHeight * aspectRatio - _controlsWidth - 2 * _borderWidth,
      size.height - bottom - videoHeight - 2 * _borderWidth,
      right,
      size.height - bottom,
    );
    final inner = frame.deflate(_borderWidth);
    final video = Rect.fromLTRB(inner.left, inner.top, inner.right - _controlsWidth, inner.bottom);
    return (frame: frame, video: video);
  }

  final Widget video;
  final bool playing;
  final VoidCallback? onPlayPause;
  final VoidCallback onClose;
  final VoidCallback onRestore;

  @override
  State<AndroidVideoMiniPlayer> createState() => _AndroidVideoMiniPlayerState();
}

class _AndroidVideoMiniPlayerState extends State<AndroidVideoMiniPlayer> {
  double _drag = 0;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: widget.onRestore,
    onVerticalDragStart: (_) => _drag = 0,
    onVerticalDragUpdate: (details) => _drag += details.primaryDelta ?? 0,
    onVerticalDragEnd: (details) {
      if (_drag < -40 || (details.primaryVelocity ?? 0) < -300) widget.onRestore();
    },
    child: Container(
      decoration: BoxDecoration(
        color: Colors.black,
        border: Border.all(color: Colors.white24, width: AndroidVideoMiniPlayer._borderWidth),
        borderRadius: BorderRadius.circular(AndroidVideoMiniPlayer._cornerRadius),
        boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 8)],
      ),
      child: Row(
        // The host cuts out the physical left side for the native surface.
        textDirection: TextDirection.ltr,
        children: [
          Expanded(
            child: ClipRRect(borderRadius: AndroidVideoMiniPlayer.videoCorners, child: widget.video),
          ),
          SizedBox(
            width: AndroidVideoMiniPlayer._controlsWidth,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                Flexible(
                  child: IconButton(
                    tooltip: widget.playing ? 'Pause video' : 'Play video',
                    onPressed: widget.onPlayPause,
                    icon: AppIcon(
                      widget.playing ? Symbols.pause_rounded : Symbols.play_arrow_rounded,
                      color: Colors.white,
                    ),
                  ),
                ),
                Flexible(
                  child: IconButton(
                    tooltip: 'Close video',
                    onPressed: widget.onClose,
                    icon: const AppIcon(Symbols.close_rounded, color: Colors.white),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
