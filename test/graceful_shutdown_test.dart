import 'package:flutter_test/flutter_test.dart';
import 'package:looper_player/core/single_instance_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Graceful Shutdown Tests', () {
    test('SingleInstanceService.dispose() completes safely without throwing', () async {
      // Calling dispose when not initialized or bound should complete cleanly
      await expectLater(SingleInstanceService.dispose(), completes);
    });

    test('SingleInstanceService.parseArgs handles various command lines cleanly', () {
      final res = SingleInstanceService.parseArgs(['--enqueue', 'song.mp3', 'cover.jpg']);
      expect(res['action'], equals('enqueue'));
      expect(res['files'], equals(['song.mp3']));
    });
  });
}
