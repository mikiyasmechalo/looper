import 'dart:async';
import 'dart:io';
import 'package:looper_player/core/app_fonts.dart';
import 'package:looper_player/core/ui_utils.dart';
import 'package:looper_player/core/app_icons.dart';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:looper_player/ui/widgets/app_loading_indicator.dart';
import 'package:looper_player/ui/widgets/color_maper.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:animations/animations.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:window_manager/window_manager.dart';
import '../widgets/player_bar.dart';
import '../widgets/expanded_player.dart';
import 'package:looper_player/features/library/presentation/library_notifier.dart';
import 'package:looper_player/features/library/presentation/songs_list.dart';
import 'package:looper_player/features/library/presentation/library_grids.dart';
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/ui/screens/home_dashboard.dart';
import 'package:looper_player/features/playlists/presentation/playlist_view.dart';
import 'package:looper_player/features/search/presentation/search_view.dart';
import 'package:looper_player/core/navigation_provider.dart';
import 'package:looper_player/features/library/presentation/smart_views.dart';
import 'package:looper_player/ui/screens/settings_view.dart';
import 'package:looper_player/ui/screens/welcome_screen.dart';
import 'package:looper_player/ui/widgets/folder_picker_helper.dart';
import 'package:looper_player/features/analyze/presentation/screens/looper_analyze_view.dart';

import 'package:looper_player/ui/widgets/collection_detail_view.dart';
import 'package:looper_player/features/playback/presentation/lyrics_view.dart';
import 'package:looper_player/features/playback/presentation/playback_notifier.dart';
import 'package:looper_player/features/playback/presentation/lyrics_notifier.dart';
import 'package:looper_player/features/library/presentation/queue_view.dart';
import 'package:looper_player/features/settings/presentation/settings_notifier.dart';
import 'package:looper_player/features/settings/presentation/widgets/battery_saver_tiles.dart';
import 'package:looper_player/core/providers.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:looper_player/l10n/app_localizations.dart';
import '../widgets/global_search_bar.dart';
import 'package:looper_player/features/playback/presentation/widgets/overlay_lyrics_widget.dart';
import 'package:looper_player/core/update_service.dart';
import 'package:looper_player/core/memory_service.dart';

