import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';

import '../support/messaging_shell.dart';

/// A photo whose bytes are read once [read] completes.
class _SlowPhoto extends XFile {
  _SlowPhoto(this.read) : super.fromData(Uint8List(0), name: 'a.jpg');

  final Future<void> read;

  @override
  Future<Uint8List> readAsBytes() async {
    await read;
    return Uint8List.fromList([1, 2, 3]);
  }
}

/// Program §10 row 34: what one account began and is still running when another
/// one signed in on this device. Both accounts know Bob and have the chat with
/// him open, the worst case: the next account could send all of it.
///
/// A sign-out ends every wait on the box and on the account socket at once. It
/// does not end a plain web request (the page behind a link, a GIF's host) or
/// the read of a file.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const first = 7;
  const second = 8;
  const bob = 2;
  const chat = 10;

  late MessagingShell shell;

  Future<void> signIn(int user) async {
    await shell.signIn(user);
    shell.friend(bob, chat: chat);
    await shell.openChat(chat);
  }

  setUp(() async {
    shell = await MessagingShell.start(user: first);
    await signIn(first);
  });

  tearDown(() => shell.dispose());

  /// Sends that wait for something a sign-out does not end: each starts its
  /// send, which goes on once [answer] completes.
  final waiting = <String, void Function(Completer<void> answer)>{
    'a text whose link is being looked at': (answer) {
      shell
        ..previewHold = answer
        ..sendTextWithPreview('look https://example.com/page');
    },
    'a GIF that is still coming from its host': (answer) => http.runWithClient(
      () => shell.messaging.sendGif('https://giphy.test/a.gif', bob),
      () => MockClient((_) async {
        await answer.future;
        return http.Response.bytes([1, 2, 3], 200);
      }),
    ),
    'a photo whose file is still being read': (answer) => shell.messaging
        .sendImageMessage(_SlowPhoto(answer.future), bob)
        .ignore(),
  };

  for (final MapEntry(key: what, value: send) in waiting.entries) {
    group('$what,', () {
      late Completer<void> answer;

      setUp(() async {
        answer = Completer<void>();
        send(answer);
        await shell.settle();
        expect(shell.encryption.encryptCalls, isEmpty, reason: 'it waits');
        shell.signOut();
      });

      Future<void> answered() async {
        answer.complete();
        await shell.settle();
      }

      test('does not go out from the account that signed in after its '
          'own', () async {
        await signIn(second);
        await answered();

        expect(shell.encryption.encryptCalls, isEmpty, reason: 'sealed');
        expect(shell.box.uploads, isEmpty, reason: 'uploaded');
        expect(shell.box.delivered, isEmpty, reason: 'sent');
        expect(shell.messaging.messages, isEmpty, reason: 'shown');
      });

      test('is dropped while nobody is signed in: the next account finds no '
          'trace of it', () async {
        await answered();
        await signIn(second);
        await shell.settle();

        expect(shell.encryption.encryptCalls, isEmpty, reason: 'sealed');
        expect(shell.box.delivered, isEmpty, reason: 'sent');
        expect(shell.messaging.messages, isEmpty, reason: 'shown');
      });

      test('goes out once when its own account came back before the '
          'answer', () async {
        await signIn(first);
        await answered();

        expect(shell.encryption.encryptCalls, [(bob, 1)]);
        expect(shell.box.delivered, hasLength(1));
      });
    });
  }
}
