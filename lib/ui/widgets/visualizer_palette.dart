import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:looper_player/features/playback/presentation/visualizer_engine.dart';

/// Converts an artwork/theme accent color into a readable two-tone vertical
/// gradient with lightness clamping and neutral silver/white protection for
/// monochrome or grey covers.
class VisualizerPalette {
  VisualizerPalette._();

  static const double minSaturation = 0.12;
  static const double baseLightnessFloor = 0.52;
  static const double baseLightnessCeiling = 0.68;
  static const double tipLift = 0.22;

  static const ({Color base, Color tip}) neutralColors = (
    base: Color(0xFFC8C8C8),
    tip: Color(0xFFF5F5F5),
  );

  static ({Color base, Color tip}) resolveColors(Color artworkAccent) {
    final hsl = HSLColor.fromColor(artworkAccent);
    if (hsl.saturation < minSaturation) {
      return neutralColors;
    }

    final sat = (hsl.saturation * 1.1).clamp(minSaturation, 1.0);
    final baseL = hsl.lightness.clamp(baseLightnessFloor, baseLightnessCeiling);
    final tipL = math.min(0.92, baseL + tipLift);

    final baseColor =
        hsl.withSaturation(sat).withLightness(baseL).toColor();
    final tipColor =
        hsl.withSaturation(sat * 0.85).withLightness(tipL).toColor();
    return (base: baseColor, tip: tipColor);
  }

  static LinearGradient buildGradient({
    required Color accent,
    required VisualizerRenderStyle style,
    required bool useGradientPalette,
    double opacity = 1.0,
  }) {
    final Color baseColor;
    final Color tipColor;

    if (useGradientPalette) {
      final pair = resolveColors(accent);
      baseColor = pair.base.withValues(alpha: opacity);
      tipColor = pair.tip.withValues(alpha: opacity);
    } else {
      baseColor = accent.withValues(alpha: opacity);
      tipColor = accent.withValues(alpha: opacity * 0.72);
    }

    if (style == VisualizerRenderStyle.mirror) {
      return LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [tipColor, baseColor, tipColor],
        stops: const [0.0, 0.5, 1.0],
      );
    }

    return LinearGradient(
      begin: Alignment.bottomCenter,
      end: Alignment.topCenter,
      colors: [baseColor, tipColor],
      stops: const [0.0, 1.0],
    );
  }
}
