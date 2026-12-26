import 'package:fireplace/models/message_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a stored quote names no row of this process by an old unsent id '
      '(#479)', () {
    // An unsent row counts from -1 again at every start: the id would name
    // whatever message is written first today.
    ReplyToPreview stored(int id) => ReplyToPreview.fromJson(
      ReplyToPreview(
        id: id,
        content: 'words',
        senderUsername: 'alice',
        messageType: MessageType.text,
        wireId: 'wire-1',
      ).toJson(),
    );
    expect(stored(-1).id, 0);
    expect(stored(-1).content, 'words');
    expect(stored(41).id, 41);
  });
}
