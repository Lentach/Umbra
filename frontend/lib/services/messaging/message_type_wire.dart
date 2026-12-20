import '../../models/message_model.dart';

/// The [MessageType] a message type string names, as an envelope, a stored
/// record, a kept send or a quote carries it: the exact upper-case name,
/// else null. `MessageModel.fromJson` parses differently (any case, text
/// when unknown).
MessageType? messageTypeOfWire(String? type) {
  switch (type) {
    case 'TEXT':
      return MessageType.text;
    case 'PING':
      return MessageType.ping;
    case 'VOICE':
      return MessageType.voice;
    case 'IMAGE':
      return MessageType.image;
    case 'GIF':
      return MessageType.gif;
    case 'FILE':
      return MessageType.file;
    case 'VIDEO':
      return MessageType.video;
    default:
      return null;
  }
}
