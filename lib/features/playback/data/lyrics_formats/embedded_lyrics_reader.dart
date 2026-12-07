import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'id3_sylt_reader.dart';

typedef EmbeddedContainerExtras = ({String? lyrics, bool isCompilation});

/// Reads embedded lyrics and compilation flags (`TCMP`/`TCP`, `cpil`,
/// `COMPILATION`) natively in pure Dart across ID3v2, FLAC (`VORBIS_COMMENT`),
/// OGG/OPUS (`\x03vorbis`, `OpusTags`, Ogg-FLAC), MP4/M4A (`©lyr`, `cpil`,
/// `----`), and WAV/AIFF (`id3 ` chunk), so local playback and library
/// scanning do not depend on an external `ffprobe` binary.
class EmbeddedLyricsReader {
  static const int _maxBlockBytes = 16 * 1024 * 1024;
  static const int _maxOggPagesToInspect = 128;

  static final RegExp _lrcTimePattern = RegExp(
    r'\[\d{1,3}:\d{2}(?:[:\.]\d{2,3})?\]',
  );

  /// Whether [rawKey] represents a lyrics metadata tag key across ID3, Vorbis,
  /// MP4, ASF, or ffprobe outputs (including language-suffixed keys like
  /// `lyrics-eng` or `USLT-eng`).
  static bool isLyricsTagKey(String rawKey) {
    var key = rawKey.trim().toLowerCase();
    if (key.isEmpty) return false;
    // Strip common prefixes/namespaces (e.g. `wm/lyrics`, `----:com.apple.iTunes:LYRICS`).
    final colonIdx = key.lastIndexOf(':');
    if (colonIdx >= 0 && colonIdx + 1 < key.length) {
      key = key.substring(colonIdx + 1).trim();
    }
    final slashIdx = key.lastIndexOf('/');
    if (slashIdx >= 0 && slashIdx + 1 < key.length) {
      key = key.substring(slashIdx + 1).trim();
    }

    if (key == 'lyrics' ||
        key == 'lyric' ||
        key == 'syncedlyrics' ||
        key == 'synced lyrics' ||
        key == 'synced_lyrics' ||
        key == 'synced-lyrics' ||
        key == 'unsyncedlyrics' ||
        key == 'unsynced lyrics' ||
        key == 'unsynced_lyrics' ||
        key == 'unsync-lyrics' ||
        key == 'uslt' ||
        key == 'sylt' ||
        key == '©lyr' ||
        key == 'lyr' ||
        key == 'lrc') {
      return true;
    }

    return key.startsWith('lyrics-') ||
        key.startsWith('lyrics_') ||
        key.startsWith('lyrics ') ||
        key.startsWith('uslt-') ||
        key.startsWith('uslt_') ||
        key.startsWith('unsync-lyrics-') ||
        key.startsWith('unsyncedlyrics-') ||
        key.startsWith('syncedlyrics-');
  }

  static bool _isTruthyCompilationValue(String rawValue) {
    final v = rawValue.replaceAll('\x00', '').trim().toLowerCase();
    return v == '1' || v == 'true' || v == 'yes';
  }

  /// Extracts lyrics from a tag map, preferring timed/LRC lyrics if present.
  static String? extractFromTagMap(Map<String, dynamic> tags) {
    String? plainFallback;
    for (final entry in tags.entries) {
      if (!isLyricsTagKey(entry.key)) continue;
      final value = entry.value?.toString().replaceAll('\r', '').trim();
      if (value == null || value.isEmpty) continue;
      if (_lrcTimePattern.hasMatch(value)) return value;
      plainFallback ??= value;
    }
    return plainFallback;
  }

  /// Reads embedded lyrics from [path], returning null if none found or unreadable.
  static Future<String?> readFile(String path) async =>
      (await readExtrasFromFile(path)).lyrics;

