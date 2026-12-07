import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:isar/isar.dart';
import 'package:looper_player/core/app_fonts.dart';
import 'package:looper_player/core/db_service.dart';
import 'package:looper_player/core/navigation_provider.dart';
import 'package:looper_player/features/library/data/album_key_utils.dart';
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/settings/presentation/settings_notifier.dart';
import 'package:looper_player/l10n/app_localizations.dart';

/// Navigates to the collection page for [song]'s artist.
///
/// Captures [navNotifier] synchronously before querying Isar so navigation stays
/// safe even if the calling widget unmounts during the database lookup.
Future<void> navigateToArtist(
  NavigationNotifier navNotifier,
  Song song,
  AppLocalizations l10n,
) async {
  final artistName = song.artist;
  if (artistName == null || artistName.isEmpty) return;

  final artistSongs = await DbService.isar.songs
      .filter()
      .artistEqualTo(artistName)
      .or()
      .albumArtistEqualTo(artistName)
      .findAll();

  final artist = await DbService.isar.artists
      .filter()
      .nameEqualTo(artistName)
      .findFirst();

  navNotifier.showCollection(
    title: artistName,
    subtitle: l10n.artists,
    art: artist?.artPath ?? song.artPath,
    imageUrl: artist?.artistImageUrl,
    images: artist?.artistImages ?? const [],
    songs: artistSongs,
    highlightItem: NavItem.artists,
  );
}

/// Navigates to the collection page for [song]'s album.
///
/// Captures [navNotifier] synchronously before querying Isar so navigation stays
/// safe even if the calling widget unmounts during the database lookup.
Future<void> navigateToAlbum(
  NavigationNotifier navNotifier,
  Song song,
) async {
  final albumName = song.album;
  if (albumName == null || albumName.isEmpty) return;

  final ownerArtist = AlbumKeyUtils.songAlbumOwner(song);
  final albumSongs = await AlbumKeyUtils.querySongsForAlbum(
    DbService.isar,
    albumName: albumName,
    albumArtist: ownerArtist,
  );

  final album = await AlbumKeyUtils.findAlbum(
    DbService.isar,
    albumName: albumName,
    albumArtist: ownerArtist,
  );

  final displayArtist =
      AlbumKeyUtils.resolveAlbumDisplayArtist(albumSongs, album?.artist) ??
      ownerArtist;

  navNotifier.showCollection(
    title: albumName,
    subtitle: displayArtist,
    artist: displayArtist,
    art: album?.artPath ?? song.artPath,
    songs: albumSongs,
    highlightItem: NavItem.albums,
  );
}

/// Song subtitle showing clickable, hover-highlighted artist and album links.
class HoverableSongSubtitle extends ConsumerStatefulWidget {
  final Song song;
  final bool showAlbum;
  final AppLocalizations l10n;
  final Color? baseColor;
  final VoidCallback? onBeforeNavigate;

  const HoverableSongSubtitle({
    super.key,
    required this.song,
    required this.l10n,
    this.showAlbum = true,
    this.baseColor,
    this.onBeforeNavigate,
  });

  @override
  ConsumerState<HoverableSongSubtitle> createState() =>
      _HoverableSongSubtitleState();
}

class _HoverableSongSubtitleState extends ConsumerState<HoverableSongSubtitle> {
  bool _hoverArtist = false;
  bool _hoverAlbum = false;
  bool _disposed = false;

  late final TapGestureRecognizer _artistRecognizer;
  late final TapGestureRecognizer _albumRecognizer;

  @override
  void initState() {
    super.initState();
    _artistRecognizer = TapGestureRecognizer()..onTap = _handleArtistTap;
    _albumRecognizer = TapGestureRecognizer()..onTap = _handleAlbumTap;
  }

  @override
  void didUpdateWidget(covariant HoverableSongSubtitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.song.path != widget.song.path) {
      _hoverArtist = false;
      _hoverAlbum = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _artistRecognizer
      ..onTap = null
      ..dispose();
    _albumRecognizer
      ..onTap = null
      ..dispose();
    super.dispose();
  }

  // TextSpan keeps validForMouseTracker == true after its State disposes, so
  // MouseTracker may fire onExit after unmount; always guard with mounted.
  void _handleArtistEnter(PointerEnterEvent _) {
    if (!mounted || _disposed || _hoverArtist) return;
    setState(() => _hoverArtist = true);
  }

  void _handleArtistExit(PointerExitEvent _) {
    if (!mounted || _disposed || !_hoverArtist) return;
    setState(() => _hoverArtist = false);
  }

  void _handleAlbumEnter(PointerEnterEvent _) {
    if (!mounted || _disposed || _hoverAlbum) return;
    setState(() => _hoverAlbum = true);
  }

  void _handleAlbumExit(PointerExitEvent _) {
    if (!mounted || _disposed || !_hoverAlbum) return;
    setState(() => _hoverAlbum = false);
  }

  void _handleArtistTap() {
    if (!mounted || _disposed) return;
    final navNotifier = ref.read(appNavigationProvider.notifier);
    final song = widget.song;
    final l10n = widget.l10n;
    widget.onBeforeNavigate?.call();
    navigateToArtist(navNotifier, song, l10n);
  }

  void _handleAlbumTap() {
    if (!mounted || _disposed) return;
    final navNotifier = ref.read(appNavigationProvider.notifier);
    final song = widget.song;
    widget.onBeforeNavigate?.call();
    navigateToAlbum(navNotifier, song);
  }

  @override
  Widget build(BuildContext context) {
    final artist = widget.song.artist ?? widget.l10n.unknownArtist;
    final album = widget.song.album;
    final hasAlbum = widget.showAlbum && album != null && album.isNotEmpty;
    final accentColor = Color(
      ref.watch(settingsProvider.select((s) => s.accentColor)),
    );
    final mutedColor = widget.baseColor ?? Colors.white.withValues(alpha: 0.5);

    final defaultStyle = AppFonts.jostStyle(
      color: mutedColor,
      fontSize: 13,
    );

    return Text.rich(
      TextSpan(
        style: defaultStyle,
        children: [
          TextSpan(
            text: artist,
            style: defaultStyle.copyWith(
              color: _hoverArtist ? accentColor : mutedColor,
              decoration:
                  _hoverArtist ? TextDecoration.underline : TextDecoration.none,
              decorationColor: accentColor,
            ),
            mouseCursor: SystemMouseCursors.click,
            onEnter: _handleArtistEnter,
            onExit: _handleArtistExit,
            recognizer: _artistRecognizer,
          ),
          if (hasAlbum) ...[
            TextSpan(
              text: ' · ',
              style: defaultStyle,
            ),
            TextSpan(
              text: album,
              style: defaultStyle.copyWith(
                color: _hoverAlbum ? accentColor : mutedColor,
                decoration:
                    _hoverAlbum ? TextDecoration.underline : TextDecoration.none,
                decorationColor: accentColor,
              ),
              mouseCursor: SystemMouseCursors.click,
              onEnter: _handleAlbumEnter,
              onExit: _handleAlbumExit,
              recognizer: _albumRecognizer,
            ),
          ],
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}