import '../widgets/empty_library_view.dart';
import 'package:looper_player/ui/widgets/header_button.dart';
import 'package:looper_player/features/library/presentation/folder_browser_view.dart';
import 'package:looper_player/ui/widgets/mini_player_standard.dart';
import 'package:looper_player/ui/widgets/mini_player_corner_widget.dart';
import 'package:looper_player/core/single_instance_service.dart';
import 'package:looper_player/core/window_state_service.dart';
import 'package:looper_player/core/global_hotkeys_service.dart';
import 'package:looper_player/core/windows_taskbar_service.dart';
import 'package:looper_player/features/playback/presentation/mini_player_overlay_service.dart';
import 'package:looper_player/ui/widgets/sidebar_setup_dialog.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  bool _isDraggingOver = false;
  bool _isSidebarSetupDialogOpen = false;
  Timer? _enqueueToastTimer;
  int _pendingEnqueueCount = 0;

  void _showEnqueueToast(int count) {
    _pendingEnqueueCount += count;
    _enqueueToastTimer?.cancel();
    _enqueueToastTimer = Timer(const Duration(milliseconds: 250), () {
      if (!mounted || _pendingEnqueueCount <= 0) return;
      final total = _pendingEnqueueCount;
      _pendingEnqueueCount = 0;
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            total == 1
                ? 'Added 1 song to queue'
                : 'Added $total songs to queue',
          ),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
    });
  }

  @override
  void dispose() {
    _enqueueToastTimer?.cancel();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();

    // Register listener for runtime file associations & context menu actions
    SingleInstanceService.setListener((action, files) {
      if (!mounted || files.isEmpty) return;
      final notifier = ref.read(playbackProvider.notifier);
      if (action == 'enqueue') {
        notifier.enqueueFromFiles(files);
        _showEnqueueToast(files.length);
      } else {
        notifier.playFromFiles(files);
        if (files.length > 1) {
          _showEnqueueToast(files.length);
        }
      }
    });

    // Trigger library scan for saved folders on startup
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // Wait for settings to load from DB
      await ref.read(settingsProvider.notifier).initialization;
      final settings = ref.read(settingsProvider);

      // Initialize System-Wide Global Hotkeys (Desktop)
      await ref.read(globalHotkeysServiceProvider).init();

      // Initialize Windows Taskbar Thumbnail Toolbar Controls
      ref.read(windowsTaskbarServiceProvider).init();

      // Check for application updates on GitHub
      UpdateService.checkForUpdates(ref: ref, context: context);

      // Release transient startup memory early and start background periodic sweep
      Future.delayed(const Duration(milliseconds: 1500), () {
        MemoryService.trimWorkingSet();
      });
      Future.delayed(const Duration(seconds: 4), () {
        MemoryService.trimWorkingSet();
        MemoryService.startPeriodicTrimming();
      });

      // Handle CLI / Startup arguments (e.g. Open With, Add to Queue)
      final startupArgs = ref.read(startupArgsProvider);
      final parsed = SingleInstanceService.parseArgs(startupArgs);
      final List<String> files = List<String>.from(parsed['files'] as List);
      final String action = parsed['action'] as String;

      if (files.isNotEmpty) {
        final notifier = ref.read(playbackProvider.notifier);
        if (action == 'enqueue') {
          await notifier.enqueueFromFiles(files);
        } else {
          await notifier.playFromFile(files.first);
          if (files.length > 1) {
            await notifier.enqueueFromFiles(files.sublist(1));
          }
        }
        if (settings.libraryFolders.isNotEmpty) {
          ref
              .read(libraryProvider.notifier)
              .scanSavedFolders(showVisualIndicator: false);
        }
        return;
      }

      // Always trigger background scan for saved/discovered folders on startup
      ref
          .read(libraryProvider.notifier)
          .scanSavedFolders(showVisualIndicator: false);
    });
  }

  @override
  Widget build(BuildContext context) {
    WindowStateService.instance.attach(ref);

    final library = ref.watch(libraryProvider);
    final nav = ref.watch(appNavigationProvider);
    final currentSongArtPath = ref.watch(
      playbackProvider.select((s) => s.currentSong?.artPath),
    );
    final settings = ref.watch(settingsProvider);
    final isDynamic = settings.enableDynamicTheming;
    final l10n = AppLocalizations.of(context)!;

    // Ensure lyrics pre-fetching is active
    ref.watch(lyricsProvider);

    final lyricsOnly =
        ref.watch(lyricsFullscreenProvider) && nav.activeItem == NavItem.lyrics;
    ref.listen(appNavigationProvider.select((n) => n.activeItem), (_, item) {
      if (item != NavItem.lyrics) {
        ref.read(lyricsFullscreenProvider.notifier).set(false);
      }
    });

    final isSetupComplete = ref.watch(welcomeBypassedProvider);
    final bool showWelcome = !isSetupComplete;

    void checkAndShowSidebarSetup() {
      if (_isSidebarSetupDialogOpen ||
          settings.hasCompletedSidebarSetup ||
          showWelcome ||
          library.songs.isEmpty ||
          library.isScanning) {
        return;
      }
      _isSidebarSetupDialogOpen = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (mounted) {
          await SidebarSetupDialog.show(context);
          _isSidebarSetupDialogOpen = false;
        }
      });
    }

    ref.listen(libraryProvider.select((l) => l.isScanning), (prev, isScanning) {
      if (prev == true && isScanning == false) {
        checkAndShowSidebarSetup();
      }
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      checkAndShowSidebarSetup();
    });

    // Only below this width does the sidebar collapse into a drawer; above it
    // it always stays visible (just with reduced padding when compact).
    final bool isNarrow = MediaQuery.of(context).size.width < 560;

    final isOverlayMode = ref.watch(overlayModeProvider);

    if (isOverlayMode) {
      return const Scaffold(
        backgroundColor: Colors.transparent,
        body: OverlayLyricsWidget(),
      );
    }

    final miniPlayerMode = ref.watch(miniPlayerModeProvider);
    if (miniPlayerMode == MiniPlayerMode.miniPlayer) {
      return const Scaffold(
        backgroundColor: Colors.transparent,
        body: StandardMiniPlayer(),
      );
    }
    if (miniPlayerMode == MiniPlayerMode.cornerWidget) {
      return const Scaffold(
        backgroundColor: Colors.transparent,
        body: CornerWidgetPlayer(),
      );
    }

    final bool hasBgLayer =
        settings.enableDynamicTheming || settings.keepBackgroundGradient;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      drawer: isNarrow
          ? Drawer(
              child: Container(
                color: Theme.of(context).colorScheme.surface,
                child: Sidebar(l10n: l10n, isDrawer: true),
              ),
            )
          : null,
      body: DropTarget(
        onDragEntered: (detail) {
          setState(() => _isDraggingOver = true);
        },
        onDragExited: (detail) {
          setState(() => _isDraggingOver = false);
        },
        onDragDone: (detail) async {
          setState(() => _isDraggingOver = false);
          final rawPaths = detail.files.map((f) => f.path).toList();
          final supportedExtensions = {
            '.mp3', '.flac', '.wav', '.m4a', '.ogg', '.opus',
            '.aac', '.alac', '.wma', '.aiff', '.ape',
          };
          final audioPaths = rawPaths.where((p) {
            final lower = p.toLowerCase();
            return supportedExtensions.any((ext) => lower.endsWith(ext));
          }).toList();

          if (audioPaths.isEmpty) return;

          final notifier = ref.read(playbackProvider.notifier);
          if (audioPaths.length == 1) {
            await notifier.playFromFile(audioPaths.first);
          } else {
            await notifier.playFromFiles(audioPaths);
          }
        },
        child: SafeArea(
          child: Stack(
            fit: StackFit.expand,
            children: [
            // Solid Base Layer to guarantee 100% opacity against the OS desktop
            Positioned.fill(
              child: ColoredBox(
                color: Theme.of(context).scaffoldBackgroundColor,
              ),
            ),

            // Global Background Art / persistent gradient
            if (!showWelcome && !nav.isPlayerExpanded) ...[
              if (currentSongArtPath != null && settings.enableDynamicTheming) ...[
                Positioned.fill(
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 800),
                    transitionBuilder: (child, animation) {
                      return FadeTransition(
                        opacity: animation,
                        child: child,
                      );
                    },
                    child: _DesktopBlurredBackgroundArt(
                      key: ValueKey(currentSongArtPath),
                      artPath: currentSongArtPath,
                    ),
                  ),
                ),
                Positioned.fill(
                  child: Container(
                    color: Colors.black.withValues(alpha: 0.78),
                  ),
                ),
              ] else if (settings.keepBackgroundGradient) ...[
                Positioned.fill(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 600),
                    curve: Curves.easeInOut,
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: Alignment.topRight,
                        radius: 1.5,
                        colors: [
                          Theme.of(
                            context,
                          ).colorScheme.primary.withValues(alpha: 0.18),
                          Theme.of(context).scaffoldBackgroundColor,
                        ],
                        stops: const [0.0, 1.0],
                      ),
                    ),
                  ),
                ),
              ],
            ],

            Positioned.fill(
              child: Offstage(
                offstage: nav.isPlayerExpanded,
                child: Column(
                children: [
                  // Custom Title Bar always at the top
                  SizedBox(height: 30, child: CustomTitleBar(showMenu: isNarrow)),
                Expanded(
                  child: RepaintBoundary(
                    child: showWelcome
                        ? const WelcomeScreen()
                        : LayoutBuilder(
                          builder: (context, constraints) {
                            final bool isNarrowLayout =
                                constraints.maxWidth < 560;

                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                // Sidebar - hidden on very narrow screens or during lyrics fullscreen
                                if (!isNarrowLayout && !lyricsOnly)
                                  AnimatedContainer(
                                    duration: const Duration(milliseconds: 250),
                                    curve: Curves.easeInOutCubic,
                                    clipBehavior: Clip.hardEdge,
                                    width: (settings.isSidebarCollapsed
                                            ? 68
                                            : (constraints.maxWidth < 1000
                                                ? 200
                                                : 240))
                                        .s,
                                    decoration: BoxDecoration(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .surfaceContainerHighest
                                          .withValues(alpha: 0.01),
                                      border: Border(
                                        right: BorderSide(
                                          color: Theme.of(context)
                                              .colorScheme
                                              .outlineVariant
                                              .withValues(alpha: 0.2),
                                          width: 1.5,
                                        ),
                                      ),
                                    ),
                                    child: Material(
                                      color: Colors.transparent,
                                      child: Sidebar(l10n: l10n),
                                    ),
                                  ),

                                 // Main Content Area
                                 Expanded(
                                   child: Column(
                                     crossAxisAlignment:
                                         CrossAxisAlignment.start,
                                     children: [
                                       if ((nav.activeItem != NavItem.lyrics &&
                                               nav.activeItem != NavItem.analyze) &&
                                           (!settings.moveNavButtonsToSidebar ||
                                               nav.activeItem == NavItem.home ||
                                               nav.activeItem == NavItem.search ||
                                               ref.watch(showTopSearchProvider) ||
                                               ref.watch(searchQueryProvider).isNotEmpty))
                                         Padding(
                                           padding: const EdgeInsets.symmetric(
                                             horizontal: 24,
                                           ),
                                           child: Row(
                                             children: [
                                                if (!settings.moveNavButtonsToSidebar) ...[
                                                  AnimatedContainer(
                                                    duration: const Duration(
                                                      milliseconds: 300,
                                                    ),
                                                    curve: Curves.easeInOutCubic,
                                                    width: nav.history.isEmpty
                                                        ? 0
                                                        : 120,
                                                    child: ClipRect(
                                                      child: AnimatedScale(
                                                        scale: nav.history.isEmpty
                                                            ? 0.0
                                                            : 1.0,
                                                        duration: const Duration(
                                                          milliseconds: 300,
                                                        ),
                                                        curve: Curves.easeOutBack,
                                                        child: Padding(
                                                          padding:
                                                              const EdgeInsets.only(
                                                                right: 16,
                                                              ),
                                                          child: HeaderButton(
                                                            onTap: () => ref
                                                                .read(
                                                                  appNavigationProvider
                                                                      .notifier,
                                                                )
                                                                .goBack(),
                                                            icon: LucideIcons
                                                                .arrowLeft,
                                                            label: 'Back',
                                                            isDynamic: isDynamic,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                                Expanded(
                                                  flex: 6,
                                                  child: Row(
                                                    children: [
                                                      Flexible(
                                                        child: ConstrainedBox(
                                                          constraints:
                                                              const BoxConstraints(
                                                            maxWidth: 720,
                                                          ),
                                                          child: GlobalSearchBar(
                                                            autofocus: settings.moveNavButtonsToSidebar &&
                                                                nav.activeItem != NavItem.home,
                                                          ),
                                                        ),
                                                      ),
                                                      if (settings.moveNavButtonsToSidebar &&
                                                          (nav.activeItem == NavItem.search ||
                                                              (nav.activeItem != NavItem.home &&
                                                                  (ref.watch(showTopSearchProvider) ||
                                                                      ref.watch(searchQueryProvider).isNotEmpty)))) ...[
                                                        const SizedBox(width: 8),
                                                        HeaderButton(
                                                          onTap: () {
                                                            ref.read(showTopSearchProvider.notifier).state = false;
                                                            ref.read(searchQueryProvider.notifier).state = '';
                                                            FocusManager.instance.primaryFocus?.unfocus();
                                                            if (ref.read(appNavigationProvider).activeItem == NavItem.search) {
                                                              ref.read(appNavigationProvider.notifier).goBack();
                                                            }
                                                          },
                                                          icon: LucideIcons.x,
                                                          label: 'Close',
                                                          isDynamic: isDynamic,
                                                        ),
                                                      ],
                                                    ],
                                                  ),
                                                ),
                                                const Spacer(),
                                                if (nav.activeItem == NavItem.home) ...[
                                                  if (!settings.showSidebarAnalyze) ...[
                                                    HeaderButton(
                                                      onTap: () {
                                                        ref
                                                            .read(
                                                              appNavigationProvider
                                                                  .notifier,
                                                            )
                                                            .setItem(
                                                              NavItem.analyze,
                                                            );
                                                      },
                                                      icon: LucideIcons.barChart2,
                                                      label: 'Stats',
                                                      isDynamic: isDynamic,
                                                    ),
                                                    const SizedBox(width: 8),
                                                  ],
                                                  HeaderButton(
                                                    onTap: () {
                                                      FolderPickerHelper.pickFolder(
                                                        context,
                                                        ref,
                                                      );
                                                    },
                                                    icon: LucideIcons.plus,
                                                    label: 'Add Folder',
                                                    isDynamic: isDynamic,
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                        Expanded(
                                          child: _buildMainContent(
                                            nav,
                                            library,
                                            context,
                                            l10n,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                  ),
                ),
                // Global Player Bar always at the bottom
                if (!nav.isPlayerExpanded && !lyricsOnly)
                  const RepaintBoundary(child: PlayerBar()),
              ],
            ),
          ),
        ),
            // Floating Battery Saver Badge (Main window only, hidden in expanded player)
            if (!nav.isPlayerExpanded)
              Positioned(
                right: 20,
                bottom: !lyricsOnly ? 92 : 24,
                child: const BatterySaverFloatingBadge(),
              ),

            // Expanded Player View
            if (nav.isPlayerExpanded)
              Positioned.fill(
                child: RepaintBoundary(
                  child: WillPopScope(
                    onWillPop: () async {
                      ref
                          .read(appNavigationProvider.notifier)
                          .setPlayerExpansion(false);
                      return false;
                    },
                    child: const ExpandedPlayer(),
                  ),
                ),
              ),

            // Drag & Drop visual overlay
            if (_isDraggingOver)
              Positioned.fill(
                child: Container(
                  color: Colors.black.withValues(alpha: 0.75),
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 36,
                        vertical: 28,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E1E1E),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                          color: Theme.of(context).colorScheme.primary,
                          width: 2,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Theme.of(context)
                                .colorScheme
                                .primary
                                .withValues(alpha: 0.35),
                            blurRadius: 24,
                          ),
                        ],
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            LucideIcons.playCircle,
                            size: 52,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'Drop to Play in Looper',
                            style: AppFonts.jostStyle(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.bold,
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
    ),
  );
}

  Widget _buildMainContent(
    NavigationState nav,
    LibraryState library,
    BuildContext context,
    AppLocalizations l10n,
  ) {
    if (!library.isInitialized ||
        (library.isScanning && library.songs.isEmpty)) {
      return const AppLoadingIndicator();
    }

    return PageTransitionSwitcher(
      duration: const Duration(milliseconds: 300),
      transitionBuilder: (child, primaryAnimation, secondaryAnimation) {
        return FadeThroughTransition(
          animation: primaryAnimation,
          secondaryAnimation: secondaryAnimation,
          fillColor: Colors.transparent,
          child: child,
        );
      },
      child: _getWidgetForNavItem(nav, library, context, l10n),
    );
  }

  Widget _getWidgetForNavItem(
    NavigationState nav,
    LibraryState library,
    BuildContext context,
    AppLocalizations l10n,
  ) {
    switch (nav.activeItem) {
      case NavItem.search:
        return const SearchView(key: ValueKey('search'));
      case NavItem.albums:
        return const AlbumsGrid(key: ValueKey('albums'));
      case NavItem.artists:
        return const ArtistsGrid(key: ValueKey('artists'));
      case NavItem.playlists:
        return const PlaylistView(key: ValueKey('playlists'));
      case NavItem.favorites:
        return const FavoritesView(key: ValueKey('favorites'));
      case NavItem.recentlyPlayed:
      case NavItem.history:
        return const RecentlyPlayedView(key: ValueKey('recentlyPlayed'));
      case NavItem.lyrics:
        return const LyricsView(key: ValueKey('lyrics'));
      case NavItem.settings:
        return const SettingsView(key: ValueKey('settings'));
      case NavItem.collectionDetail:
        return CollectionDetailView(
          key: ValueKey('collection_${nav.collectionTitle}'),
          title: nav.collectionTitle ?? 'Unknown',
          subtitle: nav.collectionSubtitle,
          artPath: nav.collectionArt,
          imageUrl: nav.collectionImageUrl,
          images: nav.collectionImages,
          songs: nav.collectionSongs,
          playlist: nav.activePlaylist,
        );
      case NavItem.queue:
        return const QueueView(key: ValueKey('queue'));
      case NavItem.songs:
        return library.songs.isEmpty
            ? _buildEmptyState(context, l10n)
            : SongsList(
                songs: library.songs,
                showShuffleButton: true,
                key: const ValueKey('songs'),
              );
      case NavItem.genres:
        return const GenresGrid(key: ValueKey('genres'));
      case NavItem.folders:
        return const FolderBrowserView(key: ValueKey('folders'));
      case NavItem.analyze:
        return const LooperAnalyzeView(key: ValueKey('analyze'));
      case NavItem.home:
      default:
        return library.songs.isEmpty
            ? _buildEmptyState(context, l10n)
            : const HomeDashboard(key: ValueKey('home'));
    }
  }

  Widget _buildEmptyState(BuildContext context, AppLocalizations l10n) {
    return EmptyLibraryView(title: l10n.noSongsFound);
  }
}

class CustomTitleBar extends StatelessWidget {
  final bool showMenu;
  const CustomTitleBar({super.key, this.showMenu = false});

  @override
  Widget build(BuildContext context) {
    return WindowCaption(
      brightness: Brightness.dark,
      backgroundColor: Colors.transparent,
      title: Row(
        children: [
          if (showMenu)
            IconButton(
              icon: const Icon(LucideIcons.menu, color: Colors.white),
              onPressed: () => Scaffold.of(context).openDrawer(),
            ),
        ],
      ),
    );
  }
}

class _SidebarIconButton extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool enabled;

  const _SidebarIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.enabled = true,
  });

  @override
  State<_SidebarIconButton> createState() => _SidebarIconButtonState();
}

class _SidebarIconButtonState extends State<_SidebarIconButton> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final color = widget.enabled
        ? (_isHovered ? colorScheme.primary : Colors.white70)
        : Colors.white24;

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: widget.enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _isHovered = true),
        onExit: (_) => setState(() => _isHovered = false),
        child: GestureDetector(
          onTap: widget.enabled ? widget.onTap : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: _isHovered && widget.enabled
                  ? colorScheme.primary.withValues(alpha: 0.15)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              widget.icon,
              size: 18,
              color: color,
            ),
          ),
        ),
      ),
    );
  }
}

class Sidebar extends ConsumerWidget {
  final AppLocalizations l10n;
  final bool isDrawer;
  const Sidebar({super.key, required this.l10n, this.isDrawer = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nav = ref.watch(appNavigationProvider);
    final settings = ref.watch(settingsProvider);
    final activeItem = nav.activeItem;
    final highlightItem = nav.highlightItem;
    final bool isCollapsed = !isDrawer && settings.isSidebarCollapsed;

    final currentSong = ref.watch(playbackProvider.select((s) => s.currentSong));

    void navigateTo(NavItem item) {
      if (item != NavItem.search) {
        ref.read(searchQueryProvider.notifier).state = '';
        ref.read(showTopSearchProvider.notifier).state = false;
      }
      ref.read(appNavigationProvider.notifier).setPlayerExpansion(false);
      ref.read(appNavigationProvider.notifier).setItem(item);
      if (Scaffold.of(context).isDrawerOpen) {
        Navigator.of(context).pop();
      }
    }

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: isCollapsed ? 6 : 10,
        vertical: 16,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final bool hasNavButtons = settings.moveNavButtonsToSidebar && !isDrawer;
          final double baseLogoHeight = hasNavButtons ? 33.0 : 44.0;
          final double maxLogoWidth = constraints.maxWidth - (hasNavButtons ? 104.0 : 44.0);
          final double logoHeight = (maxLogoWidth / 3.162).clamp(24.0, baseLogoHeight);

          return SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: (constraints.maxHeight - 32).clamp(
                  0.0,
                  double.infinity,
                ),
              ),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    isCollapsed
                        ? Column(
                            children: [
                              Center(
                                child: SizedBox(
                                  height: 38,
                                  width: 38,
                                  child: SvgPicture.asset(
                                    'assets/logo_icon_transparent.svg',
                                    fit: BoxFit.contain,
                                    colorMapper: AccentColorMapper(
                                      Theme.of(context).colorScheme.primary,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              if (!isDrawer)
                                _SidebarIconButton(
                                  icon: LucideIcons.panelLeftOpen,
                                  tooltip: 'Expand sidebar',
                                  onTap: () => ref
                                      .read(settingsProvider.notifier)
                                      .updateIsSidebarCollapsed(false),
                                ),
                              if (settings.moveNavButtonsToSidebar && !isDrawer) ...[
                                const SizedBox(height: 6),
                                _SidebarIconButton(
                                  icon: LucideIcons.arrowLeft,
                                  tooltip: 'Back',
                                  enabled: nav.history.isNotEmpty,
                                  onTap: () => ref
                                      .read(appNavigationProvider.notifier)
                                      .goBack(),
                                ),
                                const SizedBox(height: 6),
                                _SidebarIconButton(
                                  icon: LucideIcons.search,
                                  tooltip: 'Search',
                                  onTap: () {
                                    ref.read(showTopSearchProvider.notifier).state = true;
                                    WidgetsBinding.instance.addPostFrameCallback((_) {
                                      ref.read(searchFocusNodeProvider).requestFocus();
                                    });
                                  },
                                ),
                              ],
                            ],
                          )
                        : Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: AnimatedContainer(
                                      duration: const Duration(milliseconds: 200),
                                      curve: Curves.easeOutCubic,
                                      height: logoHeight,
                                      child: SvgPicture.asset(
                                        'assets/main_logo_transparent.svg',
                                        fit: BoxFit.contain,
                                        alignment: Alignment.centerLeft,
                                        colorMapper: AccentColorMapper(
                                          Theme.of(context).colorScheme.primary,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                if (settings.moveNavButtonsToSidebar && !isDrawer) ...[
                                  _SidebarIconButton(
                                    icon: LucideIcons.arrowLeft,
                                    tooltip: 'Back',
                                    enabled: nav.history.isNotEmpty,
                                    onTap: () => ref
                                        .read(appNavigationProvider.notifier)
                                        .goBack(),
                                  ),
                                  const SizedBox(width: 2),
                                  _SidebarIconButton(
                                    icon: LucideIcons.search,
                                    tooltip: 'Search',
                                    onTap: () {
                                      ref.read(showTopSearchProvider.notifier).state = true;
                                      WidgetsBinding.instance.addPostFrameCallback((_) {
                                        ref.read(searchFocusNodeProvider).requestFocus();
                                      });
                                    },
                                  ),
                                  const SizedBox(width: 2),
                                ],
                                if (!isDrawer)
                                  _SidebarIconButton(
                                    icon: LucideIcons.panelLeftClose,
                                    tooltip: 'Collapse sidebar',
                                    onTap: () => ref
                                        .read(settingsProvider.notifier)
                                        .updateIsSidebarCollapsed(true),
                                  ),
                              ],
                            ),
                          ),
                    const SizedBox(height: 20),
                    _SidebarItem(
                      customIcon: AppIcons.home,
                      label: 'Home',
                      isSelected:
                          activeItem == NavItem.home ||
                          highlightItem == NavItem.home,
                      onTap: () => navigateTo(NavItem.home),
                      isCollapsed: isCollapsed,
                    ),
                    ...settings.sidebarItemOrder
                        .map(
                          (itemId) => _buildSidebarNavElement(
                            itemId,
                            settings: settings,
                            nav: nav,
                            currentSong: currentSong,
                            activeItem: activeItem,
                            highlightItem: highlightItem,
                            isCollapsed: isCollapsed,
                            context: context,
                            ref: ref,
                            navigateTo: navigateTo,
                            l10n: l10n,
                          ),
                        )
                        .whereType<Widget>(),
                    _SidebarItem(
                      customIcon: AppIcons.settings,
                      label: l10n.settings,
                      isSelected:
                          activeItem == NavItem.settings ||
                          highlightItem == NavItem.settings,
                      onTap: () => navigateTo(NavItem.settings),
                      isCollapsed: isCollapsed,
                    ),
                    const SizedBox(height: 16),
                    Container(
                      height: 1,
                      width: double.infinity,
                      margin: const EdgeInsets.symmetric(
                        horizontal: 10,
                      ),
                      color: Colors.white10,
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget? _buildSidebarNavElement(
    String id, {
    required AppSettings settings,
    required NavigationState nav,
    required Song? currentSong,
    required NavItem? activeItem,
    required NavItem? highlightItem,
    required bool isCollapsed,
    required BuildContext context,
    required WidgetRef ref,
    required void Function(NavItem) navigateTo,
    required AppLocalizations l10n,
  }) {
    switch (id) {
      case 'now_playing':
        if (!settings.showSidebarNowPlaying) return null;
        return _SidebarItem(
          icon: LucideIcons.headphones,
          label: l10n.nowPlaying,
          isSelected: nav.isPlayerExpanded && currentSong != null,
          onTap: () {
            if (currentSong != null) {
              ref
                  .read(appNavigationProvider.notifier)
                  .setPlayerExpansion(true);
            } else {
              navigateTo(NavItem.queue);
            }
            if (Scaffold.of(context).isDrawerOpen) {
              Navigator.of(context).pop();
            }
          },
          isCollapsed: isCollapsed,
        );
      case 'songs':
        if (!settings.showSidebarSongs) return null;
        return _SidebarItem(
          customIcon: AppIcons.songs,
          label: l10n.songs,
          isSelected:
              activeItem == NavItem.songs ||
              highlightItem == NavItem.songs,
          onTap: () => navigateTo(NavItem.songs),
          isCollapsed: isCollapsed,
        );
      case 'albums':
        if (!settings.showSidebarAlbums) return null;
        return _SidebarItem(
          icon: LucideIcons.disc,
          label: l10n.albums,
          isSelected:
              activeItem == NavItem.albums ||
              highlightItem == NavItem.albums,
          onTap: () => navigateTo(NavItem.albums),
          isCollapsed: isCollapsed,
        );
      case 'artists':
        if (!settings.showSidebarArtists) return null;
        return _SidebarItem(
          icon: LucideIcons.mic2,
          label: l10n.artists,
          isSelected:
              activeItem == NavItem.artists ||
              highlightItem == NavItem.artists,
          onTap: () => navigateTo(NavItem.artists),
          isCollapsed: isCollapsed,
        );
      case 'playlists':
        if (!settings.showSidebarPlaylists) return null;
        return _SidebarItem(
          customIcon: AppIcons.library,
          label: l10n.playlists,
          isSelected:
              activeItem == NavItem.playlists ||
              highlightItem == NavItem.playlists,
          onTap: () => navigateTo(NavItem.playlists),
          isCollapsed: isCollapsed,
        );
      case 'folders':
        if (!settings.showSidebarFolders) return null;
        return _SidebarItem(
          icon: LucideIcons.folder,
          label: 'Folders',
          isSelected:
              activeItem == NavItem.folders ||
              highlightItem == NavItem.folders,
          onTap: () => navigateTo(NavItem.folders),
          isCollapsed: isCollapsed,
        );
      case 'recently_played':
        if (!settings.showSidebarRecentlyPlayed) return null;
        return _SidebarItem(
          icon: LucideIcons.clock,
          label: 'Recently Played',
          isSelected:
              activeItem == NavItem.recentlyPlayed ||
              highlightItem == NavItem.recentlyPlayed,
          onTap: () => navigateTo(NavItem.recentlyPlayed),
          isCollapsed: isCollapsed,
        );
      case 'favorites':
        if (!settings.showSidebarFavorites) return null;
        return _SidebarItem(
          icon: LucideIcons.star,
          label: 'Favorites',
          isSelected:
              activeItem == NavItem.favorites ||
              highlightItem == NavItem.favorites,
          onTap: () => navigateTo(NavItem.favorites),
          isCollapsed: isCollapsed,
        );
      case 'queue':
        if (!settings.showSidebarQueue) return null;
        return _SidebarItem(
          icon: LucideIcons.listOrdered,
          label: l10n.playQueue,
          isSelected:
              activeItem == NavItem.queue ||
              highlightItem == NavItem.queue,
          onTap: () => navigateTo(NavItem.queue),
          isCollapsed: isCollapsed,
        );
      case 'genres':
        if (!settings.showSidebarGenres) return null;
        return _SidebarItem(
          icon: LucideIcons.radio,
          label: l10n.genres,
          isSelected:
              activeItem == NavItem.genres ||
              highlightItem == NavItem.genres,
          onTap: () => navigateTo(NavItem.genres),
          isCollapsed: isCollapsed,
        );
      case 'lyrics':
        if (!settings.showSidebarLyrics) return null;
        return _SidebarItem(
          customIcon: AppIcons.lyrics,
          label: 'Lyrics',
          isSelected:
              activeItem == NavItem.lyrics ||
              highlightItem == NavItem.lyrics,
          onTap: () => navigateTo(NavItem.lyrics),
          isCollapsed: isCollapsed,
        );
      case 'analyze':
        if (!settings.showSidebarAnalyze) return null;
        return _SidebarItem(
          icon: LucideIcons.barChart2,
          label: 'Analyze',
          isSelected:
              activeItem == NavItem.analyze ||
              highlightItem == NavItem.analyze,
          onTap: () => navigateTo(NavItem.analyze),
          isCollapsed: isCollapsed,
        );
      default:
        return null;
    }
  }
}

class _SidebarItem extends StatelessWidget {
  final IconData? icon;
  final String? customIcon;
  final String label;
  final bool isSelected;
  final VoidCallback onTap;
  final bool isCollapsed;

  const _SidebarItem({
    this.icon,
    this.customIcon,
    required this.label,
    required this.onTap,
    this.isSelected = false,
    this.isCollapsed = false,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final Color selectedColor = colorScheme.primary;
    final Color unselectedColor = Colors.white.withValues(alpha: 0.4);

    final iconWidget = customIcon != null
        ? SvgPicture.asset(
            customIcon!,
            width: AppIcons.sidebarIcon.s,
            height: AppIcons.sidebarIcon.s,
            colorFilter: ColorFilter.mode(
              isSelected ? selectedColor : unselectedColor,
              BlendMode.srcIn,
            ),
          )
        : Icon(
            icon,
            size: AppIcons.sidebarIcon.s,
            color: isSelected ? selectedColor : unselectedColor,
          );

    if (isCollapsed) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Tooltip(
          message: label,
          preferBelow: false,
          child: Center(
            child: Material(
              color: isSelected
                  ? colorScheme.primary.withValues(alpha: 0.18)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(10),
                hoverColor: colorScheme.primary.withValues(alpha: 0.08),
                child: SizedBox(
                  width: 44.s,
                  height: 40.s,
                  child: Center(child: iconWidget),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      child: Material(
        color: Colors.transparent,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 10),
          leading: iconWidget,
          title: Text(
            label,
            style: AppFonts.jostStyle(
              fontSize: 14.ts,
              color: isSelected ? selectedColor : unselectedColor,
              fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          dense: true,
          visualDensity: VisualDensity.compact,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          onTap: onTap,
        ),
      ),
    );
  }
}

class _DesktopBlurredBackgroundArt extends StatelessWidget {
  final String artPath;
  const _DesktopBlurredBackgroundArt({required this.artPath, super.key});

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: ClipRect(
        child: ImageFiltered(
          imageFilter: ImageFilter.blur(
            sigmaX: 18.0,
            sigmaY: 18.0,
          ),
          child: Image.file(
            File(artPath),
            fit: BoxFit.cover,
            width: double.infinity,
            height: double.infinity,
            filterQuality: FilterQuality.low,
            cacheWidth: 64,
            cacheHeight: 64,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          ),
        ),
      ),
    );
  }
}
