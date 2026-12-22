import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../models/conversation_model.dart';
import '../../models/message_model.dart';
import '../../providers/conversation_helpers.dart' as conv_helpers;
import '../../providers/conversations_provider.dart';
import '../contacts/contact_record.dart' show BoxPin;

/// The chat list as a messaging module reads it: which chat this device
/// holds with a person, with whom a chat is, the chat itself, the chat on
/// screen and whether the app is; and the two writes a module makes, a chat's
/// last message and its E2E pin. A port: the module never reaches the
/// provider behind it.
abstract interface class ChatDirectory {
  /// Whether the chat list is wired yet; until it is, no chat is known and
  /// nothing is written.
  bool get isWired;

  /// The chat on screen as the chat list names it; null when none is.
  int? get activeConversationId;

  /// Whether the person can see the app now (in the foreground, not behind the
  /// passcode lock); null while the chat list is not wired, which counts as
  /// visible: only a false answer holds anything back.
  bool? get isClientVisible;

  /// Every chat this device holds, as the chat list holds them (unsorted).
  List<ConversationModel> get all;

  /// The last message of chat [conversationId] in the list; null when it
  /// shows none.
  MessageModel? lastMessage(int conversationId);

  /// [message] is the last message of chat [conversationId] in the list;
  /// null: it shows none.
  void updateLastMessage(int conversationId, MessageModel? message);

  /// The E2E pin of chat [conversationId] (item 4, E19f), an unpin included;
  /// null when it was never written.
  BoxPin? boxPinOf(int conversationId);

  /// [pin] is the E2E pin of chat [conversationId] from now on, showing
  /// [shown]; the caller decided that it wins ([BoxPin.supersedes]).
  void applyBoxPin(int conversationId, BoxPin pin, {MessageModel? shown});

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
  bool get isWired => provider != null;

  @override
  int? get activeConversationId =>
      activeConversationIdOverride ?? provider?.activeConversationId;

  @override
  bool? get isClientVisible => provider?.isClientVisible;

  @override
  List<ConversationModel> get all => provider?.conversations ?? const [];

  @override
  MessageModel? lastMessage(int conversationId) =>
      provider?.lastMessages[conversationId];

  @override
  void updateLastMessage(int conversationId, MessageModel? message) =>
      provider?.updateLastMessage(conversationId, message);

  @override
  BoxPin? boxPinOf(int conversationId) => provider?.boxPinOf(conversationId);

  @override
  void applyBoxPin(int conversationId, BoxPin pin, {MessageModel? shown}) =>
      provider?.applyBoxPin(conversationId, pin, shown: shown);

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
