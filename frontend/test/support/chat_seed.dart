import 'package:fireplace/models/conversation_model.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';

/// Installs [json] (the shape the server's `conversationsList` used to carry:
/// conversation maps with optional `unreadCount` and `lastMessage`) as the
/// provider's chat list, as a contact-store hydration would. Replaces the
/// list; a second call is a new snapshot. An `unreadCount` becomes that many
/// messages ([_unreadIds]): the badge counts ids and takes no number.
void seedConversations(
  ConversationsProvider provider,
  List<Map<String, dynamic>> json,
) {
  final unread = <int, Set<int>>{};
  final lastMessages = <int, MessageModel>{};
  final conversations = <ConversationModel>[];
  for (final m in json) {
    final conversation = ConversationModel.fromJson(m);
    conversations.add(conversation);
    final count = (m['unreadCount'] as num?)?.toInt();
    if (count != null) unread[conversation.id] = _unreadIds(count).toSet();
    final last = m['lastMessage'];
    if (last != null) {
      lastMessages[conversation.id] = MessageModel.fromJson(
        last as Map<String, dynamic>,
      );
    }
  }
  provider.debugSeed(conversations, unread: unread, lastMessages: lastMessages);
}

/// Ids no message of a test has (its own count up from 1, or from the first
/// local id), new ones at every call.
List<int> _unreadIds(int count) => [
  for (var n = 0; n < count; n++) --_lastUnreadId,
];

int _lastUnreadId = -1000000;

/// [count] messages from [senderId] arrive in chat [conversationId], which is
/// not on screen.
void arriveUnread(
  ConversationsProvider provider,
  int conversationId,
  int count, {
  int senderId = 2,
}) {
  for (final id in _unreadIds(count)) {
    provider.countUnread(
      MessageModel(
        id: id,
        content: 'unread',
        senderId: senderId,
        senderUsername: 'peer',
        conversationId: conversationId,
        createdAt: DateTime.utc(2026),
      ),
    );
  }
}
