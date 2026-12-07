import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:isar/isar.dart';
import 'package:looper_player/ui/widgets/premium_section.dart';
import 'package:looper_player/features/settings/presentation/settings_notifier.dart';
import 'package:looper_player/ui/widgets/optimized_image.dart';
import 'package:looper_player/ui/widgets/artist_image.dart';
import 'package:looper_player/ui/widgets/playlist_artwork.dart';
import 'package:looper_player/ui/widgets/app_bottom_sheet.dart';
import 'package:looper_player/ui/widgets/collection_about_sheet.dart';
import 'package:looper_player/ui/widgets/collection_options_bottom_sheet.dart';
import 'package:looper_player/ui/widgets/playlist_options_bottom_sheet.dart';
import 'package:looper_player/ui/widgets/standard_play_shuffle_bar.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:looper_player/features/library/data/album_key_utils.dart';
import 'package:looper_player/features/library/data/artist_album_bio_service.dart';
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/library/domain/release_date_utils.dart';
import 'package:looper_player/features/library/presentation/songs_list.dart';
import 'package:looper_player/features/playback/presentation/playback_notifier.dart';
import 'package:looper_player/features/playlists/presentation/playlist_view.dart';
import 'package:looper_player/core/navigation_provider.dart';
import 'package:looper_player/core/db_service.dart';
import 'package:looper_player/core/providers.dart';
import 'package:looper_player/features/library/presentation/library_notifier.dart';
import 'package:looper_player/l10n/app_localizations.dart';
import 'package:looper_player/core/app_fonts.dart';
import 'package:looper_player/features/playlists/domain/smart_playlist.dart';
import 'package:looper_player/features/playlists/presentation/smart_playlists_provider.dart';

// Persistent collection sorting is stored in settings.collectionSortOptionIndex

enum CollectionSortOption {
  trackNumber,
  title,
  artist,
  album,
  playCount,
  duration,
  year,
  dateAdded,
}

class CollectionDetailView extends ConsumerWidget {
  final String title;
  final String? subtitle;
  final String? artPath;
  final String? imageUrl;
  final List<String> images;
  final List<Song> songs;
  final Playlist? playlist;

