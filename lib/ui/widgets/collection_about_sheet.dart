import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:looper_player/core/app_fonts.dart';
import 'package:looper_player/features/library/data/album_key_utils.dart';
import 'package:looper_player/features/library/data/artist_album_bio_service.dart';
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/library/domain/release_date_utils.dart';
import 'package:looper_player/features/library/presentation/library_notifier.dart';
import 'package:looper_player/features/settings/presentation/settings_notifier.dart';
import 'package:looper_player/ui/widgets/artist_image.dart';
import 'package:looper_player/ui/widgets/premium_section.dart';

void showArtistAboutSheet(
  BuildContext context, {
  required Artist artist,
  required List<Song> songs,
  required List<Album> albums,
}) {
  showModalBottomSheet(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (_) => CollectionAboutSheet.artist(
      artist: artist,
      songs: songs,
      albums: albums,
    ),
  );
}

void showAlbumAboutSheet(
  BuildContext context, {
  required Album album,
  required List<Song> songs,
}) {
  showModalBottomSheet(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.6),
    builder: (_) => CollectionAboutSheet.album(album: album, songs: songs),
  );
}

class CollectionAboutSheet extends ConsumerStatefulWidget {
  final Artist? artist;
  final Album? album;
  final List<Song> songs;
  final List<Album> artistAlbums;

  const CollectionAboutSheet._({
    this.artist,
    this.album,
    required this.songs,
    this.artistAlbums = const [],
  });

  factory CollectionAboutSheet.artist({
    required Artist artist,
    required List<Song> songs,
    required List<Album> albums,
  }) => CollectionAboutSheet._(
    artist: artist,
    songs: songs,
    artistAlbums: albums,
  );

  factory CollectionAboutSheet.album({
    required Album album,
    required List<Song> songs,
  }) => CollectionAboutSheet._(album: album, songs: songs);

  @override
  ConsumerState<CollectionAboutSheet> createState() =>
      _CollectionAboutSheetState();
}

class _CollectionAboutSheetState extends ConsumerState<CollectionAboutSheet> {
  CollectionBioResult? _bio;
  bool _isLoading = true;

  bool get _isArtist => widget.artist != null;

  @override
  void initState() {
    super.initState();
    _loadBio();
  }

  Future<void> _loadBio({bool forceRefresh = false}) async {
    if (mounted) {
      setState(() => _isLoading = true);
    }
    final service = ref.read(artistAlbumBioServiceProvider);
    CollectionBioResult? fetched;
    if (_isArtist) {
      fetched = await service.fetchArtistBio(
        widget.artist!.name,
        forceRefresh: forceRefresh,
      );
    } else if (widget.album != null) {
      fetched = await service.fetchAlbumBio(
        widget.album!.name,
        artistName: widget.album!.artist,
        localSongs: widget.songs,
        forceRefresh: forceRefresh,
      );
    }
    if (mounted) {
      setState(() {
        _bio = fetched;
        _isLoading = false;
      });
    }
  }

