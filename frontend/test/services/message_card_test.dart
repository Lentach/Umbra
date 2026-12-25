import 'package:fireplace/services/android_fcm_local_notifications.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

/// Android closes a card only by the id AND the tag it was posted with. The
/// app used to look for a tag that nothing on Android writes, so the card
/// stayed after the message was read.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');

  test('the message card is closed under the name it was posted with', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final asked = <String, Map<Object?, Object?>>{};
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.arguments case final Map<Object?, Object?> arguments) {
        asked[call.method] = arguments;
      }
      return true;
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(channel, null);
    });
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    await initAndroidFcmLocalNotificationsOnMainIsolate();

    await showBoxMessageLocalNotification();
    final posted = asked['show']!;
    await closeMessageCard();

    expect(asked['cancel'], {
      'id': posted['id'],
      'tag': (posted['platformSpecifics']! as Map<Object?, Object?>)['tag'],
    });
    expect(asked['cancel']!['tag'], isNotNull);
  });
}
