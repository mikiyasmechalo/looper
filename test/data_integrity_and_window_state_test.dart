import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_player/core/navigation_provider.dart';
import 'package:looper_player/core/window_state_service.dart';
import 'package:looper_player/features/library/data/scanner.dart';

void main() {
  group('LibraryScanner.getFileAddedDate', () {
    test('Returns file creation time on Windows even when mtime is touched later', () async {
      final tempDir = await Directory.systemTemp.createTemp('looper_date_test_');
      try {
        final file = File('${tempDir.path}/sample.mp3');
        await file.writeAsBytes([1, 2, 3, 4]);
        final initialDate = LibraryScanner.getFileAddedDate(file);

        // Bump mtime far into the future to simulate an external tag edit
        final editedMtime = DateTime.now().add(const Duration(days: 30));
        await file.setLastModified(editedMtime);

        final afterEditDate = LibraryScanner.getFileAddedDate(file);
        if (Platform.isWindows) {
          expect(afterEditDate.difference(initialDate).inSeconds.abs(), lessThan(5));
        } else {
          expect(afterEditDate, equals(file.lastModifiedSync()));
        }
      } finally {
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('NavigationNotifier.updateActiveCollection', () {
    test('Supports updating artist image fields and clearing album art', () {
      final notifier = NavigationNotifier(
        NavigationState(
          activeItem: NavItem.collectionDetail,
          collectionTitle: 'Test Album',
          collectionArt: 'old_art.jpg',
          collectionImageUrl: 'old_artist.jpg',
          collectionImages: const ['old_artist.jpg'],
        ),
      );

      notifier.updateActiveCollection(
        oldTitle: 'Test Album',
        newTitle: 'Test Album',
        newImageUrl: 'new_artist.jpg',
        newImages: const ['new_artist.jpg', 'old_artist.jpg'],
        clearArt: true,
      );

      expect(notifier.state.collectionArt, isNull);
      expect(notifier.state.collectionImageUrl, equals('new_artist.jpg'));
      expect(notifier.state.collectionImages, equals(['new_artist.jpg', 'old_artist.jpg']));
    });
  });

  group('WindowState maximized persistence', () {
    test('Round-trips isMaximized and bounds through JSON cleanly', () {
      const original = WindowState(
        isMaximized: true,
        width: 1440,
        height: 900,
        x: 120,
        y: 80,
        playerType: 'normal',
      );
      final restored = WindowState.fromJson(original.toJson());
      expect(restored.isMaximized, isTrue);
      expect(restored.width, equals(1440));
      expect(restored.height, equals(900));
      expect(restored.x, equals(120));
      expect(restored.y, equals(80));
      expect(restored.playerType, equals('normal'));
    });
  });
}
