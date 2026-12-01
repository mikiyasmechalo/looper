import 'package:flutter/material.dart';
import 'package:looper_player/features/playback/domain/lyric_models.dart';
import 'package:looper_player/features/playback/presentation/lyrics_view.dart';
import 'package:looper_player/features/playback/presentation/widgets/lyrics/advanced_lyric_line/advanced_lyric_line.dart';
import 'package:looper_player/features/playback/presentation/widgets/lyrics/advanced_lyric_line/word_synced_lyric_text.dart';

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
      return Text(line.text, textAlign: textAlign);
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
          return Text(line.text, textAlign: textAlign);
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
}
