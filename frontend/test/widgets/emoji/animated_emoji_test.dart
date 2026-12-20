// Animated emoji (Noto Animated Emoji, Telegram-style): a lone emoji plays
// once when it is new and again on a tap; a reaction plays when it arrives or
// its count rises; nothing plays for history or under reduce motion. The pack
// is the real shipped asset, so the six quick reactions are proven to have an
// animation under the key the app looks them up by.

import 'package:clock/clock.dart';
import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/widgets/emoji/emoji_animations.dart';
import 'package:fireplace/widgets/message/chat_message_bubble.dart';
import 'package:fireplace/widgets/message/message_context_menu_overlay.dart';
import 'package:fireplace/widgets/message/text_message_content.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lottie/lottie.dart';
import 'package:provider/provider.dart';

MessageModel _message(
  String content, {
  required String wireId,
  DateTime? createdAt,
  Map<String, List<int>> reactions = const {},
}) => MessageModel(
  id: wireId.hashCode,
  content: content,
  senderId: 2,
  senderUsername: 'bob',
  conversationId: 1,
  // `clock` is the test's fake clock: it moves with `pump`.
  createdAt: createdAt ?? clock.now(),
  deliveryStatus: MessageDeliveryStatus.read,
  wireId: wireId,
  reactions: reactions,
);

Widget _app(Widget child, {bool reduceMotion = false}) => MaterialApp(
  theme: RpgTheme.themeDataLight,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: Scaffold(
      body: MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>(create: (_) => AuthProvider()),
          ChangeNotifierProvider<MessagingProvider>(
            create: (_) => MessagingProvider(),
          ),
          ChangeNotifierProvider<SettingsProvider>(
            create: (_) => SettingsProvider(),
          ),
        ],
        child: Center(child: SizedBox(width: 360, child: child)),
      ),
    ),
  ),
);

/// Keyed by the message id, as the chat list keys its rows
/// (`screens/chat_detail/scroll.dart`): a new id is a new element.
Widget _jumbo(MessageModel message, {bool reduceMotion = false}) => _app(
  KeyedSubtree(
    key: ValueKey(message.id),
    child: TextMessageContent(
      message: message,
      isMine: false,
      textColor: Colors.black,
      isDark: false,
      maxWidth: 280,
    ),
  ),
  reduceMotion: reduceMotion,
);

/// An own send as the chat list shows it: first the optimistic row (a
/// negative id, a temp id, no wire id: `messaging_provider.send.dart`), then
/// the stored row (a new local id, the wire id, the same temp id:
/// `services/messaging/message_outbox.dart`).
MessageModel _ownSend({required bool stored}) => MessageModel(
  id: stored ? 42 : -7,
  content: '🔥',
  senderId: 1,
  senderUsername: '',
  conversationId: 1,
  createdAt: clock.now(),
  deliveryStatus: stored
      ? MessageDeliveryStatus.sent
      : MessageDeliveryStatus.sending,
  tempId: 'temp-7',
  wireId: stored ? 'send-token-7' : null,
);

Widget _chips(Map<String, List<int>> reactions) => _app(
  ReactionChipsRow(reactions: reactions, currentUserId: 1, onTap: (_, _) {}),
);

/// The lone emoji's glyph.
final Finder _glyph = find.descendant(
  of: find.byType(TextMessageContent),
  matching: find.byType(RichText),
);

/// Pumps one frame (post-frame plays start), then reports whether an
/// animation is on screen.
Future<bool> _playing(WidgetTester tester) async {
  await tester.pump();
  return find.byType(Lottie).evaluate().isNotEmpty;
}

