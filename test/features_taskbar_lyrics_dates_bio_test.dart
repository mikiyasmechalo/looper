import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:looper_player/features/library/data/artist_album_bio_service.dart';
import 'package:looper_player/features/library/domain/release_date_utils.dart';
import 'package:looper_player/features/playback/domain/lyric_models.dart';
import 'package:looper_player/features/playback/presentation/lyrics_view.dart';
import 'package:looper_player/features/playback/presentation/mini_player_overlay_service.dart';
import 'package:looper_player/features/playback/presentation/widgets/lyrics/advanced_lyric_line/word_synced_lyric_text.dart';
import 'package:looper_player/ui/widgets/mini_player_lyric_line.dart';

void main() {
  group('MiniPlayerSettingsState hideFromTaskbar persistence', () {
    test('defaults to false and round-trips through JSON cleanly', () {
      const defaults = MiniPlayerSettingsState();
      expect(defaults.hideFromTaskbar, isFalse);

      final legacy = MiniPlayerSettingsState.fromJson({
        'padding': 16,
        'alwaysOnTop': false,
      });
      expect(legacy.hideFromTaskbar, isFalse);
      expect(legacy.alwaysOnTop, isFalse);

      final hidden = defaults.copyWith(hideFromTaskbar: true);
      final encoded = jsonDecode(jsonEncode(hidden.toJson())) as Map<String, dynamic>;
      final restored = MiniPlayerSettingsState.fromJson(encoded);
      expect(restored.hideFromTaskbar, isTrue);
    });
  });

  group('Release date normalization & display helpers', () {
    test('normalizes ISO timestamps, slash dates, and year-month values', () {
      expect(normalizeReleaseDate('2024-05-17T00:00:00Z'), '2024-05-17');
      expect(normalizeReleaseDate('2024/5/7'), '2024-05-07');
      expect(normalizeReleaseDate('2024-9'), '2024-09');
      expect(normalizeReleaseDate('2024'), '2024');
      expect(normalizeReleaseDate('   '), isNull);
    });

    test('extracts years and detects higher precision dates', () {
      expect(extractYearFromReleaseDate('2024-05-17'), 2024);
      expect(extractYearFromReleaseDate('May 1998'), 1998);
      expect(extractYearFromReleaseDate('Unknown'), isNull);

      expect(hasMoreDatePrecision('2024-05-17', null), isTrue);
      expect(hasMoreDatePrecision('2024-05-17', '2024'), isTrue);
      expect(hasMoreDatePrecision('2024-05-17', '2024-05-17'), isFalse);
      expect(hasMoreDatePrecision('2024', '2024-05-17'), isFalse);
    });

    test('formats release dates cleanly with year fallback', () {
      expect(formatReleaseDateDisplay('2024-05-17', 2024), 'May 17, 2024');
      expect(formatReleaseDateDisplay('2024-05', 2024), 'May 2024');
      expect(formatReleaseDateDisplay(null, 2021), '2021');
      expect(formatReleaseDateDisplay(null, 0), isNull);
    });
  });

  group('MiniPlayerLyricLineContent word & character sync', () {
    final wordLine = LyricLine(
      startTime: const Duration(seconds: 1),
      endTime: const Duration(seconds: 4),
      text: 'Hello world',
      words: const [
        LyricWord(
          startTime: Duration(seconds: 1),
          endTime: Duration(seconds: 2),
          text: 'Hello ',
        ),
        LyricWord(
          startTime: Duration(seconds: 2),
          endTime: Duration(seconds: 4),
          text: 'world',
        ),
      ],
    );

    testWidgets('uses WordSyncedLyricText with wipe=true for char mode and wipe=false for word mode', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MiniPlayerLyricLineContent(
              line: wordLine,
              isCurrent: true,
              isPast: false,
              isPlaying: false,
              position: const Duration(milliseconds: 1500),
              syncMode: LyricsSyncMode.char,
              style: const TextStyle(fontSize: 18, color: Colors.white),
              primaryColor: Colors.green,
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );

      final charWidget = tester.widget<WordSyncedLyricText>(
        find.byType(WordSyncedLyricText),
      );
      expect(charWidget.wipe, isTrue);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MiniPlayerLyricLineContent(
              line: wordLine,
              isCurrent: true,
              isPast: false,
              isPlaying: false,
              position: const Duration(milliseconds: 1500),
              syncMode: LyricsSyncMode.word,
              style: const TextStyle(fontSize: 18, color: Colors.white),
              primaryColor: Colors.green,
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );

      final wordWidget = tester.widget<WordSyncedLyricText>(
        find.byType(WordSyncedLyricText),
      );
      expect(wordWidget.wipe, isFalse);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MiniPlayerLyricLineContent(
              line: wordLine,
              isCurrent: true,
              isPast: false,
              isPlaying: false,
              position: const Duration(milliseconds: 1500),
              syncMode: LyricsSyncMode.line,
              style: const TextStyle(fontSize: 18, color: Colors.white),
              primaryColor: Colors.green,
              textAlign: TextAlign.center,
            ),
          ),
        ),
      );

      expect(find.byType(WordSyncedLyricText), findsNothing);
      expect(find.text('Hello world'), findsOneWidget);
    });
  });

  group('ArtistAlbumBioService caching & API parsing', () {
    test('fetches artist bio from MusicBrainz + Wikipedia and caches locally', () async {
      final tempDir = await Directory.systemTemp.createTemp('looper_bio_test_');
      addTearDown(() => tempDir.delete(recursive: true));

      int requestCount = 0;
      final mockClient = MockClient((request) async {
        requestCount++;
        final url = request.url.toString();
        if (url.contains('musicbrainz.org/ws/2/artist?')) {
          return http.Response(
            jsonEncode({
              'artists': [
                {
                  'id': 'mbid-123',
                  'name': 'Daft Punk',
                  'disambiguation': 'French electronic duo',
                  'area': {'name': 'France'},
                  'life-span': {'begin': '1993', 'end': '2021', 'ended': true},
                  'tags': [
                    {'name': 'electronic', 'count': 10},
                    {'name': 'house', 'count': 8},
                  ],
                },
              ],
            }),
            200,
          );
        }
        if (url.contains('musicbrainz.org/ws/2/artist/mbid-123')) {
          return http.Response(
            jsonEncode({
              'relations': [
                {
                  'url': {'resource': 'https://en.wikipedia.org/wiki/Daft_Punk'},
                },
              ],
              'genres': [
                {'name': 'french house', 'count': 12},
              ],
            }),
            200,
          );
        }
        if (url.contains('en.wikipedia.org/api/rest_v1/page/summary/')) {
          return http.Response(
            jsonEncode({
              'type': 'standard',
              'extract': 'Daft Punk were a French electronic music duo formed in Paris.',
              'content_urls': {
                'desktop': {'page': 'https://en.wikipedia.org/wiki/Daft_Punk'},
              },
            }),
            200,
          );
        }
        return http.Response('Not found', 404);
      });

      final service = ArtistAlbumBioService(
        null,
        client: mockClient,
        cacheDirProvider: () async => tempDir,
      );

      final first = await service.fetchArtistBio('Daft Punk');
      expect(first, isNotNull);
      expect(first!.summary, contains('French electronic music duo'));
      expect(first.origin, 'France');
      expect(first.activeSpan, '1993 - 2021');
      expect(first.tags, contains('french house'));
      expect(first.sourceName, 'Wikipedia & MusicBrainz');
      expect(requestCount, 3);

      // Second read hits disk cache without making network calls
      final second = await service.fetchArtistBio('Daft Punk');
      expect(second?.summary, first.summary);
      expect(requestCount, 3);
    });
  });
}
