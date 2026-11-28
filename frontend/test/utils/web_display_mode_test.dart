import 'package:fireplace/utils/web_display_mode.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  tearDown(() => debugInstalledDisplayModeOverride = null);

  group('isLockPlatform', () {
    test('native (the VM build, no override) is a lock platform', () {
      debugInstalledDisplayModeOverride = null;
      expect(isLockPlatform(), isTrue);
    });

    test('installed web is a lock platform', () {
      debugInstalledDisplayModeOverride = true;
      expect(isLockPlatform(), isTrue);
    });

    test('a plain browser tab is NOT one (H4: it never arms the lock)', () {
      debugInstalledDisplayModeOverride = false;
      expect(isLockPlatform(), isFalse);
    });
  });
}
