import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:looper_player/core/window_state_service.dart';
import 'package:looper_player/features/playback/presentation/audio_level_provider.dart';
import 'package:looper_player/features/playback/presentation/visualizer_engine.dart';
import 'package:looper_player/features/settings/presentation/settings_notifier.dart';
import 'package:looper_player/ui/widgets/visualizer_palette.dart';

/// Shared audio visualizer widget used across the Fullscreen Bottom visualizer,
/// Standard Mini Player, and Corner Widget.
class ConsolidatedVisualizer extends ConsumerStatefulWidget {
  final bool isPlaying;
  final Color accent;
  final int barCount;
  final double horizontalPadding;
  final double maxHeightFraction;
  final double? fixedGap;
  final double? barWidthFraction;
  final double minBarHeight;
  final double opacity;
  final Duration fadeOutDuration;

  const ConsolidatedVisualizer({
    super.key,
    required this.isPlaying,
    required this.accent,
    required this.barCount,
    this.horizontalPadding = 12.0,
    this.maxHeightFraction = 1.0,
    this.fixedGap,
    this.barWidthFraction,
    this.minBarHeight = 0.0,
    this.opacity = 1.0,
    this.fadeOutDuration = const Duration(milliseconds: 500),
  });

  @override
  ConsumerState<ConsolidatedVisualizer> createState() =>
      _ConsolidatedVisualizerState();
}

class _ConsolidatedVisualizerState extends ConsumerState<ConsolidatedVisualizer>
    with SingleTickerProviderStateMixin {
  late final ConsolidatedVisualizerProcessor _processor;
  late final Ticker _ticker;
  Duration _lastTickTime = Duration.zero;
  int _paintVersion = 0;

  @override
  void initState() {
    super.initState();
    _processor = ConsolidatedVisualizerProcessor(barCount: widget.barCount);
    _ticker = createTicker(_onTick);
    if (widget.isPlaying) {
      _startTicker();
    }
  }

  @override
  void didUpdateWidget(covariant ConsolidatedVisualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.barCount != oldWidget.barCount) {
      _processor.setBarCount(widget.barCount);
      _paintVersion++;
    }
    if (widget.isPlaying && !_ticker.isActive) {
      _startTicker();
    } else if (!widget.isPlaying && oldWidget.isPlaying) {
      if (!_ticker.isActive && !_processor.isSettled) {
        _startTicker();
      }
    }
  }

  void _startTicker() {
    if (ref.read(isWindowMinimizedProvider)) return;
    _lastTickTime = Duration.zero;
    if (!_ticker.isActive) {
      _ticker.start();
    }
  }

  void _onTick(Duration elapsed) {
    if (ref.read(isWindowMinimizedProvider)) {
      if (_ticker.isActive) _ticker.stop();
      _lastTickTime = Duration.zero;
      return;
    }

    final deltaMs =
        _lastTickTime == Duration.zero
            ? 33.0
            : (elapsed - _lastTickTime).inMicroseconds / 1000.0;
    if (_lastTickTime != Duration.zero && deltaMs < 32.0) {
      return;
    }
    _lastTickTime = elapsed;

    final settings = ref.read(settingsProvider);
    final engine = VisualizerEngineMode.fromIndex(settings.visualizerEngine);
    final frame = ref.read(spectrumFrameProvider);

    final changed = _processor.step(
      frame: frame,
      elapsed: elapsed,
      dtMs: deltaMs,
      isPlaying: widget.isPlaying,
      engine: engine,
      fullSpectrum: settings.visualizerFullSpectrum,
    );

    if (!widget.isPlaying && _processor.isSettled) {
      if (_ticker.isActive) _ticker.stop();
      _lastTickTime = Duration.zero;
      if (changed) {
        setState(() => _paintVersion++);
      }
      return;
    }

    if (changed) {
      setState(() => _paintVersion++);
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<bool>(isWindowMinimizedProvider, (prev, isMinimized) {
      if (isMinimized) {
        if (_ticker.isActive) _ticker.stop();
        _lastTickTime = Duration.zero;
      } else if (widget.isPlaying) {
        _startTicker();
      }
    });

    // Keep spectrumFrameProvider active while visible without triggering widget
    // rebuilds on every 33ms emission; wake ticker if new audio frames arrive.
    ref.listen<SpectrumFrameSnapshot>(spectrumFrameProvider, (prev, next) {
      if (!ref.read(isWindowMinimizedProvider) &&
          widget.isPlaying &&
          next.bins.isNotEmpty &&
          !_ticker.isActive) {
        _startTicker();
      }
    });

    final vizPrefs = ref.watch(
      settingsProvider.select(
        (s) => (
          engine: s.visualizerEngine,
          style: s.visualizerRenderStyle,
          fullSpectrum: s.visualizerFullSpectrum,
          useGradientPalette: s.visualizerUseGradientPalette,
        ),
      ),
    );
    final style = VisualizerRenderStyle.fromIndex(vizPrefs.style);
    final gradient = VisualizerPalette.buildGradient(
      accent: widget.accent,
      style: style,
      useGradientPalette: vizPrefs.useGradientPalette,
      opacity: widget.opacity,
    );

    return AnimatedOpacity(
      opacity: widget.isPlaying ? 1.0 : 0.0,
      duration: widget.fadeOutDuration,
      curve: Curves.easeInOut,
      child: CustomPaint(
        painter: ConsolidatedVisualizerPainter(
          levels: _processor.smoothedLevels,
          paintVersion: _paintVersion,
          style: style,
          gradient: gradient,
          horizontalPadding: widget.horizontalPadding,
          maxHeightFraction: widget.maxHeightFraction,
          fixedGap: widget.fixedGap,
          barWidthFraction: widget.barWidthFraction,
          minBarHeight: widget.minBarHeight,
        ),
        size: Size.infinite,
      ),
    );
  }
}

