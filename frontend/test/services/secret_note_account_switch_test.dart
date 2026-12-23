import 'dart:async';
import 'dart:typed_data';

import 'package:fireplace/services/media_crypto_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/messaging_shell.dart';
import '../support/native_webcrypto.dart';

/// A secret note is uploaded before the outbox knows of it, so the shell asks
/// for itself whose note it is (program §10 row 36).
///
/// It stands here and not with the other shell tests because it needs the
/// native webcrypto library, which only the services leg of CI builds.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const first = 7;
  const second = 8;
  const bob = 2;
  const chat = 10;

  for (final switched in [true, false]) {
    test(
      'a secret note that is being uploaded '
      '${switched ? 'when another account signs in is sent by nobody' : 'goes out once it is stored'}',
      () async {
        try {
          await MediaCryptoService().encrypt(Uint8List.fromList([1]));
        } on Object catch (e) {
          skipWithoutNativeWebcrypto(e);
          return;
        }
        final stored = Completer<void>();
        final requests = <Uri>[];
        // The shell makes its web client while it starts.
        final shell = await http.runWithClient(
          () => MessagingShell.start(user: first),
          () => MockClient((request) async {
            requests.add(request.url);
            await stored.future;
            return http.Response('{"token":"note"}', 201);
          }),
        );
        addTearDown(shell.dispose);
        Future<void> openBob() {
          shell.friend(bob, chat: chat);
          return shell.openChat(chat);
        }

        await openBob();
        final sending = shell.sendSecretNote('a secret', chat: chat);
        while (requests.isEmpty) {
          await shell.settle(1);
        }

        if (switched) {
          shell.signOut();
          await shell.signIn(second);
          await openBob();
        }
        stored.complete();
        await sending;
        await shell.settle();

        expect(requests.single.path, endsWith('/notes'));
        expect(shell.box.delivered, hasLength(switched ? 0 : 1));
        expect(shell.messaging.messages, hasLength(switched ? 0 : 1));
      },
    );
  }
}
