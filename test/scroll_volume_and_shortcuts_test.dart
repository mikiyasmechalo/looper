import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_player/core/providers.dart';
import 'package:looper_player/ui/widgets/artist_image.dart';
import 'package:looper_player/ui/widgets/volume_scroll_listener.dart';

void main() {
  group('VolumeScrollListener trackpad & mouse wheel tests', () {
    testWidgets('Handles PointerScrollEvent and PointerPanZoomUpdateEvent deltas', (tester) async {
      double volume = 0.5;
      bool ignore = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: VolumeScrollListener(
                shouldIgnore: () => ignore,
                onVolumeDelta: (delta) {
                  volume = (volume + delta).clamp(0.0, 1.0);
                },
                child: const SizedBox(
                  width: 100,
                  height: 100,
                  child: ColoredBox(color: Colors.blue),
                ),
              ),
            ),
          ),
        ),
      );

      final center = tester.getCenter(find.byType(VolumeScrollListener));

      // Mouse wheel up -> volume increases
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: center);
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: center,
          scrollDelta: const Offset(0, -120),
        ),
      );
      await tester.pump();
      expect(volume, closeTo(0.55, 0.001));

      // Trackpad pan zoom down (negative dy) -> volume decreases
      tester.binding.handlePointerEvent(
        PointerPanZoomStartEvent(pointer: 2, position: center),
      );
      tester.binding.handlePointerEvent(
        PointerPanZoomUpdateEvent(
          pointer: 2,
          position: center,
          panDelta: const Offset(0, -28.0),
        ),
      );
      tester.binding.handlePointerEvent(
        PointerPanZoomEndEvent(pointer: 2, position: center),
      );
      await tester.pump();
      expect(volume, lessThan(0.55));

      // When shouldIgnore is true, volume remains unchanged
      final beforeIgnore = volume;
      ignore = true;
      tester.binding.handlePointerEvent(
        PointerScrollEvent(
          position: center,
          scrollDelta: const Offset(0, -120),
        ),
      );
      await tester.pump();
      expect(volume, equals(beforeIgnore));

      await mouse.removePointer();
    });
  });

  group('ArtistImage cache & Mini/Fullscreen panel providers', () {
    test('ArtistImage.clearExistenceCache clears cleanly without error', () {
      ArtistImage.clearExistenceCache();
    });

    test('Panel command & expanded panel providers toggle cleanly', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);

      expect(container.read(expandedPlayerPanelProvider), isNull);
      container.read(expandedPlayerPanelProvider.notifier).state =
          ExpandedPlayerPanelTab.lyrics;
      expect(
        container.read(expandedPlayerPanelProvider),
        equals(ExpandedPlayerPanelTab.lyrics),
      );

      container.read(miniPlayerPanelCommandProvider.notifier).state = (
        action: MiniPlayerToggleAction.queue,
        seq: 1,
      );
      expect(
        container.read(miniPlayerPanelCommandProvider)?.action,
        equals(MiniPlayerToggleAction.queue),
      );
    });
  });
}