  /// Reads both embedded lyrics and compilation flag in a single file pass.
  static Future<EmbeddedContainerExtras> readExtrasFromFile(String path) async {
    RandomAccessFile? raf;
    try {
      final file = File(path);
      if (!await file.exists()) {
        return (lyrics: null, isCompilation: false);
      }
      raf = await file.open();
      final length = await raf.length();
      if (length < 12) return (lyrics: null, isCompilation: false);

      final head = await raf.read(16);
      if (head.length < 12) return (lyrics: null, isCompilation: false);

      String? untimedFallback;
      bool isCompilation = false;
      var startOffset = 0;

      // Some files (MP3, WAV, FLAC) begin with an ID3v2 header.
      final id3Size = Id3SyltReader.tagSize(head);
      if (id3Size != null) {
        final tagBytes = await Id3SyltReader.readTagBytesFromRaf(raf);
        if (tagBytes != null) {
          final id3 = Id3SyltReader.readExtrasFromTag(
            tagBytes,
            isLyricsKey: isLyricsTagKey,
          );
          if (id3.isCompilation) isCompilation = true;
          final id3Lyrics = id3.lyrics;
          if (id3Lyrics != null && id3Lyrics.trim().isNotEmpty) {
            if (_lrcTimePattern.hasMatch(id3Lyrics) && isCompilation) {
              return (lyrics: id3Lyrics, isCompilation: true);
            }
            untimedFallback = id3Lyrics;
          }
        }
        startOffset = 10 + id3Size;
        if (startOffset + 12 >= length) {
          return (lyrics: untimedFallback, isCompilation: isCompilation);
        }
        await raf.setPosition(startOffset);
      } else {
        await raf.setPosition(0);
      }

      final containerHead = startOffset == 0 ? head : await raf.read(16);
      if (containerHead.length < 12) {
        return (lyrics: untimedFallback, isCompilation: isCompilation);
      }

      EmbeddedContainerExtras container = (lyrics: null, isCompilation: false);
      if (_matchesAscii(containerHead, 0, 'fLaC')) {
        container = await _readFlac(raf, startOffset + 4, length);
      } else if (_matchesAscii(containerHead, 0, 'OggS')) {
        container = await _readOgg(raf, startOffset, length);
      } else if (_matchesAscii(containerHead, 4, 'ftyp')) {
        container = await _readMp4(raf, startOffset, length);
      } else if ((_matchesAscii(containerHead, 0, 'RIFF') &&
              _matchesAscii(containerHead, 8, 'WAVE')) ||
          (_matchesAscii(containerHead, 0, 'FORM') &&
              (_matchesAscii(containerHead, 8, 'AIFF') ||
                  _matchesAscii(containerHead, 8, 'AIFC')))) {
        final littleEndian = _matchesAscii(containerHead, 0, 'RIFF');
        container = await _readRiffOrAiff(
          raf,
          startOffset + 12,
          length,
          littleEndian: littleEndian,
        );
      }

      isCompilation = isCompilation || container.isCompilation;
      final containerLyrics = container.lyrics;
      if (containerLyrics != null && containerLyrics.trim().isNotEmpty) {
        if (_lrcTimePattern.hasMatch(containerLyrics) ||
            untimedFallback == null ||
            !_lrcTimePattern.hasMatch(untimedFallback)) {
          return (lyrics: containerLyrics, isCompilation: isCompilation);
        }
      }
      return (lyrics: untimedFallback, isCompilation: isCompilation);
    } catch (_) {
      return (lyrics: null, isCompilation: false);
    } finally {
      await raf?.close();
    }
  }

  /// Parses VorbisComment bytes (starting at vendor_length uint32 LE) directly,
  /// skipping decoding huge binary fields such as METADATA_BLOCK_PICTURE.
  static String? parseVorbisComment(Uint8List bytes) =>
      parseVorbisCommentExtras(bytes).lyrics;

