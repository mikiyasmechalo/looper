import 'dart:io';
import 'dart:convert';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'dart:math' as math;
import 'logger_helper.dart';

class AudioService {
  late final Player player;
  List<double>? _lastEqualizerGains;
  bool _equalizerEnabled = false;
  bool _vocalReducerEnabled = false;
  double _vocalReducerStrength = 1.0;
  String? _customFilterString;
  String? _lastArtPath;
  Uint8List? _cachedArtBytes;
  String _cachedArtMime = 'image/jpeg';
  MediaSessionArtwork _lastArtwork = MediaSessionArtwork.embedded;
  String? _lastSessionSignature;
  String? _lastTrackKey;
  int _mediaSessionSeq = 0;
  InterruptionPolicy _interruptionPolicy = InterruptionPolicy.pauseAndResume;

  Timer? _liveEqThrottleTimer;
  List<double>? _throttledGains;
  bool _throttledEnabled = false;
  String? _throttledCustomFilter;

  // True between `play()` call and first non-empty playlist event — used
  // to trigger a deferred EQ application once FILE_LOADED populates items.
  bool _pendingEqApply = false;

  static String? _resolvedResamplerFilter;
  static bool _resamplerProbed = false;
  static AudioService? instance;

  Future<void> restartApp() async {
    exit(0);
  }

  // Callbacks for UI/Queue control bindings
  void Function()? onNext;
  void Function()? onPrevious;
  void Function(Duration)? onSeek;
  void Function()? onFavoriteToggle;
  void Function()? onShuffleToggle;
  void Function()? onRepeatToggle;
  void Function()? onPlay;
  void Function()? onPause;
  void Function()? onPlayPause;

  AudioService() {
    instance = this;
    LoggerHelper.write('AudioService: Constructing Player...');
    player = Player();
    _initPlayer();

    // ── EQ deferred-apply on FILE_LOADED ────────────────────────────────────────
    // `player.open()` sends a loadfile command and returns before mpv
    // fires FILE_LOADED. At that point `playlist.items` is still empty,
    // so calling `setEqualizerGains()` immediately after `open()` hits the
    // empty-guard and bails — the EQ is never applied.
    //
    // Fix: set `_pendingEqApply = true` before `open()`, then watch the
    // playlist stream. The first time items becomes non-empty (= FILE_LOADED
    // has fired and the filter chain is live) we apply the pending EQ.
    player.stream.playlist.listen((playlist) {
      if (_pendingEqApply && playlist.items.isNotEmpty) {
        _pendingEqApply = false;
        if (_lastEqualizerGains != null) {
          setEqualizerGains(
            _lastEqualizerGains!,
            _equalizerEnabled,
            customFilter: _customFilterString,
          );
        }
      }
    });

    _attachMediaSessionListeners();
  }

  Future<void> _initPlayer() async {
    LoggerHelper.write('AudioService: Initializing player properties...');
    // ponytail: Let native mpv engine negotiate audio format, buffer sizes, and readahead limits.
    // Overriding these manually (e.g. forcing float32 or 4s buffers) breaks playback and overflows
    // demuxer packet queues on budget devices.

    /*
    try {
      await player.setRawProperty('playback-time-update-interval', '0.015');
      LoggerHelper.write('AudioService: Set update interval to 15ms.');
    } catch (e) {
      LoggerHelper.write('AudioService: Failed to set raw property update interval.', e);
    }

    try {
      await player.setAudioFormat(Format.float32);
    } catch (e) {
      try {
        await player.setRawProperty('audio-format', 'float');
      } catch (_) {}
    }
    */

    try {
      await player.setRawProperty('volume-max', '150');
    } catch (e) {}

    try {
      await player.setRawProperty('gapless-audio', 'yes');
    } catch (e) {}

    try {
      await player.setRawProperty('prefetch-playlist', 'yes');
    } catch (e) {}

    try {
      await player.setRawProperty('audio-stream-silence', 'yes');
    } catch (e) {}

    try {
      await player.setRawProperty('audio-pitch-correction', 'no');
    } catch (e) {}

    // Disable native video, video output, subtitle, OSD, and scripting engines entirely.
    // Looper is a dedicated audio player; disabling these prevents MPV from
    // spawning video decoding threads, ffmpeg video contexts, and frame queues
    // when tracks contain embedded album art / APIC pictures, while avoiding OSD/Lua heap.
    try {
      await player.setRawProperty('vid', 'no');
      await player.setRawProperty('video', 'no');
      await player.setRawProperty('audio-display', 'no');
      await player.setRawProperty('vo', 'null');
      await player.setRawProperty('sub', 'no');
      await player.setRawProperty('osd-bar', 'no');
      await player.setRawProperty('osd-level', '0');
      await player.setRawProperty('load-scripts', 'no');
      await player.setRawProperty('audio-buffer', '0.15');
    } catch (_) {}

    // Audio Buffering & Readahead Calculations:
    // Tuned for lean local audio playback (~5MB total cache footprint).
    try {
      await player.setRawProperty('demuxer-max-bytes', '4194304'); // 4MB forward cache
      await player.setRawProperty(
        'demuxer-readahead-secs',
        '8',
      ); // 8s forward readahead
      await player.setRawProperty(
        'demuxer-max-back-bytes',
        '1048576',
      ); // 1MB back-cache
    } catch (e) {}

    try {
      await player.setRawProperty('hwdec', 'no');
    } catch (e) {}

    _initMediaSession();
  }

