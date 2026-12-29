import 'dart:convert';

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/services/box/box_media_url.dart';
import 'package:fireplace/services/media_crypto_service.dart';
import 'package:fireplace/services/messaging/unsent_files.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/widgets/media/fullscreen_image_viewer.dart';
import 'package:fireplace/widgets/message/file_message_content.dart';
import 'package:fireplace/widgets/message/gif_message_content.dart';
import 'package:fireplace/widgets/message/image_message_content.dart';
import 'package:fireplace/widgets/message/inline_video_arbiter.dart';
import 'package:fireplace/widgets/message/media_gallery.dart';
import 'package:fireplace/widgets/message/video_message_content.dart';
import 'package:fireplace/widgets/message/video_playback_session.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/l10n.dart';
import '../../support/profile_photo_fakes.dart';
import '../../support/unsent_files_fakes.dart';

class _AskedArbiter extends InlineVideoArbiter {
  _AskedArbiter() : super.forTest();

  int asked = 0;

  @override
  bool request(Object owner, VoidCallback onRevoke, {required int priority}) {
    asked++;
    return super.request(owner, onRevoke, priority: priority);
  }
}

/// An attachment of ours that is not on the box yet is shown from the file
/// this device keeps of it (#455), and nothing is asked of the network.
void main() {
  const own = 1;
  final picture = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGA'
    'WjR9awAAAABJRU5ErkJggg==',
  );

  late TagMediaCrypto crypto;
  late EncryptedMedia sealed;
  late MessagingProvider messaging;
  late List<Uri> asked;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    crypto = TagMediaCrypto();
    sealed = await crypto.encrypt(picture);
    debugMediaCryptoOverride = crypto;
    final files = MemoryUnsentFiles();
    files.held[(own, 'm1')] = sealed.ciphertext;
    debugUnsentFiles = files;
    messaging = MessagingProvider()..setCurrentUserId(own);
    asked = [];
  });

  tearDown(() {
    debugMediaCryptoOverride = null;
    debugUnsentFiles = MemoryUnsentFiles();
  });

  MessageModel row(MessageType type, {String content = ''}) => MessageModel(
    id: -1,
    content: content,
    senderId: own,
    senderUsername: '',
    conversationId: 10,
    createdAt: DateTime.now(),
    deliveryStatus: MessageDeliveryStatus.failed,
    messageType: type,
    tempId: 'm1',
    mediaUrl: unsentMediaUrl('m1'),
    mediaKey: sealed.keyBase64,
    mediaIv: sealed.ivBase64,
  );

  /// [body] with every request to the network written down in [asked].
  Future<void> offline(Future<void> Function() body) => http.runWithClient(
    body,
    () => MockClient((request) async {
      asked.add(request.url);
      return http.Response('', 404);
    }),
  );

  Future<void> show(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: messaging,
        child: MaterialApp(
          theme: RpgTheme.themeDataLight,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: child),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  testWidgets('a photo shows its picture', (tester) async {
    await offline(
      () => show(tester, ImageMessageContent(message: row(MessageType.image))),
    );
    expect(find.byType(Image), findsOneWidget);
    expect(find.text(l10n.imageFailedToLoad), findsNothing);
    expect(asked, isEmpty);
  });

  for (final (type, content) in <(MessageType, Widget Function(MessageModel))>[
    (MessageType.image, (m) => ImageMessageContent(message: m)),
    (MessageType.gif, (m) => GifMessageContent(message: m)),
  ]) {
    testWidgets('the picture of a ${type.name} does not blink when it is on the '
        'box and its address changes', (tester) async {
      final here = row(type);
      await offline(() => show(tester, content(here)));
      expect(find.byType(RawImage), findsOneWidget);

      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: messaging,
          child: MaterialApp(
            theme: RpgTheme.themeDataLight,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: content(here.copyWith(mediaUrl: boxMediaUrl('a' * 43))),
            ),
          ),
        ),
      );
      expect(find.byType(RawImage), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        tester.widget<Image>(find.byType(Image)).gaplessPlayback,
        isTrue,
        reason: 'the new bytes are decoded behind the old picture',
      );
    });
  }

  testWidgets('a file shows its name, red as it is', (tester) async {
    await show(
      tester,
      FileMessageContent(
        message: row(MessageType.file, content: 'report.pdf'),
        textColor: Colors.black,
      ),
    );
    expect(find.text('report.pdf'), findsOneWidget);
  });

  test('a video is loaded, not "still sending"', () async {
    String? loaded;
    final session = VideoPlaybackSession(
      message: row(MessageType.video),
      loadBytes: ({required url, key, iv, box}) async {
        loaded = url;
        throw StateError('no player here');
      },
    );
    addTearDown(session.dispose);
    expect(await session.load(), VideoStageError.unplayable);
    expect(loaded, unsentMediaUrl('m1'));
  });

  testWidgets('a video starts in its row', (tester) async {
    final arbiter = _AskedArbiter();
    await show(
      tester,
      ChangeNotifierProvider(
        create: (_) => SettingsProvider(),
        child: VideoMessageContent(
          message: row(MessageType.video),
          arbiter: arbiter,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(arbiter.asked, 1);
  });

  testWidgets('the picture open in full stays when its upload ends, is not '
      'loaded again, and closes when the message is deleted', (tester) async {
    final photo = row(MessageType.image);
    messaging.seedMessagesForTest(10, [photo]);
    await show(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showMediaGallery(context, message: photo),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    final loads = crypto.decrypts;

    messaging.seedMessagesForTest(10, [
      photo.copyWith(mediaUrl: boxMediaUrl('a' * 43)),
    ]);
    await tester.pumpAndSettle();
    expect(find.byType(FullscreenImageViewer), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(crypto.decrypts, loads);

    messaging.seedMessagesForTest(10, []);
    await tester.pumpAndSettle();
    expect(find.byType(FullscreenImageViewer), findsNothing);
  });
}