  const CollectionDetailView({
    super.key,
    required this.title,
    this.subtitle,
    this.artPath,
    this.imageUrl,
    this.images = const [],
    required this.songs,
    this.playlist,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activeSong = ref.watch(playbackProvider.select((s) => s.currentSong));
    final l10n = AppLocalizations.of(context)!;

    final nav = ref.watch(appNavigationProvider);

    final bool isSmartPlaylist = subtitle == 'Smart Playlist' ||
        (nav.activeItem == NavItem.collectionDetail && nav.collectionSubtitle == 'Smart Playlist');

    final bool isArtistCollection = playlist == null &&
        !isSmartPlaylist &&
        (nav.highlightItem == NavItem.artists ||
            subtitle == l10n.artist ||
            subtitle?.toLowerCase() == 'artist' ||
            subtitle == l10n.artists);

    final bool isPlaylistCollection = !isSmartPlaylist &&
        (playlist != null ||
            nav.highlightItem == NavItem.playlists ||
            subtitle == 'Playlist');

    final bool isAlbumCollection = playlist == null &&
        !isArtistCollection &&
        !isPlaylistCollection &&
        subtitle != l10n.genre &&
        subtitle?.toLowerCase() != 'genre';

    // Reactively watch the playlist object if it is passed, so the title updates when renamed
    final reactivePlaylist = playlist != null
        ? ref.watch(playlistProvider.select((list) => list.firstWhere((p) => p.id == playlist!.id, orElse: () => playlist!)))
        : null;

    final effectiveTitle = reactivePlaylist != null
        ? reactivePlaylist.name
        : (nav.activeItem == NavItem.collectionDetail && nav.collectionTitle != null
            ? nav.collectionTitle!
            : title);

    final effectiveSubtitle = reactivePlaylist != null
        ? subtitle
        : (nav.activeItem == NavItem.collectionDetail
            ? nav.collectionSubtitle
            : subtitle);

    final effectiveArtPath = reactivePlaylist != null
        ? artPath
        : (nav.activeItem == NavItem.collectionDetail
            ? nav.collectionArt
            : artPath);

    final titleToRender = effectiveTitle;

    // Reactively watch songs of this playlist using playlistSongsProvider
    final playlistSongsAsync = playlist != null
        ? ref.watch(playlistSongsProvider(playlist!.id))
        : null;

    final songsToRender = playlistSongsAsync != null
        ? (playlistSongsAsync.value ?? <Song>[])
        : (nav.activeItem == NavItem.collectionDetail && nav.collectionSongs.isNotEmpty
            ? nav.collectionSongs
            : songs);

    final bool isTopPlayedSmart = isSmartPlaylist &&
        (titleToRender.contains('Most Played') ||
            titleToRender.contains('Top') ||
            titleToRender == 'Top Songs');

    final bool isRecentlyAddedSmart = isSmartPlaylist &&
        (titleToRender.contains('Recently Added') ||
            titleToRender.contains('Newly Added'));

    final int sortOptionIndex;
    final bool isAscending;

    if (isAlbumCollection) {
      sortOptionIndex = ref.watch(settingsProvider.select((s) => s.albumDetailSortOptionIndex));
      isAscending = ref.watch(settingsProvider.select((s) => s.albumDetailSortAscending));
    } else if (isArtistCollection) {
      sortOptionIndex = ref.watch(settingsProvider.select((s) => s.artistDetailSortOptionIndex));
      isAscending = ref.watch(settingsProvider.select((s) => s.artistDetailSortAscending));
    } else if (isPlaylistCollection) {
      sortOptionIndex = ref.watch(settingsProvider.select((s) => s.playlistDetailSortOptionIndex));
      isAscending = ref.watch(settingsProvider.select((s) => s.playlistDetailSortAscending));
    } else if (isSmartPlaylist) {
      final customSort = ref.watch(settingsProvider.select((s) => s.collectionSortOptionIndex));
      final customAsc = ref.watch(settingsProvider.select((s) => s.collectionSortAscending));
      if (customSort != 0) {
        sortOptionIndex = customSort;
        isAscending = customAsc;
      } else if (isTopPlayedSmart) {
        sortOptionIndex = CollectionSortOption.playCount.index;
        isAscending = false;
      } else if (isRecentlyAddedSmart) {
        sortOptionIndex = CollectionSortOption.dateAdded.index;
        isAscending = false;
      } else {
        sortOptionIndex = -1;
        isAscending = false;
      }
    } else {
      sortOptionIndex = ref.watch(settingsProvider.select((s) => s.collectionSortOptionIndex));
      isAscending = ref.watch(settingsProvider.select((s) => s.collectionSortAscending));
    }

    // Always sort a copy of the list so we don't mutate input state.
    final sortedSongs = List<Song>.from(songsToRender);
    if (sortOptionIndex >= 0 && sortOptionIndex < CollectionSortOption.values.length) {
      final sortOption = CollectionSortOption.values[sortOptionIndex];
      switch (sortOption) {
        case CollectionSortOption.trackNumber:
          sortedSongs.sort((a, b) => isAscending
              ? (a.trackNumber ?? 0).compareTo(b.trackNumber ?? 0)
              : (b.trackNumber ?? 0).compareTo(a.trackNumber ?? 0));
          break;
        case CollectionSortOption.title:
          sortedSongs.sort((a, b) => isAscending
              ? a.title.toLowerCase().compareTo(b.title.toLowerCase())
              : b.title.toLowerCase().compareTo(a.title.toLowerCase()));
          break;
        case CollectionSortOption.artist:
          sortedSongs.sort((a, b) => isAscending
              ? (a.artist ?? '').toLowerCase().compareTo((b.artist ?? '').toLowerCase())
              : (b.artist ?? '').toLowerCase().compareTo((a.artist ?? '').toLowerCase()));
          break;
        case CollectionSortOption.album:
          sortedSongs.sort((a, b) => isAscending
              ? (a.album ?? '').toLowerCase().compareTo((b.album ?? '').toLowerCase())
              : (b.album ?? '').toLowerCase().compareTo((a.album ?? '').toLowerCase()));
          break;
        case CollectionSortOption.playCount:
          sortedSongs.sort((a, b) {
            final cmp = isAscending
                ? (a.playCount).compareTo(b.playCount)
                : (b.playCount).compareTo(a.playCount);
            if (cmp != 0) return cmp;
            final aDate = a.lastPlayed ?? DateTime.fromMillisecondsSinceEpoch(0);
            final bDate = b.lastPlayed ?? DateTime.fromMillisecondsSinceEpoch(0);
            final dateCmp = isAscending ? aDate.compareTo(bDate) : bDate.compareTo(aDate);
            if (dateCmp != 0) return dateCmp;
            return a.title.toLowerCase().compareTo(b.title.toLowerCase());
          });
          break;
        case CollectionSortOption.duration:
          sortedSongs.sort((a, b) => isAscending
              ? (a.duration ?? 0).compareTo(b.duration ?? 0)
              : (b.duration ?? 0).compareTo(a.duration ?? 0));
          break;
        case CollectionSortOption.year:
          sortedSongs.sort((a, b) => isAscending
              ? (a.year ?? 0).compareTo(b.year ?? 0)
              : (b.year ?? 0).compareTo(a.year ?? 0));
          break;
        case CollectionSortOption.dateAdded:
          sortedSongs.sort((a, b) => isAscending
              ? a.dateAdded.compareTo(b.dateAdded)
              : b.dateAdded.compareTo(a.dateAdded));
          break;
      }
    }

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isNarrow = constraints.maxWidth < 600;
            return CustomScrollView(
              physics: const BouncingScrollPhysics(),
              slivers: [
                SliverToBoxAdapter(
                  child: Column(
                    children: [
                      // Desktop Top Spacer to prevent header overlay issues
                      const SizedBox(height: 16),
                      // Header - Now always a Row for cover and name
                      Container(
                        padding: const EdgeInsets.fromLTRB(10, 8, 14, 16),
                        child: isNarrow
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Center(
                                    child: _buildArt(
                                      context,
                                      ref,
                                      (playlist != null || isPlaylistCollection || isSmartPlaylist) ? songsToRender : null,
                                      customArtPath: effectiveArtPath,
                                      isSmartPlaylist: isSmartPlaylist,
                                      titleToRender: titleToRender,
                                    ),
                                  ),
                                  const SizedBox(height: 20),
                                  _buildInfo(
                                    context,
                                    ref,
                                    true,
                                    activeSong?.artPath,
                                    reactivePlaylist,
                                    titleToRender,
                                    effectiveSubtitle,
                                    effectiveArtPath,
                                    sortedSongs,
                                  ),
                                ],
                              )
                            : Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  _buildArt(
                                    context,
                                    ref,
                                    (playlist != null || isPlaylistCollection || isSmartPlaylist) ? songsToRender : null,
                                    customArtPath: effectiveArtPath,
                                    isSmartPlaylist: isSmartPlaylist,
                                    titleToRender: titleToRender,
                                  ),
                                  const SizedBox(width: 20),
                                  Expanded(
                                    child: _buildInfo(
                                      context,
                                      ref,
                                      true,
                                      activeSong?.artPath,
                                      reactivePlaylist,
                                      titleToRender,
                                      effectiveSubtitle,
                                      effectiveArtPath,
                                      sortedSongs,
                                    ),
                                  ),
                                ],
                              ),
                      ),
                    ],
                  ),
                ),
                if (sortedSongs.isNotEmpty)
                  SliverFixedExtentList(
                    itemExtent: 72.0,
                    delegate: SliverChildBuilderDelegate(
                      (context, index) {
                        final song = sortedSongs[index];
                        final l10n = AppLocalizations.of(context)!;
                        return SongTile(
                          song: song,
                          l10n: l10n,
                          songs: sortedSongs,
                          playlist: reactivePlaylist,
                          showAlbum: !isAlbumCollection,
                          queueName: titleToRender,
                        );
                      },
                      childCount: sortedSongs.length,
                    ),
                  ),
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: 32,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// Subtitle line for the detail header. For album collections it includes the
  /// artist name and number of songs (e.g. "Artist Name · 12 Songs"). For artist
  /// collections it shows just the number of songs (e.g. "12 Songs"). Playlist
  /// and genre collections keep their plain type label.
  String _subtitleWithCount(
    BuildContext context,
    WidgetRef ref,
    String? effectiveSubtitle,
    List<Song> collectionSongs, {
    String? releaseDateDisplay,
  }) {
    final l10n = AppLocalizations.of(context)!;
    final nav = ref.read(appNavigationProvider);
    final isArtistCollection = nav.highlightItem == NavItem.artists ||
        effectiveSubtitle == l10n.artists ||
        effectiveSubtitle == l10n.artist ||
        effectiveSubtitle?.toLowerCase() == 'artist' ||
        effectiveSubtitle?.toLowerCase() == 'artists';

    final int totalMs = collectionSongs.fold(0, (acc, s) => acc + (s.duration ?? 0));
    final String durationPart;
    if (totalMs > 0) {
      final d = Duration(milliseconds: totalMs);
      final hours = d.inHours;
      final minutes = d.inMinutes % 60;
      if (hours > 0) {
        durationPart = minutes > 0 ? ' · $hours hr $minutes min' : ' · $hours hr';
      } else {
        durationPart = ' · $minutes min';
      }
    } else {
      durationPart = '';
    }

    if (isArtistCollection) {
      return '${collectionSongs.length} ${l10n.songs}$durationPart';
    }

    final releasePart = releaseDateDisplay != null && releaseDateDisplay.isNotEmpty
        ? ' · $releaseDateDisplay'
        : '';

    final isTypeLabel = playlist != null ||
        effectiveSubtitle == 'Playlist' ||
        effectiveSubtitle == l10n.genre ||
        effectiveSubtitle?.toLowerCase() == 'genre';
    if (isTypeLabel || effectiveSubtitle == null) {
      final label = effectiveSubtitle ?? '';
      return label.isNotEmpty
          ? '$label$releasePart · ${collectionSongs.length} ${l10n.songs}$durationPart'
          : '${releaseDateDisplay != null && releaseDateDisplay.isNotEmpty ? '$releaseDateDisplay · ' : ''}${collectionSongs.length} ${l10n.songs}$durationPart';
    }
    if (effectiveSubtitle == l10n.artists) {
      return '${collectionSongs.length} ${l10n.songs}$durationPart';
    }
    final displaySubtitle = isArtistCollection
        ? effectiveSubtitle
        : (AlbumKeyUtils.resolveAlbumDisplayArtist(
                collectionSongs,
                nav.collectionArtist ?? effectiveSubtitle,
              ) ??
              effectiveSubtitle);
    return '$displaySubtitle$releasePart · ${collectionSongs.length} ${l10n.songs}$durationPart';
  }

