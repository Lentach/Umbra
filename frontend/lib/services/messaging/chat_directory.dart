import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../models/conversation_model.dart';
import '../../models/message_model.dart';
import '../../providers/conversation_helpers.dart' as conv_helpers;
import '../../providers/conversations_provider.dart';
import '../contacts/contact_record.dart' show BoxPin;
import '../contacts/contact_store.dart';

/// The chat list as a messaging module reads it: which chat this device
/// holds with a person, with whom a chat is, the chat itself, the chat on
/// screen and whether the app is; and what a module writes there: a chat's
/// last message, its E2E pin, that something arrived in it, and that a held
/// frame was announced (kept with the frame's journal row). A port: the module
/// never reaches the provider behind it.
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

  /// Chat [conversationId] shows no last message in the list while the newest
  /// one left is looked up in the records; the question to answer with
  /// [offerLastMessage]. Null while no chat list is wired.
  Object? seekLastMessage(int conversationId);

  /// The answer to [question]: [message] is the newest one left in chat
  /// [conversationId], null when none is. It changes nothing when the list
  /// heard anything else of that chat meanwhile (a message, a cleared chat, a
  /// sign-out).
  void offerLastMessage(
    Object question,
    int conversationId,
    MessageModel? message,
  );

  /// The E2E pin of chat [conversationId] (item 4, E19f), an unpin included;
  /// null when it was never written.
  BoxPin? boxPinOf(int conversationId);

  /// [pin] is the E2E pin of chat [conversationId] from now on, showing
  /// [shown]; the caller decided that it wins ([BoxPin.supersedes]).
  void applyBoxPin(int conversationId, BoxPin pin, {MessageModel? shown});

  /// The countdown of [row] started. Where a chat's pin shows this message,
  /// what it shows runs out with it.
  void pinnedRowStarted(MessageModel row);

  /// Whether the person muted chat [conversationId].
  bool isMuted(int conversationId);

  /// A frame of chat [conversationId] that is held unread arrived at
  /// [receivedAt]: the chat moves in the list, forward only.
  void noteHeldArrival(int conversationId, DateTime receivedAt);

  /// The one announcement of held frame [localId] (decision 161): true for the
  /// call that marked its journal row, false when it is not to be announced
  /// (again). Null while the account's contact store is not there.
  Future<bool>? claimHeldAnnouncement(int localId);

  /// Something arrived in chat [conversationId]: it shows again if it was
  /// deleted on this device (owner decision 52).
  void revealChat(int conversationId);

  /// The held frame [localId] of chat [conversationId] was told to the person
  /// (decision 161): it counts in the chat's badge, once, until the app is
  /// finished with it or the chat is opened.
  void countHeldUnread(int conversationId, int localId);

  /// Chat [conversationId] is on screen: the frames held for it were seen, so
  /// a restart counts them no more. Kept with each frame's journal row.
  void markHeldSeen(int conversationId);

  /// Message [localId] is gone, read or not: its chat's badge counts it no
  /// longer, and an edit of it is over.
  void messageGone(int localId);

  /// Something arrived in chat [conversationId] while the page is hidden: the
  /// web page asks for its card (decision 76). Nothing while it is visible.
  void postHiddenArrivalCard(int conversationId);

  /// Chat [conversationId] as this device holds it; null when it holds none.
  ConversationModel? chat(int conversationId);

  /// [count] local message ids in one block from the box's allocator (E64f):
  /// the first of them. Null while no chat list or contact store is there, or
  /// when the store could not hand them out.
  Future<int?>? allocateLocalIds(int count);

  /// Each of [rows] (chat id → a message) becomes its chat's last message
  /// unless the one held is as new or newer.
  void applyNewerLastMessages(Map<int, MessageModel> rows);

  /// The stored peer messages [rows] were not shown here yet (decision 73):
  /// each one not counted yet adds to its chat's badge.
  void seedUnread(Iterable<MessageModel> rows);

  /// The peer message [message] arrived in a chat that is not on screen: one
  /// more on its badge. One counted while its frame was held counts on.
  void countUnread(MessageModel message);

  /// The id of the chat between [own] and [peer] on this device; null when
  /// there is none.
  int? conversationWith(int peer, {required int own});

  /// The other party of chat [conversationId] of account [own]; null when
  /// this device holds no such chat.
  int? peerOf(int conversationId, {required int own});

  /// The chat with [peer] has the timer [seconds] (null = off), set at [at]:
  /// kept unless the one held is as new or newer. Null while no chat list is
  /// wired.
  Future<void>? applyTimer(int peer, int? seconds, DateTime at);

  /// A friendship began: the chat list takes the store's chats again.
  void refreshChats();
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
  Object? seekLastMessage(int conversationId) =>
      provider?.seekLastMessage(conversationId);

  @override
  void offerLastMessage(
    Object question,
    int conversationId,
    MessageModel? message,
  ) => provider?.offerLastMessage(question, conversationId, message);

  @override
  BoxPin? boxPinOf(int conversationId) => provider?.boxPinOf(conversationId);

  @override
  void applyBoxPin(int conversationId, BoxPin pin, {MessageModel? shown}) =>
      provider?.applyBoxPin(conversationId, pin, shown: shown);

  @override
  void pinnedRowStarted(MessageModel row) => provider?.pinnedRowStarted(row);

  @override
  bool isMuted(int conversationId) =>
      provider?.isChatMuted(conversationId) ?? false;

  @override
  void noteHeldArrival(int conversationId, DateTime receivedAt) =>
      provider?.noteHeldArrival(conversationId, receivedAt);

  @override
  Future<bool>? claimHeldAnnouncement(int localId) =>
      provider?.contactStore?.claimHeldAnnouncement(localId);

  @override
  void revealChat(int conversationId) => provider?.revealChat(conversationId);

  @override
  void countHeldUnread(int conversationId, int localId) =>
      provider?.countHeldUnread(conversationId, localId);

  @override
  void markHeldSeen(int conversationId) =>
      provider?.markHeldSeen(conversationId);

  @override
  void messageGone(int localId) => provider?.messageGone(localId);

  @override
  void postHiddenArrivalCard(int conversationId) =>
      provider?.postHiddenArrivalCard(conversationId);

  @override
  ConversationModel? chat(int conversationId) =>
      provider?.conversations.where((c) => c.id == conversationId).firstOrNull;

  @override
  Future<int?>? allocateLocalIds(int count) =>
      provider?.contactStore?.allocateLocalIds(count);

  @override
  void applyNewerLastMessages(Map<int, MessageModel> rows) =>
      provider?.applyNewerLastMessages(rows);

  @override
  void seedUnread(Iterable<MessageModel> rows) => provider?.seedUnread(rows);

  @override
  void countUnread(MessageModel message) => provider?.countUnread(message);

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

  @override
  Future<void>? applyTimer(int peer, int? seconds, DateTime at) =>
      provider?.applyLocalChatTimer(peer, seconds, at);

  @override
  void refreshChats() => provider?.refreshChats();
}
