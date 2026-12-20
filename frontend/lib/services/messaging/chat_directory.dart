import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../models/conversation_model.dart';
import '../../providers/conversation_helpers.dart' as conv_helpers;
import '../../providers/conversations_provider.dart';

/// The chat list as a messaging module reads it: which chat this device
/// holds with a person, with whom a chat is, the chat itself and the chat on
/// screen. A port: the module never reaches the provider behind it.
abstract interface class ChatDirectory {
  /// The chat on screen as the chat list names it; null when none is.
  int? get activeConversationId;

  /// Chat [conversationId] as this device holds it; null when it holds none.
  ConversationModel? chat(int conversationId);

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

  /// Stands for the chat list's active chat when set: only tests set it
  /// (`MessagingProvider.setActiveConversationIdForTest`).
  @visibleForTesting
  int? activeConversationIdOverride;

  @override
  int? get activeConversationId =>
      activeConversationIdOverride ?? provider?.activeConversationId;

  @override
  ConversationModel? chat(int conversationId) =>
      provider?.conversations.where((c) => c.id == conversationId).firstOrNull;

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