  /// Parses both lyrics and `COMPILATION` tag from a VorbisComment block.
  static EmbeddedContainerExtras parseVorbisCommentExtras(Uint8List bytes) {
    if (bytes.length < 8) return (lyrics: null, isCompilation: false);
    var pos = 0;
    final vendorLen = _uint32Le(bytes, pos);
    pos += 4;
    if (vendorLen < 0 || pos + vendorLen + 4 > bytes.length) {
      return (lyrics: null, isCompilation: false);
    }
    pos += vendorLen;

    final commentCount = _uint32Le(bytes, pos);
    pos += 4;
    if (commentCount <= 0) return (lyrics: null, isCompilation: false);

    String? timedLyrics;
    String? plainFallback;
    bool isCompilation = false;

    for (var i = 0; i < commentCount; i++) {
      if (pos + 4 > bytes.length) break;
      final itemLen = _uint32Le(bytes, pos);
      pos += 4;
      if (itemLen < 0 || pos + itemLen > bytes.length) break;
      final itemEnd = pos + itemLen;
      final eqIdx = bytes.indexOf(0x3D, pos); // '='
      if (eqIdx > pos && eqIdx < itemEnd) {
        final key = utf8
            .decode(Uint8List.sublistView(bytes, pos, eqIdx), allowMalformed: true);
        final lowerKey = key.trim().toLowerCase();
        if (lowerKey == 'compilation' || lowerKey == 'tcmp' || lowerKey == 'cpil') {
          final val = utf8.decode(
            Uint8List.sublistView(bytes, eqIdx + 1, itemEnd),
            allowMalformed: true,
          );
          if (_isTruthyCompilationValue(val)) {
            isCompilation = true;
          }
        } else if (isLyricsTagKey(key)) {
          final value = utf8
              .decode(
                Uint8List.sublistView(bytes, eqIdx + 1, itemEnd),
                allowMalformed: true,
              )
              .replaceAll('\x00', '')
              .replaceAll('\r', '')
              .trim();
          if (value.isNotEmpty) {
            if (_lrcTimePattern.hasMatch(value)) {
              timedLyrics ??= value;
            } else {
              plainFallback ??= value;
            }
          }
        }
      }
      pos = itemEnd;
    }
    return (lyrics: timedLyrics ?? plainFallback, isCompilation: isCompilation);
  }

  static Future<EmbeddedContainerExtras> _readFlac(
    RandomAccessFile raf,
    int offset,
    int fileLength,
  ) async {
    var pos = offset;
    String? timed;
    String? untimed;
    bool isCompilation = false;

    for (var block = 0; block < 128 && pos + 4 <= fileLength; block++) {
      await raf.setPosition(pos);
      final header = await raf.read(4);
      if (header.length < 4) break;
      final isLast = (header[0] & 0x80) != 0;
      final blockType = header[0] & 0x7F;
      final blockLength = (header[1] << 16) | (header[2] << 8) | header[3];
      final dataStart = pos + 4;
      final dataEnd = dataStart + blockLength;
      if (blockLength < 0 || dataEnd > fileLength) break;

      if (blockType == 4 && blockLength <= _maxBlockBytes) {
        final payload = Uint8List.fromList(await raf.read(blockLength));
        final parsed = parseVorbisCommentExtras(payload);
        if (parsed.isCompilation) isCompilation = true;
        final found = parsed.lyrics;
        if (found != null) {
          if (_lrcTimePattern.hasMatch(found)) {
            timed ??= found;
          } else {
            untimed ??= found;
          }
        }
      }

      pos = dataEnd;
      if (isLast) break;
    }
    return (lyrics: timed ?? untimed, isCompilation: isCompilation);
  }

  static Future<EmbeddedContainerExtras> _readOgg(
    RandomAccessFile raf,
    int offset,
    int fileLength,
  ) async {
    var pos = offset;
    final packetBuilder = BytesBuilder(copy: false);
    int? activeSerial;

    for (var page = 0; page < _maxOggPagesToInspect && pos + 27 <= fileLength; page++) {
      await raf.setPosition(pos);
      final header = await raf.read(27);
      if (header.length < 27 || !_matchesAscii(header, 0, 'OggS')) break;

      final headerType = header[5];
      final serial = _uint32Le(header, 14);
      final numSegments = header[26];
      if (pos + 27 + numSegments > fileLength) break;

      final segTable = await raf.read(numSegments);
      if (segTable.length < numSegments) break;

      var payloadSize = 0;
      for (final seg in segTable) {
        payloadSize += seg;
      }
      final payloadStart = pos + 27 + numSegments;
      if (payloadStart + payloadSize > fileLength) break;

      // Track packets only for the primary audio logical stream.
      activeSerial ??= serial;
      if (serial != activeSerial) {
        pos = payloadStart + payloadSize;
        continue;
      }
      if ((headerType & 0x01) == 0 && packetBuilder.length > 0) {
        packetBuilder.clear();
      }

      if (payloadSize > _maxBlockBytes) break;
      final payload = await raf.read(payloadSize);
      if (payload.length < payloadSize) break;

      var segOffset = 0;
      for (final segLen in segTable) {
        if (segLen > 0) {
          if (packetBuilder.length + segLen > _maxBlockBytes) {
            return (lyrics: null, isCompilation: false);
          }
          packetBuilder.add(
            Uint8List.sublistView(payload, segOffset, segOffset + segLen),
          );
          segOffset += segLen;
        }
        if (segLen < 255) {
          final packet = packetBuilder.takeBytes();
          final isCommentHeader =
              (packet.length >= 7 &&
                  packet[0] == 0x03 &&
                  _matchesAscii(packet, 1, 'vorbis')) ||
              (packet.length >= 8 && _matchesAscii(packet, 0, 'OpusTags')) ||
              (packet.length >= 8 &&
                  packet[0] != 0x7F &&
                  (packet[0] & 0x7F) == 4);
          final parsed = _inspectOggHeaderPacket(packet);
          if (isCommentHeader || parsed.lyrics != null || parsed.isCompilation) {
            return parsed;
          }
          if (_isLikelyAudioPacket(packet)) {
            return (lyrics: null, isCompilation: false);
          }
        }
      }
      pos = payloadStart + payloadSize;
    }
    return (lyrics: null, isCompilation: false);
  }

