import 'dart:ffi';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:metadata_god/metadata_god.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart' as win32;
import 'package:path_provider/path_provider.dart';
import '../../../core/db_service.dart';
import '../domain/models/models.dart';
import 'package:isar/isar.dart';
import '../../playback/data/metadata_service.dart';
import 'artwork_downloader_service.dart';
import 'artist_repository.dart';
import 'album_key_utils.dart';
import "package:audiotags/audiotags.dart" as audiotags;

class ScanResult {
  final int songsCount;
  final Set<String> musicFolders;

  ScanResult({required this.songsCount, required this.musicFolders});
}

class LibraryScanner {
  /// Returns the preferred addition timestamp for a newly discovered file.
  /// On Windows, uses file creation time (ftCreationTime) when valid so
  /// pre-existing files whose tags were edited externally are not treated
  /// as newly added on a full rescan; falls back to lastModifiedSync().
  static DateTime getFileAddedDate(File file) {
    if (Platform.isWindows) {
      final pathPtr = file.path.toNativeUtf16();
      final data = calloc<win32.WIN32_FILE_ATTRIBUTE_DATA>();
      try {
        if (win32.GetFileAttributesEx(pathPtr, 0, data) != 0) {
          final ft = data.ref.ftCreationTime;
          final ticks = (ft.dwHighDateTime << 32) | ft.dwLowDateTime;
          const epochDiffTicks = 116444736000000000;
          if (ticks > epochDiffTicks) {
            final micros = (ticks - epochDiffTicks) ~/ 10;
            final created = DateTime.fromMicrosecondsSinceEpoch(
              micros,
              isUtc: true,
            ).toLocal();
            if (created.year >= 1980 && created.year <= 2100) {
              return created;
            }
          }
        }
      } catch (_) {
      } finally {
        calloc.free(pathPtr);
        calloc.free(data);
      }
    }
    try {
      return file.lastModifiedSync();
    } catch (_) {
      return DateTime.now();
    }
  }
  final List<String> supportedExtensions = [
    '.mp3',
    '.flac',
    '.opus',
    '.aac',
    '.m4a',
    '.m4b',
    '.wav',
    '.ogg',
    '.aiff',
    '.alac',
    '.wma',
  ];

