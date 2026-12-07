import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:isar/isar.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:looper_player/core/db_service.dart';
import 'package:looper_player/features/library/data/album_key_utils.dart';
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/library/domain/release_date_utils.dart';
import 'package:looper_player/features/playback/data/audio_analyzer.dart';
import 'package:looper_player/features/playback/data/lyrics_providers/lyrics_http.dart';
import 'package:looper_player/features/settings/presentation/settings_notifier.dart';

final artistAlbumBioServiceProvider = Provider<ArtistAlbumBioService>(
  (ref) => ArtistAlbumBioService(ref),
);

/// Cached biography and catalog metadata for an Artist or Album.
class CollectionBioResult {
  final String kind; // 'artist' or 'album'
  final String name;
  final String? subtitle;
  final String? summary;
  final String? sourceName;
  final String? sourceUrl;
  final String? releaseDate;
  final String? origin;
  final String? activeSpan;
  final List<String> tags;
  final DateTime fetchedAt;

  const CollectionBioResult({
    required this.kind,
    required this.name,
    this.subtitle,
    this.summary,
    this.sourceName,
    this.sourceUrl,
    this.releaseDate,
    this.origin,
    this.activeSpan,
    this.tags = const [],
    required this.fetchedAt,
  });

  bool get hasOnlineContent =>
      (summary != null && summary!.trim().isNotEmpty) ||
      (releaseDate != null && releaseDate!.trim().isNotEmpty) ||
      tags.isNotEmpty ||
      (origin != null && origin!.trim().isNotEmpty);

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'name': name,
    if (subtitle != null) 'subtitle': subtitle,
    if (summary != null) 'summary': summary,
    if (sourceName != null) 'sourceName': sourceName,
    if (sourceUrl != null) 'sourceUrl': sourceUrl,
    if (releaseDate != null) 'releaseDate': releaseDate,
    if (origin != null) 'origin': origin,
    if (activeSpan != null) 'activeSpan': activeSpan,
    'tags': tags,
    'fetchedAt': fetchedAt.toIso8601String(),
  };

  factory CollectionBioResult.fromJson(Map<String, dynamic> json) {
    return CollectionBioResult(
      kind: json['kind'] as String? ?? 'artist',
      name: json['name'] as String? ?? '',
      subtitle: json['subtitle'] as String?,
      summary: json['summary'] as String?,
      sourceName: json['sourceName'] as String?,
      sourceUrl: json['sourceUrl'] as String?,
      releaseDate: json['releaseDate'] as String?,
      origin: json['origin'] as String?,
      activeSpan: json['activeSpan'] as String?,
      tags: (json['tags'] as List?)?.whereType<String>().toList() ?? const [],
      fetchedAt:
          DateTime.tryParse(json['fetchedAt'] as String? ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

/// Fetches and caches online biographies and catalog metadata (MusicBrainz +
/// Wikipedia) while also probing local embedded tags for missing album dates.
class ArtistAlbumBioService {
  final Ref? _ref;
  final http.Client _client;
  final Future<Directory> Function()? _cacheDirProvider;

  static const Duration _cacheTtl = Duration(days: 30);
  static const Duration _mbRateLimit = Duration(milliseconds: 1100);
  static DateTime? _lastMbRequestAt;

  static final Set<String> _probedAlbumDates = <String>{};

  ArtistAlbumBioService(
    this._ref, {
    http.Client? client,
    Future<Directory> Function()? cacheDirProvider,
  }) : _client = client ?? http.Client(),
       _cacheDirProvider = cacheDirProvider;

  bool get _allowInternet =>
      _ref?.read(settingsProvider.select((s) => s.enableInternet)) ?? true;

  Future<Directory> _getCacheDir() async {
    if (_cacheDirProvider != null) {
      final dir = await _cacheDirProvider();
      if (!await dir.exists()) await dir.create(recursive: true);
      return dir;
    }
    final appDir = await getApplicationSupportDirectory();
    final cacheDir = Directory(p.join(appDir.path, 'bio_cache'));
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    return cacheDir;
  }

  static String buildCacheKey(String kind, String name, [String? artist]) {
    final normalized = [
      kind.trim().toLowerCase(),
      name.trim().toLowerCase(),
      if (artist != null && artist.trim().isNotEmpty) artist.trim().toLowerCase(),
    ].join('|');
    return '${kind}_${sha1.convert(utf8.encode(normalized))}';
  }

  Future<CollectionBioResult?> readCachedBio(String cacheKey) async {
    try {
      final dir = await _getCacheDir();
      final file = File(p.join(dir.path, '$cacheKey.json'));
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return null;
      final parsed = CollectionBioResult.fromJson(decoded);
      if (DateTime.now().difference(parsed.fetchedAt) > _cacheTtl) {
        return null;
      }
      return parsed;
    } catch (_) {
      return null;
    }
  }

  Future<void> writeCachedBio(
    String cacheKey,
    CollectionBioResult result,
  ) async {
    try {
      final dir = await _getCacheDir();
      final file = File(p.join(dir.path, '$cacheKey.json'));
      await file.writeAsString(jsonEncode(result.toJson()));
    } catch (_) {}
  }

  Future<void> _throttleMusicBrainz() async {
    final last = _lastMbRequestAt;
    if (last != null) {
      final elapsed = DateTime.now().difference(last);
      if (elapsed < _mbRateLimit) {
        await Future.delayed(_mbRateLimit - elapsed);
      }
    }
    _lastMbRequestAt = DateTime.now();
  }

  /// Lazily probes the first track of an album using FFprobe (cached in RAM)
  /// to recover a fuller `YYYY-MM-DD` / `YYYY-MM` release date tag without
  /// slowing down library scanning.
  Future<void> probeAndPersistAlbumReleaseDate(
    String albumName,
    List<Song> songs, {
    String? albumArtist,
  }) async {
    if (albumName.isEmpty || songs.isEmpty) return;
    final resolvedArtist =
        albumArtist ?? AlbumKeyUtils.resolveAlbumDisplayArtist(songs);
    final normKey = AlbumKeyUtils.albumGroupKey(albumName, resolvedArtist);
    if (_probedAlbumDates.contains(normKey)) return;
    _probedAlbumDates.add(normKey);

    try {
      final existingAlbum = await AlbumKeyUtils.findAlbum(
        DbService.isar,
        albumName: albumName,
        albumArtist: resolvedArtist,
      );
      if (existingAlbum == null) return;
      if (existingAlbum.releaseDate != null &&
          existingAlbum.releaseDate!.length >= 10) {
        return;
      }

      for (final song in songs.take(2)) {
        final analysis = await AudioAnalyzer.analyze(song.path);
        final foundDate = normalizeReleaseDate(analysis?.releaseDate);
        if (foundDate == null) continue;
        final foundYear = extractYearFromReleaseDate(foundDate);

        final needsDate = hasMoreDatePrecision(
          foundDate,
          existingAlbum.releaseDate,
        );
        final needsYear =
            (existingAlbum.year == null || existingAlbum.year == 0) &&
            foundYear != null;

        if (needsDate || needsYear) {
          await DbService.isar.writeTxn(() async {
            final fresh = await DbService.isar.albums.get(existingAlbum.id);
            if (fresh == null) return;
            if (needsDate) fresh.releaseDate = foundDate;
            if (needsYear) fresh.year = foundYear;
            await DbService.isar.albums.put(fresh);
          });
          break;
        }
      }
    } catch (e) {
      debugPrint('[ArtistAlbumBioService] Release date probe failed: $e');
    }
  }

  Future<void> _persistAlbumReleaseDateIfImproved(
    String albumName,
    String? releaseDate, {
    String? albumArtist,
  }) async {
    final norm = normalizeReleaseDate(releaseDate);
    if (norm == null) return;
    try {
      final album = await AlbumKeyUtils.findAlbum(
        DbService.isar,
        albumName: albumName,
        albumArtist: albumArtist,
      );
      if (album == null) return;
      final year = extractYearFromReleaseDate(norm);
      final needsDate = hasMoreDatePrecision(norm, album.releaseDate);
      final needsYear =
          (album.year == null || album.year == 0) && year != null;
      if (!needsDate && !needsYear) return;

      await DbService.isar.writeTxn(() async {
        final fresh = await DbService.isar.albums.get(album.id);
        if (fresh == null) return;
        if (needsDate) fresh.releaseDate = norm;
        if (needsYear) fresh.year = year;
        await DbService.isar.albums.put(fresh);
      });
    } catch (_) {}
  }

  Future<CollectionBioResult?> fetchArtistBio(
    String artistName, {
    bool forceRefresh = false,
  }) async {
    final trimmed = artistName.trim();
    if (trimmed.isEmpty) return null;
    final key = buildCacheKey('artist', trimmed);
    if (!forceRefresh) {
      final cached = await readCachedBio(key);
      if (cached != null) return cached;
    }
    if (!_allowInternet) return null;

    String? origin;
    String? activeSpan;
    List<String> tags = const [];
    String? wikiTitle;
    String? wikidataQid;
    String? mbDisambiguation;

    try {
      await _throttleMusicBrainz();
      final uri = Uri.https('musicbrainz.org', '/ws/2/artist', {
        'query': 'artist:"$trimmed"',
        'fmt': 'json',
        'limit': '3',
      });
      final res = await _client
          .get(uri, headers: LyricsHttp.headers)
          .timeout(LyricsHttp.timeout);

      if (res.statusCode == 200) {
        final json = jsonDecode(res.body) as Map<String, dynamic>;
        final artists = (json['artists'] as List?) ?? const [];
        final best = _pickBestMatch(artists, trimmed, key: 'name');
        if (best != null) {
          final mbid = best['id'] as String?;
          mbDisambiguation = best['disambiguation'] as String?;
          final area = best['area'] as Map<String, dynamic>?;
          final beginArea = best['begin-area'] as Map<String, dynamic>?;
          origin =
              (beginArea?['name'] as String?) ?? (area?['name'] as String?);
          final lifeSpan = best['life-span'] as Map<String, dynamic>?;
          if (lifeSpan != null) {
            final begin = lifeSpan['begin'] as String?;
            final end = lifeSpan['end'] as String?;
            final ended = lifeSpan['ended'] == true;
            if (begin != null && begin.isNotEmpty) {
              activeSpan = ended && end != null && end.isNotEmpty
                  ? '$begin - $end'
                  : '$begin - present';
            }
          }
          tags = _extractTags(best['tags'] as List?);

          if (mbid != null && mbid.isNotEmpty) {
            final details = await _fetchMbEntityRelations('artist', mbid);
            wikiTitle = details.wikipediaTitle;
            wikidataQid = details.wikidataQid;
            if (details.tags.isNotEmpty) {
              tags = details.tags;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[ArtistAlbumBioService] MusicBrainz artist error: $e');
    }

    if (wikiTitle == null && wikidataQid != null) {
      wikiTitle = await _resolveWikipediaTitleFromWikidata(wikidataQid);
    }

    final wiki = await _fetchWikipediaSummary(
      directTitle: wikiTitle,
      searchQuery: wikiTitle == null ? '$trimmed musician artist' : null,
      matchHint: trimmed,
    );

    final result = CollectionBioResult(
      kind: 'artist',
      name: trimmed,
      subtitle: mbDisambiguation?.isNotEmpty == true ? mbDisambiguation : null,
      summary: wiki?.extract,
      sourceName: wiki != null
          ? (origin != null || tags.isNotEmpty
                ? 'Wikipedia & MusicBrainz'
                : 'Wikipedia')
          : (origin != null || tags.isNotEmpty ? 'MusicBrainz' : null),
      sourceUrl: wiki?.url,
      origin: origin,
      activeSpan: activeSpan,
      tags: tags,
      fetchedAt: DateTime.now(),
    );

    if (result.hasOnlineContent) {
      await writeCachedBio(key, result);
    }
    return result;
  }

  Future<CollectionBioResult?> fetchAlbumBio(
    String albumName, {
    String? artistName,
    List<Song> localSongs = const [],
    bool forceRefresh = false,
  }) async {
    final trimmedAlbum = albumName.trim();
    if (trimmedAlbum.isEmpty) return null;
    final trimmedArtist = artistName?.trim();
    final key = buildCacheKey('album', trimmedAlbum, trimmedArtist);

    if (!forceRefresh) {
      final cached = await readCachedBio(key);
      if (cached != null) {
        if (cached.releaseDate != null) {
          await _persistAlbumReleaseDateIfImproved(
            trimmedAlbum,
            cached.releaseDate,
            albumArtist: trimmedArtist,
          );
        }
        return cached;
      }
    }

    if (localSongs.isNotEmpty) {
      await probeAndPersistAlbumReleaseDate(
        trimmedAlbum,
        localSongs,
        albumArtist: trimmedArtist,
      );
    }

    if (!_allowInternet) return null;

    String? releaseDate;
    String? releaseType;
    List<String> tags = const [];
    String? wikiTitle;
    String? wikidataQid;

    try {
      await _throttleMusicBrainz();
      final queryParts = <String>['releasegroup:"$trimmedAlbum"'];
      if (trimmedArtist != null &&
          trimmedArtist.isNotEmpty &&
          trimmedArtist.toLowerCase() != 'unknown artist') {
        queryParts.add('artist:"$trimmedArtist"');
      }
      final uri = Uri.https('musicbrainz.org', '/ws/2/release-group', {
        'query': queryParts.join(' AND '),
        'fmt': 'json',
        'limit': '3',
      });
      final res = await _client
          .get(uri, headers: LyricsHttp.headers)
          .timeout(LyricsHttp.timeout);

      if (res.statusCode == 200) {
        final json = jsonDecode(res.body) as Map<String, dynamic>;
        final groups = (json['release-groups'] as List?) ?? const [];
        final best = _pickBestMatch(groups, trimmedAlbum, key: 'title');
        if (best != null) {
          releaseDate = normalizeReleaseDate(
            best['first-release-date'] as String?,
          );
          releaseType = best['primary-type'] as String?;
          tags = _extractTags(best['tags'] as List?);
          final mbid = best['id'] as String?;
          if (mbid != null && mbid.isNotEmpty) {
            final details = await _fetchMbEntityRelations(
              'release-group',
              mbid,
            );
            wikiTitle = details.wikipediaTitle;
            wikidataQid = details.wikidataQid;
            if (details.tags.isNotEmpty) {
              tags = details.tags;
            }
          }
        }
      }
    } catch (e) {
      debugPrint('[ArtistAlbumBioService] MusicBrainz album error: $e');
    }

    if (releaseDate != null) {
      await _persistAlbumReleaseDateIfImproved(
        trimmedAlbum,
        releaseDate,
        albumArtist: trimmedArtist,
      );
    }

    if (wikiTitle == null && wikidataQid != null) {
      wikiTitle = await _resolveWikipediaTitleFromWikidata(wikidataQid);
    }

    final searchQ = trimmedArtist != null && trimmedArtist.isNotEmpty
        ? '$trimmedAlbum $trimmedArtist album'
        : '$trimmedAlbum album';
    final wiki = await _fetchWikipediaSummary(
      directTitle: wikiTitle,
      searchQuery: wikiTitle == null ? searchQ : null,
      matchHint: trimmedAlbum,
    );

    final result = CollectionBioResult(
      kind: 'album',
      name: trimmedAlbum,
      subtitle: releaseType,
      summary: wiki?.extract,
      sourceName: wiki != null
          ? (releaseDate != null || tags.isNotEmpty
                ? 'Wikipedia & MusicBrainz'
                : 'Wikipedia')
          : (releaseDate != null || tags.isNotEmpty ? 'MusicBrainz' : null),
      sourceUrl: wiki?.url,
      releaseDate: releaseDate,
      origin: releaseType,
      tags: tags,
      fetchedAt: DateTime.now(),
    );

    if (result.hasOnlineContent) {
      await writeCachedBio(key, result);
    }
    return result;
  }

  Map<String, dynamic>? _pickBestMatch(
    List items,
    String target, {
    required String key,
  }) {
    if (items.isEmpty) return null;
    final lowerTarget = target.trim().toLowerCase();
    for (final item in items) {
      if (item is Map<String, dynamic>) {
        final val = (item[key] as String?)?.trim().toLowerCase();
        if (val == lowerTarget) return item;
      }
    }
    return items.first is Map<String, dynamic>
        ? items.first as Map<String, dynamic>
        : null;
  }

  List<String> _extractTags(List? rawTags) {
    if (rawTags == null || rawTags.isEmpty) return const [];
    final mapped = rawTags
        .whereType<Map<String, dynamic>>()
        .where((t) => (t['name'] as String?)?.isNotEmpty == true)
        .toList()
      ..sort(
        (a, b) => ((b['count'] as num?) ?? 0).compareTo(
          (a['count'] as num?) ?? 0,
        ),
      );
    return mapped
        .take(5)
        .map((t) => (t['name'] as String).trim())
        .toList(growable: false);
  }

  Future<({String? wikipediaTitle, String? wikidataQid, List<String> tags})>
  _fetchMbEntityRelations(String entity, String mbid) async {
    try {
      await _throttleMusicBrainz();
      final uri = Uri.https('musicbrainz.org', '/ws/2/$entity/$mbid', {
        'inc': 'url-rels+tags+genres',
        'fmt': 'json',
      });
      final res = await _client
          .get(uri, headers: LyricsHttp.headers)
          .timeout(LyricsHttp.timeout);
      if (res.statusCode != 200) {
        return (wikipediaTitle: null, wikidataQid: null, tags: const <String>[]);
      }
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      final rels = (json['relations'] as List?) ?? const [];
      String? wikiTitle;
      String? wikidataQid;

      for (final rel in rels.whereType<Map<String, dynamic>>()) {
        final urlMap = rel['url'] as Map<String, dynamic>?;
        final resource = urlMap?['resource'] as String?;
        if (resource == null) continue;
        final uriParsed = Uri.tryParse(resource);
        if (uriParsed == null) continue;

        if (wikiTitle == null &&
            uriParsed.host.endsWith('en.wikipedia.org') &&
            uriParsed.pathSegments.length >= 2 &&
            uriParsed.pathSegments.first == 'wiki') {
          wikiTitle = Uri.decodeComponent(
            uriParsed.pathSegments.sublist(1).join('/'),
          );
        } else if (wikidataQid == null &&
            uriParsed.host.endsWith('wikidata.org') &&
            uriParsed.pathSegments.isNotEmpty) {
          final last = uriParsed.pathSegments.last;
          if (last.startsWith('Q')) {
            wikidataQid = last;
          }
        }
      }

      final genres = _extractTags(json['genres'] as List?);
      final tags = genres.isNotEmpty
          ? genres
          : _extractTags(json['tags'] as List?);
      return (wikipediaTitle: wikiTitle, wikidataQid: wikidataQid, tags: tags);
    } catch (_) {
      return (wikipediaTitle: null, wikidataQid: null, tags: const <String>[]);
    }
  }

  Future<String?> _resolveWikipediaTitleFromWikidata(String qid) async {
    try {
      final uri = Uri.https('www.wikidata.org', '/w/api.php', {
        'action': 'wbgetentities',
        'ids': qid,
        'props': 'sitelinks',
        'sitefilter': 'enwiki',
        'format': 'json',
      });
      final res = await _client
          .get(uri, headers: LyricsHttp.headers)
          .timeout(LyricsHttp.timeout);
      if (res.statusCode != 200) return null;
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      final entities = json['entities'] as Map<String, dynamic>?;
      final entity = entities?[qid] as Map<String, dynamic>?;
      final sitelinks = entity?['sitelinks'] as Map<String, dynamic>?;
      final enwiki = sitelinks?['enwiki'] as Map<String, dynamic>?;
      return enwiki?['title'] as String?;
    } catch (_) {
      return null;
    }
  }

  Future<({String extract, String? url})?> _fetchWikipediaSummary({
    String? directTitle,
    String? searchQuery,
    required String matchHint,
  }) async {
    try {
      var title = directTitle;
      if (title == null && searchQuery != null && searchQuery.isNotEmpty) {
        final searchUri = Uri.https('en.wikipedia.org', '/w/api.php', {
          'action': 'query',
          'list': 'search',
          'srsearch': searchQuery,
          'srlimit': '3',
          'format': 'json',
        });
        final searchRes = await _client
            .get(searchUri, headers: LyricsHttp.headers)
            .timeout(LyricsHttp.timeout);
        if (searchRes.statusCode == 200) {
          final json = jsonDecode(searchRes.body) as Map<String, dynamic>;
          final results =
              ((json['query'] as Map<String, dynamic>?)?['search'] as List?) ??
              const [];
          final hintLower = matchHint.toLowerCase();
          for (final item in results.whereType<Map<String, dynamic>>()) {
            final t = (item['title'] as String?) ?? '';
            if (t.toLowerCase().contains(hintLower)) {
              title = t;
              break;
            }
          }
          if (title == null && results.isNotEmpty) {
            final first = results.first;
            if (first is Map<String, dynamic>) {
              title = first['title'] as String?;
            }
          }
        }
      }

      if (title == null || title.trim().isEmpty) return null;

      final encodedTitle = Uri.encodeComponent(title.replaceAll(' ', '_'));
      final summaryUri = Uri.parse(
        'https://en.wikipedia.org/api/rest_v1/page/summary/$encodedTitle',
      );
      final res = await _client
          .get(summaryUri, headers: LyricsHttp.headers)
          .timeout(LyricsHttp.timeout);
      if (res.statusCode != 200) return null;

      final json = jsonDecode(res.body) as Map<String, dynamic>;
      if (json['type'] == 'disambiguation') return null;
      final extract = (json['extract'] as String?)?.trim();
      if (extract == null || extract.isEmpty) return null;
      final contentUrls = json['content_urls'] as Map<String, dynamic>?;
      final desktop = contentUrls?['desktop'] as Map<String, dynamic>?;
      final pageUrl = desktop?['page'] as String?;
      return (extract: extract, url: pageUrl);
    } catch (e) {
      debugPrint('[ArtistAlbumBioService] Wikipedia summary error: $e');
      return null;
    }
  }
}