  Future<void> setGaplessAudio(bool enabled) async {
    try {
      await player.setRawProperty('gapless-audio', enabled ? 'yes' : 'no');
    } catch (e) {
      LoggerHelper.write('AudioService: Failed to set gapless-audio to $enabled', e);
    }
  }

  void _initMediaSession({
    InterruptionPolicy interruptionPolicy = InterruptionPolicy.pauseAndResume,
  }) {
    _interruptionPolicy = interruptionPolicy;

    player.setMediaSession(
      MediaSession(
        appName: 'Looper Player',
        desktopEntry: 'looper_player',
        autoApplyPlaylistNavigation:
            false, // Let our PlaybackNotifier coordinate queue actions
        actions: const {
          MediaAction.play,
          MediaAction.pause,
          MediaAction.playPause,
          MediaAction.next,
          MediaAction.previous,
          MediaAction.seek,
          MediaAction.like,
          MediaAction.setShuffle,
          MediaAction.setRepeatMode,
        },
        interruptionPolicy: _interruptionPolicy,
      ),
    );
  }

  /// Re-publishes the interruption policy to the native desktop media session.
  void applyAudioFocusPolicy(
    InterruptionPolicy interruptionPolicy,
  ) {
    _initMediaSession(
      interruptionPolicy: interruptionPolicy,
    );
  }

  // Listen to media session command streams
  void _attachMediaSessionListeners() {
    player.stream.mediaSessionCommands.listen((cmd) {
      if (cmd is MediaSessionCommandPlay) {
        onPlay?.call();
      } else if (cmd is MediaSessionCommandPause) {
        onPause?.call();
      } else if (cmd is MediaSessionCommandPlayPause) {
        onPlayPause?.call();
      } else if (cmd is MediaSessionCommandNext) {
        onNext?.call();
      } else if (cmd is MediaSessionCommandPrevious) {
        onPrevious?.call();
      } else if (cmd is MediaSessionCommandSeekTo) {
        onSeek?.call(cmd.position);
      } else if (cmd is MediaSessionCommandSetShuffle) {
        onShuffleToggle?.call();
      } else if (cmd is MediaSessionCommandSetRepeatMode) {
        // Repeat mode toggling is handled by a custom callback; reuse onNext as a proxy
        // The actual nextRepeatMode() is called via onRepeatToggle
        onRepeatToggle?.call();
      } else if (cmd is MediaSessionCommandLike) {
        onFavoriteToggle?.call();
      }
    });
  }

  // --- Caching Configurations ---

  Future<void> configureCache({
    required bool enabled,
    required int maxBytes,
    required int cacheSecs,
    required int backBytes,
  }) async {
    try {
      await player.setCache(
        CacheSettings(
          mode: enabled ? Cache.yes : Cache.no,
          secs: Duration(seconds: cacheSecs),
        ),
      );
      await player.setDemuxer(
        DemuxerSettings(maxBytes: maxBytes, maxBackBytes: backBytes),
      );
    } catch (e) {}
  }

  // --- ReplayGain Scaling ---

  Future<void> configureReplayGain({
    required int mode, // 0 = off, 1 = track, 2 = album
    required double preamp,
  }) async {
    try {
      final rgMode = mode == 1
          ? ReplayGain.track
          : (mode == 2 ? ReplayGain.album : ReplayGain.no);
      await player.setReplayGain(
        ReplayGainSettings(
          mode: rgMode,
          preamp: preamp,
          clip: true, // Limit peaks to prevent digital clipping
        ),
      );
    } catch (e) {}
  }

  // --- Multi-track Audio Stream Handling ---

  Future<List<Map<String, dynamic>>> getAudioTracks() async {
    try {
      final String? trackListJson = await player.getRawProperty('track-list');
      if (trackListJson == null) return [];
      final List<dynamic> rawTracks = jsonDecode(trackListJson);
      return rawTracks
          .where((t) => t['type'] == 'audio')
          .map(
            (t) => {
              'id': t['id'] as int,
              'title': t['title'] ?? 'Track ${t['id']}',
              'lang': t['lang'] ?? 'unknown',
              'codec': t['codec'] ?? 'unknown',
              'channels': t['demux-channels'] ?? 2,
              'selected': t['selected'] as bool? ?? false,
            },
          )
          .toList();
    } catch (e) {
      return [];
    }
  }

