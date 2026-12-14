import 'dart:async';

import 'package:fireplace/utils/gone_account_teardown.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('tearDownGoneAccount', () {
    test('starts the retire before the disconnect and ends it before the '
        'wipe: the wipe destroys the keys the delete signs with', () async {
      final log = <String>[];
      final retire = Completer<void>();
      final done = tearDownGoneAccount(
        retireQueues: () {
          log.add('retire-start');
          return retire.future.whenComplete(() => log.add('retire-end'));
        },
        disconnect: () => log.add('disconnect'),
        wipeKeys: () async => log.add('wipe'),
      );
      await pumpEventQueue();
      expect(log, ['retire-start', 'disconnect']);

      retire.complete();
      await done;
      expect(log, ['retire-start', 'disconnect', 'retire-end', 'wipe']);
    });

    test('a retire that throws never keeps the keys', () async {
      final log = <String>[];
      await tearDownGoneAccount(
        retireQueues: () => throw StateError('box unreachable'),
        disconnect: () => log.add('disconnect'),
        wipeKeys: () async => log.add('wipe'),
      );
      expect(log, ['disconnect', 'wipe']);
    });

    test('a retire that never answers is cut at the budget, abandoned, and '
        'the wipe still runs after it', () async {
      final log = <String>[];
      await tearDownGoneAccount(
        retireQueues: () => Completer<void>().future,
        disconnect: () => log.add('disconnect'),
        abandonRetire: () => log.add('abandon'),
        wipeKeys: () async => log.add('wipe'),
        budget: const Duration(milliseconds: 20),
      );
      expect(log, ['disconnect', 'abandon', 'wipe']);
    });

    test('a retire that ends within the budget is not abandoned', () async {
      final log = <String>[];
      await tearDownGoneAccount(
        retireQueues: () async => log.add('retired'),
        disconnect: () => log.add('disconnect'),
        abandonRetire: () => log.add('abandon'),
        wipeKeys: () async => log.add('wipe'),
      );
      expect(log, ['retired', 'disconnect', 'wipe']);
    });
  });
}
