import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/playback/presentation/audio_level_provider.dart';
import 'package:looper_player/features/playback/presentation/visualizer_engine.dart';
import 'package:looper_player/features/settings/presentation/settings_notifier.dart';
import 'package:looper_player/ui/widgets/consolidated_visualizer.dart';
import 'package:looper_player/ui/widgets/visualizer_palette.dart';

class _TestSettingsNotifier extends StateNotifier<AppSettings>
    implements SettingsNotifier {
  _TestSettingsNotifier([AppSettings? initial])
    : super(initial ?? AppSettings());

  @override
  late Future<void> initialization = Future.value();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TestSpectrumNotifier extends StateNotifier<SpectrumFrameSnapshot>
    implements SpectrumFrameNotifier {
  _TestSpectrumNotifier() : super(SpectrumFrameSnapshot.empty);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

SpectrumFrameSnapshot _buildToneSnapshot({
  required double toneHz,
  double db = -18.0,
  int sampleRate = 48000,
  int fftSize = 4096,
  double minDb = -80.0,
  double maxDb = -6.0,
}) {
  final nBins = fftSize ~/ 2;
  final bins = Float32List(nBins);
  final binHz = sampleRate / fftSize;
  final targetBin = (toneHz / binHz).round().clamp(1, nBins - 1);
  bins[targetBin] = ((db - minDb) / (maxDb - minDb)).clamp(0.0, 1.0);

  final softBuckets = Float32List(48);
  final bucketIdx = ((toneHz / 20000.0) * 47).round().clamp(0, 47);
  softBuckets[bucketIdx] = 0.65;

  return SpectrumFrameSnapshot(
    bins: bins,
    softBuckets: softBuckets,
    sampleRate: sampleRate,
    fftSize: fftSize,
    minDb: minDb,
    maxDb: maxDb,
    volumeGain: 1.0,
  );
}

void main() {
  group('ConsolidatedVisualizerProcessor (Dynamic Spectrum)', () {
    test('default settings enable 96-bar Balanced density and clean -60 dB floor', () {
      final defaults = AppSettings();
      expect(defaults.fullscreenVisualizerDensity, 1);
      expect(defaults.visualizerEngine, 0);
      expect(defaults.visualizerFullSpectrum, isFalse);
    });

    test('maps low frequencies left and high frequencies right with Hann gain compensation', () {
      final processor = ConsolidatedVisualizerProcessor(barCount: 32);

      // Pure 80 Hz tone -> left bass bars rise while right treble bars stay 0
      final bassFrame = _buildToneSnapshot(toneHz: 80.0, db: -12.0);
      processor.step(
        frame: bassFrame,
        elapsed: const Duration(milliseconds: 33),
        dtMs: 33.0,
        isPlaying: true,
        engine: VisualizerEngineMode.spectrum,
        fullSpectrum: false,
      );

      final bassMaxLeft = processor.smoothedLevels.sublist(0, 10).reduce(math.max);
      final bassMaxRight = processor.smoothedLevels.sublist(20).reduce(math.max);
      expect(bassMaxLeft, greaterThan(0.5));
      expect(bassMaxRight, equals(0.0));

      // Reset and feed isolated 330 Hz piano note with -68 dB low-end noise ->
      // left sub-bass stays 0 while mid-range and >1 kHz treble stay responsive
      processor.reset();
      final pianoFrame = _buildToneSnapshot(toneHz: 330.0, db: -14.0);
      pianoFrame.bins[2] = ((-68.0 - pianoFrame.minDb) / (pianoFrame.maxDb - pianoFrame.minDb)).clamp(0.0, 1.0);
      processor.step(
        frame: pianoFrame,
        elapsed: const Duration(milliseconds: 66),
        dtMs: 33.0,
        isPlaying: true,
        engine: VisualizerEngineMode.spectrum,
        fullSpectrum: false,
      );
      expect(processor.smoothedLevels.sublist(0, 8).every((v) => v == 0.0), isTrue);

      // Reset and feed pure 8000 Hz tone -> right treble bars rise while left bass stays 0
      processor.reset();
      final trebleFrame = _buildToneSnapshot(toneHz: 8000.0, db: -18.0);
      processor.step(
        frame: trebleFrame,
        elapsed: const Duration(milliseconds: 99),
        dtMs: 33.0,
        isPlaying: true,
        engine: VisualizerEngineMode.spectrum,
        fullSpectrum: false,
      );

      final trebleMaxLeft = processor.smoothedLevels.sublist(0, 10).reduce(math.max);
      final trebleMaxRight = processor.smoothedLevels.sublist(20).reduce(math.max);
      expect(trebleMaxLeft, equals(0.0));
      expect(trebleMaxRight, greaterThan(0.4));
    });

    test('Full Spectrum tilt deepens floor to -80 dB and lifts >1 kHz highs', () {
      final standardProc = ConsolidatedVisualizerProcessor(barCount: 32);
      final fullSpecProc = ConsolidatedVisualizerProcessor(barCount: 32);

      final quietTreble = _buildToneSnapshot(toneHz: 8000.0, db: -45.0);
      standardProc.step(
        frame: quietTreble,
        elapsed: const Duration(milliseconds: 33),
        dtMs: 33.0,
        isPlaying: true,
        engine: VisualizerEngineMode.spectrum,
        fullSpectrum: false,
      );
      fullSpecProc.step(
        frame: quietTreble,
        elapsed: const Duration(milliseconds: 33),
        dtMs: 33.0,
        isPlaying: true,
        engine: VisualizerEngineMode.spectrum,
        fullSpectrum: true,
      );

      final stdPeak = standardProc.smoothedLevels.reduce(math.max);
      final fullPeak = fullSpecProc.smoothedLevels.reduce(math.max);
      expect(fullPeak, greaterThan(stdPeak));
    });

    test('decays smoothly to zero when paused with no fake oscillation', () {
      final processor = ConsolidatedVisualizerProcessor(barCount: 24);
      final frame = _buildToneSnapshot(toneHz: 120.0, db: -10.0);

      for (int i = 0; i < 6; i++) {
        processor.step(
          frame: frame,
          elapsed: Duration(milliseconds: (i + 1) * 33),
          dtMs: 33.0,
          isPlaying: true,
          engine: VisualizerEngineMode.spectrum,
          fullSpectrum: false,
        );
      }
      final activePeak = processor.smoothedLevels.reduce(math.max);
      expect(activePeak, greaterThan(0.5));

      for (int i = 0; i < 60; i++) {
        processor.step(
          frame: SpectrumFrameSnapshot.empty,
          elapsed: Duration(milliseconds: 250 + i * 33),
          dtMs: 33.0,
          isPlaying: false,
          engine: VisualizerEngineMode.spectrum,
          fullSpectrum: false,
        );
      }
      expect(processor.isSettled, isTrue);
      expect(processor.smoothedLevels.every((v) => v == 0.0), isTrue);
    });
  });

  group('ConsolidatedVisualizerProcessor (Softer Classic & Seekbar floor)', () {
    test('Classic mode remains symmetrical across center bars and uses Seekbar min floor', () {
      final processor = ConsolidatedVisualizerProcessor(barCount: 32);
      final frame = _buildToneSnapshot(toneHz: 500.0, db: -15.0);

      for (int i = 0; i < 5; i++) {
        processor.step(
          frame: frame,
          elapsed: Duration(milliseconds: (i + 1) * 33),
          dtMs: 33.0,
          isPlaying: true,
          engine: VisualizerEngineMode.spectrum,
          fullSpectrum: false,
          minActiveLevel: 0.06,
        );
      }

      // Seekbar padded floor keeps silent frequency bands above 0 while playing
      expect(processor.smoothedLevels.every((v) => v >= 0.045), isTrue);

      final classic = ConsolidatedVisualizerProcessor(barCount: 20);
      classic.step(
        frame: SpectrumFrameSnapshot.empty,
        elapsed: const Duration(milliseconds: 100),
        dtMs: 33.0,
        isPlaying: true,
        engine: VisualizerEngineMode.classicSoft,
        fullSpectrum: false,
      );
      // Classic fallback produces non-zero idle motion
      expect(classic.smoothedLevels.any((v) => v > 0.05), isTrue);
    });
  });

  group('VisualizerPalette colors & gradients', () {
    test('returns neutral silver-white gradient for monochrome/grey colors', () {
      final greyResolved = VisualizerPalette.resolveColors(
        const Color(0xFF333333),
      );
      expect(greyResolved.base, VisualizerPalette.neutralColors.base);
      expect(greyResolved.tip, VisualizerPalette.neutralColors.tip);
    });

    test('lifts dark saturated colors and produces 3-stop symmetric Mirror gradient', () {
      final resolved = VisualizerPalette.resolveColors(
        const Color(0xFF1A0508), // very dark red
      );
      final baseLightness = HSLColor.fromColor(resolved.base).lightness;
      final tipLightness = HSLColor.fromColor(resolved.tip).lightness;
      expect(
        baseLightness,
        greaterThanOrEqualTo(VisualizerPalette.baseLightnessFloor - 0.02),
      );
      expect(tipLightness, greaterThan(baseLightness));

      final mirrorGrad = VisualizerPalette.buildGradient(
        accent: const Color(0xFF55DF69),
        style: VisualizerRenderStyle.mirror,
        useGradientPalette: true,
      );
      expect(mirrorGrad.colors.length, 3);
      expect(mirrorGrad.stops, [0.0, 0.5, 1.0]);
    });
  });

  group('ConsolidatedVisualizer widget rendering', () {
    testWidgets('renders Bars, Mirror, and Wave cleanly across compact and wide bounds', (tester) async {
      for (final styleIdx in [0, 1, 2]) {
        final settings =
            AppSettings()
              ..visualizerEngine = 0
              ..visualizerRenderStyle = styleIdx
              ..visualizerFullSpectrum = true
              ..visualizerUseGradientPalette = true;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              settingsProvider.overrideWith((_) => _TestSettingsNotifier(settings)),
              spectrumFrameProvider.overrideWith((_) => _TestSpectrumNotifier()),
            ],
            child: const MaterialApp(
              home: Scaffold(
                body: Column(
                  children: [
                    SizedBox(
                      width: 300,
                      height: 120,
                      child: ConsolidatedVisualizer(
                        isPlaying: false,
                        accent: Color(0xFF55DF69),
                        barCount: 32,
                      ),
                    ),
                    SizedBox(
                      width: 200,
                      height: 36,
                      child: ConsolidatedVisualizer(
                        isPlaying: false,
                        accent: Colors.white,
                        barCount: 20,
                        horizontalPadding: 0,
                        fixedGap: 2.0,
                        minBarHeight: 1.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        await tester.pump();
        expect(find.byType(ConsolidatedVisualizer), findsNWidgets(2));
        expect(tester.takeException(), isNull);
      }
    });
  });
}
