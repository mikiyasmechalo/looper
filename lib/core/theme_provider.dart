import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/settings/presentation/settings_notifier.dart';
import 'package:adaptive_palette/adaptive_palette.dart';
import 'package:looper_player/features/playback/presentation/playback_notifier.dart';

class ThemeState {
  final ColorScheme colorScheme;
  final bool isDynamic;

  ThemeState({required this.colorScheme, this.isDynamic = true});

  ThemeState copyWith({ColorScheme? colorScheme, bool? isDynamic}) {
    return ThemeState(
      colorScheme: colorScheme ?? this.colorScheme,
      isDynamic: isDynamic ?? this.isDynamic,
    );
  }
}

class ThemeNotifier extends StateNotifier<ThemeState> {
  final Ref _ref;
  AppSettings _settings;
  bool _isUpdating = false;

  ThemeNotifier(this._ref, this._settings)
    : super(
        ThemeState(
          colorScheme: ColorScheme.fromSeed(
            seedColor: Color(_settings.accentColor),
            primary: Color(_settings.accentColor),
            surface: _settings.darkTheme
                ? Colors.black
                : const Color(0xFF11110E),
            surfaceContainer: _settings.darkTheme
                ? const Color(0xFF0A0A0A)
                : const Color(0xFF1E1E1E),
            brightness: Brightness.dark,
          ),
        ),
      );

  // Update internal settings reference when they change
  void updateSettings(AppSettings newSettings) {
    if (_isUpdating) return; // Prevent loop during dynamic update

    final oldSettings = _settings;
    _settings = newSettings;

    // Handle theme reset / update logic
    if (!newSettings.enableDynamicTheming) {
      if (newSettings.dynamicAccentColor) {
        final playback = _ref.read(playbackProvider);
        if (playback.currentSong?.artPath != null) {
          updateFromImage(playback.currentSong?.artPath);
        } else if (oldSettings.darkTheme != newSettings.darkTheme) {
          _resetTheme();
        }
      } else {
        // dynamicAccentColor is OFF
        if (oldSettings.enableDynamicTheming) {
          _resetTheme();
        } else if (oldSettings.accentColor != newSettings.accentColor ||
            oldSettings.darkTheme != newSettings.darkTheme) {
          _resetTheme();
        }
        // When dynamicAccentColor is toggled from ON to OFF, keep current active accent color
      }
    } else {
      if (!oldSettings.enableDynamicTheming) {
        final playback = _ref.read(playbackProvider);
        updateFromImage(playback.currentSong?.artPath);
      } else if (oldSettings.accentColor != newSettings.accentColor) {
        final playback = _ref.read(playbackProvider);
        if (playback.currentSong == null) {
          _resetTheme();
        }
      } else if (oldSettings.darkTheme != newSettings.darkTheme) {
        final playback = _ref.read(playbackProvider);
        if (playback.currentSong?.artPath != null) {
          updateFromImage(playback.currentSong?.artPath);
        } else {
          _resetTheme();
        }
      }
    }
  }

  final Map<String, Color> _paletteCache = {};

  Future<void> updateFromImage(String? imagePath) async {
    if (imagePath == null) {
      return;
    }

    try {
      _isUpdating = true;
      Color? vibrantColor = _paletteCache[imagePath];
      if (vibrantColor == null) {
        final file = File(imagePath);
        if (!await file.exists()) {
          _isUpdating = false;
          return;
        }

        final colors = await FluidPaletteExtractor.extractColors(
          ResizeImage(FileImage(file), width: 96, height: 96),
          count: 1,
        );

        final raw = colors.isNotEmpty ? colors.first : null;
        if (raw != null) {
          // Brighten the extracted color to make it pop as an accent color on dark backgrounds
          final HSLColor hsl = HSLColor.fromColor(raw);
          double newLightness = hsl.lightness + 0.15;
          if (newLightness < 0.60) {
            newLightness = 0.60;
          }
          newLightness = newLightness.clamp(0.0, 0.95);
          vibrantColor = hsl.withLightness(newLightness).toColor();
          if (_paletteCache.length >= 24) {
            _paletteCache.remove(_paletteCache.keys.first);
          }
          _paletteCache[imagePath] = vibrantColor;
        }
      }

      if (vibrantColor != null) {
        // Update the state
        final surfaceColor = _settings.darkTheme
            ? Colors.black
            : const Color(0xFF11110E);
        final containerColor = _settings.darkTheme
            ? const Color(0xFF0A0A0A)
            : const Color(0xFF1E1E1E);

        state = state.copyWith(
          colorScheme: ColorScheme.fromSeed(
            seedColor: vibrantColor,
            primary: vibrantColor,
            onPrimary: Colors.white,
            surface: surfaceColor,
            surfaceContainer: containerColor,
            brightness: Brightness.dark,
          ),
        );

        // PERSIST only when the accent color actually changed to avoid rebuilding settings watchers every track
        final nextColorInt = vibrantColor.toARGB32();
        if ((_settings.saveDynamicColor || _settings.dynamicAccentColor) &&
            nextColorInt != _settings.accentColor) {
          await _ref
              .read(settingsProvider.notifier)
              .updateAccentColor(nextColorInt);
        }
      }
    } catch (e) {
      debugPrint('Error updating theme from image $imagePath: $e');
    } finally {
      _isUpdating = false;
    }
  }

  void _resetTheme() {
    // darkTheme ON = OLED/Pure Black (#000000)
    // darkTheme OFF = Premium Deep Black (#11110E)
    final surfaceColor = _settings.darkTheme
        ? Colors.black
        : const Color(0xFF11110E);
    final containerColor = _settings.darkTheme
        ? const Color(0xFF0A0A0A)
        : const Color(0xFF1E1E1E);

    state = state.copyWith(
      colorScheme: ColorScheme.fromSeed(
        seedColor: Color(_settings.accentColor),
        primary: Color(_settings.accentColor),
        surface: surfaceColor,
        surfaceContainer: containerColor,
        brightness: Brightness.dark,
      ),
    );
  }
}

final themeProvider = StateNotifierProvider<ThemeNotifier, ThemeState>((ref) {
  // Use read here to avoid the re-creation loop
  final initialSettings = ref.read(settingsProvider);
  final notifier = ThemeNotifier(ref, initialSettings);

  // Watch current song and update theme if dynamic theming or dynamic accent color is enabled
  ref.listen(playbackProvider, (previous, next) {
    final currentSettings = ref.read(settingsProvider);
    if ((currentSettings.enableDynamicTheming ||
            currentSettings.dynamicAccentColor) &&
        next.currentSong?.artPath != previous?.currentSong?.artPath) {
      notifier.updateFromImage(next.currentSong?.artPath);
    }
  });

  // Handle settings changes without re-creating the notifier
  ref.listen(settingsProvider, (previous, next) {
    notifier.updateSettings(next);
  });

  return notifier;
});
