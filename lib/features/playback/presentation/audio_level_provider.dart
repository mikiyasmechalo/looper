// ============================================================================
// Provides live FFT + downsampled spectrum snapshots driven by mpv_audio_kit's
// DSP tap (`PlayerStream.fft`), keeping memory allocations bounded to a single
// auto-disposed listener while a visualizer is visible on screen.
// ============================================================================

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mpv_audio_kit/mpv_audio_kit.dart';
import 'package:looper_player/core/window_state_service.dart';
import 'package:looper_player/features/settings/presentation/settings_notifier.dart';

import 'playback_notifier.dart';

const int _kSoftBucketCount = 48;

/// Immutable spectrum snapshot carrying both full-resolution FFT bins (for
/// log-band peak & sub-bin interpolation) and downsampled 48-bucket values
/// (for the Softer Classic fallback).
class SpectrumFrameSnapshot {
  final Float32List bins;
  final Float32List softBuckets;
  final int sampleRate;
  final int fftSize;
  final double minDb;
  final double maxDb;
  final double volumeGain;

  const SpectrumFrameSnapshot({
    required this.bins,
    required this.softBuckets,
    required this.sampleRate,
    required this.fftSize,
    required this.minDb,
    required this.maxDb,
    required this.volumeGain,
  });

  static final SpectrumFrameSnapshot empty = SpectrumFrameSnapshot(
    bins: Float32List(0),
    softBuckets: Float32List(0),
    sampleRate: 48000,
    fftSize: 4096,
    minDb: -80.0,
    maxDb: -6.0,
    volumeGain: 1.0,
  );
}

/// Primary live FFT stream shared by all consolidated visualizers.
final spectrumFrameProvider = StateNotifierProvider.autoDispose<
  SpectrumFrameNotifier,
  SpectrumFrameSnapshot
>((ref) => SpectrumFrameNotifier(ref));

/// Backwards-compatible 48-bucket view derived from [spectrumFrameProvider].
final spectrumProvider = Provider.autoDispose<List<double>>(
  (ref) => ref.watch(spectrumFrameProvider.select((s) => s.softBuckets)),
);

class SpectrumFrameNotifier extends StateNotifier<SpectrumFrameSnapshot> {
  SpectrumFrameNotifier(this._ref) : super(SpectrumFrameSnapshot.empty) {
    _setup();
    _playbackSub = _ref.listen<PlaybackState>(playbackProvider, (prev, next) {
      if (prev?.isPlaying != next.isPlaying) {
        if (!next.isPlaying) {
          state = SpectrumFrameSnapshot.empty;
        } else {
          _ensureActive();
        }
      }
    });
    _minimizedSub = _ref.listen<bool>(isWindowMinimizedProvider, (
      prev,
      isMinimized,
    ) {
      if (isMinimized) {
        _fftSub?.cancel();
        _fftSub = null;
        if (state.bins.isNotEmpty || state.softBuckets.isNotEmpty) {
          state = SpectrumFrameSnapshot.empty;
        }
      } else if (_ref.read(playbackProvider).isPlaying) {
        _ensureActive();
      }
    });
    _engineSub = _ref.listen<int>(
      settingsProvider.select((s) => s.visualizerEngine),
      (prev, next) {
        if (prev != next) {
          _configurePlayerSpectrum();
        }
      },
    );
  }

  final Ref _ref;
  StreamSubscription<FftFrame>? _fftSub;
  ProviderSubscription<PlaybackState>? _playbackSub;
  ProviderSubscription<bool>? _minimizedSub;
  ProviderSubscription<int>? _engineSub;

  ({int fftSize, double minDb, double maxDb}) _currentDspConfig() {
    final engine = _ref.read(
      settingsProvider.select((s) => s.visualizerEngine),
    );
    // Dynamic Spectrum mode uses 4096-pt FFT (~11.7 Hz/bin @ 48 kHz) over [-80, -6] dB
    // so both -60 dB standard and -80 dB full-spectrum modes resolve cleanly
    // without running a second FFT or external ffmpeg decoder.
    if (engine == 0) {
      return (fftSize: 4096, minDb: -80.0, maxDb: -6.0);
    }
    return (fftSize: 2048, minDb: -100.0, maxDb: -30.0);
  }