  Widget _buildArt(
    BuildContext context,
    WidgetRef ref,
    List<Song>? playlistSongs, {
    String? customArtPath,
    bool isSmartPlaylist = false,
    String? titleToRender,
  }) {
    final double size = 140; // Unified size for a cleaner Row look

    if (playlistSongs != null) {
      if (isSmartPlaylist) {
        final smart = ref.watch(smartPlaylistsProvider).value?.where((p) =>
            p.title == titleToRender ||
            (titleToRender != null && (
              (titleToRender.contains('Most Played') || titleToRender.contains('Top')) && p.id == 'top_played' ||
              (titleToRender.contains('Recently Added') || titleToRender.contains('Newly Added')) && p.id == 'recently_added'
            ))
        ).firstOrNull;

        if (smart != null) {
          return SizedBox(
            width: size,
            height: size,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: smart.gradientColors,
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                      ),
                      child: Stack(
                        children: [
                          if (playlistSongs.isNotEmpty)
                            Opacity(
                              opacity: 0.35,
                              child: PlaylistArtwork(
                                songs: playlistSongs,
                                fallbackBackground: Colors.transparent,
                                borderRadius: BorderRadius.circular(16),
                              ),
                            ),
                          Center(
                            child: Container(
                              width: 48,
                              height: 48,
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.35),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.25),
                                  width: 1.5,
                                ),
                              ),
                              child: Center(
                                child: Icon(
                                  smart.icon,
                                  size: 24,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        }
      }

      return SizedBox(
        width: size,
        height: size,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: PlaylistArtwork(
            songs: playlistSongs,
            fallbackBackground: Theme.of(context).colorScheme.primaryContainer
                .withValues(alpha: 0.5),
          ),
        ),
      );
    }

    return ArtistImage(
      images: images,
      imagePath: customArtPath ?? artPath,
      imageUrl: imageUrl,
      width: size,
      height: size,
      borderRadius: BorderRadius.circular(16),
      placeholder: Container(
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(16),
        ),
        child: const Icon(
          LucideIcons.music,
          size: 48,
          color: Colors.grey,
        ),
      ),
    );
  }