  static EmbeddedContainerExtras _inspectOggHeaderPacket(Uint8List packet) {
    if (packet.length >= 7 &&
        packet[0] == 0x03 &&
        _matchesAscii(packet, 1, 'vorbis')) {
      return parseVorbisCommentExtras(Uint8List.sublistView(packet, 7));
    }
    if (packet.length >= 8 && _matchesAscii(packet, 0, 'OpusTags')) {
      return parseVorbisCommentExtras(Uint8List.sublistView(packet, 8));
    }
    // Ogg FLAC metadata packet header: bit 7 is last-metadata-block flag,
    // lower 7 bits == 4 indicates VORBIS_COMMENT.
    if (packet.length >= 8 &&
        packet[0] != 0x7F &&
        (packet[0] & 0x7F) == 4 &&
        packet.length <= _maxBlockBytes) {
      return parseVorbisCommentExtras(Uint8List.sublistView(packet, 4));
    }
    return (lyrics: null, isCompilation: false);
  }

  static bool _isLikelyAudioPacket(Uint8List packet) {
    if (packet.isEmpty) return false;
    // Vorbis setup header starts with 0x05 + 'vorbis'; audio packets follow it.
    if (packet.length >= 7 && _matchesAscii(packet, 1, 'vorbis')) {
      return packet[0] == 0x05;
    }
    return false;
  }

  static Future<EmbeddedContainerExtras> _readMp4(
    RandomAccessFile raf,
    int offset,
    int fileLength,
  ) async {
    final moov = await _findMp4Box(raf, offset, fileLength, 'moov');
    if (moov == null) return (lyrics: null, isCompilation: false);

    // Usually moov -> udta -> meta -> ilst; also check direct moov -> meta -> ilst.
    ({int start, int end})? ilst;
    final udta = await _findMp4Box(raf, moov.start, moov.end, 'udta');
    if (udta != null) {
      final meta = await _findMp4Box(raf, udta.start, udta.end, 'meta');
      if (meta != null && meta.start + 4 <= meta.end) {
        ilst = await _findMp4Box(raf, meta.start + 4, meta.end, 'ilst');
      }
    }
    if (ilst == null) {
      final meta = await _findMp4Box(raf, moov.start, moov.end, 'meta');
      if (meta != null && meta.start + 4 <= meta.end) {
        ilst = await _findMp4Box(raf, meta.start + 4, meta.end, 'ilst');
      }
    }
    if (ilst == null) return (lyrics: null, isCompilation: false);

    final ilstSize = ilst.end - ilst.start;
    if (ilstSize <= 0 || ilstSize > _maxBlockBytes) {
      return (lyrics: null, isCompilation: false);
    }
    await raf.setPosition(ilst.start);
    final bytes = Uint8List.fromList(await raf.read(ilstSize));
    return _parseMp4Ilst(bytes);
  }

