import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../media/media_item.dart' show CardShape;
import '../services/settings_service.dart' show LibraryDensity;

/// Shared sizing math for media cards rendered in list mode.
class MediaCardListLayout {
  static const double padding = 8.0;
  static const double titleLineHeight = 1.2;
  static const double summaryLineHeight = 1.3;
  static const double titleGap = 4;
  static const double metadataGap = 2;

  static double basePosterWidth(int density) {
    return 70 + LibraryDensity.factor(density) * 50;
  }

  /// [shape] wins over [usesWideAspectRatio] when provided.
  static double posterWidth({required int density, bool usesWideAspectRatio = false, CardShape? shape}) {
    final base = basePosterWidth(density);
    return _resolveShape(shape, usesWideAspectRatio) == CardShape.wide ? base * 1.6 : base;
  }

  static double posterHeight({required int density, bool usesWideAspectRatio = false, CardShape? shape}) {
    final base = basePosterWidth(density);
    return switch (_resolveShape(shape, usesWideAspectRatio)) {
      CardShape.wide => base * 0.9,
      CardShape.square => base,
      CardShape.poster => base * 1.5,
    };
  }

  static double estimatedRowHeight({required int density, bool usesWideAspectRatio = false, CardShape? shape}) {
    final poster = posterHeight(density: density, usesWideAspectRatio: usesWideAspectRatio, shape: shape);
    return poster + padding * 2;
  }

  static double titleFontSize(int density) => 13 + LibraryDensity.factor(density) * 3;
  static double metadataFontSize(int density) => 10 + LibraryDensity.factor(density) * 3;
  static int summaryMaxLines(int density) => math.max(2, density);

  /// Catalog movies and shows have up to two title lines, one metadata
  /// line and a summary. Reserve the taller of that column and the poster
  /// so every index has a known offset even with nonlinear text scaling.
  static double catalogRowHeight(BuildContext context, int density) {
    final scaler = MediaQuery.textScalerOf(context);
    final title = scaler.scale(titleFontSize(density));
    final body = scaler.scale(metadataFontSize(density));
    final metadataHeight = Theme.of(context).textTheme.bodySmall?.height ?? 1.5;
    final textHeight =
        2 * (title * titleLineHeight).ceil() +
        titleGap +
        (body * metadataHeight).ceil() +
        metadataGap +
        summaryMaxLines(density) * (body * summaryLineHeight).ceil();
    return math.max(posterHeight(density: density), textHeight) + padding * 2;
  }

  static CardShape _resolveShape(CardShape? shape, bool usesWideAspectRatio) =>
      shape ?? (usesWideAspectRatio ? CardShape.wide : CardShape.poster);
}
