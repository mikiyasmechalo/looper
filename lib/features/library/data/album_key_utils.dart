import 'package:isar/isar.dart';
import 'package:looper_player/features/library/domain/models/models.dart';

/// Shared normalization, grouping, and lookup helpers for [Album] records.
///
/// Ensures albums are uniquely identified by `(albumName, albumArtist)` rather
/// than album title alone, and always prefers non-empty `albumArtist` tags over
/// per-track `artist` tags (which often list featured collaborators).
class AlbumKeyUtils {
  /// Trims [raw] and returns `null` if blank.
  static String? cleanText(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Resolves the canonical album owner artist for a single [song], preferring
  /// non-empty `albumArtist` and falling back to `artist`.
  static String? songAlbumOwner(Song song) =>
      cleanText(song.albumArtist) ?? cleanText(song.artist);

  /// Normalized composite key `name||artist` (lowercase, trimmed) for maps/caching.
  static String albumGroupKey(String albumName, String? albumArtist) {
    final normName = albumName.trim().toLowerCase();
    final normArtist = (cleanText(albumArtist) ?? '').toLowerCase();
    return '$normName||$normArtist';
  }

  /// Case-insensitive comparison between two optional artist strings.
  static bool sameArtist(String? a, String? b) {
    final ca = cleanText(a);
    final cb = cleanText(b);
    if (ca == null && cb == null) return true;
    if (ca == null || cb == null) return false;
    return ca.toLowerCase() == cb.toLowerCase();
  }

  /// Returns `true` when [song] belongs to the album identified by [albumName]
  /// and optional [albumArtist].
  static bool songMatchesAlbum(
    Song song, {
    required String albumName,
    String? albumArtist,
  }) {
    final songAlbum = cleanText(song.album);
    if (songAlbum == null ||
        songAlbum.toLowerCase() != albumName.trim().toLowerCase()) {
      return false;
    }

    final targetArtist = cleanText(albumArtist);
    if (targetArtist == null) {
      return true;
    }

    final owner = songAlbumOwner(song);
    if (owner == null) return false;
    return owner.toLowerCase() == targetArtist.toLowerCase();
  }

  /// Filters an iterable of songs to those matching `(albumName, albumArtist)`.
  static List<Song> filterSongsForAlbum(
    Iterable<Song> songs, {
    required String albumName,
    String? albumArtist,
  }) {
    return songs
        .where(
          (s) => songMatchesAlbum(
            s,
            albumName: albumName,
            albumArtist: albumArtist,
          ),
        )
        .toList();
  }

  /// Resolves the authoritative display/album artist from [songs] using the
  /// majority non-empty `song.albumArtist` tag first, falling back to
  /// [storedAlbumArtist] and finally common `song.artist`.
  static String? resolveAlbumDisplayArtist(
    Iterable<Song> songs, [
    String? storedAlbumArtist,
  ]) {
    final songList = songs.toList();
    final albumArtistCounts = <String, int>{};
    final albumArtistCasing = <String, String>{};

    for (final s in songList) {
      final aa = cleanText(s.albumArtist);
      if (aa == null) continue;
      final key = aa.toLowerCase();
      albumArtistCounts[key] = (albumArtistCounts[key] ?? 0) + 1;
      albumArtistCasing.putIfAbsent(key, () => aa);
    }

    if (albumArtistCounts.isNotEmpty) {
      final bestKey = albumArtistCounts.entries
          .reduce((a, b) => a.value >= b.value ? a : b)
          .key;
      return albumArtistCasing[bestKey];
    }

    final stored = cleanText(storedAlbumArtist);
    if (stored != null) return stored;

    final trackArtistCounts = <String, int>{};
    final trackArtistCasing = <String, String>{};
    for (final s in songList) {
      final ta = cleanText(s.artist);
      if (ta == null) continue;
      final key = ta.toLowerCase();
      trackArtistCounts[key] = (trackArtistCounts[key] ?? 0) + 1;
      trackArtistCasing.putIfAbsent(key, () => ta);
    }
    if (trackArtistCounts.isNotEmpty) {
      final bestKey = trackArtistCounts.entries
          .reduce((a, b) => a.value >= b.value ? a : b)
          .key;
      return trackArtistCasing[bestKey];
    }

    return null;
  }

  /// Queries Isar for all songs matching [albumName] (and scoped to [albumArtist]
  /// when provided).
  static Future<List<Song>> querySongsForAlbum(
    Isar isar, {
    required String albumName,
    String? albumArtist,
  }) async {
    final byTitle = await isar.songs
        .filter()
        .albumEqualTo(albumName, caseSensitive: false)
        .findAll();
    if (cleanText(albumArtist) == null) {
      return byTitle;
    }
    return byTitle
        .where(
          (s) => songMatchesAlbum(
            s,
            albumName: albumName,
            albumArtist: albumArtist,
          ),
        )
        .toList();
  }

  /// Finds an [Album] record matching `(albumName, albumArtist)`.
  static Future<Album?> findAlbum(
    Isar isar, {
    required String albumName,
    String? albumArtist,
  }) async {
    final candidates = await isar.albums
        .filter()
        .nameEqualTo(albumName, caseSensitive: false)
        .findAll();
    if (candidates.isEmpty) return null;

    final targetArtist = cleanText(albumArtist);
    if (targetArtist != null) {
      for (final a in candidates) {
        if (sameArtist(a.artist, targetArtist)) {
          return a;
        }
      }
      return null;
    }
    return candidates.first;
  }

  /// Reconciles `Album` rows with current `Song` records:
  /// 1. Splits any previously merged same-named albums whose tracks belong to
  ///    different album owners (`albumArtist ?? artist`).
  /// 2. Updates `Album.artist` when tracks carry an authoritative `albumArtist`
  ///    instead of an old per-track featured `artist`.
  /// 3. Removes empty orphaned `Album` rows.
  static Future<void> reconcileAlbumsWithSongs(Isar isar) async {
    final allSongs = await isar.songs.where().findAll();
    final allAlbums = await isar.albums.where().findAll();

    // Group songs by (albumTitleLower, ownerArtistLower)
    final Map<String, List<Song>> groupedSongs = {};
    final Map<String, String> canonicalTitle = {};
    final Map<String, String?> canonicalOwner = {};

    for (final song in allSongs) {
      final title = cleanText(song.album);
      if (title == null) continue;
      final owner = songAlbumOwner(song);
      final key = albumGroupKey(title, owner);
      (groupedSongs[key] ??= []).add(song);
      canonicalTitle.putIfAbsent(key, () => title);
      canonicalOwner.putIfAbsent(key, () => owner);
    }

    // Track which (nameLower) album rows exist so we can reuse/fix or split them
    final Map<String, List<Album>> existingByTitle = {};
    for (final album in allAlbums) {
      (existingByTitle[album.name.trim().toLowerCase()] ??= []).add(album);
    }

    final List<Album> toPut = [];
    final Set<int> matchedAlbumIds = {};

    for (final entry in groupedSongs.entries) {
      final key = entry.key;
      final songs = entry.value;
      final title = canonicalTitle[key]!;
      final resolvedOwner = resolveAlbumDisplayArtist(songs, canonicalOwner[key]);
      final candidates = existingByTitle[title.toLowerCase()] ?? const <Album>[];

      Album? match;
      // 1. Exact artist match
      for (final c in candidates) {
        if (!matchedAlbumIds.contains(c.id) && sameArtist(c.artist, resolvedOwner)) {
          match = c;
          break;
        }
      }
      // 2. Previously merged single row whose `artist` came from a track-artist
      //    rather than this group's `albumArtist`: reuse only if not yet claimed
      if (match == null) {
        for (final c in candidates) {
          if (matchedAlbumIds.contains(c.id)) continue;
          final cArtist = cleanText(c.artist)?.toLowerCase();
          final belongsToGroup = cArtist != null &&
              songs.any((s) => cleanText(s.artist)?.toLowerCase() == cArtist);
          if (cArtist == null || belongsToGroup || candidates.length == 1) {
            match = c;
            break;
          }
        }
      }

      if (match != null) {
        matchedAlbumIds.add(match.id);
        bool changed = false;
        if (resolvedOwner != null && !sameArtist(match.artist, resolvedOwner)) {
          match.artist = resolvedOwner;
          changed = true;
        }
        if (match.artPath == null) {
          final firstArt = songs
              .map((s) => cleanText(s.artPath))
              .whereType<String>()
              .firstOrNull;
          if (firstArt != null) {
            match.artPath = firstArt;
            changed = true;
          }
        }
        if (match.year == null || match.year == 0) {
          final firstYear = songs
              .map((s) => s.year)
              .where((y) => y != null && y > 0)
              .firstOrNull;
          if (firstYear != null) {
            match.year = firstYear;
            changed = true;
          }
        }
        if (changed) {
          toPut.add(match);
        }
      } else {
        final firstArt = songs
            .map((s) => cleanText(s.artPath))
            .whereType<String>()
            .firstOrNull;
        final firstYear = songs
            .map((s) => s.year)
            .where((y) => y != null && y > 0)
            .firstOrNull;
        final earliestAdded = songs
            .map((s) => s.dateAdded)
            .reduce((a, b) => a.isBefore(b) ? a : b);

        toPut.add(
          Album()
            ..name = title
            ..artist = resolvedOwner
            ..artPath = firstArt
            ..year = firstYear
            ..dateAdded = earliestAdded,
        );
      }
    }

    final idsToDelete = allAlbums
        .where((a) => !matchedAlbumIds.contains(a.id))
        .map((a) => a.id)
        .toList();

    if (toPut.isEmpty && idsToDelete.isEmpty) return;

    await isar.writeTxn(() async {
      if (toPut.isNotEmpty) {
        await isar.albums.putAll(toPut);
      }
      if (idsToDelete.isNotEmpty) {
        await isar.albums.deleteAll(idsToDelete);
      }
    });
  }
}
