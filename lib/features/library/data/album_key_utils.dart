import 'package:isar/isar.dart';
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:path/path.dart' as p;

/// Grouped collection of tracks belonging to a single logical [Album].
class AlbumGroup {
  final String title;
  final String? artist;
  final String key;
  final List<Song> songs;

  const AlbumGroup({
    required this.title,
    required this.artist,
    required this.key,
    required this.songs,
  });
}

/// Resolution result for grouping a set of [Song] records into [AlbumGroup]s.
class AlbumGroupingResult {
  final List<AlbumGroup> groups;
  final Map<String, String> keyBySongPath;
  final Map<String, String?> ownerBySongPath;

  const AlbumGroupingResult({
    required this.groups,
    required this.keyBySongPath,
    required this.ownerBySongPath,
  });
}

/// Shared normalization, grouping, and lookup helpers for [Album] records.
///
/// Follows industry-standard player rules (`MusicBee` / `foobar2000` /
/// `Navidrome` / `Plex`):
/// - Tracks with explicit `albumArtist` always group by `(albumName, albumArtist)`.
/// - Tracks missing `albumArtist` inherit sibling tracks' `albumArtist` in the
///   same album folder, collapse featuring suffixes (`"A feat. B"` -> `"A"`),
///   and group multi-artist compilations in a shared album folder under
///   `'Various Artists'` rather than fracturing charts/soundtracks per track.
class AlbumKeyUtils {
  static const String variousArtists = 'Various Artists';

  static final RegExp _discSubdirPattern = RegExp(
    r'^(?:cd|disc|disk|vol(?:ume)?)\s*0*\d+(?:\s*[-_:].*)?$',
    caseSensitive: false,
  );
  static final RegExp _trailingBracketFeatPattern = RegExp(
    r'\s*[\(\[]\s*(?:feat\.?|ft\.?|featuring)\b[^\)\]]*[\)\]]\s*$',
    caseSensitive: false,
  );
  static final RegExp _trailingFeatPattern = RegExp(
    r'\s+(?:feat\.?|ft\.?|featuring)\b.*$',
    caseSensitive: false,
  );