/// Reusable painter rendering studio `bars`, `mirror`, or `wave`
/// geometry without per-frame Path reallocations.
class ConsolidatedVisualizerPainter extends CustomPainter {
  final List<double> levels;
  final int paintVersion;
  final VisualizerRenderStyle style;
  final LinearGradient gradient;
  final double horizontalPadding;
  final double maxHeightFraction;
  final double? fixedGap;
  final double? barWidthFraction;
  final double minBarHeight;

  final Path _wavePath = Path();

  ConsolidatedVisualizerPainter({
    required this.levels,
    required this.paintVersion,
    required this.style,
    required this.gradient,
    this.horizontalPadding = 12.0,
    this.maxHeightFraction = 1.0,
    this.fixedGap,
    this.barWidthFraction,
    this.minBarHeight = 0.0,
  });

  bool _allSilent() {
    for (int i = 0; i < levels.length; i++) {
      if (levels[i] > 0.001) return false;
    }
    return true;
  }

  ({double barW, double gap, double radius}) _barGeometry(double slot) {
    final frac = barWidthFraction;
    if (fixedGap != null && frac == null) {
      final gap = math.min(fixedGap!, slot * 0.45);
      final barW = math.max(1.2, slot - gap);
      return (barW: barW, gap: gap, radius: math.min(barW / 2, 3.0));
    }
    if (frac != null && frac > 0 && frac <= 1.0) {
      final thin = math.max(1.0, slot * frac);
      return (barW: thin, gap: slot - thin, radius: thin / 2);
    }
    final gap = math.min(4.0, slot * 0.28);
    final barW = math.max(1.0, slot - gap);
    return (barW: barW, gap: gap, radius: math.min(barW / 2, 3.0));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final n = levels.length;
    if (n == 0 || size.width <= 0 || size.height <= 0) return;
    if (minBarHeight <= 0.0 && _allSilent()) return;

    final h = size.height;
    final maxH = h * maxHeightFraction;
    final usableW = math.max(1.0, size.width - horizontalPadding * 2);

    final shader = gradient.createShader(Rect.fromLTWH(0, 0, size.width, h));
    final paint = Paint()
      ..style = PaintingStyle.fill
      ..shader = shader;

    switch (style) {
      case VisualizerRenderStyle.mirror:
        final slot = usableW / n;
        final geom = _barGeometry(slot);
        final mid = h / 2.0;
        final halfMax = maxH / 2.0;
        final minHalf = math.max(geom.radius, minBarHeight / 2.0);
        final rRadius = Radius.circular(geom.radius);
        for (int i = 0; i < n; i++) {
          final level = levels[i];
          if (level <= 0.002 && minBarHeight <= 0.0) continue;
          final half = math.max(minHalf, level * halfMax).clamp(0.0, halfMax);
          final x = horizontalPadding + i * slot + geom.gap / 2.0;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, mid - half, geom.barW, half * 2.0),
              rRadius,
            ),
            paint,
          );
        }
        break;

      case VisualizerRenderStyle.wave:
        _wavePath.reset();
        Offset pointAt(int idx) {
          final clamped = idx.clamp(0, n - 1);
          final x =
              n == 1
                  ? size.width / 2.0
                  : horizontalPadding + usableW * clamped / (n - 1);
          final y = (h - levels[clamped] * maxH).clamp(0.0, h);
          return Offset(x, y);
        }

        final firstPt = pointAt(0);
        final lastPt = pointAt(n - 1);
        _wavePath.moveTo(firstPt.dx, h);
        _wavePath.lineTo(firstPt.dx, firstPt.dy);
        for (int i = 0; i < n - 1; i++) {
          final p0 = pointAt(i - 1);
          final p1 = pointAt(i);
          final p2 = pointAt(i + 1);
          final p3 = pointAt(i + 2);
          final c1 = Offset(
            p1.dx + (p2.dx - p0.dx) / 6.0,
            (p1.dy + (p2.dy - p0.dy) / 6.0).clamp(0.0, h),
          );
          final c2 = Offset(
            p2.dx - (p3.dx - p1.dx) / 6.0,
            (p2.dy - (p3.dy - p1.dy) / 6.0).clamp(0.0, h),
          );
          _wavePath.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, p2.dx, p2.dy);
        }
        _wavePath.lineTo(lastPt.dx, h);
        _wavePath.close();
        canvas.drawPath(_wavePath, paint);
        break;

      case VisualizerRenderStyle.bars:
        final slot = usableW / n;
        final geom = _barGeometry(slot);
        final minH = math.max(geom.radius * 2.0, minBarHeight);
        final rRadius = Radius.circular(geom.radius);
        for (int i = 0; i < n; i++) {
          final level = levels[i];
          if (level <= 0.002 && minBarHeight <= 0.0) continue;
          final barH = math.max(minH, level * maxH).clamp(0.0, maxH);
          final x = horizontalPadding + i * slot + geom.gap / 2.0;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, h - barH, geom.barW, barH),
              rRadius,
            ),
            paint,
          );
        }
        break;
    }
  }

  @override
  bool shouldRepaint(covariant ConsolidatedVisualizerPainter old) =>
      old.paintVersion != paintVersion ||
      old.style != style ||
      old.gradient != gradient ||
      old.horizontalPadding != horizontalPadding ||
      old.maxHeightFraction != maxHeightFraction ||
      old.minBarHeight != minBarHeight;
}