  Future<ScanResult> scanDirectory(
    String path, {
    bool addFolderToSettings = false,
    void Function(int found, int processed, int total)? onProgress,
  }) async {
    final dir = Directory(path);
    if (!await dir.exists()) {
      return ScanResult(songsCount: 0, musicFolders: {});
    }

    final List<File> filesToProcess = [];
    final Set<String> musicFolders = {};
    final Set<String> visitedPaths = {};

    Future<void> traverse(Directory currentDir, [int depth = 0]) async {
      if (depth > 12) return;

      String canonicalPath;
      try {
        canonicalPath = currentDir.resolveSymbolicLinksSync();
      } catch (_) {
        canonicalPath = currentDir.path;
      }
      if (visitedPaths.contains(canonicalPath)) return;
      visitedPaths.add(canonicalPath);

      final baseName = p.basename(currentDir.path);
      // Skip hidden folders and Android/system directories to avoid slow scans or access issues
      if (baseName.startsWith('.') && baseName != '.') return;
      final lowerName = baseName.toLowerCase();
      if (lowerName == 'android' ||
          lowerName == 'node_modules' ||
          lowerName == '\$recycle.bin' ||
          lowerName == 'system volume information') {
        return;
      }

      List<FileSystemEntity> entities = [];
      try {
        entities = await currentDir
            .list(recursive: false, followLinks: false)
            .toList();
      } catch (e) {
        // Silently catch and skip restricted directories without crashing the whole scan!
        return;
      }

      for (final entity in entities) {
        final name = p.basename(entity.path);
        if (name.startsWith('.') && name != '.') continue;

        if (entity is File) {
          final ext = p.extension(entity.path).toLowerCase();
          if (supportedExtensions.contains(ext)) {
            filesToProcess.add(entity);
            musicFolders.add(p.dirname(entity.path));
            onProgress?.call(filesToProcess.length, 0, filesToProcess.length);
          }
        } else if (entity is Directory) {
          await traverse(entity, depth + 1);
        }
      }
    }

    try {
      await traverse(dir);
    } catch (e) {}

    if (filesToProcess.isEmpty) {
      // Clean up any songs in Isar that were in this folder
      await DbService.isar.writeTxn(() async {
        final normPath = p.normalize(path);
        final prefix = normPath.endsWith(p.separator) ? normPath : '$normPath${p.separator}';
        final toDelete = await DbService.isar.songs
            .filter()
            .pathStartsWith(prefix, caseSensitive: false)
            .or()
            .pathEqualTo(normPath, caseSensitive: false)
            .findAll();
        final idsToDelete = toDelete.map((s) => s.id).toList();
        if (idsToDelete.isNotEmpty) {
          await DbService.isar.songs.deleteAll(idsToDelete);
        }
      });
      return ScanResult(songsCount: 0, musicFolders: {});
    }

    // Get all existing songs under this scan path
    // (keys normalized and lowercased for case-insensitive matching on Windows)
    final normPath = p.normalize(path);
    final prefix = normPath.endsWith(p.separator) ? normPath : '$normPath${p.separator}';
    final songsInPathDb = await DbService.isar.songs
        .filter()
        .pathStartsWith(prefix, caseSensitive: false)
        .or()
        .pathEqualTo(normPath, caseSensitive: false)
        .findAll();

    final Map<String, Song> dbSongsMap = {
      for (var s in songsInPathDb) p.normalize(s.path).toLowerCase(): s,
    };

    // Find deleted files (present in DB under this path but no longer on disk)
    final Set<String> currentFilePaths = filesToProcess
        .map((f) => p.normalize(f.path).toLowerCase())
        .toSet();
    final List<int> idsToDelete = [];
    dbSongsMap.forEach((pKey, song) {
      if (!currentFilePaths.contains(pKey)) {
        idsToDelete.add(song.id);
      }
    });

    if (idsToDelete.isNotEmpty) {
      await DbService.isar.writeTxn(() async {
        await DbService.isar.songs.deleteAll(idsToDelete);
      });
    }

    // Preserve existing Song.dateAdded for tracks already in the DB so external or
    // in-app tag edits that bump file mtime do not push old tracks to Recently Added.

    // Find new files to process (on disk but not in DB)
    final List<File> newFilesToProcess = filesToProcess
        .where((f) => !dbSongsMap.containsKey(p.normalize(f.path).toLowerCase()))
        .toList();

    // If requested, add discovered folders to settings
    if (addFolderToSettings) {}

    if (newFilesToProcess.isNotEmpty) {
      const int batchSize =
          16; // Process in batches of 16 to keep memory footprint minimal
      final settings =
          await DbService.isar.appSettings.where().findFirst() ?? AppSettings();
      final useAlbumArtist = settings.useAlbumArtistForArtists;

      for (int i = 0; i < newFilesToProcess.length; i += batchSize) {
        final end = (i + batchSize < newFilesToProcess.length)
            ? i + batchSize
            : newFilesToProcess.length;
        final batch = newFilesToProcess.sublist(i, end);

        final results = await Future.wait(
          batch.map((f) => _extractMetadata(f)),
        );
        final batchResults = results.whereType<Map<String, dynamic>>().toList();

        if (batchResults.isNotEmpty) {
          await DbService.isar.writeTxn(() async {
            for (final data in batchResults) {
              final song = data['song'] as Song;
              final albumName = (data['album'] as String?) ?? song.album;
              final artistName = (data['artist'] as String?) ?? song.artist;
              final albumArtistName = (data['albumArtist'] as String?) ?? song.albumArtist;
              final artPath = data['artPath'] as String?;

              // Put song — reuse ID if path already exists to avoid unique violations
              final existingSong = await DbService.isar.songs
                  .filter()
                  .pathEqualTo(song.path, caseSensitive: false)
                  .findFirst();
              if (existingSong != null) {
                song.id = existingSong.id;
                song.dateAdded = existingSong.dateAdded;
                song.isFavorite = existingSong.isFavorite;
                song.playCount = existingSong.playCount;
                song.lastPlayed = existingSong.lastPlayed;
                song.lyrics = existingSong.lyrics ?? song.lyrics;
                song.lyricsOffsetMs = existingSong.lyricsOffsetMs ?? song.lyricsOffsetMs;
                song.hasCustomEqualizer = existingSong.hasCustomEqualizer;
                song.equalizerGains = existingSong.equalizerGains;
              } else {
                // Check if we have preserved PlaybackHistoryEntry records for this song
                final historyEntries = await DbService.isar.playbackHistoryEntrys
                    .filter()
                    .songPathEqualTo(song.path)
                    .or()
                    .titleEqualTo(song.title, caseSensitive: false)
                    .and()
                    .artistEqualTo(song.artist ?? '', caseSensitive: false)
                    .sortByTimestampDesc()
                    .findAll();
                if (historyEntries.isNotEmpty) {
                  song.playCount = historyEntries.length;
                  song.lastPlayed = historyEntries.first.timestamp;
                }
              }
              await DbService.isar.songs.put(song);

              if (albumName != null) {
                final cleanAlbumArtist = AlbumKeyUtils.cleanText(
                  albumArtistName,
                );
                final effectiveAlbumArtist =
                    cleanAlbumArtist ?? AlbumKeyUtils.cleanText(artistName);

                Album? existingAlbum = await AlbumKeyUtils.findAlbum(
                  DbService.isar,
                  albumName: albumName,
                  albumArtist: effectiveAlbumArtist,
                );
                // If an earlier track from the same album lacked albumArtist and
                // stored a per-track artist instead, update that album row rather
                // than creating a duplicate when explicit albumArtist belongs to it.
                if (existingAlbum == null &&
                    cleanAlbumArtist != null &&
                    !AlbumKeyUtils.sameArtist(artistName, cleanAlbumArtist)) {
                  existingAlbum = await AlbumKeyUtils.findAlbum(
                    DbService.isar,
                    albumName: albumName,
                    albumArtist: artistName,
                  );
                }

                if (existingAlbum == null) {
                  final album = Album()
                    ..name = albumName
                    ..artist = effectiveAlbumArtist
                    ..artPath = artPath
                    ..year = song.year
                    ..dateAdded = DateTime.now();
                  await DbService.isar.albums.put(album);
                } else {
                  bool albumChanged = false;
                  if (cleanAlbumArtist != null &&
                      !AlbumKeyUtils.sameArtist(
                        existingAlbum.artist,
                        cleanAlbumArtist,
                      )) {
                    existingAlbum.artist = cleanAlbumArtist;
                    albumChanged = true;
                  }
                  if (existingAlbum.artPath == null && artPath != null) {
                    existingAlbum.artPath = artPath;
                    albumChanged = true;
                  }
                  if ((existingAlbum.year == null || existingAlbum.year == 0) &&
                      song.year != null &&
                      song.year! > 0) {
                    existingAlbum.year = song.year;
                    albumChanged = true;
                  }
                  if (albumChanged) {
                    await DbService.isar.albums.put(existingAlbum);
                  }
                }
              }

              final targetArtistName = useAlbumArtist
                  ? (albumArtistName ?? artistName)
                  : artistName;

              if (targetArtistName != null) {
                final existingArtist = await DbService.isar.artists
                    .filter()
                    .nameEqualTo(targetArtistName, caseSensitive: false)
                    .findFirst();
                if (existingArtist == null) {
                  final artist = Artist()..name = targetArtistName;
                  await DbService.isar.artists.put(artist);
                }
              }
            }
          });
        }

        onProgress?.call(filesToProcess.length, end, newFilesToProcess.length);

        // Small pause to allow Dart GC and UI thread to breathe
        await Future.delayed(const Duration(milliseconds: 20));
      }
    }

    // Consolidate duplicate artist entities across case variations and
    // keep per-(album, artist) Album records aligned with song metadata
    await ArtistRepository.consolidateArtists();
    await AlbumKeyUtils.reconcileAlbumsWithSongs(DbService.isar);

    return ScanResult(
      songsCount: filesToProcess.length,
      musicFolders: musicFolders,
    );
  }

