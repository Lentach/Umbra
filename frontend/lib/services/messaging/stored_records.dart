import '../../models/conversation_model.dart';
import '../../models/message_model.dart';
import '../encryption_service.dart' show WireKey;

/// The payload key of a box message's record holding its tick (slice (g)):
/// OUR message's `delivered` or `read`, as a peer's receipt moved it (E61f;
/// absent = sent); a PEER's `read` once this device's read receipt was
/// taken (E61d; absent = delivered).
const String kBoxTickKey = 'tick';

/// The records of the box messages this device stores (decision 14: no
/// server row will ever name one): a message written as its record, and a
/// record read back as the row it stands for. Holds nothing between calls.
abstract interface class StoredRecords {
  /// Stores [decrypted] as its record. [writtenHere]: this device just SENT
  /// it (own box message), so the record names this device as the writer,
  /// which is what lets the re-send of unconfirmed rows tell it from a
  /// sibling's sent copy. [sealedFor]: the friend's pinned identity it was
  /// sealed for (re-send invariant). Nothing is stored for a row holding a
  /// label instead of a message, nor for an empty text; a failed write is
  /// dropped, never thrown.
  Future<void> persist(
    MessageModel decrypted, {
    bool writtenHere = false,
    String? sealedFor,
  });

  /// [msg] rebuilt from a stored record's [payload]: its words, type,
  /// attachment, link preview (thumbnail re-validated), wire id, quote,
  /// reactions and edit time.
  MessageModel restore(MessageModel msg, Map<String, dynamic> payload);

  /// [wireId] scoped to the account that sent it (PR2.1; see [WireKey]);
  /// null without one. [senderId] must be authenticated: our own account
  /// for our own sends, or the sender whose pairwise session decrypted the
  /// frame.
  WireKey? wireKeyOf(int senderId, String? wireId);

  /// The row box message [id] of [conversationId] stands for, rebuilt from
  /// its [record]; [conversation] (when this device holds the chat) names
  /// the sender. Null when the record names no sender or time, or holds
  /// nothing that can be shown.
  MessageModel? rowOf(
    int id,
    int conversationId,
    Map<String, dynamic> record,
    ConversationModel? conversation,
  );

  /// Every box message this device stores for [conversationId], as the rows
  /// [rowOf] makes of them.
  Future<List<MessageModel>> rowsOf(int conversationId);
}
