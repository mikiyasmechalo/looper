import 'dart:io';

class UiUtils {
  static bool get isLinux => Platform.isLinux;
  static bool get isDesktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  /// Returns a scaling factor for UI components.
  static double get scale => 1.0;

  /// Scales a value based on the platform.
  static double s(double value) => value;

  /// Scales text size.
  static double ts(double value) => value;

  /// Returns spacing.
  static double spacing(double value) => value;

  /// Formats a Duration object into a string (e.g. 'm:ss' or 'h:mm:ss').
  static String formatDuration(Duration d) {
    final hours = d.inHours;
    final minutes = d.inMinutes % 60;
    final seconds = (d.inSeconds % 60).toString().padLeft(2, '0');
    if (hours > 0) {
      final minStr = minutes.toString().padLeft(2, '0');
      return '$hours:$minStr:$seconds';
    }
    return '${d.inMinutes}:$seconds';
  }

  /// Formats milliseconds into a string.
  static String formatDurationMs(int? ms) {
    if (ms == null) return '0:00';
    return formatDuration(Duration(milliseconds: ms));
  }

  /// Formats double seconds into a string.
  static String formatDurationSeconds(double seconds) {
    return formatDuration(Duration(milliseconds: (seconds * 1000).toInt()));
  }

  /// Gets the formatted audio quality text based on file path extension.
  static String getAudioQualityText(String path) {
    final ext = path.split('.').last.toLowerCase().toUpperCase();
    if (['FLAC', 'WAV', 'ALAC', 'APE'].contains(ext)) {
      return 'Lossless • $ext';
    } else if (ext == 'MP3' || ext == 'M4A' || ext == 'AAC') {
      return 'High Quality • $ext';
    } else {
      return 'High Quality • Audio';
    }
  }

  /// Opens the system file manager and selects/highlights [filePath] when supported.
  static Future<void> revealFileInExplorer(String filePath) async {
    if (filePath.isEmpty) return;
    try {
      if (Platform.isWindows) {
        await Process.run('explorer.exe', ['/select,', filePath]);
      } else if (Platform.isMacOS) {
        await Process.run('open', ['-R', filePath]);
      } else if (Platform.isLinux) {
        final parent = File(filePath).parent.path;
        await Process.run('xdg-open', [parent]);
      }
    } catch (_) {}
  }
}

extension UiScalingExtension on num {
  double get s => UiUtils.s(toDouble());
  double get ts => UiUtils.ts(toDouble());
  double get sp => UiUtils.spacing(toDouble());
}
