import '../../providers/conversation_helpers.dart' as conv_helpers;
import '../../providers/conversations_provider.dart';

/// The chat list as a messaging module reads it: which chat this device
/// holds with a person. Reads the app's [ConversationsProvider] once the
/// shell is handed one ([provider]); with none, no chat is known.
final class ChatDirectory {
  /// The chat list; null until the shell is wired.
  ConversationsProvider? provider;

  /// The id of the chat between [own] and [peer] on this device; null when
  /// there is none.
  int? conversationWith(int peer, {required int own}) => provider?.conversations
      .where((c) => conv_helpers.getOtherUserId(c, own) == peer)
      .firstOrNull
      ?.id;
}
