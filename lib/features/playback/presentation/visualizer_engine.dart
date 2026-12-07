import 'dart:math' as math;
import 'dart:typed_data';

import 'package:looper_player/features/playback/presentation/audio_level_provider.dart';

/// Visualizer calculation engine selection.
enum VisualizerEngineMode {
  /// Left-to-right log frequency (`20 Hz..20 kHz`), peak-per-band with
  /// sub-bin geometric interpolation, optional +1.5 dB/oct treble tilt,
  /// and continuous 35ms / 220ms attack/release smoothing.
  spectrum,

  /// Looper's original symmetrical center-out bell curve with gentle smoothing
  /// and idle sine fallback.
  classicSoft;

  static VisualizerEngineMode fromIndex(int index) =>
      index == 1
          ? VisualizerEngineMode.classicSoft
          : VisualizerEngineMode.spectrum;
}

/// Visual geometry style for consolidated visualizers (Fullscreen Bottom & Mini).
enum VisualizerRenderStyle {
  bars,
  mirror,
  wave;

  static VisualizerRenderStyle fromIndex(int index) => switch (index) {
    1 => VisualizerRenderStyle.mirror,
    2 => VisualizerRenderStyle.wave,
    _ => VisualizerRenderStyle.bars,
  };
}

/// Unified, allocation-free spectrum target mapper & temporal smoother shared
/// across Fullscreen Bottom, Fullscreen Seekbar, Standard Mini Player, and
/// Corner Mini Player.
class ConsolidatedVisualizerProcessor {
  static const double minHz = 20.0;
  static const double maxHz = 20000.0;
  static const double spectrumFloorDb = -60.0;
  static const double spectrumFullSpectrumFloorDb = -80.0;
  static const double spectrumCeilDb = -6.0;
  static const double tiltPivotHz = 1000.0;
  static const double fullSpectrumTiltDbPerOctave = 1.5;

  /// mpv_audio_kit normalizes Hann FFT magnitudes by 2/N instead of 4/N,
  /// reading -6.02 dB low across every bin. Compensating restores true 0 dBFS.
  static const double hannCoherentGainDb = 6.0205999;

  static const double spectrumAttackMs = 35.0;
  static const double spectrumReleaseMs = 220.0;

  static const double classicAttack = 0.40;
  static const double classicRelease = 0.07;

  int _barCount;
  late Float32List _targets;
  late Float32List _smoothed;

  // Cached log-frequency band layout (rebuilt only when barCount or
  // sampleRate/fftSize changes).
  int _cachedSampleRate = 0;
  int _cachedFftSize = 0;
  late Float64List _bandLoHz;
  late Float64List _bandHiHz;
  late Float64List _bandCenterHz;
  late Float64List _bandTiltDb;

  // Classic Soft LUTs (computed once per barCount).
  late Float64List _sinePhase;
  late Float64List _sineFreq;
  late Float64List _normCenter;
  late Float64List _audioFreqScale;
  late Float64List _bellShape;
  late Float64List _trebleBoost;
  late Float64List _fallbackScale;

  ConsolidatedVisualizerProcessor({required int barCount})
    : _barCount = barCount.clamp(4, 256) {
    _allocForBarCount(_barCount);
  }

  int get barCount => _barCount;

  /// Direct read-only view of the current smoothed bar levels (`0..1`).
  List<double> get smoothedLevels => _smoothed;

  void setBarCount(int count) {
    final clamped = count.clamp(4, 256);
    if (clamped == _barCount) return;
    _barCount = clamped;
    _allocForBarCount(clamped);
  }

  void reset() {
    _targets.fillRange(0, _barCount, 0.0);
    _smoothed.fillRange(0, _barCount, 0.0);
  }

  bool get isSettled {
    for (int i = 0; i < _barCount; i++) {
      if (_smoothed[i] >= 0.005) return false;
    }
    return true;
  }

  void _allocForBarCount(int count) {
    _targets = Float32List(count);
    _smoothed = Float32List(count);
    _bandLoHz = Float64List(count);
    _bandHiHz = Float64List(count);
    _bandCenterHz = Float64List(count);
    _bandTiltDb = Float64List(count);
    _cachedSampleRate = 0;
    _cachedFftSize = 0;

    _sinePhase = Float64List(count);
    _sineFreq = Float64List(count);
    _normCenter = Float64List(count);
    _audioFreqScale = Float64List(count);
    _bellShape = Float64List(count);
    _trebleBoost = Float64List(count);
    _fallbackScale = Float64List(count);

    final center = (count - 1) / 2.0;
    for (int i = 0; i < count; i++) {
      _sinePhase[i] = (i / count) * 2.0 * math.pi + (i % 3) * 1.1;
      _sineFreq[i] = 1.0 + (i % 5) * 0.3;
      final n = center > 0 ? (i - center).abs() / center : 0.0;
      _normCenter[i] = n;
      _audioFreqScale[i] = math.pow(n, 0.85).toDouble();
      _bellShape[i] = (1.0 - 0.20 * math.pow(n, 1.4)).clamp(0.4, 1.0);
      _trebleBoost[i] = (0.75 + 0.60 * math.pow(n, 0.6)).clamp(0.5, 1.35);
      _fallbackScale[i] = 1.0 - n * 0.45;
    }
  }

