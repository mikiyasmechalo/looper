import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'package:looper_player/core/app_fonts.dart';
import 'package:looper_player/core/app_haptics.dart';
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/playback/data/lyrics_fetcher.dart';
import 'package:looper_player/features/playback/data/lyrics_providers/lyrics_provider_info.dart';
import 'package:looper_player/features/playback/presentation/lyrics_notifier.dart';
import 'package:looper_player/features/settings/presentation/settings_notifier.dart';
import 'package:looper_player/l10n/app_localizations.dart';

/// Compact right-click Lyrics Options menu tailored for Mini Player and Corner
/// Widget dimensions. Includes a quick action to switch to Window Options.
class MiniPlayerLyricsMenu extends ConsumerStatefulWidget {
  final Song? song;
  final VoidCallback onClose;
  final VoidCallback onOpenWindowOptions;
  final ValueChanged<bool>? onScrollHoverChanged;

  const MiniPlayerLyricsMenu({
    super.key,
    required this.song,
    required this.onClose,
    required this.onOpenWindowOptions,
    this.onScrollHoverChanged,
  });

  @override
  ConsumerState<MiniPlayerLyricsMenu> createState() =>
      _MiniPlayerLyricsMenuState();
}

class _MiniPlayerLyricsMenuState extends ConsumerState<MiniPlayerLyricsMenu> {
  final ScrollController _scrollController = ScrollController();
  bool _busy = false;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final settings = ref.watch(settingsProvider);
    final lyricsState = ref.watch(lyricsProvider);
    final accent = Theme.of(context).colorScheme.primary;
    final song = widget.song;

    final isWordSynced = lyricsState.parsedLines.any((l) => l.hasWordTiming);
    final isSynced = lyricsState.isSynced;
    final hasLyrics = lyricsState.parsedLines.isNotEmpty;
    final offsetMs = song == null
        ? 0
        : (lyricsState.songId == song.id
              ? lyricsState.songOffsetMs
              : (song.lyricsOffsetMs ?? 0));

    final syncStyle = switch (settings.lyricsSyncStyle) {
      'line' || 'word' => settings.lyricsSyncStyle,
      _ => 'char',
    };

    final availableProviders = [
      'Local',
      for (final id in LyricsFetcher.providerOrder(settings))
        LyricsProviderInfo.of(id)?.label ?? id,
    ];

    void updateOffset(int newOffset) {
      if (song == null) return;
      AppHaptics.selection();
      ref
          .read(lyricsProvider.notifier)
          .updateSongOffsetMs(song, newOffset.clamp(-10000, 10000));
    }