  /// Trims [raw] and returns `null` if blank.
  static String? cleanText(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Strips trailing featured-artist annotations (e.g. `feat. ...`, `ft. ...`)
  /// so albums missing `albumArtist` don't split across guest features.
  static String stripFeaturing(String artist) {
    var result = artist.trim();
    result = result.replaceFirst(_trailingBracketFeatPattern, '').trim();
    result = result.replaceFirst(_trailingFeatPattern, '').trim();
    return result.isEmpty ? artist.trim() : result;
  }

  /// Normalizes a song path to its canonical lowercase album folder, folding
  /// disc subdirectories (`CD 1`, `Disc 2`, etc.) into their parent directory.
  static String canonicalAlbumDir(String filePath) {
    final normalized = filePath.replaceAll('\\', '/');
    var dir = p.posix.dirname(normalized);
    if (dir == '.' || dir.isEmpty) return '';
    final folderName = p.posix.basename(dir);
    if (_discSubdirPattern.hasMatch(folderName)) {
      final parent = p.posix.dirname(dir);
      if (parent.isNotEmpty && parent != '.') {
        dir = parent;
      }
    }
    return dir.toLowerCase();
  }

  /// Resolves the canonical album owner artist for a single [song] in isolation,
  /// preferring non-empty `albumArtist` and falling back to base `artist`.
  static String? songAlbumOwner(Song song) {
    final albumArtist = cleanText(song.albumArtist);
    if (albumArtist != null) return albumArtist;
    final trackArtist = cleanText(song.artist);
    return trackArtist == null ? null : stripFeaturing(trackArtist);
  }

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

  /// Returns IDs of [albums] that no longer correspond to any logical album
  /// group in [songs].
  static List<int> findOrphanedAlbumIds(
    Iterable<Album> albums,
    Iterable<Song> songs,
  ) {
    final grouped = groupSongsByAlbum(songs);
    final validKeys = {for (final g in grouped.groups) g.key};
    return albums
        .where((a) => !validKeys.contains(albumGroupKey(a.name, a.artist)))
        .map((a) => a.id)
        .toList();
  }

  /// Groups [songs] deterministically into logical [AlbumGroup]s, keeping
  /// different artists' same-named albums separate while unifying compilations
  /// (tagged, multi-artist album folders, and featuring variations).
  static AlbumGroupingResult groupSongsByAlbum(
    Iterable<Song> songs, {
    Set<String>? mixedDirectories,
  }) {
    final songList = songs.toList();
    final albumTitlesInDir = <String, Set<String>>{};
    final songsByTitle = <String, List<Song>>{};
    final titleDisplay = <String, String>{};

    for (final song in songList) {
      final title = cleanText(song.album);
      if (title == null) continue;
      final titleLower = title.toLowerCase();
      titleDisplay.putIfAbsent(titleLower, () => title);
      (songsByTitle[titleLower] ??= []).add(song);
      final dir = canonicalAlbumDir(song.path);
      if (dir.isNotEmpty) {
        (albumTitlesInDir[dir] ??= {}).add(titleLower);
      }
    }

    final groupedMap = <String, List<Song>>{};
    final groupTitle = <String, String>{};
    final groupOwner = <String, String?>{};
    final keyBySongPath = <String, String>{};
    final ownerBySongPath = <String, String?>{};

    for (final titleEntry in songsByTitle.entries) {
      final titleLower = titleEntry.key;
      final title = titleDisplay[titleLower]!;
      final titleSongs = titleEntry.value;

      // Track explicit albumArtists present per directory for this title so
      // partially-tagged sibling tracks stay unified in the same folder.
      final taggedByDir = <String, List<String>>{};
      final untaggedByDir = <String, List<Song>>{};

      void assignSong(Song song, String? owner) {
        final key = albumGroupKey(title, owner);
        (groupedMap[key] ??= []).add(song);
        groupTitle.putIfAbsent(key, () => title);
        groupOwner.putIfAbsent(key, () => owner);
        final normPath = song.path.toLowerCase();
        keyBySongPath[normPath] = key;
        ownerBySongPath[normPath] = owner;
      }

      for (final song in titleSongs) {
        final explicitOwner = cleanText(song.albumArtist);
        final dir = canonicalAlbumDir(song.path);
        if (explicitOwner != null) {
          (taggedByDir[dir] ??= []).add(explicitOwner);
          assignSong(song, explicitOwner);
        } else {
          (untaggedByDir[dir] ??= []).add(song);
        }
      }

      final explicitDirOwner = <String, String?>{};
      for (final entry in taggedByDir.entries) {
        final distinct = <String, String>{};
        for (final owner in entry.value) {
          distinct.putIfAbsent(owner.toLowerCase(), () => owner);
        }
        if (distinct.length == 1) {
          explicitDirOwner[entry.key] = distinct.values.first;
        }
      }

      for (final dirEntry in untaggedByDir.entries) {
        final dir = dirEntry.key;
        final bucket = dirEntry.value;

        final inheritedOwner = explicitDirOwner[dir];
        if (inheritedOwner != null) {
          for (final song in bucket) {
            assignSong(song, inheritedOwner);
          }
          continue;
        }

        final distinctBaseArtists = <String, String>{};
        for (final song in bucket) {
          final rawArtist = cleanText(song.artist);
          if (rawArtist == null) continue;
          final base = stripFeaturing(rawArtist);
          distinctBaseArtists.putIfAbsent(base.toLowerCase(), () => base);
        }

        if (distinctBaseArtists.length <= 1) {
          final singleOwner = distinctBaseArtists.isEmpty
              ? null
              : distinctBaseArtists.values.first;
          for (final song in bucket) {
            assignSong(song, singleOwner);
          }
          continue;
        }

        final isMixedDir =
            (mixedDirectories?.contains(dir) ?? false) ||
            ((albumTitlesInDir[dir]?.length ?? 0) > 1);
        final treatAsCompilation =
            (dir.isNotEmpty && !isMixedDir) ||
            (bucket.length >= 3 && !_hasCollidingTrackNumbers(bucket));

        if (treatAsCompilation) {
          for (final song in bucket) {
            assignSong(song, variousArtists);
          }
        } else {
          for (final song in bucket) {
            final rawArtist = cleanText(song.artist);
            final baseOwner = rawArtist == null ? null : stripFeaturing(rawArtist);
            assignSong(song, baseOwner);
          }
        }
      }
    }

    // Refine display casing/majority artist per group using tagged songs first.
    final groups = <AlbumGroup>[];
    for (final entry in groupedMap.entries) {
      final key = entry.key;
      final groupSongs = entry.value;
      final title = groupTitle[key]!;
      final displayArtist =
          resolveAlbumDisplayArtist(groupSongs, groupOwner[key]) ??
          groupOwner[key];
      for (final s in groupSongs) {
        ownerBySongPath[s.path.toLowerCase()] = displayArtist;
      }
      groups.add(
        AlbumGroup(
          title: title,
          artist: displayArtist,
          key: key,
          songs: groupSongs,
        ),
      );
    }

    return AlbumGroupingResult(
      groups: groups,
      keyBySongPath: keyBySongPath,
      ownerBySongPath: ownerBySongPath,
    );
  }

  static bool _hasCollidingTrackNumbers(List<Song> songs) {
    final seen = <(int, int)>{};
    int numbered = 0;
    for (final s in songs) {
      final tn = s.trackNumber;
      if (tn == null || tn <= 0) continue;
      numbered++;
      final key = (s.discNumber ?? 1, tn);
      if (!seen.add(key)) {
        return true;
      }
    }
    // If tracks aren't numbered at all inside a mixed folder, avoid blind merge.
    return numbered < (songs.length / 2);
  }

  /// Returns `true` when [song] belongs to the album identified by [albumName]
  /// and optional [albumArtist]. Pass [contextSongs] when matching an untagged
  /// compilation so tracks missing `albumArtist` still resolve under their
  /// compilation owner (e.g. `Various Artists`).
  static bool songMatchesAlbum(
    Song song, {
    required String albumName,
    String? albumArtist,
    Iterable<Song>? contextSongs,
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

    if (contextSongs != null) {
      final grouped = groupSongsByAlbum(
        contextSongs.where(
          (s) =>
              cleanText(s.album)?.toLowerCase() ==
              albumName.trim().toLowerCase(),
        ),
      );
      final targetKey = albumGroupKey(albumName, targetArtist);
      return grouped.keyBySongPath[song.path.toLowerCase()] == targetKey;
    }

    final owner = songAlbumOwner(song);
    if (owner == null) return false;
    return owner.toLowerCase() == targetArtist.toLowerCase();
  }

  /// Filters an iterable of songs to those matching `(albumName, albumArtist)`,
  /// applying folder/compilation context across [songs].
  static List<Song> filterSongsForAlbum(
    Iterable<Song> songs, {
    required String albumName,
    String? albumArtist,
    Set<String>? mixedDirectories,
  }) {
    final targetName = albumName.trim().toLowerCase();
    final sameTitleSongs = songs
        .where((s) => cleanText(s.album)?.toLowerCase() == targetName)
        .toList();
    if (sameTitleSongs.isEmpty) return const [];

    final targetArtist = cleanText(albumArtist);
    if (targetArtist == null) {
      return sameTitleSongs;
    }

    final grouped = groupSongsByAlbum(
      sameTitleSongs,
      mixedDirectories: mixedDirectories,
    );
    final targetKey = albumGroupKey(albumName, targetArtist);
    for (final group in grouped.groups) {
      if (group.key == targetKey) {
        return group.songs;
      }
    }
    return const [];
  }

  /// Resolves the canonical `(albumName, ownerArtist)` for [song] considering
  /// sibling songs sharing the same album title.
  static Future<({String albumName, String? ownerArtist, List<Song> songs})>
  resolveSongAlbumContext(Isar isar, Song song) async {
    final albumName = cleanText(song.album) ?? '';
    if (albumName.isEmpty) {
      return (albumName: '', ownerArtist: null, songs: const <Song>[]);
    }

    final byTitle = await isar.songs
        .filter()
        .albumEqualTo(albumName, caseSensitive: false)
        .findAll();
    final mixedDirs = await _findMixedDirectories(isar, byTitle, albumName);
    final grouped = groupSongsByAlbum(byTitle, mixedDirectories: mixedDirs);
    final songKey = grouped.keyBySongPath[song.path.toLowerCase()];

    for (final group in grouped.groups) {
      if (group.key == songKey) {
        return (
          albumName: albumName,
          ownerArtist: group.artist,
          songs: group.songs,
        );
      }
    }

    final fallbackOwner = songAlbumOwner(song);
    return (
      albumName: albumName,
      ownerArtist: fallbackOwner,
      songs: [song],
    );
  }

  /// Resolves the authoritative display/album artist from [songs] using the
  /// majority non-empty `song.albumArtist` tag first, falling back to
  /// [storedAlbumArtist] and finally base `song.artist` (returning `'Various Artists'`
  /// when multiple distinct base artists share the songs).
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
      final base = stripFeaturing(ta);
      final key = base.toLowerCase();
      trackArtistCounts[key] = (trackArtistCounts[key] ?? 0) + 1;
      trackArtistCasing.putIfAbsent(key, () => base);
    }
    if (trackArtistCounts.length > 1) {
      return variousArtists;
    }
    if (trackArtistCounts.length == 1) {
      return trackArtistCasing.values.first;
    }

    return null;
  }