  void _ensureSpectrumBandLut(int sampleRate, int fftSize) {
    if (_cachedSampleRate == sampleRate && _cachedFftSize == fftSize) return;
    _cachedSampleRate = sampleRate;
    _cachedFftSize = fftSize;

    final binHz = sampleRate / fftSize;
    final halfBins = fftSize ~/ 2;
    final topHz = math.min(maxHz, (halfBins - 1) * binHz);
    if (topHz <= minHz) return;

    final logMin = math.log(minHz);
    final logSpan = math.log(topHz) - logMin;

    for (int b = 0; b < _barCount; b++) {
      final lo = math.exp(logMin + logSpan * b / _barCount);
      final hi = math.exp(logMin + logSpan * (b + 1) / _barCount);
      final center = math.sqrt(lo * hi);
      _bandLoHz[b] = lo;
      _bandHiHz[b] = hi;
      _bandCenterHz[b] = center;
      final octavesAbovePivot = math.log(center / tiltPivotHz) / math.ln2;
      _bandTiltDb[b] =
          octavesAbovePivot > 0
              ? fullSpectrumTiltDbPerOctave * octavesAbovePivot
              : 0.0;
    }
  }

  /// Advances one animation tick using [frame], returning true if visual output
  /// changed enough to warrant a repaint.
  bool step({
    required SpectrumFrameSnapshot? frame,
    required Duration elapsed,
    required double dtMs,
    required bool isPlaying,
    required VisualizerEngineMode engine,
    required bool fullSpectrum,
    double minActiveLevel = 0.0,
    double changeThreshold = 0.0005,
  }) {
    final safeDt = dtMs.clamp(1.0, 100.0);

    if (!isPlaying) {
      _targets.fillRange(0, _barCount, 0.0);
    } else if (engine == VisualizerEngineMode.spectrum) {
      if (frame != null && frame.bins.isNotEmpty) {
        _computeSpectrumTargets(frame, fullSpectrum: fullSpectrum);
      } else {
        _targets.fillRange(0, _barCount, 0.0);
      }
    } else {
      _computeClassicTargets(frame, elapsed);
    }

    if (isPlaying && minActiveLevel > 0.0) {
      for (int i = 0; i < _barCount; i++) {
        if (_targets[i] < minActiveLevel) {
          _targets[i] = minActiveLevel;
        }
      }
    }

    final double upAlpha;
    final double downAlpha;
    if (engine == VisualizerEngineMode.spectrum) {
      upAlpha = 1.0 - math.exp(-safeDt / spectrumAttackMs);
      downAlpha = 1.0 - math.exp(-safeDt / spectrumReleaseMs);
    } else {
      upAlpha = classicAttack;
      downAlpha = classicRelease;
    }

    bool changed = false;
    for (int i = 0; i < _barCount; i++) {
      final t = _targets[i];
      final s = _smoothed[i];
      final alpha = t > s ? upAlpha : downAlpha;
      final next = s + (t - s) * alpha;
      if ((next - s).abs() > changeThreshold) {
        _smoothed[i] = next;
        changed = true;
      }
    }

    if (!isPlaying && isSettled) {
      _smoothed.fillRange(0, _barCount, 0.0);
    }

    return changed;
  }

