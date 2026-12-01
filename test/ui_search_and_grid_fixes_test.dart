import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_player/core/providers.dart';
import 'package:looper_player/features/library/domain/models/models.dart';
import 'package:looper_player/features/library/presentation/library_grids.dart';
import 'package:looper_player/features/settings/presentation/settings_notifier.dart';

class _SentinelSettingsNotifier extends StateNotifier<AppSettings>
    implements SettingsNotifier {
  _SentinelSettingsNotifier(super.state);

  @override
  Future<void> get initialization => Future.value();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Card style column sanitization', () {
    test('normalizeGridColumns rejects corrupt negative sentinel values', () {
      expect(normalizeGridColumns(-987678174), equals(0));
      expect(normalizeGridColumns(-9223372036854775808), equals(0));
      expect(normalizeGridColumns(2), equals(0));
      expect(normalizeGridColumns(11), equals(0));
      expect(normalizeGridColumns(6), equals(6));
      expect(normalizeGridColumns(0), equals(0));
    });
  });

  group('SnackBar non-persisting action behavior', () {
    testWidgets('SnackBar with action and persist: false auto-closes after duration', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: const Text('Saved'),
                      duration: const Duration(seconds: 3),
                      persist: false,
                      action: SnackBarAction(label: 'Open', onPressed: () {}),
                    ),
                  );
                },
                child: const Text('Show'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      expect(find.text('Saved'), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.text('Saved'), findsNothing);
    });
  });

  group('showTopSearchProvider visibility state', () {
    test('showTopSearchProvider starts false and toggles cleanly', () {
      final container = ProviderContainer(
        overrides: [
          settingsProvider.overrideWith(
            (ref) => _SentinelSettingsNotifier(
              AppSettings()..moveNavButtonsToSidebar = true,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(showTopSearchProvider), isFalse);
      container.read(showTopSearchProvider.notifier).state = true;
      expect(container.read(showTopSearchProvider), isTrue);
    });
  });
}
