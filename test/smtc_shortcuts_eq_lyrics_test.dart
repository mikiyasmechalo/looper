import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_player/core/system_tray_service.dart';
import 'package:looper_player/core/update_service.dart';
import 'package:looper_player/features/playback/data/lyrics_formats/embedded_lyrics_reader.dart';
import 'package:looper_player/features/playback/data/lyrics_formats/id3_sylt_reader.dart';
import 'package:looper_player/features/playback/domain/lyric_models.dart'
    as domain_lyrics;
import 'package:looper_player/features/shortcuts/domain/shortcut_models.dart';

void main() {
  group('Shortcut actions & key search matching', () {
    test('includes global focus shortcut without duplicate exit_mini_player', () {
      final bringToFocus = AppShortcutAction.findById('global_bring_to_focus');
      final exitMini = AppShortcutAction.findById('exit_mini_player');

      expect(bringToFocus, isNotNull);
      expect(bringToFocus!.category, ShortcutCategory.global);
      expect(bringToFocus.defaultPrimary.key, LogicalKeyboardKey.keyL);
      expect(bringToFocus.defaultPrimary.isCtrl, isTrue);
      expect(bringToFocus.defaultPrimary.isAlt, isTrue);

      expect(exitMini, isNull);
    });

    test('matchesActionSearch handles compact combos, aliases, secondary, and unbound', () {
      final openSearch = AppShortcutAction.findById('open_search')!;
      final nextTrack = AppShortcutAction.findById('global_next_track')!;
      final cheatsheet = AppShortcutAction.findById('show_cheatsheet')!;

      // Matches secondary Ctrl+F without spaces when not customized
      expect(
        AppKeyCombo.matchesActionSearch(
          action: openSearch,
          primary: openSearch.defaultPrimary,
          isCustomized: false,
          query: 'ctrl+f',
        ),
        isTrue,
      );

      // Does not match defaultSecondary once user customized the binding
      expect(
        AppKeyCombo.matchesActionSearch(
          action: openSearch,
          primary: const AppKeyCombo(key: LogicalKeyboardKey.keyK, isCtrl: true),
          isCustomized: true,
          query: 'ctrl+f',
        ),
        isFalse,
      );

      // Matches arrow aliases instead of only Unicode symbol '→'
      expect(
        AppKeyCombo.matchesActionSearch(
          action: nextTrack,
          primary: nextTrack.defaultPrimary,
          isCustomized: false,
          query: 'shift+right',
        ),
        isTrue,
      );

      // Matches '?' for Shift + /
      expect(
        AppKeyCombo.matchesActionSearch(
          action: cheatsheet,
          primary: cheatsheet.defaultPrimary,
          isCustomized: false,
          query: '?',
        ),
        isTrue,
      );

      // Matches disabled/none when unbound
      expect(
        AppKeyCombo.matchesActionSearch(
          action: openSearch,
          primary: null,
          isCustomized: true,
          query: 'none',
        ),
        isTrue,
      );

      // Matches exact comboFilter on pressed keys
      expect(
        AppKeyCombo.matchesActionSearch(
          action: openSearch,
          primary: openSearch.defaultPrimary,
          isCustomized: false,
          query: 'ignored text',
          comboFilter: const AppKeyCombo(
            key: LogicalKeyboardKey.keyF,
            isCtrl: true,
          ),
        ),
        isTrue,
      );
    });
  });

  group('No-lyrics local metadata filtering invariant', () {
    test('metadata-only and empty LRC text parse to zero lines', () {
      const metadataOnly = '''
[ti:Snail]
[ar:BENEE]
[al:Hey u x]
[offset:0]
''';
      expect(
        domain_lyrics.LrcParser.parse(metadataOnly, Duration.zero),
        isEmpty,
      );
      expect(
        domain_lyrics.LrcParser.parse('   \n  \n ', Duration.zero),
        isEmpty,
      );
      expect(
        domain_lyrics.LrcParser.parse('[00:05.00] Hello world', Duration.zero),
        isNotEmpty,
      );
      expect(
        domain_lyrics.LrcParser.parse('Plain lyric line', Duration.zero),
        isNotEmpty,
      );
    });
  });

  group('PointerSignalResolver scroll isolation & Shift detection', () {
    testWidgets('inner pointerSignalResolver consumes wheel event without scrolling parent', (tester) async {
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      double gain = 0.0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              controller: scrollController,
              child: Column(
                children: [
                  SizedBox(
                    height: 120,
                    width: 200,
                    child: Listener(
                      behavior: HitTestBehavior.translucent,
                      onPointerSignal: (event) {
                        if (event is! PointerScrollEvent) return;
                        GestureBinding.instance.pointerSignalResolver.register(
                          event,
                          (resolved) {
                            if (resolved is! PointerScrollEvent) return;
                            gain = (gain + (resolved.scrollDelta.dy < 0 ? 0.25 : -0.25))
                                .clamp(-20.0, 20.0);
                          },
                        );
                      },
                      child: const ColoredBox(
                        key: Key('eq_scroll_target'),
                        color: Colors.grey,
                      ),
                    ),
                  ),
                  const SizedBox(height: 1200),
                ],
              ),
            ),
          ),
        ),
      );

      final targetCenter = tester.getCenter(find.byKey(const Key('eq_scroll_target')));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: targetCenter);
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: targetCenter,
          scrollDelta: const Offset(0, -120),
        ),
      );
      await tester.pump();

      expect(gain, 0.25);
      expect(scrollController.offset, 0.0);
    });

    test('SystemTrayService.isShiftPressedNow returns false when idle', () {
      expect(SystemTrayService.isShiftPressedNow(), isFalse);
    });
  });

  group('EmbeddedLyricsReader pure-Dart container extraction', () {
    List<int> u32Be(int v) => [
      (v >> 24) & 0xFF,
      (v >> 16) & 0xFF,
      (v >> 8) & 0xFF,
      v & 0xFF,
    ];

    List<int> u32Le(int v) => [
      v & 0xFF,
      (v >> 8) & 0xFF,
      (v >> 16) & 0xFF,
      (v >> 24) & 0xFF,
    ];

    List<int> syncSafe(int v) => [
      (v >> 21) & 0x7F,
      (v >> 14) & 0x7F,
      (v >> 7) & 0x7F,
      v & 0x7F,
    ];

    Uint8List buildId3TagWithFrame(String id, List<int> body) {
      final frameHeader = [
        ...utf8.encode(id),
        ...u32Be(body.length),
        0,
        0,
      ];
      final frames = [...frameHeader, ...body];
      return Uint8List.fromList([
        ...utf8.encode('ID3'),
        3, 0, // ID3v2.3
        0,
        ...syncSafe(frames.length),
        ...frames,
      ]);
    }

    Uint8List buildVorbisCommentPayload(Map<String, String> comments) {
      final out = BytesBuilder();
      final vendor = utf8.encode('looper-test');
      out.add(u32Le(vendor.length));
      out.add(vendor);
      out.add(u32Le(comments.length));
      comments.forEach((k, v) {
        final entry = utf8.encode('$k=$v');
        out.add(u32Le(entry.length));
        out.add(entry);
      });
      return out.toBytes();
    }

    List<int> buildMp4Box(String type, List<int> body, {List<int>? typeBytes}) {
      final t = typeBytes ?? utf8.encode(type);
      final total = 8 + body.length;
      return [...u32Be(total), ...t, ...body];
    }

    test('reads ID3v2 USLT and TXXX:UNSYNCEDLYRICS without ffprobe', () async {
      final usltBody = [
        3, // UTF-8
        ...utf8.encode('eng'),
        0, // empty descriptor
        ...utf8.encode('[00:01.00]Hello from USLT'),
      ];
      final usltTag = buildId3TagWithFrame('USLT', usltBody);
      expect(
        Id3SyltReader.readLyricsFromTag(
          usltTag,
          isLyricsKey: EmbeddedLyricsReader.isLyricsTagKey,
        ),
        '[00:01.00]Hello from USLT',
      );

      final txxxBody = [
        3, // UTF-8
        ...utf8.encode('UNSYNCEDLYRICS'),
        0,
        ...utf8.encode('Plain lyrics via TXXX'),
      ];
      final txxxTag = buildId3TagWithFrame('TXXX', txxxBody);
      expect(
        Id3SyltReader.readLyricsFromTag(
          txxxTag,
          isLyricsKey: EmbeddedLyricsReader.isLyricsTagKey,
        ),
        'Plain lyrics via TXXX',
      );
    });

    test('reads FLAC VORBIS_COMMENT, Ogg OpusTags, MP4 ©lyr, and WAV id3 chunks', () async {
      final tmp = await Directory.systemTemp.createTemp('looper_lyrics_test_');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });

      // 1. FLAC with VORBIS_COMMENT block (type 4)
      final vc = buildVorbisCommentPayload({
        'TITLE': 'Track',
        'LYRICS-ENG': '[00:02.00]FLAC embedded line',
      });
      final flacFile = File('${tmp.path}/test.flac');
      await flacFile.writeAsBytes([
        ...utf8.encode('fLaC'),
        0x84, // last block + type 4 (VORBIS_COMMENT)
        (vc.length >> 16) & 0xFF,
        (vc.length >> 8) & 0xFF,
        vc.length & 0xFF,
        ...vc,
      ]);
      expect(
        await EmbeddedLyricsReader.readFile(flacFile.path),
        '[00:02.00]FLAC embedded line',
      );

      // 2. Ogg Opus with OpusTags packet
      final opusHead = utf8.encode('OpusHead..........');
      final opusVc = buildVorbisCommentPayload({'LYRICS': 'Opus stream lyrics'});
      final opusTagsPacket = [...utf8.encode('OpusTags'), ...opusVc];
      List<int> oggPage(List<int> packet, int serial, int seq) => [
        ...utf8.encode('OggS'),
        0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        ...u32Le(serial),
        ...u32Le(seq),
        0, 0, 0, 0,
        1,
        packet.length,
        ...packet,
      ];
      final opusFile = File('${tmp.path}/test.opus');
      await opusFile.writeAsBytes([
        ...oggPage(opusHead, 42, 0),
        ...oggPage(opusTagsPacket, 42, 1),
      ]);
      expect(
        await EmbeddedLyricsReader.readFile(opusFile.path),
        'Opus stream lyrics',
      );

      // 3. M4A / MP4 with moov -> udta -> meta -> ilst -> ©lyr
      final dataBox = buildMp4Box('data', [
        0, 0, 0, 1, // UTF-8
        0, 0, 0, 0, // locale
        ...utf8.encode('[00:04.50]MP4 synced line'),
      ]);
      final lyrBox = buildMp4Box(
        '',
        dataBox,
        typeBytes: const [0xA9, 0x6C, 0x79, 0x72],
      );
      final ilstBox = buildMp4Box('ilst', lyrBox);
      final metaBox = buildMp4Box('meta', [0, 0, 0, 0, ...ilstBox]);
      final udtaBox = buildMp4Box('udta', metaBox);
      final moovBox = buildMp4Box('moov', udtaBox);
      final ftypBox = buildMp4Box('ftyp', utf8.encode('M4A \x00\x00\x00\x00M4A '));
      final m4aFile = File('${tmp.path}/test.m4a');
      await m4aFile.writeAsBytes([...ftypBox, ...moovBox]);
      expect(
        await EmbeddedLyricsReader.readFile(m4aFile.path),
        '[00:04.50]MP4 synced line',
      );

      // 4. WAV RIFF with id3  chunk
      final id3 = buildId3TagWithFrame('USLT', [
        3,
        ...utf8.encode('eng'),
        0,
        ...utf8.encode('WAV ID3 lyrics'),
      ]);
      final pad = id3.length.isOdd ? [0] : <int>[];
      final id3Chunk = [...utf8.encode('id3 '), ...u32Le(id3.length), ...id3, ...pad];
      final riffBody = [...utf8.encode('WAVE'), ...id3Chunk];
      final wavFile = File('${tmp.path}/test.wav');
      await wavFile.writeAsBytes([
        ...utf8.encode('RIFF'),
        ...u32Le(riffBody.length),
        ...riffBody,
      ]);
      expect(
        await EmbeddedLyricsReader.readFile(wavFile.path),
        'WAV ID3 lyrics',
      );
    });

    test('extractFromTagMap matches language-suffixed keys and prefers timed lines', () {
      final result = EmbeddedLyricsReader.extractFromTagMap({
        'artist': 'Artist',
        'lyrics-eng': 'Plain unsynced text',
        'USLT-jpn': '[00:10.00]Synced Japanese text',
      });
      expect(result, '[00:10.00]Synced Japanese text');
      expect(EmbeddedLyricsReader.isLyricsTagKey('----:com.apple.iTunes:LYRICS'), isTrue);
      expect(EmbeddedLyricsReader.isLyricsTagKey('UNSYNCED LYRICS'), isTrue);
      expect(EmbeddedLyricsReader.isLyricsTagKey('title'), isFalse);
    });

    test('detects ID3 TCMP, FLAC COMPILATION, and MP4 cpil compilation flags', () async {
      final tmp = await Directory.systemTemp.createTemp('looper_comp_test_');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });

      // ID3 TCMP=1
      final tcmpTag = buildId3TagWithFrame('TCMP', [3, ...utf8.encode('1')]);
      final id3Extras = Id3SyltReader.readExtrasFromTag(tcmpTag);
      expect(id3Extras.isCompilation, isTrue);

      // FLAC COMPILATION=1
      final vc = buildVorbisCommentPayload({'COMPILATION': '1'});
      final flacFile = File('${tmp.path}/comp.flac');
      await flacFile.writeAsBytes([
        ...utf8.encode('fLaC'),
        0x84,
        (vc.length >> 16) & 0xFF,
        (vc.length >> 8) & 0xFF,
        vc.length & 0xFF,
        ...vc,
      ]);
      expect((await EmbeddedLyricsReader.readExtrasFromFile(flacFile.path)).isCompilation, isTrue);

      // MP4 cpil=1
      final cpilData = buildMp4Box('data', [0, 0, 0, 21, 0, 0, 0, 0, 1]);
      final cpilBox = buildMp4Box('cpil', cpilData);
      final ilstBox = buildMp4Box('ilst', cpilBox);
      final metaBox = buildMp4Box('meta', [0, 0, 0, 0, ...ilstBox]);
      final udtaBox = buildMp4Box('udta', metaBox);
      final moovBox = buildMp4Box('moov', udtaBox);
      final ftypBox = buildMp4Box('ftyp', utf8.encode('M4A \x00\x00\x00\x00M4A '));
      final m4aFile = File('${tmp.path}/comp.m4a');
      await m4aFile.writeAsBytes([...ftypBox, ...moovBox]);
      expect((await EmbeddedLyricsReader.readExtrasFromFile(m4aFile.path)).isCompilation, isTrue);
    });
  });

  group('UpdateService SemVer pre-release comparison', () {
    test('compares beta, rc, stable, and core versions accurately', () {
      expect(UpdateService.isUpdateAvailable('1.0.0-beta.2', 'v1.0.0-beta.3'), isTrue);
      expect(UpdateService.isUpdateAvailable('1.0.0-beta.2+2', 'v1.0.0-beta.3'), isTrue);
      expect(UpdateService.isUpdateAvailable('1.0.0-beta.9', 'v1.0.0-beta.10'), isTrue);
      expect(UpdateService.isUpdateAvailable('1.0.0-alpha.1', 'v1.0.0-beta.1'), isTrue);
      expect(UpdateService.isUpdateAvailable('1.0.0-beta.3', 'v1.0.0-rc.1'), isTrue);
      expect(UpdateService.isUpdateAvailable('1.0.0-beta.3', 'v1.0.0'), isTrue);
      expect(UpdateService.isUpdateAvailable('1.0.0-beta.3', 'v1.0.1'), isTrue);

      expect(UpdateService.isUpdateAvailable('1.0.0-beta.3', 'v1.0.0-beta.3'), isFalse);
      expect(UpdateService.isUpdateAvailable('1.0.0-beta.3+3', 'v1.0.0-beta.3'), isFalse);
      expect(UpdateService.isUpdateAvailable('1.0.0-beta.3', 'v1.0.0-beta.2'), isFalse);
      expect(UpdateService.isUpdateAvailable('1.0.0', 'v1.0.0-beta.4'), isFalse);
    });
  });
}
