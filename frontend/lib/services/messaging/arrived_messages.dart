import '../../models/message_model.dart';
import '../../utils/e2e_envelope.dart';

/// What a box frame that was read becomes: the row its envelope makes, the
/// copy already held or destroyed here, the record proven on disk, the row
/// shown and what showing it starts.
abstract interface class ArrivedMessages {
  /// [msg] carrying what the decrypted envelope [parsed] says. The sender's
  /// word about its device list is heard here too.
  MessageModel fromEnvelope(MessageModel msg, E2eEnvelopeFields parsed);

  /// [row] with what only a box message carries: its own timer and a reply's
  /// quote.
  Future<MessageModel> withExtras(MessageModel row, E2eEnvelopeFields parsed);

  /// Stores and shows [decrypted] unless it is a copy already held, one
  /// destroyed here, or empty. True when finished with it. [relay] runs once
  /// it is shown here for the first time, never for a duplicate.
  Future<bool> consume(
    MessageModel decrypted, {
    required DateTime receivedAt,
    void Function()? relay,
  });

  /// Stores [msg]'s record and shows it unless [alreadyShown]. True only once
  /// the record is proven on disk; until then the row is held for the next
  /// offer, which stores it alone.
  Future<bool> store(
    MessageModel msg, {
    required bool alreadyShown,
    required DateTime receivedAt,
  });

  /// Shows [msg] in its chat: the row, the chat list, what tells the person.
  void show(MessageModel msg);
}
