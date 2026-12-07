import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:looper_player/features/playback/domain/lyric_models.dart';
import 'package:looper_player/features/playback/presentation/lyrics_view.dart';
import 'package:looper_player/features/playback/presentation/widgets/lyrics/advanced_lyric_line/advanced_lyric_line.dart';
import 'package:looper_player/features/playback/presentation/widgets/lyrics/advanced_lyric_line/word_synced_lyric_text.dart';

/// Shared lyric auto-scroll helper for mini-player lyric views. Uses bounded
/// iterative stepping when [targetIndex] is outside the currently built list
/// range so wrapped multi-line lyrics with sub-lyrics still center reliably.
void scrollMiniPlayerLyricToActive({
  required ScrollController scrollController,
  required Map<int, GlobalKey> lineKeys,
  required int targetIndex,
  required bool animate,
  required bool Function() isMounted,
  int attempt = 0,
}) {
  if (!isMounted() || targetIndex < 0) return;

  final ctx = lineKeys[targetIndex]?.currentContext;
  if (ctx != null) {
    Scrollable.ensureVisible(
      ctx,
      duration: animate ? const Duration(milliseconds: 350) : Duration.zero,
      curve: Curves.easeOutCubic,
      alignment: 0.38,
    );
    return;
  }

  if (!scrollController.hasClients || attempt >= 8) return;

  final pos = scrollController.position;
  int? minBuilt;
  int? maxBuilt;
  for (final entry in lineKeys.entries) {
    if (entry.value.currentContext == null) continue;
    minBuilt = minBuilt == null ? entry.key : math.min(minBuilt, entry.key);
    maxBuilt = maxBuilt == null ? entry.key : math.max(maxBuilt, entry.key);
  }

  final double nextOffset;
  if (minBuilt == null || maxBuilt == null) {
    nextOffset = (targetIndex * 54.0).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
  } else if (targetIndex > maxBuilt) {
    final delta = math.max(
      pos.viewportDimension * 0.85,
      (targetIndex - maxBuilt) * 44.0,
    );
    nextOffset = (pos.pixels + delta).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
  } else if (targetIndex < minBuilt) {
    final delta = math.max(
      pos.viewportDimension * 0.85,
      (minBuilt - targetIndex) * 44.0,
    );
    nextOffset = (pos.pixels - delta).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
  } else {
    return;
  }

  if ((nextOffset - pos.pixels).abs() < 0.5) return;
  scrollController.jumpTo(nextOffset);

  WidgetsBinding.instance.addPostFrameCallback((_) {
    scrollMiniPlayerLyricToActive(
      scrollController: scrollController,
      lineKeys: lineKeys,
      targetIndex: targetIndex,
      animate: animate,
      isMounted: isMounted,
      attempt: attempt + 1,
    );
  });
}

/// Shared lyric line body for compact mini players supporting instrumental
/// pulses, plain synced lines, and word/character wipe timing.
class MiniPlayerLyricLineContent extends StatelessWidget {
  final LyricLine line;
  final bool isCurrent;
  final bool isPast;
  final bool isPlaying;
  final Duration position;
  final LyricsSyncMode syncMode;
  final TextStyle style;
  final Color primaryColor;
  final Color? activeColorOverride;
  final TextAlign textAlign;

  const MiniPlayerLyricLineContent({
    super.key,
    required this.line,
    required this.isCurrent,
    required this.isPast,
    required this.isPlaying,
    required this.position,
    required this.syncMode,
    required this.style,
    required this.primaryColor,
    this.activeColorOverride,
    required this.textAlign,
  });

  @override
  Widget build(BuildContext context) {
    if (line.isInstrumental) {
      if (isCurrent) {
        return PulsingInstrumentalIcon(
          color: primaryColor,
          style: style,
          isPlaying: isPlaying,
        );
      }
      return Text(
        '\u266B',
        style: style.copyWith(
          color: isPast
              ? Colors.white.withValues(alpha: 0.12)
              : Colors.white.withValues(alpha: 0.28),
        ),
        textAlign: textAlign,
      );
    }

    final usesWordTiming =
        syncMode != LyricsSyncMode.line && line.hasWordTiming;
    if (!usesWordTiming) {
      return _withBackgroundVocals(
        Text(line.text, textAlign: textAlign),
      );
    }

    final activeColor = activeColorOverride ?? Colors.white;
    final unsungColor = isCurrent
        ? Colors.white.withValues(alpha: 0.35)
        : (style.color ?? Colors.white.withValues(alpha: 0.35));

    return TweenAnimationBuilder<double>(
      tween: Tween(end: isCurrent ? 1.0 : 0.0),
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeInOutCubic,
      builder: (context, emphasis, _) {
        if (!isCurrent && emphasis <= 0) {
          return _withBackgroundVocals(
            Text(line.text, textAlign: textAlign),
          );
        }
        return WordSyncedLyricText(
          wipe: syncMode == LyricsSyncMode.char,
          line: line,
          position: position,
          isPlaying: isPlaying,
          style: style.copyWith(shadows: const []),
          activeColor: activeColor,
          unsungColor: unsungColor,
          textAlign: textAlign,
          fontScale: 0.85,
          active: isCurrent,
          emphasis: emphasis,
        );
      },
    );
  }

  /// Renders background vocals beneath [main] on all lines (including non-active
  /// and line-synced lines) so sub-lyrics remain visible consistently.
  Widget _withBackgroundVocals(Widget main) {
    final background = line.backgroundText;
    if (background.isEmpty) return main;
    return Column(
      crossAxisAlignment: switch (textAlign) {
        TextAlign.left => CrossAxisAlignment.start,
        TextAlign.right => CrossAxisAlignment.end,
        _ => CrossAxisAlignment.center,
      },
      mainAxisSize: MainAxisSize.min,
      children: [
        main,
        const SizedBox(height: 3),
        Text(
          background,
          textAlign: textAlign,
          softWrap: true,
          style: style.copyWith(
            fontSize: (style.fontSize ?? 14) * 0.68,
            height: 1.2,
            color: (style.color ?? Colors.white).withValues(
              alpha: ((style.color ?? Colors.white).a) * 0.7,
            ),
          ),
        ),
      ],
    );
  }
}
