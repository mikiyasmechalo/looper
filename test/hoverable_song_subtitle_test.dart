import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/settings/presentation/settings_notifier.dart';
import 'package:looper_player/l10n/app_localizations_en.dart';
import 'package:looper_player/ui/widgets/hoverable_song_subtitle.dart';

class _TestSettingsNotifier extends StateNotifier<AppSettings>
    implements SettingsNotifier {
  _TestSettingsNotifier() : super(AppSettings());

  @override
  Future<void> get initialization => Future.value();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets(
    'Unmounting HoverableSongSubtitle while hovering artist does not throw or wedge MouseTracker clicks',
    (tester) async {
      final song = Song()
        ..path = 'C:/music/test.mp3'
        ..title = 'Test Track'
        ..artist = 'Test Artist'
        ..album = 'Test Album';
      final l10n = AppLocalizationsEn();
      final showSubtitle = ValueNotifier<bool>(true);
      var replacementTapped = false;

      final container = ProviderContainer(
        overrides: [
          settingsProvider.overrideWith((ref) => _TestSettingsNotifier()),
        ],
      );
      addTearDown(container.dispose);
      addTearDown(showSubtitle.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: ValueListenableBuilder<bool>(
                    valueListenable: showSubtitle,
                    builder: (context, visible, _) {
                      if (visible) {
                        return HoverableSongSubtitle(
                          song: song,
                          l10n: l10n,
                        );
                      }
                      return ElevatedButton(
                        onPressed: () => replacementTapped = true,
                        child: const Text('Replacement Button'),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      // Hover mouse directly over the artist link TextSpan.
      final subtitleBox = tester.getRect(find.byType(HoverableSongSubtitle));
      final artistPoint = Offset(subtitleBox.left + 12, subtitleBox.center.dy);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: artistPoint);
      await tester.pump();
      expect(tester.takeException(), isNull);

      // Unmount HoverableSongSubtitle while the mouse remains over the TextSpan coordinates.
      showSubtitle.value = false;
      await tester.pump();
      expect(tester.takeException(), isNull);

      // Move mouse and verify clicks still work normally across the app.
      final buttonCenter = tester.getCenter(find.byType(ElevatedButton));
      await mouse.moveTo(buttonCenter);
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.tap(find.byType(ElevatedButton));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(replacementTapped, isTrue);

      await mouse.removePointer();
    },
  );

  testWidgets(
    'Tapping hovered subtitle to unmount via onBeforeNavigate keeps mouse clicks working',
    (tester) async {
      // Null artist renders fallback label while navigateToArtist exits before DB access.
      final song = Song()
        ..path = 'C:/music/test2.mp3'
        ..title = 'Track 2'
        ..album = 'Some Album';
      final l10n = AppLocalizationsEn();
      final showSubtitle = ValueNotifier<bool>(true);
      var beforeNavigateCalled = false;
      var replacementTapped = false;

      final container = ProviderContainer(
        overrides: [
          settingsProvider.overrideWith((ref) => _TestSettingsNotifier()),
        ],
      );
      addTearDown(container.dispose);
      addTearDown(showSubtitle.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: ValueListenableBuilder<bool>(
                    valueListenable: showSubtitle,
                    builder: (context, visible, _) {
                      if (visible) {
                        return HoverableSongSubtitle(
                          song: song,
                          l10n: l10n,
                          onBeforeNavigate: () {
                            beforeNavigateCalled = true;
                            showSubtitle.value = false;
                          },
                        );
                      }
                      return ElevatedButton(
                        onPressed: () => replacementTapped = true,
                        child: const Text('Next Screen Button'),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final subtitleBox = tester.getRect(find.byType(HoverableSongSubtitle));
      final artistPoint = Offset(subtitleBox.left + 12, subtitleBox.center.dy);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: artistPoint);
      await tester.pump();
      expect(tester.takeException(), isNull);

      // Tap using the mouse pointer directly on the hovered TextSpan.
      await mouse.down(artistPoint);
      await mouse.up();
      await tester.pump();
      expect(beforeNavigateCalled, isTrue);
      expect(tester.takeException(), isNull);

      // Verify subsequent pointer moves and clicks still register normally.
      final buttonCenter = tester.getCenter(find.byType(ElevatedButton));
      await mouse.moveTo(buttonCenter);
      await tester.pump();
      await mouse.down(buttonCenter);
      await mouse.up();
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(replacementTapped, isTrue);

      await mouse.removePointer();
    },
  );
}
