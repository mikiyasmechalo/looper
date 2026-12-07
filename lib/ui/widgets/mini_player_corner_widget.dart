import 'dart:async';
import 'dart:math';
import 'dart:ui';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide RepeatMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:window_manager/window_manager.dart';
import 'package:looper_player/core/system_tray_service.dart';

import 'package:looper_player/core/app_fonts.dart';
import 'package:looper_player/core/app_icons.dart';
import 'package:looper_player/core/providers.dart';
import 'package:looper_player/core/window_state_service.dart';
import 'package:looper_player/core/windows_taskbar_service.dart';
import 'package:looper_player/features/playback/presentation/lyrics_notifier.dart';
import 'package:looper_player/features/playback/presentation/lyrics_view.dart';
import 'package:looper_player/features/playback/presentation/mini_player_overlay_service.dart';
import 'package:looper_player/features/playback/presentation/playback_notifier.dart';
import 'package:looper_player/features/settings/presentation/settings_notifier.dart';
import 'package:looper_player/ui/widgets/consolidated_visualizer.dart';
import 'package:looper_player/ui/widgets/mini_player_lyric_line.dart';
import 'package:looper_player/ui/widgets/mini_player_lyrics_menu.dart';
import 'package:looper_player/ui/widgets/optimized_image.dart';
import 'package:looper_player/ui/widgets/premium_section.dart';
import 'package:looper_player/ui/widgets/volume_scroll_listener.dart';

enum _ExpandedView { none, queue, lyrics }

class CornerWidgetPlayer extends ConsumerStatefulWidget {
  const CornerWidgetPlayer({super.key});

  @override
  ConsumerState<CornerWidgetPlayer> createState() => _CornerWidgetPlayerState();
}

