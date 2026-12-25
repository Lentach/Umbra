import '../../models/message_model.dart';

/// An edit: its message, and the words that stand for it in the composer.
typedef _Edit = ({MessageModel message, String words});

/// What stands typed and not sent in the composer of each chat: the chat's own
/// text and, in front of it, the words of the edit that runs there. It is there
/// again when the chat is. In memory only, and of this account only (a chat has
/// the same id in every account).
///
/// An edit never outlives its message ([messagesGone]): its words are a copy of
/// a text that has to be gone then.
class ComposerTexts {
  /// Each chat's own text.
  final Map<int, String> _own = {};

  /// The edit that runs in a chat, one at most.
  final Map<int, _Edit> _running = {};

  /// The last edit sent from a chat, for as long as nobody answered it and the
  /// person typed nothing there since.
  final Map<int, _Edit> _sent = {};

  /// What the composer of [chat] shows.
  String of(int chat) => _running[chat]?.words ?? _own[chat] ?? '';

  /// The message that is edited in [chat].
  MessageModel? editedIn(int chat) => _running[chat]?.message;

  /// The person typed: the composer of [chat] holds [text] now.
  void keep(int chat, String text) {
    _sent.remove(chat);
    final edit = _running[chat];
    if (edit != null) {
      _running[chat] = (message: edit.message, words: text);
    } else if (text.isEmpty) {
      _own.remove(chat);
    } else {
      _own[chat] = text;
    }
  }

  /// [text] was taken out of [chat]'s own text for a send that did not happen:
  /// it stands there again, before what was typed since.
  void giveBack(int chat, String text) {
    final since = _own[chat];
    _own[chat] = since == null ? text : '$text\n$since';
  }

  /// [message] is edited in its chat from now on, in the place of any other
  /// one. The one that runs already keeps its words. Whether it is another.
  bool beginEdit(MessageModel message) {
    final chat = message.conversationId;
    if (_running[chat]?.message.id == message.id) return false;
    _sent.remove(chat);
    _running[chat] = (message: message, words: message.content);
    return true;
  }

  /// The person gave the edit in [chat] up. Whether one ran.
  bool endEdit(int chat) => _running.remove(chat) != null;

  /// The edit that runs in the chat of [row] is on its way; [row] is its
  /// message as it was before.
  void editSent(MessageModel row) {
    final edit = _running.remove(row.conversationId);
    if (edit == null) return;
    _sent[row.conversationId] = (message: row, words: edit.words);
  }

  /// The edit of [row] ([editSent]) is over. One that nobody took runs again
  /// with its words, to be tried again, unless the person typed there since or
  /// began another. Whether it does.
  bool editSettled(MessageModel row, {required bool saved}) {
    final chat = row.conversationId;
    final edit = _sent[chat];
    if (edit == null || !identical(edit.message, row)) return false;
    _sent.remove(chat);
    if (!saved) _running[chat] = edit;
    return !saved;
  }

  /// The messages that are [gone] are edited no more. Whether one was.
  bool messagesGone(bool Function(MessageModel message) gone) {
    _sent.removeWhere((_, edit) => gone(edit.message));
    final before = _running.length;
    _running.removeWhere((_, edit) => gone(edit.message));
    return _running.length != before;
  }

  /// The chat [chat] is cleared or gone. Whether something stood in it.
  bool drop(int chat) {
    _sent.remove(chat);
    final own = _own.remove(chat);
    return _running.remove(chat) != null || own != null;
  }

  void clear() {
    _own.clear();
    _running.clear();
    _sent.clear();
  }
}