  Future<Map<String, dynamic>?> _extractMetadata(
    File file, {
    bool downloadArtworkIfMissing = false,
  }) async {
    try {
      Metadata? metadata;
      try {
        // Enforce strict 800ms timeout on native metadata read to prevent scanning/UI hangs
        metadata = await MetadataGod.readMetadata(
          file: file.path,
        ).timeout(const Duration(milliseconds: 800));
      } catch (e) {}

      // Fallback or supplement: if metadata_god failed OR was missing discNumber/trackNumber/albumArtist/etc.
      if (metadata == null ||
          metadata.discNumber == null ||
          metadata.trackNumber == null ||
          metadata.albumArtist == null ||
          metadata.albumArtist!.trim().isEmpty ||
          metadata.title == null ||
          metadata.artist == null ||
          metadata.album == null) {
        try {
          final tag = await audiotags.AudioTags.read(file.path);
          if (tag != null) {
            final cleanMetaAlbumArtist = AlbumKeyUtils.cleanText(
              metadata?.albumArtist,
            );
            final cleanTagAlbumArtist = AlbumKeyUtils.cleanText(
              tag.albumArtist,
            );
            // Merge AudioTags with any partial metadata_god results
            metadata = Metadata(
              title: (metadata?.title != null && metadata!.title!.isNotEmpty)
                  ? metadata.title
                  : tag.title,
              artist: (metadata?.artist != null &&
                      metadata!.artist != 'Unknown Artist')
                  ? metadata.artist
                  : (tag.trackArtist ?? cleanTagAlbumArtist),
              album: (metadata?.album != null &&
                      metadata!.album != 'Unknown Album')
                  ? metadata.album
                  : tag.album,
              albumArtist: cleanMetaAlbumArtist ?? cleanTagAlbumArtist,
              genre: metadata?.genre ?? tag.genre,
              trackNumber: metadata?.trackNumber ?? tag.trackNumber,
              trackTotal: metadata?.trackTotal ?? tag.trackTotal,
              discNumber: metadata?.discNumber ?? tag.discNumber,
              discTotal: metadata?.discTotal ?? tag.discTotal,
              year: metadata?.year ?? tag.year,
              durationMs: metadata?.durationMs ??
                  (tag.duration != null ? tag.duration! * 1000.0 : null),
              picture: metadata?.picture ??
                  (tag.pictures.isNotEmpty
                      ? Picture(
                          mimeType:
                              tag.pictures.first.mimeType?.name ?? 'image/jpeg',
                          data: tag.pictures.first.bytes,
                        )
                      : null),
            );
          }
        } catch (_) {}
      }

      final embeddedExtras = await MetadataService.readEmbeddedExtras(file.path);
      final resolvedAlbumArtist =
          AlbumKeyUtils.cleanText(metadata?.albumArtist) ??
          (embeddedExtras.isCompilation ? 'Various Artists' : null);

      String? artPath;
      if (metadata?.picture != null) {
        artPath = await saveAlbumArt(
          metadata?.album ?? 'unknown',
          metadata!.picture!.data,
          artistName: resolvedAlbumArtist ??
              AlbumKeyUtils.cleanText(metadata.artist),
        );
      }

      final lyrics = embeddedExtras.lyrics;

      final fileDate = getFileAddedDate(file);

      final song = Song()
        ..path = p.normalize(file.path)
        ..title = metadata?.title ?? p.basenameWithoutExtension(file.path)
        ..artist = metadata?.artist ?? 'Unknown Artist'
        ..album = metadata?.album ?? 'Unknown Album'
        ..albumArtist = resolvedAlbumArtist
        ..genre = metadata?.genre
        ..duration = metadata?.durationMs?.toInt()
        ..trackNumber = metadata?.trackNumber
        ..trackTotal = metadata?.trackTotal
        ..discNumber = metadata?.discNumber
        ..discTotal = metadata?.discTotal
        ..year = metadata?.year
        ..artPath = artPath
        ..lyrics = lyrics
        ..dateAdded = fileDate;

      if (artPath == null && downloadArtworkIfMissing) {
        artPath = await ArtworkDownloaderService().downloadArtworkForSong(song);
        song.artPath = artPath;
      }

      return {
        'song': song,
        'metadata':
            metadata ??
            Metadata(title: song.title, artist: song.artist, album: song.album),
        'artPath': artPath,
      };
    } catch (e) {
      return null;
    }
  }

  Future<String?> saveAlbumArt(
    String albumName,
    List<int> data, {
    String? artistName,
  }) async {
    try {
      final appDir = await getApplicationSupportDirectory();
      final artDir = Directory(p.join(appDir.path, 'album_art'));
      if (!await artDir.exists()) await artDir.create(recursive: true);

      final digest = sha1.convert(data).toString().substring(0, 12);
      final cleanAlbum = albumName.replaceAll(RegExp(r'[^\w\s]+'), '');
      final cleanArtist = AlbumKeyUtils.cleanText(artistName)
          ?.replaceAll(RegExp(r'[^\w\s]+'), '');
      final prefix = (cleanArtist != null && cleanArtist.isNotEmpty)
          ? '${cleanAlbum}_$cleanArtist'
          : cleanAlbum;
      final fileName = '${prefix}_$digest.jpg';

      final file = File(p.join(artDir.path, fileName));
      if (!await file.exists()) {
        await file.writeAsBytes(data);
      }
      return file.path;
    } catch (e) {
      return null;
    }
  }
}