  Future<void> selectAudioTrack(int trackId) async {
    try {
      // Find matching track
      final activeTracks = player.state.tracks.where((t) => t.type == 'audio');
      final match = activeTracks.firstWhere(
        (t) => t.id == trackId,
        orElse: () => activeTracks.first,
      );
      await player.setAudioTrack(Track.id(match.id));
    } catch (e) {}
  }

  // --- Hardware Device Routing ---

  Future<List<Map<String, String>>> getAudioDevices() async {
    try {
      return player.state.audioDevices
          .map<Map<String, String>>(
            (d) => {
              'name': (d.name as String?) ?? '',
              'description': (d.description as String?) ?? '',
            },
          )
          .toList();
    } catch (e) {
      return [];
    }
  }

  Future<void> routeAudioDevice(String deviceName) async {
    try {
      final match = player.state.audioDevices.firstWhere(
        (d) => d.name == deviceName,
        orElse: () => player.state.audioDevices.first,
      );
      await player.setAudioDevice(match);
    } catch (e) {}
  }

  Future<void> configureHardwareExclusive(bool exclusive) async {
    try {
      await player.setAudioExclusive(exclusive);
    } catch (e) {}
  }

  // --- Playback Controls ---

  MediaSession _buildMediaSession({
    required String title,
    required String artist,
    required String album,
    required MediaSessionArtwork artwork,
    required Duration? duration,
    required bool isFavorite,
    required InterruptionPolicy policy,
  }) {
    return MediaSession(
      title: title,
      artist: artist,
      album: album,
      artwork: artwork,
      duration: duration,
      isFavorite: isFavorite,
      appName: 'Looper Player',
      desktopEntry: 'looper_player',
      autoApplyPlaylistNavigation: false,
      actions: const {
        MediaAction.play,
        MediaAction.pause,
        MediaAction.playPause,
        MediaAction.next,
        MediaAction.previous,
        MediaAction.seek,
        MediaAction.like,
        MediaAction.setShuffle,
        MediaAction.setRepeatMode,
      },
      interruptionPolicy: policy,
    );
  }

