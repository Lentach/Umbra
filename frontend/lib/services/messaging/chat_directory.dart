import '../../providers/conversation_helpers.dart' as conv_helpers;
import '../../providers/conversations_provider.dart';

/// The chat list as a messaging module reads it: which chat this device
/// holds with a person, and with whom a chat is. A port: the module never
/// reaches the provider behind it.
abstract interface class ChatDirectory {
  /// The id of the chat between [own] and [peer] on this device; null when
  /// there is none.
  int? conversationWith(int peer, {required int own});

  /// The other party of chat [conversationId] of account [own]; null when
  /// this device holds no such chat.
  int? peerOf(int conversationId, {required int own});
}

/// [ChatDirectory] over the app's [ConversationsProvider], once the shell is
/// handed one ([provider]); with none, no chat is known. The shell holds the
/// provider here and nowhere else.
final class ConversationsChatDirectory implements ChatDirectory {
  /// The chat list; null until the shell is wired.
  ConversationsProvider? provider;

  @override
  int? conversationWith(int peer, {required int own}) => provider?.conversations
      .where((c) => conv_helpers.getOtherUserId(c, own) == peer)
      .firstOrNull
      ?.id;

  @override
  int? peerOf(int conversationId, {required int own}) {
    final c = provider?.getConversationById(conversationId);
    return c == null ? null : conv_helpers.getOtherUserId(c, own);
  }
}