class _CornerWidgetPlayerState extends ConsumerState<CornerWidgetPlayer>
    with WindowListener {
  bool _isHovered = false;
  bool _isHoveringScrollableList = false;
  bool _showSnapOverlay = false;
  bool _showLyricsMenu = false;
  _ExpandedView _expandedView = _ExpandedView.none;
  double? _originalY;
  bool _showVolumeHud = false;
  Timer? _volumeHudTimer;
  bool _isTransitioning = false;

  static const double _collapsedWidth = 330;
  static const double _collapsedHeight = 110;
  static const double _expandedWidth = 330;
  static const double _expandedHeight = 440;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
  }

  Timer? _moveDebounce;

  @override
  void dispose() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(cornerExpandedProvider.notifier).state = false;
    });
    if (_moveDebounce?.isActive ?? false) {
      _moveDebounce?.cancel();
      if (_expandedView == _ExpandedView.none) {
        windowManager.getPosition().then((pos) {
          if (isValidScreenCoord(pos.dx, pos.dy)) {
            ref
                .read(miniPlayerSettingsProvider.notifier)
                .setCornerPosition(pos.dx, pos.dy);
          }
        }).catchError((_) {});
      }
    }
    _volumeHudTimer?.cancel();
    windowManager.removeListener(this);
    super.dispose();
  }

  void _onVolumeDelta(double delta) {
    if (_isHoveringScrollableList) return;
    ref.read(playbackProvider.notifier).adjustVolume(delta);
    _triggerVolumeHud();
  }

  void _triggerVolumeHud() {
    _volumeHudTimer?.cancel();
    if (!_showVolumeHud) {
      setState(() => _showVolumeHud = true);
    }
    _volumeHudTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) {
        setState(() => _showVolumeHud = false);
      }
    });
  }

  @override
  void onWindowBlur() {
    if (!mounted) return;
    if (_showSnapOverlay || _showLyricsMenu) {
      setState(() {
        _showSnapOverlay = false;
        _showLyricsMenu = false;
      });
    }
    if (_expandedView == _ExpandedView.queue) {
      _toggleExpanded(_ExpandedView.queue);
    }
  }

  @override
  void onWindowMaximize() async {
    final service = ref.read(miniPlayerOverlayServiceProvider);
    if (service.isTransitioning) return;

    final mode = ref.read(miniPlayerModeProvider);
    if (mode == MiniPlayerMode.cornerWidget) {
      await windowManager.unmaximize();
      service.exit();
    }
  }

  @override
  void onWindowMoved() async {
    final service = ref.read(miniPlayerOverlayServiceProvider);
    if (service.isTransitioning) return;

    final mode = ref.read(miniPlayerModeProvider);
    if (mode != MiniPlayerMode.cornerWidget) return;

    _moveDebounce?.cancel();
    _moveDebounce = Timer(const Duration(milliseconds: 200), () async {
      if (!mounted) return;
      final isMax = await windowManager.isMaximized();
      final isFs = await windowManager.isFullScreen();
      if (isMax || isFs) return;

      final pos = await windowManager.getPosition();
      if (isValidScreenCoord(pos.dx, pos.dy)) {
        // Do not update the saved position while the queue/lyrics drawer is open
        if (_expandedView == _ExpandedView.none) {
          await ref
              .read(miniPlayerSettingsProvider.notifier)
              .setCornerPosition(pos.dx, pos.dy);
        }
      }
    });
  }

  void _toggleExpanded(_ExpandedView view) async {
    if (!mounted) return;
    if (_isTransitioning) return;
    final next = _expandedView == view ? _ExpandedView.none : view;
    final wasExpanded = _expandedView != _ExpandedView.none;
    final willBeExpanded = next != _ExpandedView.none;

    if (wasExpanded && willBeExpanded) {
      // Switching between queue and lyrics while already expanded - smooth cross-fade, no window resize
      if (!mounted) return;
      setState(() {
        _expandedView = next;
        _showSnapOverlay = false;
        _showLyricsMenu = false;
      });
      ref.read(cornerExpandedProvider.notifier).state = true;
      return;
    }

    _isTransitioning = true;
    try {
      if (!mounted) return;
      setState(() {
        _showSnapOverlay = false;
        _showLyricsMenu = false;
      });

      final pos = await windowManager.getPosition();
      if (!mounted) return;

      if (willBeExpanded && !wasExpanded) {
        // Collapsed -> Expanding
        _originalY = pos.dy;
        if (pos.dy > 650) {
          final shift = (_expandedHeight - _collapsedHeight);
          final newY = (pos.dy - shift).clamp(20.0, double.infinity);
          // Move the 110px window up first without resizing (prevents DWM stretch)
          await windowManager.setPosition(Offset(pos.dx, newY));
        }

        // Expand height downwards from new top position
        await ref
            .read(miniPlayerOverlayServiceProvider)
            .resizeCornerWidget(const Size(_expandedWidth, _expandedHeight));

        if (!mounted) return;
        setState(() {
          _expandedView = next;
        });
        ref.read(cornerExpandedProvider.notifier).state = true;
      } else if (!willBeExpanded && wasExpanded) {
        // Expanding -> Collapsed
        // 1. Immediately switch state to collapsed
        if (mounted) {
          setState(() {
            _expandedView = _ExpandedView.none;
          });
        }
        ref.read(cornerExpandedProvider.notifier).state = false;

        // 2. Shrink height upwards while top origin stays stationary (prevents DWM squish)
        await ref
            .read(miniPlayerOverlayServiceProvider)
            .resizeCornerWidget(const Size(_collapsedWidth, _collapsedHeight));

        // 3. Move the collapsed 110px window back down to resting corner position
        if (_originalY != null && _originalY! > 650) {
          await Future.delayed(const Duration(milliseconds: 40));
          if (!mounted) return;
          await windowManager.setPosition(Offset(pos.dx, _originalY!));
        }
        _originalY = null;
      }
    } finally {
      if (mounted) {
        _isTransitioning = false;
      }
    }
  }

  Future<void> _snapTo(Alignment alignment) async {
    final padding = ref.read(miniPlayerSettingsProvider).padding;
    final isExpanded = _expandedView != _ExpandedView.none;
    final currentSize = isExpanded
        ? const Size(_expandedWidth, _expandedHeight)
        : const Size(_collapsedWidth, _collapsedHeight);

    final targetPos = await ref
        .read(miniPlayerOverlayServiceProvider)
        .calculateSnapPosition(
          alignment: alignment,
          windowSize: currentSize,
          padding: padding,
        );
    await windowManager.setPosition(targetPos);

    if (isExpanded) {
      if (alignment == Alignment.topLeft || alignment == Alignment.topRight) {
        _originalY = null;
        await ref
            .read(miniPlayerSettingsProvider.notifier)
            .setCornerPosition(targetPos.dx, targetPos.dy);
      } else {
        final collapsedY = targetPos.dy + (_expandedHeight - _collapsedHeight);
        _originalY = collapsedY;
        await ref
            .read(miniPlayerSettingsProvider.notifier)
            .setCornerPosition(targetPos.dx, collapsedY);
      }
    } else {
      _originalY = null;
      await ref
          .read(miniPlayerSettingsProvider.notifier)
          .setCornerPosition(targetPos.dx, targetPos.dy);
    }
    if (ref.read(miniPlayerSettingsProvider).alwaysOnTop) {
      await WindowsTaskbarService.setAlwaysOnTop(true);
    }
    setState(() => _showSnapOverlay = false);
  }

  Widget _buildSnapOverlay() {
    final settings = ref.watch(miniPlayerSettingsProvider);
    final padding = settings.padding;
    final alwaysOnTop = settings.alwaysOnTop;
    final visualizerEnabled = settings.visualizerEnabled;
    final hideFromTaskbar = settings.hideFromTaskbar;
    final showCornerProgressBar = settings.showCornerProgressBar;
    final accent = Theme.of(context).colorScheme.primary;

    const padOptions = [0.0, 4.0, 8.0, 12.0, 18.0, 24.0, 36.0, 48.0];

    return Positioned.fill(
      child: GestureDetector(
        onTap: () => setState(() => _showSnapOverlay = false),
        behavior: HitTestBehavior.opaque,
        child: ColoredBox(
          color: Colors.transparent,
          child: Stack(
            children: [
              Positioned(
                top: 6,
                left: 6,
                right: 6,
                child: GestureDetector(
                  onTap: () {}, // block left-taps from dismissing menu
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                    decoration: BoxDecoration(
                      color: const Color(0xFF141417).withValues(alpha: 0.97),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.white12),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.6),
                          blurRadius: 16,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Row 1: Snap buttons + Pad pill + Window Actions
                        Row(
                          children: [
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _SnapBtn(
                                      icon: LucideIcons.arrowUpLeft,
                                      tooltip: 'Top Left',
                                      onTap: () => _snapTo(Alignment.topLeft),
                                    ),
                                    const SizedBox(width: 3),
                                    _SnapBtn(
                                      icon: LucideIcons.arrowUpRight,
                                      tooltip: 'Top Right',
                                      onTap: () => _snapTo(Alignment.topRight),
                                    ),
                                    const SizedBox(width: 3),
                                    _SnapBtn(
                                      icon: LucideIcons.arrowDownLeft,
                                      tooltip: 'Bottom Left',
                                      onTap: () =>
                                          _snapTo(Alignment.bottomLeft),
                                    ),
                                    const SizedBox(width: 3),
                                    _SnapBtn(
                                      icon: LucideIcons.arrowDownRight,
                                      tooltip: 'Bottom Right',
                                      onTap: () =>
                                          _snapTo(Alignment.bottomRight),
                                    ),
                                    const SizedBox(width: 6),
                                    GestureDetector(
                                      onTap: () {
                                        final currIdx = padOptions.indexWhere(
                                          (p) => (p - padding).abs() < 0.5,
                                        );
                                        final next =
                                            padOptions[(currIdx + 1) %
                                                padOptions.length];
                                        ref
                                            .read(
                                              miniPlayerSettingsProvider
                                                  .notifier,
                                            )
                                            .setPadding(next);
                                      },
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 7,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: Colors.white.withValues(
                                            alpha: 0.08,
                                          ),
                                          borderRadius: BorderRadius.circular(
                                            7,
                                          ),
                                          border: Border.all(
                                            color: Colors.white12,
                                          ),
                                        ),
                                        child: Text(
                                          'Pad: ${padding.toInt()}px',
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            if (_expandedView == _ExpandedView.lyrics) ...[
                              Tooltip(
                                message: 'Lyrics Options',
                                child: _ActionIconBtn(
                                  icon: LucideIcons.micVocal,
                                  tooltip: 'Lyrics Options',
                                  onTap: () => setState(() {
                                    _showSnapOverlay = false;
                                    _showLyricsMenu = true;
                                  }),
                                ),
                              ),
                              const SizedBox(width: 4),
                            ],
                            _ActionIconBtn(
                              icon: LucideIcons.minus,
                              tooltip: 'Minimize',
                              onTap: () {
                                if (hideFromTaskbar) {
                                  SystemTrayService.instance.minimizeToTray();
                                } else {
                                  windowManager.minimize();
                                }
                              },
                            ),
                            const SizedBox(width: 4),
                            _ActionIconBtn(
                              icon: LucideIcons.arrowDownToDot,
                              tooltip: 'Minimize to Tray',
                              onTap: () =>
                                  SystemTrayService.instance.minimizeToTray(),
                            ),
                  const SizedBox(width: 4),
                  _ActionIconBtn(
                    icon: LucideIcons.x,
                    tooltip: 'Close (Shift+Click to quit)',
                    hoverColor: Colors.red.withValues(alpha: 0.7),
                    onTap: () => SystemTrayService.instance.requestWindowClose(),
                  ),
                ],
              ),
              const SizedBox(height: 7),
              // Row 2: Always on Top, Visualizer, Hide from Alt+Tab, Bar
              Row(
                children: [
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _TogglePill(
                            icon: LucideIcons.pin,
                            label: 'On Top',
                            isActive: alwaysOnTop,
                            accent: accent,
                            onTap: () {
                              ref
                                  .read(miniPlayerSettingsProvider.notifier)
                                  .setAlwaysOnTop(!alwaysOnTop);
                              WindowsTaskbarService.setAlwaysOnTop(!alwaysOnTop);
                            },
                          ),
                          const SizedBox(width: 6),
                          Tooltip(
                            message: 'Visualizer',
                            child: _TogglePill(
                              icon: LucideIcons.activity,
                              label: 'Visualizer',
                              isActive: visualizerEnabled,
                              accent: accent,
                              onTap: () {
                                ref
                                    .read(miniPlayerSettingsProvider.notifier)
                                    .setVisualizer(!visualizerEnabled);
                              },
                            ),
                          ),
                          const SizedBox(width: 6),
                          Tooltip(
                            message: 'Hide Mini Player from Alt+Tab & Taskbar',
                            child: _TogglePill(
                              icon: LucideIcons.eyeOff,
                              label: 'Hide',
                              isActive: hideFromTaskbar,
                              accent: accent,
                              onTap: () {
                                final next = !hideFromTaskbar;
                                ref
                                    .read(miniPlayerSettingsProvider.notifier)
                                    .setHideFromTaskbar(next);
                                WindowsTaskbarService
                                    .setHideFromTaskbarAndAltTab(next);
                              },
                            ),
                          ),
                          const SizedBox(width: 6),
                          Tooltip(
                            message: 'Show Progress Bar',
                            child: _TogglePill(
                              icon: LucideIcons.minus,
                              label: 'Bar',
                              isActive: showCornerProgressBar,
                              accent: accent,
                              onTap: () {
                                ref
                                    .read(miniPlayerSettingsProvider.notifier)
                                    .setShowCornerProgressBar(
                                      !showCornerProgressBar,
                                    );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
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

  @override
  Widget build(BuildContext context) {
    final isExpanded = _expandedView != _ExpandedView.none;
    ref.listen<({MiniPlayerToggleAction action, int seq})?>(
      miniPlayerPanelCommandProvider,
      (prev, next) {
        if (next == null || next.seq == prev?.seq || !mounted) return;
        if (next.action == MiniPlayerToggleAction.lyrics) {
          _toggleExpanded(_ExpandedView.lyrics);
        } else {
          _toggleExpanded(_ExpandedView.queue);
        }
      },
    );

    final song = ref.watch(playbackProvider.select((s) => s.currentSong));
    final volume = ref.watch(playbackProvider.select((s) => s.volume));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final settings = ref.watch(miniPlayerSettingsProvider);
    final accent = Theme.of(context).colorScheme.primary;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: VolumeScrollListener(
        onVolumeDelta: _onVolumeDelta,
        shouldIgnore: () => _isHoveringScrollableList,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) {
            if ((event.buttons & kSecondaryMouseButton) != 0) {
              setState(() {
                if (_showSnapOverlay || _showLyricsMenu) {
                  _showSnapOverlay = false;
                  _showLyricsMenu = false;
                } else if (_expandedView == _ExpandedView.lyrics) {
                  _showLyricsMenu = true;
                } else {
                  _showSnapOverlay = true;
                }
              });
            }
          },
          child: GestureDetector(
            onDoubleTap: () => ref.read(miniPlayerOverlayServiceProvider).exit(),
            onPanStart: (details) => windowManager.startDragging(),
            supportedDevices: const {
              PointerDeviceKind.mouse,
              PointerDeviceKind.touch,
              PointerDeviceKind.stylus,
              PointerDeviceKind.trackpad,
            },
            behavior: HitTestBehavior.translucent,
            child: SizedBox.expand(
            child: MouseRegion(
              onEnter: (_) => setState(() => _isHovered = true),
              onExit: (_) => setState(() => _isHovered = false),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: const Color(0xFF18181B).withValues(alpha: 0.95),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                    child: Stack(
                      children: [

                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              if (!isExpanded) {
                                final headerHeight = constraints.maxHeight >= 94.0
                                    ? 94.0
                                    : constraints.maxHeight.clamp(0.0, 94.0);
                                return Center(
                                  child: SizedBox(
                                    height: headerHeight,
                                    child: _buildHeaderRow(
                                      isPlaying,
                                      song,
                                      settings,
                                      accent,
                                      size: headerHeight,
                                    ),
                                  ),
                                );
                              }

                              final headerHeight = 94.0.clamp(0.0, constraints.maxHeight);
                              return Padding(
                                padding: const EdgeInsets.symmetric(vertical: 8),
                                child: Column(
                                  children: [
                                    SizedBox(
                                      height: headerHeight,
                                      child: _buildHeaderRow(
                                        isPlaying,
                                        song,
                                        settings,
                                        accent,
                                        size: headerHeight,
                                      ),
                                    ),
                                    Expanded(
                                      child: Padding(
                                        padding: const EdgeInsets.only(top: 8),
                                        child: Container(
                                          decoration: BoxDecoration(
                                            color: Colors.black.withValues(alpha: 0.35),
                                            borderRadius: BorderRadius.circular(12),
                                          ),
                                          child: MouseRegion(
                                            onEnter: (_) => setState(
                                              () => _isHoveringScrollableList = true,
                                            ),
                                            onExit: (_) => setState(
                                              () => _isHoveringScrollableList = false,
                                            ),
                                            child: AnimatedSwitcher(
                                              duration: const Duration(
                                                milliseconds: 200,
                                              ),
                                              transitionBuilder: (child, animation) =>
                                                  FadeTransition(opacity: animation, child: child),
                                              child:
                                                  _expandedView == _ExpandedView.queue
                                                  ? const _QueueDrawer(
                                                      key: ValueKey('queue'),
                                                    )
                                                  : const _LyricsDrawer(
                                                      key: ValueKey('lyrics'),
                                                    ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),

                      // Top Volume Scroll HUD Line (non-interactable feedback)
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: IgnorePointer(
                          child: AnimatedOpacity(
                            opacity: _showVolumeHud ? 1.0 : 0.0,
                            duration: const Duration(milliseconds: 200),
                            child: Container(
                              height: 2.5,
                              width: double.infinity,
                              color: Colors.white.withValues(alpha: 0.12),
                              child: FractionallySizedBox(
                                alignment: Alignment.centerLeft,
                                widthFactor: (volume).clamp(0.0, 1.0),
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: accent,
                                    boxShadow: [
                                      BoxShadow(
                                        color: accent.withValues(alpha: 0.7),
                                        blurRadius: 5,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),

                      // Border overlay (drawn on top of content so it does not inset the top volume bar)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.10),
                                width: 1.0,
                              ),
                            ),
                          ),
                        ),
                      ),

                      // Snap Menu Overlay
                      if (_showSnapOverlay) _buildSnapOverlay(),

                      // Lyrics Options Overlay
                      if (_showLyricsMenu)
                        Positioned.fill(
                          child: GestureDetector(
                            onTap: () => setState(() => _showLyricsMenu = false),
                            behavior: HitTestBehavior.opaque,
                            child: ColoredBox(
                              color: Colors.transparent,
                              child: Center(
                                child: MiniPlayerLyricsMenu(
                                  song: song,
                                  onClose: () =>
                                      setState(() => _showLyricsMenu = false),
                                  onOpenWindowOptions: () => setState(() {
                                    _showLyricsMenu = false;
                                    _showSnapOverlay = true;
                                  }),
                                  onScrollHoverChanged: (hovering) {
                                    if (_isHoveringScrollableList != hovering) {
                                      setState(
                                        () => _isHoveringScrollableList =
                                            hovering,
                                      );
                                    }
                                  },
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            ),
          ),
        ),
      ),
    ),
    );
  }

  Widget _buildHeaderRow(
    bool isPlaying,
    dynamic song,
    MiniPlayerSettingsState settings,
    Color accent, {
    double size = 94.0,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        // Album Art & Hover Window Controls
        _AlbumArtWithControls(
          songPath: song?.artPath,
          size: size,
        ),

        const SizedBox(width: 12),

        // Info / Controls Crossfade + Optional Bottom Progress Bar
        Expanded(
          child: Column(
            children: [
              Expanded(
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    // Visualizer (under title section)
                    if (settings.visualizerEnabled)
                      Positioned.fill(
                        child: AnimatedOpacity(
                          opacity: _isHovered ? 0.0 : 0.35,
                          duration: const Duration(milliseconds: 250),
                          child: ConsolidatedVisualizer(
                            barCount: 20,
                            horizontalPadding: 0.0,
                            maxHeightFraction: 1.0,
                            fixedGap: 2.0,
                            minBarHeight: 1.5,
                            opacity: 1.0,
                            fadeOutDuration: const Duration(milliseconds: 350),
                            isPlaying: isPlaying,
                            accent: accent,
                          ),
                        ),
                      ),

                    // Title & Artist (Visible when NOT hovered)
                    AnimatedOpacity(
                      opacity: _isHovered ? 0.0 : 1.0,
                      duration: const Duration(milliseconds: 300),
                      child: IgnorePointer(
                        ignoring: _isHovered,
                        child: Container(
                          alignment: Alignment.centerLeft,
                          padding: const EdgeInsets.only(right: 4),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                song?.title ?? "No track",
                                style: AppFonts.jostStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                  color: Colors.white,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                song?.artist ?? "Unknown artist",
                                style: AppFonts.jostStyle(
                                  fontSize: 13,
                                  color: Colors.white.withValues(alpha: 0.6),
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                    // 2-Row Controls (Visible WHEN hovered)
                    AnimatedOpacity(
                      opacity: _isHovered ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 300),
                      child: IgnorePointer(
                        ignoring: !_isHovered,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            // 3 at the top
                            const _TopPlaybackControls(width: 48, height: 32),
                            const SizedBox(height: 6),
                            // 4 at the bottom
                            _BottomUtilControls(
                              width: 38,
                              height: 28,
                              expandedView: _expandedView,
                              onToggleExpanded: _toggleExpanded,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (settings.showCornerProgressBar) ...[
                const SizedBox(height: 2),
                _CornerProgressBar(accent: accent),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

// ─── Sub-widgets ─────────────────────────────────────────────────────────────

class _SnapBtn extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  const _SnapBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(7),
          ),
          child: Icon(icon, color: Colors.white70, size: 14),
        ),
      ),
    );
  }
}

class _ActionIconBtn extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final Color? hoverColor;
  final VoidCallback onTap;

  const _ActionIconBtn({
    required this.icon,
    required this.tooltip,
    this.hoverColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          hoverColor: hoverColor ?? Colors.white.withValues(alpha: 0.15),
          child: Container(
            width: 26,
            height: 26,
            alignment: Alignment.center,
            child: Icon(icon, size: 13, color: Colors.white70),
          ),
        ),
      ),
    );
  }
}

class _TopPlaybackControls extends ConsumerWidget {
  final double width;
  final double height;
  const _TopPlaybackControls({required this.width, required this.height});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final colorScheme = Theme.of(context).colorScheme;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        PremiumSection(
          heroTag: "mini_corner_prev_$width",
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(32),
            bottomLeft: Radius.circular(32),
            topRight: Radius.circular(8),
            bottomRight: Radius.circular(8),
          ),
          width: width,
          height: height,
          showShadow: false,
          useBlur: true,
          forceNoBlur: true,
          useExpanded: false,
          onTap: () => ref.read(playbackProvider.notifier).skipPrevious(),
          child: SvgPicture.asset(
            AppIcons.prev,
            colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
            width: height * 0.4,
            height: height * 0.4,
          ),
        ),
        const SizedBox(width: 4),
        PremiumSection(
          heroTag: "mini_corner_play_pause_$width",
          borderRadius: BorderRadius.circular(12),
          width: width,
          height: height,
          showShadow: false,
          useBlur: true,
          forceNoBlur: true,
          animate: true,
          useExpanded: false,
          backgroundColor: isPlaying ? null : colorScheme.primary,
          onTap: () => ref.read(playbackProvider.notifier).togglePlay(),
          child: AnimatedScale(
            scale: 1.0,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutBack,
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: isPlaying ? 1.0 : 0.0),
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeInOutCubic,
              builder: (context, value, child) {
                return AnimatedIcon(
                  icon: AnimatedIcons.play_pause,
                  progress: AlwaysStoppedAnimation(value),
                  color: isPlaying
                      ? Colors.white
                      : HSLColor.fromColor(
                          colorScheme.primary,
                        ).withLightness(0.15).toColor(),
                  size: height * 0.55,
                );
              },
            ),
          ),
        ),
        const SizedBox(width: 4),
        PremiumSection(
          heroTag: "mini_corner_next_$width",
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(8),
            bottomLeft: Radius.circular(8),
            topRight: Radius.circular(32),
            bottomRight: Radius.circular(32),
          ),
          width: width,
          height: height,
          showShadow: false,
          useBlur: true,
          forceNoBlur: true,
          useExpanded: false,
          onTap: () => ref.read(playbackProvider.notifier).skipNext(),
          child: SvgPicture.asset(
            AppIcons.next,
            colorFilter: const ColorFilter.mode(Colors.white, BlendMode.srcIn),
            width: height * 0.4,
            height: height * 0.4,
          ),
        ),
      ],
    );
  }
}

class _BottomUtilControls extends ConsumerWidget {
  final double width;
  final double height;
  final _ExpandedView expandedView;
  final Function(_ExpandedView) onToggleExpanded;

  const _BottomUtilControls({
    required this.width,
    required this.height,
    required this.expandedView,
    required this.onToggleExpanded,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isShuffle = ref.watch(playbackProvider.select((s) => s.isShuffle));
    final repeatMode = ref.watch(playbackProvider.select((s) => s.repeatMode));
    final colorScheme = Theme.of(context).colorScheme;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Shuffle
        PremiumSection(
          heroTag: "mini_corner_shuffle_$width",
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(26),
            bottomLeft: Radius.circular(26),
            topRight: Radius.circular(12),
            bottomRight: Radius.circular(12),
          ),
          width: width,
          height: height,
          showShadow: false,
          useBlur: true,
          forceNoBlur: true,
          useExpanded: false,
          backgroundColor: isShuffle
              ? colorScheme.primary.withValues(alpha: 0.2)
              : null,
          onTap: () => ref.read(playbackProvider.notifier).toggleShuffle(),
          child: Icon(
            LucideIcons.shuffle,
            size: height * 0.5,
            color: isShuffle ? colorScheme.primary : Colors.white70,
          ),
        ),
        const SizedBox(width: 4),

        // Repeat
        PremiumSection(
          heroTag: "mini_corner_repeat_$width",
          borderRadius: BorderRadius.circular(12),
          width: width,
          height: height,
          showShadow: false,
          useBlur: true,
          forceNoBlur: true,
          useExpanded: false,
          backgroundColor: repeatMode != RepeatMode.off
              ? colorScheme.primary.withValues(alpha: 0.2)
              : null,
          onTap: () => ref.read(playbackProvider.notifier).nextRepeatMode(),
          child: Icon(
            repeatMode == RepeatMode.one
                ? LucideIcons.repeat1
                : LucideIcons.repeat,
            size: height * 0.5,
            color: repeatMode != RepeatMode.off
                ? colorScheme.primary
                : Colors.white70,
          ),
        ),
        const SizedBox(width: 4),

        // Lyrics
        PremiumSection(
          heroTag: "mini_corner_lyrics_$width",
          borderRadius: BorderRadius.circular(12),
          width: width,
          height: height,
          showShadow: false,
          useBlur: true,
          forceNoBlur: true,
          useExpanded: false,
          backgroundColor: expandedView == _ExpandedView.lyrics
              ? colorScheme.primary.withValues(alpha: 0.2)
              : null,
          onTap: () => onToggleExpanded(_ExpandedView.lyrics),
          child: Icon(
            LucideIcons.mic2,
            size: height * 0.5,
            color: expandedView == _ExpandedView.lyrics
                ? colorScheme.primary
                : Colors.white70,
          ),
        ),
        const SizedBox(width: 4),

        // Queue
        PremiumSection(
          heroTag: "mini_corner_queue_$width",
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(12),
            bottomLeft: Radius.circular(12),
            topRight: Radius.circular(26),
            bottomRight: Radius.circular(26),
          ),
          width: width,
          height: height,
          showShadow: false,
          useBlur: true,
          forceNoBlur: true,
          useExpanded: false,
          backgroundColor: expandedView == _ExpandedView.queue
              ? colorScheme.primary.withValues(alpha: 0.2)
              : null,
          onTap: () => onToggleExpanded(_ExpandedView.queue),
          child: Icon(
            LucideIcons.listMusic,
            size: height * 0.5,
            color: expandedView == _ExpandedView.queue
                ? colorScheme.primary
                : Colors.white70,
          ),
        ),
      ],
    );
  }
}

class _AlbumArtWithControls extends ConsumerStatefulWidget {
  final String? songPath;
  final double size;
  const _AlbumArtWithControls({this.songPath, this.size = 94.0});

  @override
  ConsumerState<_AlbumArtWithControls> createState() =>
      _AlbumArtWithControlsState();
}

class _AlbumArtWithControlsState extends ConsumerState<_AlbumArtWithControls> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Container(
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: Colors.white10,
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (widget.songPath != null && widget.songPath!.isNotEmpty)
              OptimizedImage(
                imagePath: widget.songPath!,
                width: widget.size,
                height: widget.size,
                fit: BoxFit.cover,
              )
            else
              Center(
                child: Icon(
                  LucideIcons.disc,
                  size: (widget.size * 0.38).clamp(20.0, 36.0),
                  color: Colors.white24,
                ),
              ),

            AnimatedOpacity(
              opacity: _hover ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 200),
              child: Container(
                color: Colors.black.withValues(alpha: 0.55),
                child: Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _WindowBtn(
                        icon: LucideIcons.square,
                        tooltip: 'Restore Main Player',
                        onTap: () =>
                            ref.read(miniPlayerOverlayServiceProvider).exit(),
                      ),
                      const SizedBox(width: 4),
                      _WindowBtn(
                        icon: LucideIcons.x,
                        tooltip: 'Close (Shift+Click to quit)',
                        hoverColor: Colors.red.withValues(alpha: 0.8),
                        onTap: () =>
                            SystemTrayService.instance.requestWindowClose(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WindowBtn extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;
  final Color? hoverColor;
  final String? tooltip;

  const _WindowBtn({
    required this.icon,
    required this.onTap,
    this.hoverColor,
    this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 32,
      height: 32,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          hoverColor: hoverColor ?? Colors.white.withValues(alpha: 0.15),
          child: Tooltip(
            message: tooltip ?? '',
            child: Center(child: Icon(icon, size: 16, color: Colors.white)),
          ),
        ),
      ),
    );
  }
}

class _TogglePill extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool isActive;
  final Color accent;
  final VoidCallback onTap;

  const _TogglePill({
    required this.icon,
    required this.label,
    required this.isActive,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        decoration: BoxDecoration(
          color: isActive
              ? accent.withValues(alpha: 0.18)
              : Colors.white.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: isActive ? accent.withValues(alpha: 0.4) : Colors.white12,
            width: 0.8,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 11, color: isActive ? accent : Colors.white60),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: isActive ? accent : Colors.white70,
                fontSize: 10.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QueueDrawer extends ConsumerStatefulWidget {
  const _QueueDrawer({super.key});

  @override
  ConsumerState<_QueueDrawer> createState() => _QueueDrawerState();
}

class _QueueDrawerState extends ConsumerState<_QueueDrawer> {
  bool _isCompact = false;
  late final ScrollController _scrollController;
  int _lastScrolledIdx = -1;

  @override
  void initState() {
    super.initState();
    final currentPath = ref.read(playbackProvider).currentSong?.path;
    final queue = ref.read(playbackProvider).queue;
    final showPlayed = ref.read(settingsProvider).showPlayedSongsInQueue;
    final idx = queue.indexWhere((s) => s.path == currentPath);
    double initialOffset = 0.0;
    if (idx >= 0) {
      final targetIndex = (showPlayed || idx == -1) ? idx : 0;
      final double itemHeight = _isCompact ? 26.0 : 50.0;
      initialOffset = (targetIndex * itemHeight - 150.0 + itemHeight / 2)
          .clamp(0.0, double.infinity);
    }
    _scrollController = ScrollController(initialScrollOffset: initialOffset);
    _lastScrolledIdx = idx;
  }

  void _scrollToCurrent() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final currentPath = ref.read(playbackProvider).currentSong?.path;
      final queue = ref.read(playbackProvider).queue;
      final showPlayed = ref.read(settingsProvider).showPlayedSongsInQueue;
      final idx = queue.indexWhere((s) => s.path == currentPath);
      if (idx == -1) return;

      final targetIndex = (showPlayed || idx == -1) ? idx : 0;

      final double itemHeight = _isCompact ? 26.0 : 50.0;
      final max = _scrollController.position.maxScrollExtent;
      final viewport = _scrollController.position.viewportDimension;
      final target = (targetIndex * itemHeight - viewport / 2 + itemHeight / 2)
          .clamp(0.0, max);
      _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final queue = ref.watch(playbackProvider.select((s) => s.queue));
    final currentSong = ref.watch(
      playbackProvider.select((s) => s.currentSong),
    );
    final currentPath = currentSong?.path;
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final accent = Theme.of(context).colorScheme.primary;

    final showPlayed = ref.watch(
      settingsProvider.select((s) => s.showPlayedSongsInQueue),
    );
    final idx = queue.indexWhere((s) => s.path == currentPath);
    final displayed = (idx == -1 || showPlayed) ? queue : queue.sublist(idx);

    // Auto-scroll to current song only when panel first opens
    if (idx >= 0 && _lastScrolledIdx == -1) {
      _lastScrolledIdx = idx;
      _scrollToCurrent();
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                'Queue',
                style: AppFonts.jostStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: () {
                  setState(() => _isCompact = !_isCompact);
                  _scrollToCurrent();
                },
                behavior: HitTestBehavior.opaque,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    color: _isCompact
                        ? accent.withValues(alpha: 0.18)
                        : Colors.white.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(
                      color: _isCompact
                          ? accent.withValues(alpha: 0.4)
                          : Colors.white12,
                      width: 0.8,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _isCompact ? LucideIcons.list : LucideIcons.layoutList,
                        size: 10,
                        color: _isCompact ? accent : Colors.white70,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        _isCompact ? 'Compact' : 'Normal',
                        style: TextStyle(
                          color: _isCompact ? accent : Colors.white70,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Stack(
              children: [
                Positioned.fill(
                  child: ReorderableListView.builder(
                    itemExtent: _isCompact ? 26.0 : 50.0,
                    scrollController: _scrollController,
                    buildDefaultDragHandles: false,
                    padding: const EdgeInsets.only(right: 4, bottom: 38),
              onReorder: (oldI, newI) {
                final curDisp = showPlayed ? idx : 0;
                // Block dragging the current song
                if (idx != -1 && oldI == curDisp) return;
                if (newI > oldI) newI -= 1;
                // When played songs are hidden, don't allow dropping above current
                if (!showPlayed && idx != -1 && newI <= curDisp) {
                  newI = curDisp + 1;
                }
                if (oldI == newI) return;
                final int oldOrig;
                final int newOrig;
                if (showPlayed || idx == -1) {
                  oldOrig = oldI;
                  newOrig = newI;
                } else {
                  oldOrig = oldI + idx;
                  newOrig = newI + idx;
                }
                ref
                    .read(playbackProvider.notifier)
                    .reorderQueueDirect(oldOrig, newOrig);
              },
              proxyDecorator: (child, index, animation) =>
                  Material(color: Colors.transparent, child: child),
              itemCount: displayed.length,
              itemBuilder: (context, i) {
                final song = displayed[i];
                final isCurrent = song.path == currentPath;
                final originalIndex = (showPlayed || idx == -1) ? i : (i + idx);
                final isPlayed = idx != -1 && originalIndex < idx;
                final isDraggable = !isCurrent;

                return SizedBox(
                  key: ValueKey('crnq_${song.path}_$i'),
                  height: _isCompact ? 26.0 : 50.0,
                  child: Opacity(
                    opacity: isPlayed ? 0.38 : 1.0,
                    child: GestureDetector(
                      onTap: () {
                        if (originalIndex != -1) {
                          ref
                              .read(playbackProvider.notifier)
                              .playAtIndex(originalIndex);
                        }
                      },
                      child: _isCompact
                          ? Container(
                              margin: const EdgeInsets.only(bottom: 2),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: isCurrent
                                    ? accent.withValues(alpha: 0.14)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    isCurrent
                                        ? LucideIcons.disc
                                        : LucideIcons.music,
                                    size: 11,
                                    color: isCurrent ? accent : Colors.white38,
                                  ),
                                  const SizedBox(width: 7),
                                  Expanded(
                                    child: RichText(
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      text: TextSpan(
                                        children: [
                                          TextSpan(
                                            text: song.title ?? "Unknown Title",
                                            style: TextStyle(
                                              color: isCurrent
                                                  ? accent
                                                  : Colors.white.withValues(
                                                      alpha: 0.9,
                                                    ),
                                              fontSize: 11,
                                              fontWeight: isCurrent
                                                  ? FontWeight.w600
                                                  : FontWeight.w400,
                                            ),
                                          ),
                                          if (song.artist != null &&
                                              song.artist!.isNotEmpty) ...[
                                            TextSpan(
                                              text: "  •  ${song.artist!}",
                                              style: TextStyle(
                                                color: isCurrent
                                                    ? accent.withValues(
                                                        alpha: 0.75,
                                                      )
                                                    : Colors.white38,
                                                fontSize: 10,
                                                fontWeight: FontWeight.normal,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                  if (isCurrent) ...[
                                    const SizedBox(width: 6),
                                    isPlaying
                                        ? Image.asset(
                                            'assets/icons/Playing.gif',
                                            width: 13,
                                            height: 13,
                                            color: accent,
                                          )
                                        : Icon(
                                            LucideIcons.pause,
                                            size: 11,
                                            color: accent.withValues(
                                              alpha: 0.8,
                                            ),
                                          ),
                                  ],
                                  if (isDraggable)
                                    ReorderableDragStartListener(
                                      index: i,
                                      child: Padding(
                                        padding: const EdgeInsets.only(left: 4),
                                        child: Icon(
                                          LucideIcons.gripVertical,
                                          size: 12,
                                          color: Colors.white24,
                                        ),
                                      ),
                                    )
                                  else
                                    const SizedBox(width: 16),
                                ],
                              ),
                            )
                          : Container(
                              margin: const EdgeInsets.only(bottom: 4),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 3.5,
                              ),
                              decoration: BoxDecoration(
                                color: isCurrent
                                    ? accent.withValues(alpha: 0.15)
                                    : Colors.transparent,
                                border: isCurrent
                                    ? Border.all(
                                        color: accent.withValues(alpha: 0.35),
                                      )
                                    : null,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                children: [
                                  ClipRRect(
                                    borderRadius: BorderRadius.circular(6),
                                    child: Container(
                                      width: 32,
                                      height: 32,
                                      color: Colors.white10,
                                      child:
                                          song.artPath != null &&
                                              song.artPath!.isNotEmpty
                                          ? OptimizedImage(
                                              imagePath: song.artPath!,
                                              width: 32,
                                              height: 32,
                                              cacheWidth: 64,
                                              cacheHeight: 64,
                                            )
                                          : const Icon(
                                              LucideIcons.music,
                                              size: 14,
                                              color: Colors.white38,
                                            ),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          song.title ?? "Unknown",
                                          style: TextStyle(
                                            color: isCurrent
                                                ? accent
                                                : Colors.white.withValues(
                                                    alpha: 0.9,
                                                  ),
                                            fontSize: 12,
                                            fontWeight: isCurrent
                                                ? FontWeight.w600
                                                : FontWeight.normal,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                        if (song.artist != null &&
                                            song.artist!.isNotEmpty)
                                          Text(
                                            song.artist!,
                                            style: TextStyle(
                                              color: isCurrent
                                                  ? accent.withValues(
                                                      alpha: 0.7,
                                                    )
                                                  : Colors.white38,
                                              fontSize: 10,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                      ],
                                    ),
                                  ),
                                  if (isCurrent) ...[
                                    const SizedBox(width: 6),
                                    isPlaying
                                        ? Image.asset(
                                            'assets/icons/Playing.gif',
                                            width: 14,
                                            height: 14,
                                            color: accent,
                                          )
                                        : Icon(
                                            LucideIcons.pause,
                                            size: 13,
                                            color: accent.withValues(
                                              alpha: 0.8,
                                            ),
                                          ),
                                  ],
                                  if (isDraggable)
                                    ReorderableDragStartListener(
                                      index: i,
                                      child: Padding(
                                        padding: const EdgeInsets.only(left: 4),
                                        child: Icon(
                                          LucideIcons.gripVertical,
                                          size: 14,
                                          color: Colors.white24,
                                        ),
                                      ),
                                    )
                                  else
                                    const SizedBox(width: 18),
                                ],
                              ),
                            ),
                    ),
                  ),
                );
              },
                  ),
                ),
                if (queue.isNotEmpty)
                  Positioned(
                    bottom: 4,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: GestureDetector(
                        onTap: _scrollToCurrent,
                        behavior: HitTestBehavior.opaque,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1E1E22).withValues(alpha: 0.94),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.14),
                              width: 0.8,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.35),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '${idx >= 0 ? idx + 1 : 1} / ${queue.length}',
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w500,
                                  fontFamily: 'monospace',
                                ),
                              ),
                              const SizedBox(width: 7),
                              Container(width: 1, height: 9, color: Colors.white24),
                              const SizedBox(width: 7),
                              Tooltip(
                                message: 'Jump to current song',
                                child: Icon(
                                  LucideIcons.locateFixed,
                                  size: 12,
                                  color: accent,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LyricsDrawer extends ConsumerStatefulWidget {
  const _LyricsDrawer({super.key});

  @override
  ConsumerState<_LyricsDrawer> createState() => _LyricsDrawerState();
}

class _LyricsDrawerState extends ConsumerState<_LyricsDrawer> {
  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _lineKeys = {};
  int _lastActiveIndex = -1;
  int _activeIndex = -1;
  bool _needsInitialSync = true;
  Timer? _scrollTimer;

  @override
  void dispose() {
    _scrollTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToActive({bool animate = true}) {
    scrollMiniPlayerLyricToActive(
      scrollController: _scrollController,
      lineKeys: _lineKeys,
      targetIndex: _activeIndex,
      animate: animate,
      isMounted: () => mounted,
    );
  }

  void _scheduleScrollToActive() {
    _scrollTimer?.cancel();
    _scrollTimer = Timer(const Duration(milliseconds: 60), () {
      if (!mounted) return;
      _scrollToActive(animate: true);
    });
  }

  List<dynamic>? _lastParsedLines;

  @override
  Widget build(BuildContext context) {
    final lyricsState = ref.watch(lyricsProvider);
    if (!identical(lyricsState.parsedLines, _lastParsedLines)) {
      _lastParsedLines = lyricsState.parsedLines;
      _lineKeys.clear();
      _needsInitialSync = true;
      _lastActiveIndex = -1;
    }
    if (lyricsState.isLoading) {
      _needsInitialSync = true;
    }
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final posMs = ref.watch(
      playbackProvider.select((s) => s.position.inMilliseconds),
    );

    if (lyricsState.isLoading) {
      return const Center(
        child: CircularProgressIndicator(
          color: Colors.white54,
          strokeWidth: 2.5,
        ),
      );
    }
    if (lyricsState.parsedLines.isEmpty) {
      return Center(
        child: Text(
          'No lyrics found',
          style: AppFonts.jostStyle(color: Colors.white54, fontSize: 13),
        ),
      );
    }

    final lines = lyricsState.parsedLines;
    int idx = lines.indexWhere((l) => l.startTime.inMilliseconds > posMs) - 1;
    if (idx < -1) idx = lines.length - 1;
    if (idx == -1) idx = 0;

    _activeIndex = idx;
    if (_needsInitialSync) {
      _needsInitialSync = false;
      _lastActiveIndex = idx;
      _scrollTimer?.cancel();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _scrollToActive(animate: false);
      });
    } else if (idx != _lastActiveIndex) {
      _lastActiveIndex = idx;
      _scheduleScrollToActive();
    }

    final settings = ref.watch(settingsProvider);
    final uniformFontSize = settings.uniformLyricsFontSize;
    final alignmentString = settings.lyricsAlignment;
    final syncMode = LyricsSyncMode.fromSetting(settings.lyricsSyncStyle);
    final position = Duration(milliseconds: posMs);

    final textAlign = alignmentString == 'left'
        ? TextAlign.left
        : alignmentString == 'right'
        ? TextAlign.right
        : TextAlign.center;

    final lineAlignment = alignmentString == 'left'
        ? Alignment.centerLeft
        : alignmentString == 'right'
        ? Alignment.centerRight
        : Alignment.center;

    final primaryColor = Theme.of(context).colorScheme.primary;

    return ScrollConfiguration(
      behavior: const ScrollBehavior().copyWith(scrollbars: false),
      child: ListView.builder(
        controller: _scrollController,
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 100),
        itemCount: lines.length,
        itemBuilder: (context, i) {
          final line = lines[i];
          final isCurrent = i == idx;
          final isPast = i < idx;
          final isInstrumental = line.isInstrumental;
          final lineKey = _lineKeys.putIfAbsent(i, () => GlobalKey());

          final currentStyle = AppFonts.jostStyle(
            color: isCurrent
                ? Colors.white
                : (isPast
                    ? Colors.white.withValues(alpha: 0.20)
                    : Colors.white.withValues(alpha: 0.35)),
            fontSize: uniformFontSize
                ? (isInstrumental ? 18.0 : 16.0)
                : (isCurrent
                    ? (isInstrumental ? 22.0 : 18.5)
                    : (isInstrumental ? 16.0 : 14.5)),
            fontWeight: isCurrent
                ? FontWeight.w700
                : FontWeight.w400,
            height: 1.35,
            shadows: isCurrent
                ? [
                    Shadow(
                      color: primaryColor.withValues(alpha: 0.35),
                      blurRadius: 16,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          );

          final lineContent = MiniPlayerLyricLineContent(
            line: line,
            isCurrent: isCurrent,
            isPast: isPast,
            isPlaying: isPlaying,
            position: position,
            syncMode: syncMode,
            style: currentStyle,
            primaryColor: primaryColor,
            textAlign: textAlign,
          );

          return KeyedSubtree(
            key: lineKey,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () {
                    ref.read(playbackProvider.notifier).seek(line.startTime);
                  },
                  child: Container(
                    alignment: lineAlignment,
                    width: double.infinity,
                    child: AnimatedDefaultTextStyle(
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeOutCubic,
                      textAlign: textAlign,
                      style: currentStyle,
                      child: lineContent,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _CornerProgressBar extends ConsumerWidget {
  final Color accent;
  const _CornerProgressBar({required this.accent});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final position = ref.watch(playbackProvider.select((s) => s.position));
    final duration = ref.watch(playbackProvider.select((s) => s.duration));
    final total = duration.inMilliseconds.toDouble();
    final ms = position.inMilliseconds.toDouble();
    final pct = total > 0 ? (ms / total).clamp(0.0, 1.0) : 0.0;

    void seekAt(double dx, double maxWidth) {
      if (total <= 0 || maxWidth <= 0) return;
      final clamped = dx.clamp(0.0, maxWidth);
      final targetMs = ((clamped / maxWidth) * total).toInt();
      ref
          .read(playbackProvider.notifier)
          .seek(Duration(milliseconds: targetMs));
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => seekAt(d.localPosition.dx, constraints.maxWidth),
          onPanStart: (_) =>
              ref.read(playbackProvider.notifier).startScrubbing(),
          onPanUpdate: (d) => seekAt(d.localPosition.dx, constraints.maxWidth),
          onPanEnd: (_) =>
              ref.read(playbackProvider.notifier).stopScrubbing(),
          child: Container(
            height: 10,
            alignment: Alignment.center,
            child: Container(
              height: 3.5,
              width: double.infinity,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(2),
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: pct,
                  child: Container(
                    decoration: BoxDecoration(
                      color: accent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
