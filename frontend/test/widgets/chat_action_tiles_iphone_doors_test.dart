import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/widgets/chat_action_tiles.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:provider/provider.dart';

import '../support/chat_seed.dart';

class _Picker extends ImagePickerPlatform {
  final List<String> asked = [];

  XFile _file(String name) => XFile.fromData(Uint8List(1), path: name);

  @override
  Future<List<XFile>> getMedia({required MediaOptions options}) async {
    asked.add('photos and videos, at most ${options.limit}');
    return [_file('a.jpg'), _file('b.mov')];
  }

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    asked.add('photo, ${source.name}');
    return _file('c.jpg');
  }

  @override
  Future<XFile?> getVideo({
    required ImageSource source,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    Duration? maxDuration,
  }) async {
    asked.add('video, ${source.name}');
    return _file('d.mov');
  }
}

/// The paperclip in the native iPhone app: the sheet Android has, with the
/// iPhone's own pickers behind it.
void main() {
  // The Kotlin half that finds an old Android's gallery app; an iPhone has
  // nobody at that end.
  const galleryChannel = MethodChannel('fireplace/gallery');

  for (final (door, asks, files) in [
    ('gallery', 'photos and videos, at most 10', ['a.jpg', 'b.mov']),
    ('camera', 'photo, camera', ['c.jpg']),
    ('record-video', 'video, camera', ['d.mov']),
  ]) {
    testWidgets('the $door door asks for: $asks', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final before = ImagePickerPlatform.instance;
      final picker = _Picker();
      ImagePickerPlatform.instance = picker;
      final messenger = tester.binding.defaultBinaryMessenger;
      var kotlinAsked = false;
      messenger.setMockMethodCallHandler(galleryChannel, (_) async {
        kotlinAsked = true;
        return null;
      });
      addTearDown(() {
        ImagePickerPlatform.instance = before;
        messenger.setMockMethodCallHandler(galleryChannel, null);
      });
      final chats = ConversationsProvider()..setCurrentUserId(1);
      addTearDown(chats.dispose);
      seedConversations(chats, [
        {
          'id': 42,
          'userOne': {'id': 1, 'username': 'alice', 'tag': '0001'},
          'userTwo': {'id': 2, 'username': 'bob', 'tag': '0002'},
          'createdAt': '2026-12-23T00:00:00.000Z',
        },
      ]);
      chats.setActiveConversation(42);
      final picked = <String>[];
      int? chat;

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: chats),
            ChangeNotifierProvider(create: (_) => MessagingProvider()),
          ],
          child: MaterialApp(
            theme: RpgTheme.themeDataLight,
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: ChatActionTiles(
                conversationId: 42,
                onPickedFiles: (files, {required pickedIn}) async {
                  picked.addAll(files.map((f) => f.name));
                  chat = pickedIn;
                },
              ),
            ),
          ),
        ),
      );
      // The sheet's rows lie on glass; a debug build remarks that their ink
      // may not show. On every platform, and not what is tested here.
      final report = FlutterError.onError!;
      FlutterError.onError = (details) {
        if ('$details'.contains('ink splashes may be invisible')) return;
        report(details);
      };
      await tester.tap(find.byIcon(Icons.attach_file));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('attachment-door-file')), findsOneWidget);
      await tester.tap(find.byKey(Key('attachment-door-$door')));
      await tester.pumpAndSettle();
      FlutterError.onError = report;
      debugDefaultTargetPlatformOverride = null;

      expect(kotlinAsked, isFalse);
      expect(picker.asked, [asks]);
      expect(picked, files);
      expect(chat, 42);
    });
  }
}
