import 'dart:convert';
import 'dart:io';

import 'lyrics_formats/embedded_lyrics_reader.dart';

class MetadataService {
  static Future<String?> getEmbeddedLyrics(String path) async {
    // Pure-Dart reader handles ID3v2 (SYLT + USLT + TXXX), FLAC, OGG/Opus,
    // MP4/M4A (©lyr + ----), and WAV/AIFF without needing external ffprobe.
    final native = await EmbeddedLyricsReader.readFile(path);
    if (native != null && native.trim().isNotEmpty) {
      return native;
    }
    if (Platform.isLinux || Platform.isWindows) {
      return await _getLyricsWithFfprobe(path);
    }
    return null;
  }

  static Future<String?> _getLyricsWithFfprobe(String path) async {
    try {
      final result = await Process.run('ffprobe', [
        '-v',
        'quiet',
        '-print_format',
        'json',
        '-show_format',
        '-show_streams',
        path,
      ]);

      if (result.exitCode == 0) {
        final data = jsonDecode(result.stdout);
        return _extractLyricsFromJson(data);
      }
    } catch (_) {}
    return null;
  }

  static String? _extractLyricsFromJson(dynamic data) {
    if (data is! Map) return null;
    final tagMaps = <Map<String, dynamic>>[];

    final formatTags = data['format']?['tags'];
    if (formatTags is Map) {
      tagMaps.add(Map<String, dynamic>.from(formatTags));
    }

    final streams = data['streams'];
    if (streams is List) {
      for (final stream in streams) {
        final streamTags = stream is Map ? stream['tags'] : null;
        if (streamTags is Map) {
          tagMaps.add(Map<String, dynamic>.from(streamTags));
        }
      }
    }

    String? plainFallback;
    final lrcTimePattern = RegExp(r'\[\d{1,3}:\d{2}(?:[:\.]\d{2,3})?\]');
    for (final tags in tagMaps) {
      final found = EmbeddedLyricsReader.extractFromTagMap(tags);
      if (found == null) continue;
      if (lrcTimePattern.hasMatch(found)) return found;
      plainFallback ??= found;
    }
    return plainFallback;
  }
}