  String _formatDuration(int totalMs) {
    if (totalMs <= 0) return '0 min';
    final d = Duration(milliseconds: totalMs);
    final h = d.inHours;
    final m = d.inMinutes % 60;
    if (h > 0) return m > 0 ? '${h}h ${m}m' : '${h}h';
    if (m > 0) return '${m}m';
    return '${d.inSeconds}s';
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final accentColor = Color(settings.accentColor);
    final useBlur = !settings.disableBlur && !settings.isBatterySaverActive;
    final isPureBlack =
        settings.isBatterySaverActive || (settings.darkTheme && !useBlur);

    final sheetBg = isPureBlack
        ? Colors.black
        : (useBlur ? const Color(0x66161618) : const Color(0xFF161616));

    final liveAlbum = widget.album == null
        ? null
        : ref.watch(
            libraryProvider.select(
              (l) => l.albums
                  .where(
                    (a) =>
                        a.id == widget.album!.id ||
                        (a.name == widget.album!.name &&
                            AlbumKeyUtils.sameArtist(
                              a.artist,
                              widget.album!.artist,
                            )),
                  )
                  .firstOrNull,
            ),
          ) ??
          widget.album;

    final title = _isArtist ? widget.artist!.name : liveAlbum!.name;
    final subtitle = _isArtist
        ? 'Artist'
        : (liveAlbum?.artist?.isNotEmpty == true
              ? liveAlbum!.artist!
              : 'Album');

    final totalMs = widget.songs.fold<int>(
      0,
      (acc, s) => acc + (s.duration ?? 0),
    );
    final totalPlays = widget.songs.fold<int>(
      0,
      (acc, s) => acc + s.playCount,
    );
    final firstSongYear = widget.songs
        .map((s) => s.year)
        .whereType<int>()
        .where((y) => y > 0)
        .firstOrNull;
    final releaseDateDisplay = _isArtist
        ? null
        : formatReleaseDateDisplay(
            _bio?.releaseDate ?? liveAlbum?.releaseDate,
            liveAlbum?.year ?? firstSongYear,
          );

    final localGenres = widget.songs
        .map((s) => s.genre?.trim())
        .whereType<String>()
        .where((g) => g.isNotEmpty)
        .toSet()
        .toList();
    final combinedTags = <String>{
      ...localGenres,
      ...?_bio?.tags,
    }.take(6).toList();

    final artistImg = widget.artist?.artistImageUrl;
    final artistIsNet = artistImg != null && artistImg.startsWith('http');

    final maxSheetHeight = MediaQuery.of(context).size.height * 0.82;

    Widget content = Container(
      constraints: BoxConstraints(maxHeight: maxSheetHeight, maxWidth: 640),
      decoration: BoxDecoration(
        color: sheetBg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        border: Border.all(
          color: isPureBlack
              ? Colors.white12
              : Colors.white.withValues(alpha: 0.12),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 12),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.24),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 28),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      ArtistImage(
                        images: widget.artist?.artistImages,
                        imagePath: _isArtist
                            ? (artistIsNet
                                  ? widget.artist?.artPath
                                  : (artistImg ?? widget.artist?.artPath))
                            : liveAlbum?.artPath,
                        imageUrl: _isArtist && artistIsNet ? artistImg : null,
                        width: 76,
                        height: 76,
                        borderRadius: BorderRadius.circular(
                          _isArtist ? 38 : 14,
                        ),
                        placeholder: Container(
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.06),
                            borderRadius: BorderRadius.circular(
                              _isArtist ? 38 : 14,
                            ),
                          ),
                          child: Icon(
                            _isArtist ? LucideIcons.user : LucideIcons.disc,
                            size: 30,
                            color: Colors.white54,
                          ),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: AppFonts.jostStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _bio?.subtitle?.isNotEmpty == true && _isArtist
                                  ? '$subtitle · ${_bio!.subtitle}'
                                  : subtitle,
                              style: AppFonts.jostStyle(
                                fontSize: 13.5,
                                color: Colors.white60,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (releaseDateDisplay != null ||
                                _bio?.origin != null ||
                                _bio?.activeSpan != null) ...[
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                runSpacing: 6,
                                children: [
                                  if (releaseDateDisplay != null)
                                    _MetaPill(
                                      icon: LucideIcons.calendar,
                                      label: 'Released $releaseDateDisplay',
                                      accent: accentColor,
                                    ),
                                  if (_bio?.origin != null &&
                                      _bio!.origin!.isNotEmpty)
                                    _MetaPill(
                                      icon: _isArtist
                                          ? LucideIcons.mapPin
                                          : LucideIcons.disc,
                                      label: _bio!.origin!,
                                      accent: accentColor,
                                    ),
                                  if (_bio?.activeSpan != null &&
                                      _bio!.activeSpan!.isNotEmpty)
                                    _MetaPill(
                                      icon: LucideIcons.clock,
                                      label: _bio!.activeSpan!,
                                      accent: accentColor,
                                    ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),

                  // Library Stats
                  PremiumSection(
                    borderRadius: BorderRadius.circular(18),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 14,
                    ),
                    useExpanded: false,
                    backgroundColor: useBlur
                        ? Colors.white.withValues(alpha: 0.05)
                        : Colors.white.withValues(alpha: 0.04),
                    child: Row(
                      children: [
                        _StatCell(
                          label: 'Tracks',
                          value: '${widget.songs.length}',
                        ),
                        if (_isArtist)
                          _StatCell(
                            label: 'Albums',
                            value: '${widget.artistAlbums.length}',
                          ),
                        _StatCell(
                          label: 'Duration',
                          value: _formatDuration(totalMs),
                        ),
                        _StatCell(label: 'Plays', value: '$totalPlays'),
                      ],
                    ),
                  ),

                  if (combinedTags.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: combinedTags
                          .map(
                            (tag) => Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: accentColor.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: accentColor.withValues(alpha: 0.3),
                                ),
                              ),
                              child: Text(
                                tag,
                                style: AppFonts.jostStyle(
                                  fontSize: 12,
                                  color: Colors.white.withValues(alpha: 0.9),
                                ),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                  ],

                  const SizedBox(height: 18),

                  // Online Biography
                  PremiumSection(
                    borderRadius: BorderRadius.circular(18),
                    padding: const EdgeInsets.all(16),
                    useExpanded: false,
                    backgroundColor: useBlur
                        ? Colors.white.withValues(alpha: 0.05)
                        : Colors.white.withValues(alpha: 0.04),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  LucideIcons.bookOpen,
                                  size: 16,
                                  color: accentColor,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  _isArtist
                                      ? 'Artist Biography'
                                      : 'Album Overview',
                                  style: AppFonts.jostStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                            IconButton(
                              onPressed: _isLoading
                                  ? null
                                  : () {
                                      HapticFeedback.lightImpact();
                                      _loadBio(forceRefresh: true);
                                    },
                              icon: Icon(
                                LucideIcons.refreshCw,
                                size: 15,
                                color: _isLoading
                                    ? Colors.white24
                                    : Colors.white60,
                              ),
                              tooltip: 'Refresh online biography',
                              visualDensity: VisualDensity.compact,
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        if (_isLoading)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 16),
                            child: Center(
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white54,
                              ),
                            ),
                          )
                        else if (_bio?.summary != null &&
                            _bio!.summary!.trim().isNotEmpty) ...[
                          SelectableText(
                            _bio!.summary!,
                            style: AppFonts.jostStyle(
                              fontSize: 13.5,
                              height: 1.55,
                              color: Colors.white.withValues(alpha: 0.85),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              if (_bio?.sourceUrl != null)
                                InkWell(
                                  borderRadius: BorderRadius.circular(8),
                                  onTap: () {
                                    final uri = Uri.tryParse(_bio!.sourceUrl!);
                                    if (uri != null) {
                                      launchUrl(
                                        uri,
                                        mode: LaunchMode.externalApplication,
                                      );
                                    }
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 4,
                                      horizontal: 2,
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          LucideIcons.externalLink,
                                          size: 13,
                                          color: accentColor,
                                        ),
                                        const SizedBox(width: 6),
                                        Text(
                                          'Source: ${_bio?.sourceName ?? 'Wikipedia'}',
                                          style: AppFonts.jostStyle(
                                            fontSize: 12,
                                            color: accentColor,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                )
                              else if (_bio?.sourceName != null)
                                Text(
                                  'Source: ${_bio!.sourceName}',
                                  style: AppFonts.jostStyle(
                                    fontSize: 12,
                                    color: Colors.white38,
                                  ),
                                ),
                            ],
                          ),
                        ] else
                          Text(
                            settings.enableInternet
                                ? (_isArtist
                                      ? 'No online biography was found for "${widget.artist!.name}".'
                                      : 'No online overview was found for "${liveAlbum!.name}".')
                                : 'Online access is disabled. Enable Internet Features in Settings to load biographies.',
                            style: AppFonts.jostStyle(
                              fontSize: 13,
                              height: 1.45,
                              color: Colors.white54,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );

    if (useBlur && !isPureBlack) {
      content = ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
          child: content,
        ),
      );
    }

    return Align(
      heightFactor: 1.0,
      alignment: Alignment.bottomCenter,
      child: content,
    );
  }
}

class _MetaPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color accent;

  const _MetaPill({
    required this.icon,
    required this.label,
    required this.accent,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: accent),
          const SizedBox(width: 5),
          Text(
            label,
            style: AppFonts.jostStyle(fontSize: 11.5, color: Colors.white70),
          ),
        ],
      ),
    );
  }
}

class _StatCell extends StatelessWidget {
  final String label;
  final String value;

  const _StatCell({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: AppFonts.jostStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: Colors.white,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: AppFonts.jostStyle(fontSize: 11.5, color: Colors.white54),
          ),
        ],
      ),
    );
  }
}