  static Future<({int start, int end})?> _findMp4Box(
    RandomAccessFile raf,
    int rangeStart,
    int rangeEnd,
    String targetType,
  ) async {
    var pos = rangeStart;
    while (pos + 8 <= rangeEnd) {
      await raf.setPosition(pos);
      final header = await raf.read(8);
      if (header.length < 8) return null;

      var size = _uint32Be(header, 0);
      var headerLen = 8;
      if (size == 1) {
        if (pos + 16 > rangeEnd) return null;
        final ext = await raf.read(8);
        if (ext.length < 8) return null;
        size = (_uint32Be(ext, 0) << 32) | _uint32Be(ext, 4);
        headerLen = 16;
      } else if (size == 0) {
        size = rangeEnd - pos;
      }
      if (size < headerLen || pos + size > rangeEnd) return null;

      final type = String.fromCharCodes(header.sublist(4, 8));
      final bodyStart = pos + headerLen;
      final boxEnd = pos + size;
      if (type == targetType) {
        return (start: bodyStart, end: boxEnd);
      }
      pos = boxEnd;
    }
    return null;
  }

  static EmbeddedContainerExtras _parseMp4Ilst(Uint8List bytes) {
    var pos = 0;
    String? timedLyrics;
    String? plainFallback;
    bool isCompilation = false;

    while (pos + 8 <= bytes.length) {
      final size = _uint32Be(bytes, pos);
      if (size < 8 || pos + size > bytes.length) break;
      final end = pos + size;

      // Apple '©lyr' atom: 0xA9, 'l', 'y', 'r'
      final isCopyrightLyr =
          bytes[pos + 4] == 0xA9 &&
          bytes[pos + 5] == 0x6C &&
          bytes[pos + 6] == 0x79 &&
          bytes[pos + 7] == 0x72;
      final isCpil = _matchesAscii(bytes, pos + 4, 'cpil');
      final isFreeform = _matchesAscii(bytes, pos + 4, '----');

      if (isCopyrightLyr) {
        final text = _extractMp4DataText(Uint8List.sublistView(bytes, pos + 8, end));
        if (text != null) {
          if (_lrcTimePattern.hasMatch(text)) {
            timedLyrics ??= text;
          } else {
            plainFallback ??= text;
          }
        }
      } else if (isCpil) {
        if (_extractMp4BoolData(Uint8List.sublistView(bytes, pos + 8, end))) {
          isCompilation = true;
        }
      } else if (isFreeform) {
        final freeform = _extractMp4Freeform(
          Uint8List.sublistView(bytes, pos + 8, end),
        );
        if (freeform.isCompilation) isCompilation = true;
        final text = freeform.lyrics;
        if (text != null) {
          if (_lrcTimePattern.hasMatch(text)) {
            timedLyrics ??= text;
          } else {
            plainFallback ??= text;
          }
        }
      }
      pos = end;
    }
    return (lyrics: timedLyrics ?? plainFallback, isCompilation: isCompilation);
  }

  static EmbeddedContainerExtras _extractMp4Freeform(Uint8List itemChildren) {
    var pos = 0;
    String? name;
    Uint8List? dataBox;
    while (pos + 8 <= itemChildren.length) {
      final size = _uint32Be(itemChildren, pos);
      if (size < 8 || pos + size > itemChildren.length) break;
      final end = pos + size;
      final type = String.fromCharCodes(itemChildren, pos + 4, pos + 8);
      if (type == 'name' && pos + 12 < end) {
        name = utf8
            .decode(
              Uint8List.sublistView(itemChildren, pos + 12, end),
              allowMalformed: true,
            )
            .replaceAll('\x00', '')
            .trim();
      } else if (type == 'data' && pos + 16 < end) {
        dataBox = Uint8List.sublistView(itemChildren, pos, end);
      }
      pos = end;
    }
    if (name == null || dataBox == null) {
      return (lyrics: null, isCompilation: false);
    }
    final lowerName = name.toLowerCase();
    if (lowerName == 'compilation' || lowerName == 'itunescompilation') {
      final boolVal = _isMp4DataTruthy(dataBox);
      return (lyrics: null, isCompilation: boolVal);
    }
    if (isLyricsTagKey(name)) {
      return (lyrics: _decodeMp4DataBox(dataBox), isCompilation: false);
    }
    return (lyrics: null, isCompilation: false);
  }