  /// Computes log-spaced spectrum band targets from normalized linear FFT bins.
  void _computeSpectrumTargets(
    SpectrumFrameSnapshot frame, {
    required bool fullSpectrum,
  }) {
    final bins = frame.bins;
    final nBins = bins.length;
    if (nBins < 4 || frame.sampleRate <= 0) {
      _targets.fillRange(0, _barCount, 0.0);
      return;
    }

    final fftSize = frame.fftSize > 0 ? frame.fftSize : nBins * 2;
    final binHz = frame.sampleRate / fftSize;
    if (binHz <= 0) {
      _targets.fillRange(0, _barCount, 0.0);
      return;
    }

    _ensureSpectrumBandLut(frame.sampleRate, fftSize);

    final srcMinDb = frame.minDb;
    final srcRangeDb = frame.maxDb - frame.minDb;
    if (srcRangeDb <= 0) return;

    final floorDb = fullSpectrum ? spectrumFullSpectrumFloorDb : spectrumFloorDb;
    final dbSpan = spectrumCeilDb - floorDb;
    final gainDb =
        hannCoherentGainDb +
        (frame.volumeGain > 1e-6
            ? 20.0 * (math.log(frame.volumeGain) / math.ln10)
            : 0.0);

    for (int b = 0; b < _barCount; b++) {
      final lo = _bandLoHz[b];
      final hi = _bandHiHz[b];
      double db;

      if (hi - lo < binHz) {
        // Sub-bin band: convert adjacent bins to linear magnitude and
        // interpolate at geometric band center so bass never plateaus.
        final pos = _bandCenterHz[b] / binHz;
        final k0 = pos.floor().clamp(1, (nBins - 2).clamp(1, nBins - 1));
        final k1 = (k0 + 1).clamp(0, nBins - 1);
        final frac = (pos - k0).clamp(0.0, 1.0);
        final b0 = bins[k0];
        final b1 = bins[k1];
        if (b0 <= 0.0001 && b1 <= 0.0001) {
          db = floorDb;
        } else {
          final db0 = srcMinDb + b0 * srcRangeDb;
          final db1 = srcMinDb + b1 * srcRangeDb;
          final m0 =
              b0 <= 0.0001 ? 0.0 : math.pow(10.0, db0 / 20.0).toDouble();
          final m1 =
              b1 <= 0.0001 ? 0.0 : math.pow(10.0, db1 / 20.0).toDouble();
          final peak = m0 + (m1 - m0) * frac;
          if (peak <= 1e-9) {
            db = floorDb;
          } else {
            db = 20.0 * (math.log(peak) / math.ln10) + gainDb;
            // Apply +1.5 dB/oct treble presence tilt only to real signals above
            // the noise floor so quiet ambient noise stays at zero.
            if (db > floorDb) db += _bandTiltDb[b];
          }
        }
      } else {
        final binLo = (lo / binHz).ceil().clamp(1, nBins - 1);
        final binHi = math.max(
          binLo,
          math.min(nBins - 1, (hi / binHz).ceil() - 1),
        );
        double maxNorm = 0.0;
        for (int k = binLo; k <= binHi; k++) {
          final v = bins[k];
          if (v > maxNorm) maxNorm = v;
        }
        if (maxNorm <= 0.0001) {
          db = floorDb;
        } else {
          db = srcMinDb + maxNorm * srcRangeDb + gainDb;
          if (db > floorDb) db += _bandTiltDb[b];
        }
      }

      _targets[b] = ((db - floorDb) / dbSpan).clamp(0.0, 1.0);
    }
  }

  /// Preserves Looper's symmetrical center-out bell-curve response for users
  /// who prefer the softer classic look.
  void _computeClassicTargets(SpectrumFrameSnapshot? frame, Duration elapsed) {
    final buckets = frame?.softBuckets;
    bool hasFftData = false;
    if (buckets != null && buckets.isNotEmpty) {
      for (int i = 0; i < buckets.length; i++) {
        if (buckets[i] > 0.01) {
          hasFftData = true;
          break;
        }
      }
    }

    final t = elapsed.inMicroseconds / 1000000.0;

    for (int i = 0; i < _barCount; i++) {
      double target;
      if (hasFftData && buckets != null) {
        final rawPos = _audioFreqScale[i] * (buckets.length - 1);
        final idx0 = rawPos.floor().clamp(0, buckets.length - 1);
        final idx1 = rawPos.ceil().clamp(0, buckets.length - 1);
        final frac = rawPos - idx0;
        final interpolated =
            buckets[idx0] * (1.0 - frac) + buckets[idx1] * frac;

        final startIdx = idx0;
        final endIdx = (rawPos + buckets.length / _barCount).ceil().clamp(
          startIdx + 1,
          buckets.length,
        );
        double rangePeak = 0.0;
        for (int j = startIdx; j < endIdx; j++) {
          if (buckets[j] > rangePeak) rangePeak = buckets[j];
        }

        final peak = math.max(interpolated, rangePeak);
        target = (peak * _trebleBoost[i] * _bellShape[i]).clamp(0.0, 1.0);
      } else {
        final v =
            (math.sin(t * _sineFreq[i] * 2.5 + _sinePhase[i]) * 0.4 +
                    math.sin(t * _sineFreq[i] * 1.3 + _sinePhase[i] * 0.7) *
                        0.3) *
                0.5 +
            0.5;
        target = (v * _fallbackScale[i]).clamp(0.1, 1.0);
      }

      if (target > 0.05) {
        final diff = (target - _smoothed[i]).abs();
        if (diff < 0.035) {
          final jitter =
              math.sin(t * (2.2 + _sineFreq[i] * 0.6) + _sinePhase[i] * 1.3) *
              0.030;
          target = (target + jitter).clamp(0.0, 1.0);
        }
      }

      _targets[i] = target;
    }
  }
}