  Future<void> _configurePlayerSpectrum() async {
    try {
      final player = _ref.read(playbackProvider.notifier).player;
      final cfg = _currentDspConfig();
      await player.updateSpectrum(
        (s) => s.copyWith(
          fftSize: cfg.fftSize,
          minDb: cfg.minDb,
          maxDb: cfg.maxDb,
          emitInterval: const Duration(milliseconds: 33),
        ),
      );
    } catch (_) {}
  }

  Future<void> _setup() async {
    if (_ref.read(isWindowMinimizedProvider)) return;
    try {
      final player = _ref.read(playbackProvider.notifier).player;
      await _configurePlayerSpectrum();
      await _fftSub?.cancel();
      _fftSub = player.stream.fft.listen(_onFrame);
    } catch (_) {}
  }

  Future<void> _ensureActive() async {
    if (_ref.read(isWindowMinimizedProvider)) return;
    if (_fftSub == null) {
      await _setup();
    } else {
      await _configurePlayerSpectrum();
    }
  }

  void _onFrame(FftFrame frame) {
    if (_ref.read(isWindowMinimizedProvider)) {
      _fftSub?.cancel();
      _fftSub = null;
      if (state.bins.isNotEmpty || state.softBuckets.isNotEmpty) {
        state = SpectrumFrameSnapshot.empty;
      }
      return;
    }

    final playbackState = _ref.read(playbackProvider);
    if (!playbackState.isPlaying) {
      if (state.bins.isNotEmpty || state.softBuckets.isNotEmpty) {
        state = SpectrumFrameSnapshot.empty;
      }
      return;
    }

    final bands = frame.bands;
    final bins = frame.bins;
    if (bands.isEmpty && bins.isEmpty) return;

    final volume = playbackState.volume.clamp(0.0, 1.0);
    final effectiveVol = volume.clamp(0.35, 1.0);
    // Compensate software volume attenuation on pcm-tap-frame so normal
    // desktop listening levels (60-90%) retain active treble without lifting
    // quiet ambient noise off the -60 dB floor.
    final visualLoudness = 0.72 + 0.28 * volume;
    final mpvAttenuation = math.pow(effectiveVol, 2.0).toDouble();
    final gain = (visualLoudness / mpvAttenuation).clamp(0.85, 2.2);

    final softBuckets = Float32List(_kSoftBucketCount);
    if (bands.isNotEmpty) {
      for (int b = 0; b < _kSoftBucketCount; b++) {
        final start = (b * bands.length) ~/ _kSoftBucketCount;
        final end = ((b + 1) * bands.length) ~/ _kSoftBucketCount;
        double peak = 0;
        double sum = 0;
        for (int j = start; j < end; j++) {
          final v = bands[j];
          sum += v;
          if (v > peak) peak = v;
        }
        final avg = end > start ? sum / (end - start) : 0.0;
        softBuckets[b] = ((peak * 0.85 + avg * 0.15) * gain).clamp(0.0, 1.0);
      }
    }

    final cfg = _currentDspConfig();
    final sampleRate = frame.sampleRate > 0 ? frame.sampleRate : 48000;
    final fftSize = bins.isNotEmpty ? bins.length * 2 : cfg.fftSize;

    state = SpectrumFrameSnapshot(
      bins: bins,
      softBuckets: softBuckets,
      sampleRate: sampleRate,
      fftSize: fftSize,
      minDb: cfg.minDb,
      maxDb: cfg.maxDb,
      volumeGain: gain,
    );
  }

  @override
  void dispose() {
    _playbackSub?.close();
    _minimizedSub?.close();
    _engineSub?.close();
    _fftSub?.cancel();
    super.dispose();
  }
}