  Future<void> updateMediaSessionMetadata({
    required String title,
    required String artist,
    required String album,
    String? artPath,
    Duration? duration,
    bool isFavorite = false,
  }) async {
    final int seq = ++_mediaSessionSeq;
    final policy = _interruptionPolicy;

    MediaSessionArtwork resolvedArtwork;
    String? resolvedPath = _lastArtPath;
    Uint8List? resolvedBytes = _cachedArtBytes;
    String resolvedMime = _cachedArtMime;

    if (artPath == null || artPath.isEmpty) {
      resolvedArtwork = MediaSessionArtwork.embedded;
      resolvedPath = null;
      resolvedBytes = null;
    } else if (artPath == _lastArtPath && _cachedArtBytes != null) {
      resolvedArtwork = MediaSessionArtwork.custom(
        CoverArt(
          bytes: Uint8List.fromList(_cachedArtBytes!),
          mimeType: _cachedArtMime,
        ),
      );
    } else if (artPath.startsWith('http://') || artPath.startsWith('https://')) {
      resolvedArtwork = MediaSessionArtwork.uri(Uri.parse(artPath));
      resolvedPath = artPath;
      resolvedBytes = null;
    } else {
      try {
        final file = File(artPath);
        if (await file.exists()) {
          final bytes = await file.readAsBytes();
          if (seq != _mediaSessionSeq) return;
          final ext = artPath.split('.').last.toLowerCase();
          final mimeType = switch (ext) {
            'png' => 'image/png',
            'webp' => 'image/webp',
            'gif' => 'image/gif',
            'bmp' => 'image/bmp',
            _ => 'image/jpeg',
          };
          resolvedPath = artPath;
          resolvedBytes = bytes;
          resolvedMime = mimeType;
          resolvedArtwork = MediaSessionArtwork.custom(
            CoverArt(bytes: bytes, mimeType: mimeType),
          );
        } else {
          resolvedPath = null;
          resolvedBytes = null;
          resolvedArtwork = MediaSessionArtwork.embedded;
        }
      } catch (e) {
        resolvedPath = null;
        resolvedBytes = null;
        resolvedArtwork = MediaSessionArtwork.embedded;
      }
    }

    if (seq != _mediaSessionSeq) return;

    final signature =
        '$title|$artist|$album|$artPath|${duration?.inMilliseconds}|$isFavorite';
    if (signature == _lastSessionSignature) {
      return;
    }

    final trackKey = '$title|$artist|$album';
    final bool isTrackChanged = _lastTrackKey != null && _lastTrackKey != trackKey;
    final bool reusedSameArtPath =
        isTrackChanged && artPath != null && artPath == _lastArtPath;

    _lastArtPath = resolvedPath;
    _cachedArtBytes = resolvedBytes;
    _cachedArtMime = resolvedMime;
    _lastArtwork = resolvedArtwork;
    _lastTrackKey = trackKey;
    _lastSessionSignature = signature;

    // On Windows SMTC, switching to another track with identical album artwork
    // bytes can be skipped by native DisplayUpdater byte-caching unless a
    // microtask-separated empty thumbnail flush forces re-commit.
    if (Platform.isWindows &&
        reusedSameArtPath &&
        resolvedArtwork != MediaSessionArtwork.embedded) {
      await player.setMediaSession(
        _buildMediaSession(
          title: title,
          artist: artist,
          album: album,
          artwork: MediaSessionArtwork.none,
          duration: duration,
          isFavorite: isFavorite,
          policy: policy,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      if (seq != _mediaSessionSeq) return;
    }

    await player.setMediaSession(
      _buildMediaSession(
        title: title,
        artist: artist,
        album: album,
        artwork: resolvedArtwork,
        duration: duration,
        isFavorite: isFavorite,
        policy: policy,
      ),
    );
  }

  Future<void> play(
    String path, {
    Map<String, dynamic>? metadata,
    bool play = true,
    List<double>? equalizerGains,
    bool? equalizerEnabled,
    String? customFilter,
    InterruptionPolicy interruptionPolicy = InterruptionPolicy.pauseAndResume,
  }) async {
    LoggerHelper.write(
      'AudioService: play() requested for path: $path, title: ${metadata?['title']}, play: $play',
    );
    if (equalizerGains != null) {
      _lastEqualizerGains = equalizerGains;
    }
    if (equalizerEnabled != null) {
      _equalizerEnabled = equalizerEnabled;
    }
    if (customFilter != null) {
      _customFilterString = customFilter;
    }

    _interruptionPolicy = interruptionPolicy;

    // Signal that we want EQ applied once FILE_LOADED fires.
    // This replaces the post-open() immediate call that always raced
    // against an empty playlist.
    _pendingEqApply = _lastEqualizerGains != null;
    _filtersInitialized = false; // Reset so deferred apply does a full rewrite

    final artPath = metadata?['artPath']?.toString();
    final String title = metadata?['title']?.toString() ?? 'Unknown Title';
    final String artist = metadata?['artist']?.toString() ?? 'Unknown Artist';
    final String album = metadata?['album']?.toString() ?? 'Unknown Album';
    final Duration? duration = metadata?['duration'] != null
        ? Duration(
            milliseconds:
                int.tryParse(metadata?['duration']?.toString() ?? '0') ?? 0,
          )
        : null;

    final bool isFavorite = metadata?['isFavorite'] == true;

    await updateMediaSessionMetadata(
      title: title,
      artist: artist,
      album: album,
      artPath: artPath,
      duration: duration,
      isFavorite: isFavorite,
    );

    final media = Media(
      path,
      extras: {
        'title': title,
        'artist': artist,
        'album': album,
        'art': ?artPath,
        'artPath': artPath,
        'duration': metadata?['duration']?.toString(),
      },
    );

    // Native prefetch enqueuing will occur natively at the player level.
    // EQ is now applied via the playlist stream listener (deferred to FILE_LOADED)
    // so we do NOT call setEqualizerGains() here — that would race the empty playlist.
    await player.open(media, play: play);
  }

  Future<void> enqueueNext(String path, {Map<String, String>? metadata}) async {
    final title = metadata?['title'];
    final artist = metadata?['artist'];
    final album = metadata?['album'];
    final artPath = metadata?['artPath'];
    
    final media = Media(
      path,
      extras: {
        ...?title != null ? {'title': title} : null,
        ...?artist != null ? {'artist': artist} : null,
        ...?album != null ? {'album': album} : null,
        'art': ?artPath,
        ...?artPath != null ? {'artPath': artPath} : null,
        ...?metadata?['duration'] != null ? {'duration': metadata!['duration']!} : null,
      },
    );
    await player.add(media);
  }

  Future<void> pause() async {
    LoggerHelper.write('AudioService: pause() requested');
    await player.pause();
  }

  Future<void> resume() async {
    LoggerHelper.write('AudioService: resume() requested');
    await player.play();
    final session = player.state.mediaSession;
    if (session != null) {
      await player.setMediaSession(session);
    }
  }

  Future<void> seek(Duration duration) async {
    LoggerHelper.write('AudioService: seek() requested to position: $duration');
    await player.seek(duration);
  }

  Future<void> stop() async {
    LoggerHelper.write('AudioService: stop() requested');
    await player.stop();
  }

  Future<void> dispose() async {
    _liveEqThrottleTimer?.cancel();
    try {
      await player.setRawProperty('audio-stream-silence', 'no');
    } catch (_) {}
    try {
      await player.setMediaSession(null);
    } catch (_) {}
    try {
      await player.stop();
    } catch (_) {}
    try {
      await player.dispose();
    } catch (_) {}
    if (identical(instance, this)) {
      instance = null;
    }
  }

  // --- Advanced DSP Settings Pipeline ---

  bool _filtersInitialized = false;

  void _triggerThrottledEq(
    List<double> gains,
    bool enabled,
    String? customFilter,
  ) {
    _throttledGains = List<double>.from(gains);
    _throttledEnabled = enabled;
    _throttledCustomFilter = customFilter;
    if (_liveEqThrottleTimer == null || !_liveEqThrottleTimer!.isActive) {
      _liveEqThrottleTimer = Timer(const Duration(milliseconds: 100), () {
        _applyThrottledEq();
      });
    }
  }

  Future<void> _applyThrottledEq() async {
    if (_throttledGains == null) return;
    await setEqualizerGains(
      _throttledGains!,
      _throttledEnabled,
      customFilter: _throttledCustomFilter,
    );
  }

  Future<void> setLiveBandGain(int bandIndex, double gain) async {
    if (!_filtersInitialized || player.state.playlist.items.isEmpty) return;
    if (_lastEqualizerGains == null) return;
    _lastEqualizerGains![bandIndex] = gain;
    try {
      await player.updateAudioEffects((e) {
        final List<double> bandsFreq = [
          65,
          92,
          131,
          185,
          262,
          370,
          523,
          740,
          1000,
          1400,
          2000,
          2900,
          4100,
          5900,
          8300,
          11700,
          16600,
          20000,
        ];
        final List<double> bandsWidth = [
          20,
          30,
          40,
          60,
          80,
          110,
          160,
          220,
          300,
          420,
          600,
          850,
          1200,
          1750,
          2500,
          3500,
          5000,
          6000,
        ];
        final List<AnequalizerBand> bands = [];
        for (int i = 0; i < 18; i++) {
          final freq = bandsFreq[i];
          final width = bandsWidth[i];
          final currentGain = _lastEqualizerGains![i].clamp(-20.0, 20.0);
          bands.add(
            AnequalizerBand(
              frequency: freq,
              bandwidth: width,
              gain: currentGain,
              type: AnequalizerBandType.butterworth,
            ),
          );
        }
        final anequalizer = AnequalizerSettings(
          enabled: _equalizerEnabled,
        ).withBands(bands, channels: 2);
        return e.copyWith(
          superequalizer: const SuperequalizerSettings(enabled: false),
          anequalizer: anequalizer,
        );
      });
    } catch (_) {}
  }

  Future<void> setLivePreamp(double preamp) async {
    if (!_filtersInitialized || player.state.playlist.items.isEmpty) return;
    if (_lastEqualizerGains == null) return;
    _lastEqualizerGains![18] = preamp;
    try {
      await player.setVolumeGain(
        _equalizerEnabled ? preamp.clamp(-12.0, 12.0) : 0.0,
      );
    } catch (_) {}
  }

  Future<void> setLiveCompressor({
    double? threshold,
    double? ratio,
    double? attack,
    double? release,
  }) async {
    if (!_filtersInitialized || player.state.playlist.items.isEmpty) return;
    try {
      await player.updateAudioEffects((e) {
        final current =
            e.acompressor ?? const AcompressorSettings(enabled: true);
        double dBToMultiplier(double dB) =>
            math.pow(10.0, dB / 20.0).toDouble();
        return e.copyWith(
          acompressor: current.copyWith(
            threshold: threshold != null
                ? dBToMultiplier(threshold.clamp(-40.0, 0.0))
                : current.threshold,
            ratio: ratio ?? current.ratio,
            attack: attack ?? current.attack,
            release: release ?? current.release,
          ),
        );
      });
    } catch (e) {}
  }

  Future<void> setLiveBass(double gain) async {
    if (!_filtersInitialized || player.state.playlist.items.isEmpty) return;
    try {
      await player.updateAudioEffects((e) {
        final current = e.bass ?? const BassSettings(enabled: true, f: 100.0);
        return e.copyWith(bass: current.copyWith(g: gain.clamp(-10.0, 15.0)));
      });
    } catch (e) {}
  }

  Future<void> setLiveTreble(double gain) async {
    if (!_filtersInitialized || player.state.playlist.items.isEmpty) return;
    try {
      await player.updateAudioEffects((e) {
        final current =
            e.treble ?? const TrebleSettings(enabled: true, f: 8000.0);
        return e.copyWith(treble: current.copyWith(g: gain.clamp(-10.0, 15.0)));
      });
    } catch (e) {}
  }

  Future<void> setLiveStereoWidth(double m) async {
    if (!_filtersInitialized || player.state.playlist.items.isEmpty) return;
    try {
      await player.updateAudioEffects((e) {
        final current =
            e.extrastereo ?? const ExtrastereoSettings(enabled: true);
        return e.copyWith(
          extrastereo: current.copyWith(m: m.clamp(-10.0, 10.0)),
        );
      });
    } catch (e) {}
  }

  Future<void> setLiveCrossfeed(double strength) async {
    if (!_filtersInitialized || player.state.playlist.items.isEmpty) return;
    try {
      await player.updateAudioEffects((e) {
        final current = e.crossfeed ?? const CrossfeedSettings(enabled: true);
        return e.copyWith(
          crossfeed: current.copyWith(strength: strength.clamp(0.0, 1.0)),
        );
      });
    } catch (e) {}
  }

  Future<void> setLiveHighpass(double f) async {
    if (!_filtersInitialized || player.state.playlist.items.isEmpty) return;
    try {
      await player.updateAudioEffects((e) {
        final current = e.highpass ?? const HighpassSettings(enabled: true);
        return e.copyWith(highpass: current.copyWith(f: f.clamp(100.0, 300.0)));
      });
    } catch (e) {}
  }

  Future<void> setLiveLowpass(double f) async {
    if (!_filtersInitialized || player.state.playlist.items.isEmpty) return;
    try {
      await player.updateAudioEffects((e) {
        final current = e.lowpass ?? const LowpassSettings(enabled: true);
        return e.copyWith(
          lowpass: current.copyWith(f: f.clamp(3000.0, 6000.0)),
        );
      });
    } catch (e) {}
  }

  Future<void> setLiveVocalReducer(bool enabled, {double strength = 1.0}) async {
    _vocalReducerEnabled = enabled;
    _vocalReducerStrength = strength.clamp(0.0, 1.0);
    if (!_filtersInitialized || player.state.playlist.items.isEmpty) return;
    try {
      await player.updateAudioEffects((e) {
        final customList = List<String>.from(e.custom);
        customList.removeWhere((f) => f.contains('@aek_karaoke'));
        if (_vocalReducerEnabled) {
          final mlev = (1.0 - _vocalReducerStrength * 0.97).toStringAsFixed(2);
          final slev = (1.0 + _vocalReducerStrength * 0.15).toStringAsFixed(2);
          customList.insert(0, '@aek_karaoke:lavfi-stereotools=mlev=$mlev:slev=$slev');
        }
        return e.copyWith(custom: customList);
      });
    } catch (e) {
      debugPrint("Failed to set live vocal reducer: $e");
    }
  }

  // ── SoX resampler filter string (injected last in every customFilters list)
  // Placed last so it is the final stage before the AO — ensuring the output
  // rate conversion (when needed) uses SoX 28-bit sinc with TPDF dither.
  // AudioEffects.custom is the sole writer of mpv's `af` property, so this
  // is the correct place for any persistent base filter.
  static const String _soxrFilter =
      '@aek_soxr:lavfi-aresample=resampler=soxr:precision=28:dither_method=triangular_hp';
  static const String _swrFilter =
      '@aek_soxr:lavfi-aresample=resampler=swr:dither_method=triangular';

  Future<void> setEqualizerGains(
    List<double> gains,
    bool enabled, {
    String? customFilter,
  }) async {
    _liveEqThrottleTimer?.cancel();
    _lastEqualizerGains = gains;
    _equalizerEnabled = enabled;
    _customFilterString = customFilter;

    if (player.state.playlist.items.isEmpty) {
      // FILE_LOADED hasn't fired yet — the playlist stream listener will
      // apply EQ once items populate. Mark _pendingEqApply so it triggers.

      _pendingEqApply = true;
      _filtersInitialized = false;
      return;
    }

    // Helper conversion dB -> ratio multiplier (e.g. 10^(dB/20))
    double dBToMultiplier(double dB) => math.pow(10.0, dB / 20.0).toDouble();

    // 1. 18-band anequalizer settings
    final List<double> bandsFreq = [
      65,
      92,
      131,
      185,
      262,
      370,
      523,
      740,
      1000,
      1400,
      2000,
      2900,
      4100,
      5900,
      8300,
      11700,
      16600,
      20000,
    ];
    final List<double> bandsWidth = [
      20,
      30,
      40,
      60,
      80,
      110,
      160,
      220,
      300,
      420,
      600,
      850,
      1200,
      1750,
      2500,
      3500,
      5000,
      6000,
    ];

    final List<AnequalizerBand> bands = [];
    if (enabled) {
      for (int i = 0; i < 18; i++) {
        final freq = bandsFreq[i];
        final width = bandsWidth[i];
        final gain = i < gains.length ? gains[i].clamp(-20.0, 20.0) : 0.0;
        bands.add(
          AnequalizerBand(
            frequency: freq,
            bandwidth: width,
            gain: gain,
            type: AnequalizerBandType.butterworth,
          ),
        );
      }
    }

    final anequalizer = AnequalizerSettings(
      enabled: enabled,
    ).withBands(bands, channels: 2);

    // 2. Dynamic Range Compressor
    final bool compEnabled =
        enabled && (gains.length > 23 ? gains[23] == 1.0 : false);
    final compressor = compEnabled
        ? AcompressorSettings(
            enabled: true,
            threshold: gains.length > 24
                ? dBToMultiplier(gains[24].clamp(-40.0, 0.0))
                : 0.125,
            ratio: gains.length > 25 ? gains[25].clamp(1.0, 20.0) : 2.0,
            attack: gains.length > 26 ? gains[26].clamp(0.01, 2000.0) : 20.0,
            release: gains.length > 27 ? gains[27].clamp(0.01, 9000.0) : 250.0,
          )
        : null;

    // 3. Loudness Normalization
    final bool loudnormEnabled =
        enabled && (gains.length > 28 ? gains[28] == 1.0 : false);
    final loudnorm = loudnormEnabled
        ? LoudnormSettings(
            enabled: true,
            I: gains.length > 29 ? gains[29].clamp(-70.0, -5.0) : -24.0,
            LRA: 11.0,
            TP: -1.5,
          )
        : null;

    // 4. Headphone Crossfeed
    final bool crossfeedEnabled =
        enabled && (gains.length > 21 ? gains[21] == 1.0 : false);
    final crossfeed = crossfeedEnabled
        ? CrossfeedSettings(
            enabled: true,
            strength: gains.length > 22 ? gains[22].clamp(0.0, 1.0) : 0.2,
          )
        : null;

    // 5. Stereo Width Expansion
    final bool widthEnabled =
        enabled && (gains.length > 30 ? gains[30] == 1.0 : false);
    final extrastereo = widthEnabled
        ? ExtrastereoSettings(
            enabled: true,
            m: gains.length > 31 ? gains[31].clamp(-10.0, 10.0) : 2.5,
          )
        : null;

    // 6. Bass & Treble tone shelving
    final bool shelvingEnabled =
        enabled && (gains.length > 44 ? gains[44] == 1.0 : true);
    final double bassGain = shelvingEnabled
        ? (gains.length > 32 ? gains[32] : 0.0)
        : 0.0;
    final double trebleGain = shelvingEnabled
        ? (gains.length > 33 ? gains[33] : 0.0)
        : 0.0;
    final bass = shelvingEnabled
        ? BassSettings(enabled: true, g: bassGain.clamp(-10.0, 15.0), f: 100.0)
        : null;
    final treble = shelvingEnabled
        ? TrebleSettings(
            enabled: true,
            g: trebleGain.clamp(-10.0, 15.0),
            f: 8000.0,
          )
        : null;

    // 7. Silence Trim (Auto-Trim Silence)
    final bool trimEnabled =
        (gains.length > 19 ? gains[19] == 1.0 : false);
    final silenceremove = trimEnabled
        ? SilenceremoveSettings(
            enabled: true,
            start_periods: 1,
            start_threshold: gains.length > 20
                ? dBToMultiplier(gains[20].clamp(-60.0, -30.0))
                : 0.003,
            stop_periods: 1,
            stop_threshold: gains.length > 20
                ? dBToMultiplier(gains[20].clamp(-60.0, -30.0))
                : 0.003,
          )
        : null;

    // 8. Lofi (acrusher + lowpass)
    final bool lofiEnabled =
        enabled && (gains.length > 41 ? gains[41] == 1.0 : false);
    final acrusher = lofiEnabled
        ? AcrusherSettings(enabled: true, bits: 8.0, samples: 4.0, mix: 0.5)
        : null;

    // 9. Speech Enhancement Filter (highpass + lowpass)
    final bool speechEnabled =
        enabled && (gains.length > 38 ? gains[38] == 1.0 : false);
    final double hpCutoff = gains.length > 39
        ? gains[39].clamp(100.0, 300.0)
        : 150.0;
    final double lpCutoff = gains.length > 40
        ? gains[40].clamp(3000.0, 6000.0)
        : 4000.0;

    final highpass = speechEnabled
        ? HighpassSettings(enabled: true, f: hpCutoff)
        : null;

    // Merge lowpass cutoff between Lofi and Speech
    final LowpassSettings? lowpass;
    if (lofiEnabled) {
      lowpass = const LowpassSettings(enabled: true, f: 3000.0);
    } else if (speechEnabled) {
      lowpass = LowpassSettings(enabled: true, f: lpCutoff);
    } else {
      lowpass = null;
    }

    // 10. Reverb (aecho)
    final bool reverbEnabled =
        enabled && (gains.length > 42 ? gains[42] == 1.0 : false);
    final aecho = reverbEnabled
        ? AechoSettings(
            enabled: true,
            delays: '40|60',
            decays: '0.4|0.3',
            in_gain: 0.8,
            out_gain: 0.5,
          )
        : null;

    // 11. Surround
    final bool surroundEnabled =
        enabled && (gains.length > 43 ? gains[43] == 1.0 : false);
    final surround = surroundEnabled ? SurroundSettings(enabled: true) : null;

    AudioEffects buildEffects() {
      final List<String> finalCustomFilters = [];
      if (_vocalReducerEnabled) {
        final mlev = (1.0 - _vocalReducerStrength * 0.97).toStringAsFixed(2);
        final slev = (1.0 + _vocalReducerStrength * 0.15).toStringAsFixed(2);
        finalCustomFilters.add('@aek_karaoke:lavfi-stereotools=mlev=$mlev:slev=$slev');
      }
      if (customFilter != null && customFilter.trim().isNotEmpty) {
        finalCustomFilters.add(customFilter.trim());
      }
      return AudioEffects(
        custom: finalCustomFilters,
        superequalizer: const SuperequalizerSettings(enabled: false),
        anequalizer: anequalizer,
        acompressor: compressor,
        loudnorm: loudnorm,
        crossfeed: crossfeed,
        extrastereo: extrastereo,
        bass: bass,
        treble: treble,
        silenceremove: silenceremove,
        acrusher: acrusher,
        lowpass: lowpass,
        highpass: highpass,
        aecho: aecho,
        surround: surround,
      );
    }

    bool success = false;
    try {
      final double preamp = gains.length > 18
          ? gains[18].clamp(-12.0, 12.0)
          : 0.0;
      await player.setVolumeGain(enabled ? preamp : 0.0);
      await player.setAudioEffects(buildEffects());
      _resolvedResamplerFilter = 'none';
      _resamplerProbed = true;
      success = true;
    } catch (e) {
      debugPrint("Failed to set audio effects: $e");
    }

    if (success) {
      _filtersInitialized = true;
      // Rubberband Tempo and Pitch Shift (gain index 34-35) - keep these working even if master EQ is disabled
      final bool pitchTempoEnabled = gains.length > 45
          ? gains[45] == 1.0
          : true;
      final double pitch = pitchTempoEnabled
          ? (gains.length > 34 ? gains[34].clamp(0.5, 2.0) : 1.0)
          : 1.0;
      final double tempo = pitchTempoEnabled
          ? (gains.length > 35 ? gains[35].clamp(0.5, 3.0) : 1.0)
          : 1.0;
      try {
        await player.setPitch(pitch);
        await player.setRate(tempo);

        // ReplayGain (gain index 36-37)
        final int rgMode = gains.length > 36 ? gains[36].toInt() : 0;
        final double rgPreamp = gains.length > 37 ? gains[37] : 0.0;
        await configureReplayGain(mode: rgMode, preamp: rgPreamp);
      } catch (e) {}
    }
  }

  Future<Map<String, String>> getAudioOutputCapabilities() async {
    final Map<String, String> capabilities = {};
    try {
      capabilities['Active Codec'] =
          await player.getRawProperty('audio-codec-name') ?? 'N/A';
    } catch (_) {}
    try {
      capabilities['Output Device'] =
          await player.getRawProperty('audio-device') ?? 'Default';
    } catch (_) {}
    try {
      final String? format = await player.getRawProperty(
        'audio-out-detected-format',
      );
      capabilities['Output Format'] = format ?? 'N/A';
    } catch (_) {}
    try {
      final String? sampleRate = await player.getRawProperty(
        'audio-out-detected-samplerate',
      );
      capabilities['Output Sample Rate'] = sampleRate != null
          ? '$sampleRate Hz'
          : 'N/A';
    } catch (_) {}
    try {
      final String? channels = await player.getRawProperty(
        'audio-out-detected-channels',
      );
      capabilities['Output Channels'] = channels ?? 'N/A';
    } catch (_) {}
    try {
      final String? sampleRate = await player.getRawProperty(
        'audio-params/samplerate',
      );
      capabilities['Source Sample Rate'] = sampleRate != null
          ? '$sampleRate Hz'
          : 'N/A';
    } catch (_) {}
    try {
      final String? format = await player.getRawProperty('audio-params/format');
      capabilities['Source Format'] = format ?? 'N/A';
    } catch (_) {}
    try {
      final String? channels = await player.getRawProperty(
        'audio-params/channel-count',
      );
      capabilities['Source Channels'] = channels ?? 'N/A';
    } catch (_) {}
    try {
      capabilities['Resampler Filter'] = _resolvedResamplerFilter ?? 'None';
    } catch (_) {}
    return capabilities;
  }
}