/// Lets every running play finish.
Future<void> _finish(WidgetTester tester) =>
    tester.pump(const Duration(seconds: 6));

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await EmojiAnimations.app.load();
  });

  test('every quick reaction has an animation, with or without VS16', () {
    for (final emoji in [...kQuickReactionEmoji, '\u2764']) {
      expect(
        EmojiAnimations.app.compositionFor(emoji),
        isNotNull,
        reason: '$emoji (${EmojiAnimations.keyOf(emoji)})',
      );
    }
  });

  group('lone emoji', () {
    testWidgets('a new one plays once, and not again when shown again', (
      tester,
    ) async {
      final message = _message('🔥', wireId: 'w-new');
      await tester.pumpWidget(_jumbo(message));
      expect(await _playing(tester), isTrue);
      await _finish(tester);
      expect(await _playing(tester), isFalse, reason: 'back to the glyph');

      // Scrolled out and back in: a fresh element, the same message.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_jumbo(message));
      expect(await _playing(tester), isFalse);
    });

    testWidgets('an own send keeps playing when its row is rebuilt as the '
        'stored row, and plays once', (tester) async {
      final length = EmojiAnimations.app.compositionFor('🔥')!.duration;
      await tester.pumpWidget(_jumbo(_ownSend(stored: false)));
      expect(await _playing(tester), isTrue);
      await tester.pump(const Duration(milliseconds: 100));

      // The stored row replaces the optimistic one mid-play: a new element.
      await tester.pumpWidget(_jumbo(_ownSend(stored: true)));
      expect(await _playing(tester), isTrue, reason: 'not cut by the re-key');
      // Carried on, not started over: it ends when the first play would have.
      await tester.pump(length - const Duration(milliseconds: 80));
      expect(await _playing(tester), isFalse, reason: 'played once, not twice');

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_jumbo(_ownSend(stored: true)));
      expect(await _playing(tester), isFalse, reason: 'played once');
    });

    testWidgets('history stays still until tapped', (tester) async {
      final old = _message(
        '😂',
        wireId: 'w-old',
        createdAt: clock.now().subtract(const Duration(hours: 1)),
      );
      await tester.pumpWidget(_jumbo(old));
      expect(await _playing(tester), isFalse);

      await tester.tap(_glyph);
      expect(await _playing(tester), isTrue);
      await _finish(tester);
    });

    testWidgets('reduce motion: never plays, not even on a tap', (
      tester,
    ) async {
      await tester.pumpWidget(
        _jumbo(_message('👍', wireId: 'w-still'), reduceMotion: true),
      );
      expect(await _playing(tester), isFalse);

      await tester.tap(_glyph);
      expect(await _playing(tester), isFalse);
    });
  });

  group('reaction chips', () {
    testWidgets('play when a reaction arrives or a count rises, never for '
        'what was there on first build', (tester) async {
      await tester.pumpWidget(
        _chips(const {
          '🔥': [1],
        }),
      );
      expect(await _playing(tester), isFalse, reason: 'first build');

      await tester.pumpWidget(
        _chips(const {
          '🔥': [1],
          '👍': [2],
        }),
      );
      expect(await _playing(tester), isTrue, reason: 'a new chip');
      await _finish(tester);

      await tester.pumpWidget(
        _chips(const {
          '🔥': [1, 2],
          '👍': [2],
        }),
      );
      expect(await _playing(tester), isTrue, reason: 'a count that rose');
      await _finish(tester);

      await tester.pumpWidget(
        _chips(const {
          '🔥': [1],
          '👍': [2],
        }),
      );
      expect(await _playing(tester), isFalse, reason: 'a count that fell');
    });

    testWidgets('the first reaction on a message on screen plays', (
      tester,
    ) async {
      final message = _message(
        'hello',
        wireId: 'w-first',
        createdAt: DateTime(2026),
      );
      await tester.pumpWidget(
        _app(ChatMessageBubble(message: message, isMine: false)),
      );
      expect(await _playing(tester), isFalse);

      await tester.pumpWidget(
        _app(
          ChatMessageBubble(
            message: message.copyWith(
              reactions: const {
                '❤️': [1],
              },
            ),
            isMine: false,
          ),
        ),
      );
      expect(await _playing(tester), isTrue);
      await _finish(tester);
    });
  });
}
