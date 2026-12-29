import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/box/box_media_fetcher.dart';
import 'package:fireplace/services/box/box_media_frame.dart';
import 'package:fireplace/services/box/box_media_store.dart';
import 'package:fireplace/services/box/box_media_url.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/media_crypto_service.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:fireplace/widgets/message/gif_message_content.dart';
import 'package:fireplace/widgets/message/image_message_content.dart';
import 'package:fireplace/widgets/message/media_gallery.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../../support/box_links.dart';
import '../../support/l10n.dart';
import '../../support/profile_photo_fakes.dart';

/// A store that counts how often a picture is asked for.
class _CountingStore extends MemoryBoxMediaStore {
  int reads = 0;

  /// Holds every answer back until it is completed.
  Completer<void>? held;

  @override
  Future<Uint8List?> get(int userId, Uint8List id) async {
    reads++;
    await held?.future;
    return super.get(userId, id);
  }
}

/// A photo or a GIF whose download broke off. The app fetches the file by
/// itself later; the row used to say "failed to load" until the chat was
/// opened again, and a tap did nothing.
void main() {
  final picture = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGA'
    'WjR9awAAAABJRU5ErkJggg==',
  );
  final id = mediaIdOf(7);
  final failed = find.text(l10n.imageFailedToLoad);
  const offline = BoxUnknown<Uint8List>(BoxUnknownReason.offline);

  late EncryptedMedia sealed;
  late _CountingStore store;
  late BoxMediaFetcher media;
  late MessagingProvider messaging;
  late int downloads;

  /// What the server answers the next download.
  late BoxResult<Uint8List> answer;

  setUp(() async {
    final crypto = TagMediaCrypto();
    sealed = await crypto.encrypt(picture);
    debugMediaCryptoOverride = crypto;
    store = _CountingStore();
    downloads = 0;
    answer = offline;
    media = BoxMediaFetcher(
      store: store,
      download: (_) async {
        downloads++;
        return answer;
      },
    );
    messaging = MessagingProvider()
      ..setCurrentUserId(1)
      ..boxLinks.wire(media: media);
  });

  tearDown(() {
    debugMediaCryptoOverride = null;
    media.dispose();
  });

  void serverHasTheFile() =>
      answer = BoxOk(frameMediaToRung(sealed.ciphertext));

  Future<void> show(
    WidgetTester tester,
    MessageType type, {
    String? otherKey,
  }) async {
    final message = MessageModel(
      id: kFirstLocalMessageId + 1,
      content: '',
      senderId: 2,
      senderUsername: 'bob',
      conversationId: 10,
      createdAt: DateTime.now(),
      messageType: type,
      mediaUrl: boxMediaUrl(id),
      mediaKey: otherKey ?? sealed.keyBase64,
      mediaIv: sealed.ivBase64,
    );
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: messaging,
        child: MaterialApp(
          theme: RpgTheme.themeDataLight,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: type == MessageType.gif
                ? GifMessageContent(message: message)
                : ImageMessageContent(message: message),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  /// What a message that arrives does: its file is fetched in the background,
  /// again 30 s after a try that failed.
  void arrive() => media.prefetch(
    1,
    boxMediaIdOf(boxMediaUrl(id))!,
    receivedAt: DateTime.now(),
  );

  for (final type in [MessageType.image, MessageType.gif]) {
    group('$type', () {
      testWidgets('appears by itself once the app has the file', (
        tester,
      ) async {
        arrive();
        await show(tester, type);
        expect(failed, findsOneWidget);
        expect(find.byType(Image), findsNothing);

        serverHasTheFile();
        await tester.pump(const Duration(seconds: 31));
        await tester.pump();

        expect(find.byType(Image), findsOneWidget);
        expect(failed, findsNothing);
      });

      testWidgets('a tap tries again at once', (tester) async {
        arrive();
        await show(tester, type);
        expect(failed, findsOneWidget);

        serverHasTheFile();
        await tester.tap(find.byIcon(Icons.refresh));
        await tester.pump();
        await tester.pump();

        expect(find.byType(Image), findsOneWidget);
        expect(failed, findsNothing);
        media.dispose();
      });

      testWidgets('a tap shows that it loads, until it did', (tester) async {
        arrive();
        await show(tester, type);
        expect(failed, findsOneWidget);

        serverHasTheFile();
        store.held = Completer();
        await tester.tap(find.byIcon(Icons.refresh));
        await tester.pump();
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(failed, findsNothing);

        store.held!.complete();
        await tester.pump();
        await tester.pump();
        expect(find.byType(Image), findsOneWidget);
        media.dispose();
      });

      testWidgets('gone from the server: tried again by a tap, never by '
          'itself', (tester) async {
        answer = const BoxRefused(BoxCode.notFound);
        arrive();
        await show(tester, type);
        final asked = downloads;
        await tester.pump(const Duration(days: 1));
        await tester.pump();
        expect(failed, findsOneWidget);
        expect(downloads, asked);

        await tester.tap(find.byIcon(Icons.refresh));
        await tester.pump(const Duration(days: 1));
        await tester.pump();
        expect(failed, findsOneWidget);
        expect(downloads, asked + 1);
      });

      testWidgets('another key: one try when the file comes, one for a tap', (
        tester,
      ) async {
        arrive();
        await show(tester, type, otherKey: base64Encode(List.filled(32, 9)));
        expect(failed, findsOneWidget);

        serverHasTheFile();
        await tester.pump(const Duration(seconds: 31));
        await tester.pump();
        final reads = store.reads;
        await tester.pump(const Duration(days: 1));
        expect(failed, findsOneWidget);
        expect(store.reads, reads);

        await tester.tap(find.byIcon(Icons.refresh));
        await tester.pump(const Duration(days: 1));
        await tester.pump();
        expect(failed, findsOneWidget);
        expect(store.reads, reads + 1);
      });
    });
  }

  testWidgets('a row that left the screen loads nothing any more', (
    tester,
  ) async {
    arrive();
    await show(tester, MessageType.image);
    await tester.pumpWidget(const SizedBox());
    final reads = store.reads;

    serverHasTheFile();
    await tester.pump(const Duration(seconds: 31));
    await tester.pump();

    // The background job's own look, and nobody else's.
    expect(store.reads, reads + 1);
    expect(tester.takeException(), isNull);
  });
}