  static bool _extractMp4BoolData(Uint8List children) {
    var pos = 0;
    while (pos + 8 <= children.length) {
      final size = _uint32Be(children, pos);
      if (size < 8 || pos + size > children.length) break;
      final end = pos + size;
      if (_matchesAscii(children, pos + 4, 'data')) {
        return _isMp4DataTruthy(Uint8List.sublistView(children, pos, end));
      }
      pos = end;
    }
    return false;
  }

  static bool _isMp4DataTruthy(Uint8List dataBox) {
    if (dataBox.length <= 16) return false;
    final dataType = _uint32Be(dataBox, 8) & 0x00FFFFFF;
    final payload = Uint8List.sublistView(dataBox, 16);
    // Data type 21 (signed BE int) or 0/implicit integer in `cpil`:
    if (dataType == 21 || dataType == 0) {
      return payload.any((b) => b != 0);
    }
    final text = _decodeMp4DataBox(dataBox);
    return text != null && _isTruthyCompilationValue(text);
  }

  static String? _extractMp4DataText(Uint8List children) {
    var pos = 0;
    while (pos + 8 <= children.length) {
      final size = _uint32Be(children, pos);
      if (size < 8 || pos + size > children.length) break;
      final end = pos + size;
      if (_matchesAscii(children, pos + 4, 'data')) {
        return _decodeMp4DataBox(Uint8List.sublistView(children, pos, end));
      }
      pos = end;
    }
    return null;
  }

  static String? _decodeMp4DataBox(Uint8List dataBox) {
    // Box header (8) + type/flags (4) + locale (4) = 16 bytes.
    if (dataBox.length <= 16) return null;
    final dataType = _uint32Be(dataBox, 8) & 0x00FFFFFF;
    final payload = Uint8List.sublistView(dataBox, 16);
    String decoded;
    if (dataType == 2) {
      // UTF-16BE
      final units = <int>[];
      for (var i = 0; i + 1 < payload.length; i += 2) {
        units.add((payload[i] << 8) | payload[i + 1]);
      }
      decoded = String.fromCharCodes(units);
    } else {
      decoded = utf8.decode(payload, allowMalformed: true);
    }
    final cleaned = decoded.replaceAll('\x00', '').replaceAll('\r', '').trim();
    return cleaned.isEmpty ? null : cleaned;
  }

  static Future<EmbeddedContainerExtras> _readRiffOrAiff(
    RandomAccessFile raf,
    int offset,
    int fileLength, {
    required bool littleEndian,
  }) async {
    var pos = offset;
    String? lyrics;
    bool isCompilation = false;
    while (pos + 8 <= fileLength) {
      await raf.setPosition(pos);
      final header = await raf.read(8);
      if (header.length < 8) break;
      final id = String.fromCharCodes(header.sublist(0, 4)).toLowerCase();
      final size = littleEndian ? _uint32Le(header, 4) : _uint32Be(header, 4);
      final dataStart = pos + 8;
      final paddedEnd = dataStart + size + (size.isOdd ? 1 : 0);
      if (size < 0 || dataStart + size > fileLength) break;

      if (id == 'id3 ' && size >= 10 && size <= _maxBlockBytes) {
        final tagBytes = Uint8List.fromList(await raf.read(size));
        final parsed = Id3SyltReader.readExtrasFromTag(
          tagBytes,
          isLyricsKey: isLyricsTagKey,
        );
        if (parsed.isCompilation) isCompilation = true;
        if (parsed.lyrics != null && parsed.lyrics!.trim().isNotEmpty) {
          lyrics ??= parsed.lyrics;
        }
      }
      pos = paddedEnd;
    }
    return (lyrics: lyrics, isCompilation: isCompilation);
  }

  static bool _matchesAscii(List<int> bytes, int offset, String ascii) {
    if (offset < 0 || offset + ascii.length > bytes.length) return false;
    for (var i = 0; i < ascii.length; i++) {
      if (bytes[offset + i] != ascii.codeUnitAt(i)) return false;
    }
    return true;
  }

  static int _uint32Be(List<int> b, int at) =>
      (b[at] << 24) | (b[at + 1] << 16) | (b[at + 2] << 8) | b[at + 3];

  static int _uint32Le(List<int> b, int at) =>
      b[at] | (b[at + 1] << 8) | (b[at + 2] << 16) | (b[at + 3] << 24);
}
