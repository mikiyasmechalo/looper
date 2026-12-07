import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_player/core/ui_utils.dart';
import 'package:looper_player/features/library/data/album_key_utils.dart';
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/playback/domain/lyric_models.dart';
import 'package:looper_player/features/playback/presentation/lyrics_view.dart';
import 'package:looper_player/features/playback/presentation/mini_player_overlay_service.dart';
import 'package:looper_player/ui/widgets/mini_player_lyric_line.dart';

Song _makeSong({
  required String path,
  required String title,
  String? artist,
  String? album,
  String? albumArtist,
  int? trackNumber,
  int? discNumber,
}) {
  return Song()
    ..path = path
    ..title = title
    ..artist = artist
    ..album = album
    ..albumArtist = albumArtist
    ..trackNumber = trackNumber
    ..discNumber = discNumber
    ..dateAdded = DateTime(2026, 1, 1);
}

void main() {
  group('AlbumKeyUtils separation & albumArtist resolution', () {
    test('separates two artists sharing the same album title', () {
      final songs = [
        _makeSong(
          path: 'a1.flac',
          title: 'Intro',
          artist: 'Artist Alpha feat. Guest',
          albumArtist: 'Artist Alpha',
          album: 'Self Titled',
        ),
        _makeSong(
          path: 'a2.flac',
          title: 'Track 2',
          artist: 'Artist Alpha',
          albumArtist: 'Artist Alpha',
          album: 'Self Titled',
        ),
        _makeSong(
          path: 'b1.flac',
          title: 'Opening',
          artist: 'Artist Beta',
          albumArtist: 'Artist Beta',
          album: 'Self Titled',
        ),
      ];

      expect(
        AlbumKeyUtils.albumGroupKey('Self Titled', 'Artist Alpha'),
        isNot(equals(AlbumKeyUtils.albumGroupKey('Self Titled', 'Artist Beta'))),
      );

      final alphaSongs = AlbumKeyUtils.filterSongsForAlbum(
        songs,
        albumName: 'Self Titled',
        albumArtist: 'Artist Alpha',
      );
      expect(alphaSongs.map((s) => s.path), ['a1.flac', 'a2.flac']);

      final betaSongs = AlbumKeyUtils.filterSongsForAlbum(
        songs,
        albumName: 'Self Titled',
        albumArtist: 'Artist Beta',
      );
      expect(betaSongs.map((s) => s.path), ['b1.flac']);
    });

    test('resolveAlbumDisplayArtist prefers albumArtist over track artist', () {
      final songs = [
        _makeSong(
          path: 't1.mp3',
          title: 'One',
          artist: 'Featured Guest, Main Artist',
          albumArtist: 'Main Artist',
          album: 'Collabs',
        ),
        _makeSong(
          path: 't2.mp3',
          title: 'Two',
          artist: 'Main Artist & Someone',
          albumArtist: 'Main Artist',
          album: 'Collabs',
        ),
      ];

      expect(
        AlbumKeyUtils.resolveAlbumDisplayArtist(songs, 'Featured Guest, Main Artist'),
        'Main Artist',
      );
    });

    test('keeps tagged compilation like US Billboard Top 100 as 1 album', () {
      final songs = [
        for (int i = 1; i <= 10; i++)
          _makeSong(
            path: 'C:/Music/Billboard/$i.mp3',
            title: 'Hit $i',
            artist: 'Artist $i',
            albumArtist: 'Various Artists',
            album: 'US Billboard Top 100 Single Charts',
            trackNumber: i,
          ),
      ];

      final grouped = AlbumKeyUtils.groupSongsByAlbum(songs);
      expect(grouped.groups.length, 1);
      expect(grouped.groups.first.artist, 'Various Artists');
      expect(grouped.groups.first.songs.length, 10);
    });

    test('keeps untagged multi-artist compilation folder (including CD1/CD2) as 1 Various Artists album', () {
      final songs = [
        _makeSong(
          path: 'C:/Music/US Billboard Top 100/CD1/01.mp3',
          title: 'Chart Hit 1',
          artist: 'Drake',
          album: 'US Billboard Top 100 Single Charts',
          trackNumber: 1,
          discNumber: 1,
        ),
        _makeSong(
          path: 'C:/Music/US Billboard Top 100/CD1/02.mp3',
          title: 'Chart Hit 2',
          artist: 'Billie Eilish',
          album: 'US Billboard Top 100 Single Charts',
          trackNumber: 2,
          discNumber: 1,
        ),
        _makeSong(
          path: 'C:/Music/US Billboard Top 100/CD2/01.mp3',
          title: 'Chart Hit 3',
          artist: 'SZA',
          album: 'US Billboard Top 100 Single Charts',
          trackNumber: 1,
          discNumber: 2,
        ),
      ];

      final grouped = AlbumKeyUtils.groupSongsByAlbum(songs);
      expect(grouped.groups.length, 1);
      expect(grouped.groups.first.artist, AlbumKeyUtils.variousArtists);
      expect(grouped.groups.first.songs.length, 3);

      final matched = AlbumKeyUtils.filterSongsForAlbum(
        songs,
        albumName: 'US Billboard Top 100 Single Charts',
        albumArtist: AlbumKeyUtils.variousArtists,
      );
      expect(matched.length, 3);
      expect(
        AlbumKeyUtils.songMatchesAlbum(
          songs.first,
          albumName: 'US Billboard Top 100 Single Charts',
          albumArtist: AlbumKeyUtils.variousArtists,
          contextSongs: songs,
        ),
        isTrue,
      );
    });

    test('keeps untagged same-named albums in separate artist folders separate and collapses featuring guests', () {
      final songs = [
        _makeSong(
          path: 'C:/Music/Queen/Greatest Hits/01.flac',
          title: 'Bohemian Rhapsody',
          artist: 'Queen',
          album: 'Greatest Hits',
          trackNumber: 1,
        ),
        _makeSong(
          path: 'C:/Music/Queen/Greatest Hits/02.flac',
          title: 'Under Pressure',
          artist: 'Queen feat. David Bowie',
          album: 'Greatest Hits',
          trackNumber: 2,
        ),
        _makeSong(
          path: 'C:/Music/Fleetwood Mac/Greatest Hits/01.flac',
          title: 'Dreams',
          artist: 'Fleetwood Mac',
          album: 'Greatest Hits',
          trackNumber: 1,
        ),
      ];

      final grouped = AlbumKeyUtils.groupSongsByAlbum(songs);
      expect(grouped.groups.length, 2);
      expect(
        grouped.groups.map((g) => g.artist).toSet(),
        {'Queen', 'Fleetwood Mac'},
      );
    });
  });

  group('MiniPlayerSettingsState & duration formatting', () {
    test('progress bar settings are independent with expected defaults', () {
      const defaults = MiniPlayerSettingsState();
      expect(defaults.showStandardProgressBar, isTrue);
      expect(defaults.showCornerProgressBar, isFalse);

      final updated = defaults.copyWith(showCornerProgressBar: true);
      expect(updated.showStandardProgressBar, isTrue);
      expect(updated.showCornerProgressBar, isTrue);

      final decoded = MiniPlayerSettingsState.fromJson(updated.toJson());
      expect(decoded.showStandardProgressBar, isTrue);
      expect(decoded.showCornerProgressBar, isTrue);

      final standardOff = decoded.copyWith(showStandardProgressBar: false);
      final roundTrip = MiniPlayerSettingsState.fromJson(standardOff.toJson());
      expect(roundTrip.showStandardProgressBar, isFalse);
      expect(roundTrip.showCornerProgressBar, isTrue);

      expect(MiniPlayerOverlayService.standardHeightForSettings(defaults), 420.0);
      expect(MiniPlayerOverlayService.standardHeightForSettings(roundTrip), 380.0);
    });

    test('AppSettings.showTrayMenuOnHover defaults to false', () {
      final settings = AppSettings();
      expect(settings.showTrayMenuOnHover, isFalse);
    });

    test('UiUtils.formatDurationMs formats >= 60 minutes with hours', () {
      expect(UiUtils.formatDurationMs(66 * 60 * 1000), '1:06:00');
      expect(UiUtils.formatDurationMs((66 * 60 + 5) * 1000), '1:06:05');
      expect(UiUtils.formatDurationMs((3 * 60 + 45) * 1000), '3:45');
    });
  });

  group('MiniPlayerLyricLineContent background vocals', () {
    testWidgets('shows sub-lyrics even on inactive lines in word & line modes', (
      tester,
    ) async {
      final line = LyricLine(
        startTime: const Duration(seconds: 5),
        endTime: const Duration(seconds: 8),
        text: 'Main lyric line',
        backgroundText: '(background vocal)',
        words: [
          LyricWord(
            startTime: const Duration(seconds: 5),
            endTime: const Duration(seconds: 6),
            text: 'Main ',
          ),
          LyricWord(
            startTime: const Duration(seconds: 6),
            endTime: const Duration(seconds: 8),
            text: 'lyric line',
          ),
        ],
      );

      for (final mode in [LyricsSyncMode.line, LyricsSyncMode.word]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: MiniPlayerLyricLineContent(
                line: line,
                isCurrent: false,
                isPast: false,
                isPlaying: true,
                position: const Duration(seconds: 1),
                syncMode: mode,
                style: const TextStyle(fontSize: 16, color: Colors.white),
                primaryColor: Colors.green,
                textAlign: TextAlign.center,
              ),
            ),
          ),
        );
        expect(find.text('Main lyric line'), findsOneWidget);
        expect(find.text('(background vocal)'), findsOneWidget);
      }
    });
  });
}