  /// Queries Isar for all songs matching [albumName] (and scoped to [albumArtist]
  /// when provided), using unified compilation/folder context.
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
    final mixedDirs = await _findMixedDirectories(isar, byTitle, albumName);
    return filterSongsForAlbum(
      byTitle,
      albumName: albumName,
      albumArtist: albumArtist,
      mixedDirectories: mixedDirs,
    );
  }

  /// Checks directories with multiple untagged artists for this [albumName] to
  /// avoid misclassifying a flat downloads folder containing unrelated albums.
  static Future<Set<String>> _findMixedDirectories(
    Isar isar,
    List<Song> byTitle,
    String albumName,
  ) async {
    final titleLower = albumName.trim().toLowerCase();
    final candidateDirs = <String>{};
    for (final s in byTitle) {
      if (cleanText(s.albumArtist) == null) {
        final dir = canonicalAlbumDir(s.path);
        if (dir.isNotEmpty) candidateDirs.add(dir);
      }
    }
    if (candidateDirs.isEmpty) return const {};

    // Check against other songs in Isar sharing any of these directory prefixes.
    final mixed = <String>{};
    final allSongs = await isar.songs.where().findAll();
    final titlesByDir = <String, Set<String>>{};
    for (final s in allSongs) {
      final dir = canonicalAlbumDir(s.path);
      if (!candidateDirs.contains(dir)) continue;
      final t = cleanText(s.album)?.toLowerCase();
      if (t != null) {
        (titlesByDir[dir] ??= {}).add(t);
      }
    }
    for (final dir in candidateDirs) {
      final titles = titlesByDir[dir];
      if (titles != null && (titles.length > 1 || !titles.contains(titleLower))) {
        mixed.add(dir);
      }
    }
    return mixed;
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

  /// Reconciles `Album` rows with current `Song` records using [groupSongsByAlbum]:
  /// 1. Keeps same-named albums by different artists separate.
  /// 2. Keeps multi-artist compilations (tagged or in compilation folders)
  ///    unified as single albums instead of splitting per track artist.
  /// 3. Updates `Album.artist`, artwork, and year when better info exists and
  ///    removes empty orphaned `Album` rows.
  static Future<void> reconcileAlbumsWithSongs(Isar isar) async {
    final allSongs = await isar.songs.where().findAll();
    final allAlbums = await isar.albums.where().findAll();
    final grouped = groupSongsByAlbum(allSongs);

    // Track existing Album rows by lowercase title so we can reuse/update cleanly.
    final Map<String, List<Album>> existingByTitle = {};
    for (final album in allAlbums) {
      (existingByTitle[album.name.trim().toLowerCase()] ??= []).add(album);
    }

    final List<Album> toPut = [];
    final Set<int> matchedAlbumIds = {};

    for (final group in grouped.groups) {
      final songs = group.songs;
      final title = group.title;
      final resolvedOwner = group.artist;
      final candidates = existingByTitle[title.toLowerCase()] ?? const <Album>[];

      Album? match;
      // 1. Exact artist match
      for (final c in candidates) {
        if (!matchedAlbumIds.contains(c.id) &&
            sameArtist(c.artist, resolvedOwner)) {
          match = c;
          break;
        }
      }
      // 2. Fallback reuse of an unmatched row from a previously merged or
      //    differently inferred owner belonging to these tracks
      if (match == null) {
        for (final c in candidates) {
          if (matchedAlbumIds.contains(c.id)) continue;
          final cArtist = cleanText(c.artist)?.toLowerCase();
          final belongsToGroup =
              cArtist != null &&
              songs.any(
                (s) =>
                    cleanText(s.artist)?.toLowerCase() == cArtist ||
                    cleanText(s.albumArtist)?.toLowerCase() == cArtist,
              );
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