  Widget _buildInfo(
    BuildContext context,
    WidgetRef ref,
    bool isNarrow,
    String? activeArtworkPath,
    Playlist? reactivePlaylist,
    String titleToRender,
    String? subtitleToRender,
    String? artPathToRender,
    List<Song> songsToRender,
  ) {
    final l10n = AppLocalizations.of(context)!;
    final nav = ref.watch(appNavigationProvider);
    final bool isSmartPlaylist = subtitleToRender == 'Smart Playlist' ||
        subtitle == 'Smart Playlist' ||
        (nav.activeItem == NavItem.collectionDetail && nav.collectionSubtitle == 'Smart Playlist');
    final isArtistCollection = !isSmartPlaylist &&
        (nav.highlightItem == NavItem.artists ||
            subtitleToRender == l10n.artists ||
            subtitleToRender == l10n.artist ||
            subtitleToRender?.toLowerCase() == 'artist' ||
            subtitleToRender?.toLowerCase() == 'artists');
    final bool isAlbumCollection = playlist == null &&
        !isSmartPlaylist &&
        !isArtistCollection &&
        subtitleToRender != l10n.genre &&
        subtitleToRender?.toLowerCase() != 'genre';

    final resolvedAlbumArtist = isAlbumCollection
        ? (AlbumKeyUtils.resolveAlbumDisplayArtist(
                songsToRender,
                ref.read(appNavigationProvider).collectionArtist ??
                    subtitleToRender,
              ) ??
              subtitleToRender)
        : subtitleToRender;

    final reactiveAlbum = isAlbumCollection
        ? ref.watch(
            libraryProvider.select(
              (l) => l.albums
                  .where(
                    (a) =>
                        a.name == titleToRender &&
                        AlbumKeyUtils.sameArtist(a.artist, resolvedAlbumArtist),
                  )
                  .firstOrNull,
            ),
          )
        : null;

    if (isAlbumCollection &&
        reactiveAlbum != null &&
        reactiveAlbum.releaseDate == null &&
        songsToRender.isNotEmpty) {
      Future.microtask(
        () => ref
            .read(artistAlbumBioServiceProvider)
            .probeAndPersistAlbumReleaseDate(
              titleToRender,
              songsToRender,
              albumArtist: resolvedAlbumArtist,
            ),
      );
    }

    final firstSongYear = songsToRender
        .map((s) => s.year)
        .whereType<int>()
        .where((y) => y > 0)
        .firstOrNull;
    final albumReleaseDisplay = isAlbumCollection
        ? formatReleaseDateDisplay(
            reactiveAlbum?.releaseDate,
            reactiveAlbum?.year ?? firstSongYear,
          )
        : null;

    Future<Album> resolveAlbum() async {
      final existingAlbum = await AlbumKeyUtils.findAlbum(
        DbService.isar,
        albumName: titleToRender,
        albumArtist: resolvedAlbumArtist,
      );
      return existingAlbum ??
          (Album()
            ..name = titleToRender
            ..artist = resolvedAlbumArtist
            ..artPath = artPathToRender ?? activeArtworkPath
            ..year = firstSongYear
            ..dateAdded = DateTime.now());
    }

    Future<Artist> resolveArtist() async {
      final existingArtist = await DbService.isar.artists
          .filter()
          .nameEqualTo(titleToRender)
          .findFirst();
      return existingArtist ??
          (Artist()
            ..name = titleToRender
            ..artPath = artPathToRender ?? activeArtworkPath
            ..artistImageUrl = imageUrl
            ..artistImages = images);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          titleToRender,
          style: AppFonts.jostStyle(
            fontSize: 28,
            fontWeight: FontWeight.bold,
            color: Colors.white,
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        if (subtitleToRender != null ||
            isArtistCollection ||
            albumReleaseDisplay != null) ...[
          const SizedBox(height: 4),
          Text(
            _subtitleWithCount(
              context,
              ref,
              subtitleToRender,
              songsToRender,
              releaseDateDisplay: albumReleaseDisplay,
            ),
            style: AppFonts.jostStyle(
              fontSize: 16,
              color: Colors.white.withValues(alpha: 0.5),
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        const SizedBox(height: 16),
        StandardPlayShuffleBar(
          padding: EdgeInsets.zero,
          onPlayAll: () {
            ref.read(playbackProvider.notifier).setPlaylist(
                  songsToRender,
                  queueName: titleToRender,
                  disableShuffle: true,
                );
          },
          onShuffle: () {
            ref
                .read(playbackProvider.notifier)
                .playShuffled(songsToRender, queueName: titleToRender);
          },
          extraActions: [
            if (isAlbumCollection || isArtistCollection)
              Consumer(
                builder: (context, ref, _) {
                  final bool isFav;
                  if (isAlbumCollection) {
                    final album = ref.watch(libraryProvider.select((l) =>
                        l.albums
                            .where(
                              (a) =>
                                  a.name == titleToRender &&
                                  AlbumKeyUtils.sameArtist(
                                    a.artist,
                                    resolvedAlbumArtist,
                                  ),
                            )
                            .firstOrNull));
                    isFav = album?.isFavorite ?? false;
                  } else {
                    final artist = ref.watch(libraryProvider.select((l) =>
                        l.artists.where((a) => a.name == titleToRender).firstOrNull));
                    isFav = artist?.isFavorite ?? false;
                  }

                  return StandardActionButton(
                    width: 44,
                    onTap: () async {
                      HapticFeedback.lightImpact();
                      if (isAlbumCollection) {
                        final album = ref
                            .read(libraryProvider)
                            .albums
                            .where(
                              (a) =>
                                  a.name == titleToRender &&
                                  AlbumKeyUtils.sameArtist(
                                    a.artist,
                                    resolvedAlbumArtist,
                                  ),
                            )
                            .firstOrNull;
                        if (album != null) {
                          final willBeFav = !album.isFavorite;
                          await ref.read(libraryProvider.notifier).toggleAlbumFavorite(album);
                          scaffoldMessengerKey.currentState?.clearSnackBars();
                          scaffoldMessengerKey.currentState?.showSnackBar(
                            SnackBar(
                              content: Text(willBeFav ? 'Added album to favorites' : 'Removed album from favorites'),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        }
                      } else {
                        final artist = ref
                            .read(libraryProvider)
                            .artists
                            .where((a) => a.name == titleToRender)
                            .firstOrNull;
                        if (artist != null) {
                          final willBeFav = !artist.isFavorite;
                          await ref.read(libraryProvider.notifier).toggleArtistFavorite(artist);
                          scaffoldMessengerKey.currentState?.clearSnackBars();
                          scaffoldMessengerKey.currentState?.showSnackBar(
                            SnackBar(
                              content: Text(willBeFav ? 'Added artist to favorites' : 'Removed artist from favorites'),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        }
                      }
                    },
                    tooltip: isFav ? 'Remove from favorites' : 'Add to favorites',
                    child: Icon(
                      isFav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                      size: 18,
                      color: isFav ? Colors.redAccent : Colors.white,
                    ),
                  );
                },
              ),
            StandardActionButton(
              width: 44,
              onTap: () {
                HapticFeedback.lightImpact();
                _showSortBottomSheet(context, ref);
              },
              tooltip: 'Sort',
              child: const Icon(LucideIcons.arrowUpDown, size: 16, color: Colors.white),
            ),
            if (isAlbumCollection || isArtistCollection)
              StandardActionButton(
                width: 44,
                onTap: () async {
                  HapticFeedback.lightImpact();
                  if (isAlbumCollection) {
                    final album = await resolveAlbum();
                    if (!context.mounted) return;
                    showAlbumAboutSheet(
                      context,
                      album: album,
                      songs: songsToRender,
                    );
                  } else {
                    final artist = await resolveArtist();
                    if (!context.mounted) return;
                    final allSongs = ref.read(libraryProvider).songs;
                    final grouping = AlbumKeyUtils.groupSongsByAlbum(allSongs);
                    final albumKeys = songsToRender
                        .where((s) => s.album != null && s.album!.isNotEmpty)
                        .map(
                          (s) =>
                              grouping.keyBySongPath[s.path.toLowerCase()] ??
                              AlbumKeyUtils.albumGroupKey(
                                s.album!,
                                AlbumKeyUtils.songAlbumOwner(s),
                              ),
                        )
                        .toSet();
                    final albums = ref
                        .read(libraryProvider)
                        .albums
                        .where(
                          (a) => albumKeys.contains(
                            AlbumKeyUtils.albumGroupKey(a.name, a.artist),
                          ),
                        )
                        .toList();
                    showArtistAboutSheet(
                      context,
                      artist: artist,
                      songs: songsToRender,
                      albums: albums,
                    );
                  }
                },
                tooltip: isArtistCollection ? 'About Artist' : 'About Album',
                child: const Icon(LucideIcons.info, size: 17, color: Colors.white),
              ),
            StandardActionButton(
              width: 44,
              onTap: () async {
                HapticFeedback.lightImpact();
                if (reactivePlaylist != null) {
                  showPlaylistOptionsBottomSheet(
                    context: context,
                    ref: ref,
                    playlist: reactivePlaylist,
                    songs: songsToRender,
                  );
                } else if (isSmartPlaylist) {
                  final smart = SmartPlaylist(
                    id: titleToRender.toLowerCase().replaceAll(' ', '_'),
                    title: titleToRender,
                    subtitle: 'Smart Playlist',
                    description: '',
                    icon: LucideIcons.sparkles,
                    gradientColors: const [Color(0xFF7C4DFF), Color(0xFF536DFE)],
                    songs: songsToRender,
                  );
                  showSmartPlaylistOptionsBottomSheet(
                    context: context,
                    ref: ref,
                    smartPlaylist: smart,
                  );
                } else if (isAlbumCollection) {
                  final album = await resolveAlbum();
                  if (!context.mounted) return;
                  await showAlbumOptionsBottomSheet(
                    context: context,
                    ref: ref,
                    album: album,
                  );
                } else if (isArtistCollection) {
                  final artist = await resolveArtist();
                  if (!context.mounted) return;
                  await showArtistOptionsBottomSheet(
                    context: context,
                    ref: ref,
                    artist: artist,
                  );
                } else {
                  showCollectionOptionsBottomSheet(
                    context: context,
                    ref: ref,
                    title: titleToRender,
                    subtitle: subtitleToRender,
                    artPath: artPathToRender,
                    imageUrl: imageUrl,
                    images: images,
                    songs: songsToRender,
                  );
                }
              },
              tooltip: 'More Options',
              child: const Icon(
                LucideIcons.moreHorizontal,
                size: 18,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ],
    );
  }

  void _showSortBottomSheet(BuildContext context, WidgetRef ref) {
    showModalBottomSheet(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        final l10n = AppLocalizations.of(context)!;
        final settings = ref.watch(settingsProvider);
        final accentColor = Color(settings.accentColor);

        final nav = ref.read(appNavigationProvider);

        final titleToRender = playlist?.name ??
            (nav.activeItem == NavItem.collectionDetail && nav.collectionTitle != null
                ? nav.collectionTitle!
                : title);

        final bool isSmartPlaylist = subtitle == 'Smart Playlist' ||
            (nav.activeItem == NavItem.collectionDetail && nav.collectionSubtitle == 'Smart Playlist');

        final bool isArtistCollection = playlist == null &&
            !isSmartPlaylist &&
            (nav.highlightItem == NavItem.artists ||
                subtitle == l10n.artist ||
                subtitle?.toLowerCase() == 'artist' ||
                subtitle == l10n.artists);

        final bool isPlaylistCollection = !isSmartPlaylist &&
            (playlist != null ||
                nav.highlightItem == NavItem.playlists ||
                subtitle == 'Playlist');

        final bool isAlbumCollection = playlist == null &&
            !isArtistCollection &&
            !isPlaylistCollection &&
            subtitle != l10n.genre &&
            subtitle?.toLowerCase() != 'genre';

        final int sortIdx;
        final bool isAscending;

        final bool isTopPlayedSmart = isSmartPlaylist &&
            (titleToRender.contains('Most Played') ||
                titleToRender.contains('Top') ||
                titleToRender == 'Top Songs');

        final bool isRecentlyAddedSmart = isSmartPlaylist &&
            (titleToRender.contains('Recently Added') ||
                titleToRender.contains('Newly Added'));

        if (isAlbumCollection) {
          sortIdx = settings.albumDetailSortOptionIndex;
          isAscending = settings.albumDetailSortAscending;
        } else if (isArtistCollection) {
          sortIdx = settings.artistDetailSortOptionIndex;
          isAscending = settings.artistDetailSortAscending;
        } else if (isPlaylistCollection) {
          sortIdx = settings.playlistDetailSortOptionIndex;
          isAscending = settings.playlistDetailSortAscending;
        } else if (isSmartPlaylist) {
          final customSort = settings.collectionSortOptionIndex;
          final customAsc = settings.collectionSortAscending;
          if (customSort != 0) {
            sortIdx = customSort;
            isAscending = customAsc;
          } else if (isTopPlayedSmart) {
            sortIdx = CollectionSortOption.playCount.index;
            isAscending = false;
          } else if (isRecentlyAddedSmart) {
            sortIdx = CollectionSortOption.dateAdded.index;
            isAscending = false;
          } else {
            sortIdx = -1;
            isAscending = false;
          }
        } else {
          sortIdx = settings.collectionSortOptionIndex;
          isAscending = settings.collectionSortAscending;
        }

        void updateSortAsc(bool asc) {
          final notifier = ref.read(settingsProvider.notifier);
          if (isAlbumCollection) {
            notifier.updateAlbumDetailSortAscending(asc);
          } else if (isArtistCollection) {
            notifier.updateArtistDetailSortAscending(asc);
          } else if (isPlaylistCollection) {
            notifier.updatePlaylistDetailSortAscending(asc);
          } else {
            notifier.updateCollectionSortAscending(asc);
          }
        }

        void updateSortIndex(int index) {
          final notifier = ref.read(settingsProvider.notifier);
          final defaultAsc = (index == CollectionSortOption.playCount.index ||
                              index == CollectionSortOption.dateAdded.index ||
                              index == CollectionSortOption.year.index)
              ? false
              : true;
          updateSortAsc(defaultAsc);
          if (isAlbumCollection) {
            notifier.updateAlbumDetailSortOptionIndex(index);
          } else if (isArtistCollection) {
            notifier.updateArtistDetailSortOptionIndex(index);
          } else if (isPlaylistCollection) {
            notifier.updatePlaylistDetailSortOptionIndex(index);
          } else {
            notifier.updateCollectionSortOptionIndex(index);
          }
        }

        final useBlur = !settings.disableBlur && !settings.isBatterySaverActive;
        final isPureBlack = settings.isBatterySaverActive || (settings.darkTheme && !useBlur);
        final sectionBg = useBlur
            ? Colors.white.withValues(alpha: 0.05)
            : (isPureBlack ? const Color(0xFF161618) : const Color(0xFF28282C));

        return AppBottomSheetContainer(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(left: 8.0),
                    child: Text(
                      l10n.sortOrder,
                      style: AppFonts.jostStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      HapticFeedback.lightImpact();
                      updateSortAsc(!isAscending);
                    },
                    icon: Icon(
                      isAscending
                          ? ((sortIdx == CollectionSortOption.title.index || sortIdx == CollectionSortOption.artist.index || sortIdx == CollectionSortOption.album.index)
                              ? LucideIcons.arrowUpAZ
                              : LucideIcons.arrowUp)
                          : ((sortIdx == CollectionSortOption.title.index || sortIdx == CollectionSortOption.artist.index || sortIdx == CollectionSortOption.album.index)
                              ? LucideIcons.arrowDownAZ
                              : LucideIcons.arrowDown),
                      size: 18,
                    ),
                    label: Text(
                      _collectionSortDirectionLabel(sortIdx, isAscending),
                    ),
                    style: TextButton.styleFrom(
                      foregroundColor: accentColor,
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ],
              ),
              const Divider(color: Colors.white10, height: 24),
              Flexible(
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 8.0),
                    child: PremiumSection(
                      borderRadius: BorderRadius.circular(20),
                      padding: EdgeInsets.zero,
                      useExpanded: false,
                      backgroundColor: sectionBg,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _SortOption(
                            label: 'Track #',
                            icon: LucideIcons.list,
                            isSelected: sortIdx == CollectionSortOption.trackNumber.index,
                            accentColor: accentColor,
                            isLast: false,
                            onTap: () {
                              HapticFeedback.lightImpact();
                              updateSortIndex(CollectionSortOption.trackNumber.index);
                              Navigator.pop(context);
                            },
                          ),
                          const Divider(color: Colors.white10, height: 1, indent: 20, endIndent: 20),
                          _SortOption(
                            label: l10n.title,
                            icon: LucideIcons.type,
                            isSelected: sortIdx == CollectionSortOption.title.index,
                            accentColor: accentColor,
                            isLast: false,
                            onTap: () {
                              HapticFeedback.lightImpact();
                              updateSortIndex(CollectionSortOption.title.index);
                              Navigator.pop(context);
                            },
                          ),
                          if (!isArtistCollection) ...[
                            const Divider(color: Colors.white10, height: 1, indent: 20, endIndent: 20),
                            _SortOption(
                              label: l10n.artist,
                              icon: LucideIcons.mic2,
                              isSelected: sortIdx == CollectionSortOption.artist.index,
                              accentColor: accentColor,
                              isLast: false,
                              onTap: () {
                                HapticFeedback.lightImpact();
                                updateSortIndex(CollectionSortOption.artist.index);
                                Navigator.pop(context);
                              },
                            ),
                          ],
                          if (!isAlbumCollection) ...[
                            const Divider(color: Colors.white10, height: 1, indent: 20, endIndent: 20),
                            _SortOption(
                              label: l10n.album,
                              icon: LucideIcons.disc,
                              isSelected: sortIdx == CollectionSortOption.album.index,
                              accentColor: accentColor,
                              isLast: false,
                              onTap: () {
                                HapticFeedback.lightImpact();
                                updateSortIndex(CollectionSortOption.album.index);
                                Navigator.pop(context);
                              },
                            ),
                          ],
                          const Divider(color: Colors.white10, height: 1, indent: 20, endIndent: 20),
                          _SortOption(
                            label: l10n.mostPlayed,
                            icon: LucideIcons.trendingUp,
                            isSelected: sortIdx == CollectionSortOption.playCount.index,
                            accentColor: accentColor,
                            isLast: false,
                            onTap: () {
                              HapticFeedback.lightImpact();
                              updateSortIndex(CollectionSortOption.playCount.index);
                              Navigator.pop(context);
                            },
                          ),
                          const Divider(color: Colors.white10, height: 1, indent: 20, endIndent: 20),
                          _SortOption(
                            label: l10n.duration,
                            icon: LucideIcons.clock,
                            isSelected: sortIdx == CollectionSortOption.duration.index,
                            accentColor: accentColor,
                            isLast: false,
                            onTap: () {
                              HapticFeedback.lightImpact();
                              updateSortIndex(CollectionSortOption.duration.index);
                              Navigator.pop(context);
                            },
                          ),
                          const Divider(color: Colors.white10, height: 1, indent: 20, endIndent: 20),
                          _SortOption(
                            label: l10n.year,
                            icon: LucideIcons.calendarDays,
                            isSelected: sortIdx == CollectionSortOption.year.index,
                            accentColor: accentColor,
                            isLast: false,
                            onTap: () {
                              HapticFeedback.lightImpact();
                              updateSortIndex(CollectionSortOption.year.index);
                              Navigator.pop(context);
                            },
                          ),
                          const Divider(color: Colors.white10, height: 1, indent: 20, endIndent: 20),
                          _SortOption(
                            label: l10n.dateAdded,
                            icon: LucideIcons.calendar,
                            isSelected: sortIdx == CollectionSortOption.dateAdded.index,
                            accentColor: accentColor,
                            isLast: true,
                            onTap: () {
                              HapticFeedback.lightImpact();
                              updateSortIndex(CollectionSortOption.dateAdded.index);
                              Navigator.pop(context);
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SortOption extends StatefulWidget {
  final String label;
  final IconData icon;
  final bool isSelected;
  final Color accentColor;
  final bool isLast;
  final VoidCallback onTap;

  const _SortOption({
    required this.label,
    required this.icon,
    required this.isSelected,
    required this.accentColor,
    required this.isLast,
    required this.onTap,
  });

  @override
  State<_SortOption> createState() => _SortOptionState();
}

class _SortOptionState extends State<_SortOption> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        MouseRegion(
          onEnter: (_) => setState(() => _isHovered = true),
          onExit: (_) => setState(() => _isHovered = false),
          cursor: SystemMouseCursors.click,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            curve: Curves.easeOutCubic,
            margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: _isHovered
                  ? Colors.white.withValues(alpha: 0.12)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                mouseCursor: SystemMouseCursors.click,
                hoverColor: Colors.transparent,
                onTap: widget.onTap,
                borderRadius: BorderRadius.circular(16),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                  child: Row(
                    children: [
                      Icon(
                        widget.icon,
                        size: 22,
                        color: widget.isSelected
                            ? widget.accentColor
                            : Colors.white.withValues(alpha: 0.9),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Text(
                          widget.label,
                          style: AppFonts.jostStyle(
                            color: widget.isSelected
                                ? Colors.white
                                : Colors.white.withValues(alpha: 0.9),
                            fontWeight: widget.isSelected || _isHovered ? FontWeight.w600 : FontWeight.w500,
                            fontSize: 16,
                          ),
                        ),
                      ),
                      if (widget.isSelected)
                        Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: widget.accentColor,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Icon(
                            LucideIcons.check,
                            color: Colors.white,
                            size: 14,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (!widget.isLast)
          const Divider(color: Colors.white10, height: 1, indent: 20, endIndent: 20),
      ],
    );
  }
}


String _collectionSortDirectionLabel(int sortIdx, bool isAsc) {
  if (sortIdx == CollectionSortOption.title.index ||
      sortIdx == CollectionSortOption.artist.index ||
      sortIdx == CollectionSortOption.album.index) {
    return isAsc ? 'A → Z' : 'Z → A';
  } else if (sortIdx == CollectionSortOption.dateAdded.index) {
    return isAsc ? 'Oldest first' : 'Newest first';
  } else if (sortIdx == CollectionSortOption.year.index) {
    return isAsc ? 'Oldest year' : 'Newest year';
  } else if (sortIdx == CollectionSortOption.playCount.index) {
    return isAsc ? 'Least played' : 'Most played';
  } else if (sortIdx == CollectionSortOption.duration.index) {
    return isAsc ? 'Shortest first' : 'Longest first';
  }
  return isAsc ? 'A → Z' : 'Z → A';
}