    return GestureDetector(
      onTap: () {},
      child: MouseRegion(
        onEnter: (_) => widget.onScrollHoverChanged?.call(true),
        onExit: (_) => widget.onScrollHoverChanged?.call(false),
        child: Container(
          width: 268,
          constraints: const BoxConstraints(maxHeight: 336),
          padding: const EdgeInsets.fromLTRB(12, 10, 3, 10),
          decoration: BoxDecoration(
            color: const Color(0xFF141418).withValues(alpha: 0.97),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white12),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.6),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Header row with title + Window Options switch + Close
              Padding(
                padding: const EdgeInsets.only(right: 9),
                child: Row(
                  children: [
                    Icon(LucideIcons.micVocal, size: 13, color: accent),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Lyrics Options',
                        style: AppFonts.jostStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    GestureDetector(
                      onTap: widget.onOpenWindowOptions,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3.5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(7),
                          border: Border.all(color: Colors.white12),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: const [
                            Icon(
                              LucideIcons.slidersHorizontal,
                              size: 11,
                              color: Colors.white70,
                            ),
                            SizedBox(width: 4),
                            Text(
                              'Window',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    GestureDetector(
                      onTap: widget.onClose,
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Icon(
                          LucideIcons.x,
                          size: 12,
                          color: Colors.white70,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Flexible(
                child: ScrollbarTheme(
                  data: ScrollbarThemeData(
                    thumbVisibility: const WidgetStatePropertyAll(false),
                    thickness: const WidgetStatePropertyAll(3.5),
                    radius: const Radius.circular(4),
                    thumbColor: WidgetStatePropertyAll(
                      Colors.white.withValues(alpha: 0.24),
                    ),
                    crossAxisMargin: 1.5,
                  ),
                  child: Scrollbar(
                    controller: _scrollController,
                    child: SingleChildScrollView(
                      controller: _scrollController,
                      padding: const EdgeInsets.only(right: 11),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (!settings.enableInternet) ...[
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.amber.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(8),
                                border: Border.all(
                                  color: Colors.amber.withValues(alpha: 0.32),
                                ),
                              ),
                              child: Row(
                                children: [
                                  const Icon(
                                    LucideIcons.wifiOff,
                                    size: 12,
                                    color: Colors.amber,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      'Internet access is off',
                                      style: AppFonts.jostStyle(
                                        color: Colors.amber,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 8),
                          ],
                          if (song != null && hasLyrics && isSynced) ...[
                            _SectionHeader(label: 'Timing Offset'),
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                _CompactChip(
                                  label: '-100',
                                  onTap: () => updateOffset(offsetMs - 100),
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: GestureDetector(
                                    onTap: offsetMs == 0
                                        ? null
                                        : () => updateOffset(0),
                                    child: Container(
                                      height: 26,
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: offsetMs != 0
                                            ? accent.withValues(alpha: 0.2)
                                            : Colors.white.withValues(
                                                alpha: 0.06,
                                              ),
                                        borderRadius: BorderRadius.circular(6),
                                        border: Border.all(
                                          color: offsetMs != 0
                                              ? accent.withValues(alpha: 0.5)
                                              : Colors.white12,
                                        ),
                                      ),
                                      child: Text(
                                        '${offsetMs > 0 ? '+' : ''}${offsetMs}ms',
                                        maxLines: 1,
                                        softWrap: false,
                                        style: TextStyle(
                                          color: offsetMs != 0
                                              ? accent
                                              : Colors.white70,
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                _CompactChip(
                                  label: '+100',
                                  onTap: () => updateOffset(offsetMs + 100),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                          ],
                          if (isWordSynced) ...[
                            _SectionHeader(label: l10n.lyricsHighlightStyle),
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 5,
                              runSpacing: 5,
                              children: [
                                for (final (value, label) in [
                                  ('line', 'Line'),
                                  ('word', 'Word'),
                                  ('char', 'Letter'),
                                ])
                                  _CompactChip(
                                    label: label,
                                    selected: syncStyle == value,
                                    accent: accent,
                                    onTap: () {
                                      AppHaptics.selection();
                                      ref
                                          .read(settingsProvider.notifier)
                                          .updateLyricsSyncStyle(value);
                                    },
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                          ],
                          if (song != null) ...[
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                _SectionHeader(
                                  label: l10n.changeLyricsProvider,
                                ),
                                if (_busy)
                                  SizedBox(
                                    width: 11,
                                    height: 11,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.6,
                                      color: accent,
                                    ),
                                  )
                                else
                                  GestureDetector(
                                    onTap: () async {
                                      setState(() => _busy = true);
                                      try {
                                        if (hasLyrics && !isSynced) {
                                          await ref
                                              .read(lyricsProvider.notifier)
                                              .findSynced(song);
                                        } else {
                                          await ref
                                              .read(lyricsProvider.notifier)
                                              .findWordSynced(song);
                                        }
                                      } finally {
                                        if (mounted) {
                                          setState(() => _busy = false);
                                        }
                                      }
                                    },
                                    child: Text(
                                      hasLyrics && !isSynced
                                          ? 'Find Synced'
                                          : 'Find Word-Sync',
                                      style: TextStyle(
                                        color: accent,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 4,
                              runSpacing: 4,
                              children: availableProviders.map((provider) {
                                final isLocalSource =
                                    lyricsState.source == 'embedded' ||
                                    lyricsState.source == 'local';
                                final isSelected =
                                    (provider.toLowerCase() == 'local' &&
                                        isLocalSource) ||
                                    (lyricsState.source?.toLowerCase() ==
                                        provider.toLowerCase());
                                return _CompactChip(
                                  label: provider == 'Local'
                                      ? l10n.lyricsProviderLocal
                                      : provider,
                                  selected: isSelected,
                                  accent: accent,
                                  onTap: _busy || isSelected
                                      ? null
                                      : () async {
                                          setState(() => _busy = true);
                                          try {
                                            await ref
                                                .read(lyricsProvider.notifier)
                                                .fetchWithProvider(
                                                  song,
                                                  provider,
                                                );
                                          } finally {
                                            if (mounted) {
                                              setState(() => _busy = false);
                                            }
                                          }
                                        },
                                );
                              }).toList(),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String label;
  const _SectionHeader({required this.label});

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: AppFonts.jostStyle(
        color: Colors.white54,
        fontSize: 10.5,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

class _CompactChip extends StatelessWidget {
  final String label;
  final bool selected;
  final Color? accent;
  final VoidCallback? onTap;

  const _CompactChip({
    required this.label,
    this.selected = false,
    this.accent,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = accent ?? Theme.of(context).colorScheme.primary;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 26,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: selected
              ? c.withValues(alpha: 0.25)
              : Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: selected ? c.withValues(alpha: 0.65) : Colors.white12,
            width: 0.8,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                color: selected ? Colors.white : Colors.white70,
                fontSize: 10.5,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
