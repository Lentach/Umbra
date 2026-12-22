import 'dart:async';

import 'package:fireplace/services/messaging/read_chains.dart';
import 'package:flutter_test/flutter_test.dart';

/// The read chains' rules (PR 2.4-3 of the messaging refactor, release-4
/// design §3): the order of the reads of one sender, and which session a read
/// belongs to, so that none that outlived a sign-out writes into the account
/// signed in now. Each test is red under a recorded mutant
/// (`scripts/messaging-mutants.mjs`, ids CH).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const carol = 3;

  late ReadChains chains;

  /// What ran, in order.
  late List<String> log;

  Future<void> settle() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  setUp(() {
    chains = ZonedReadChains();
    log = [];
  });

  /// A read of [sender] called [name] that ends when [until] does.
  Future<String> read(int sender, String name, {Completer<void>? until}) =>
      chains.run(sender, () async {
        log.add('$name starts');
        await until?.future;
        log.add('$name ends${chains.stale ? ', stale' : ''}');
        return name;
      });

  test('the reads of one sender run one at a time in the order they were '
      "queued, and another sender's does not wait for them", () async {
    final first = Completer<void>();
    final answers = [
      read(bob, 'bob 1', until: first),
      read(bob, 'bob 2'),
      read(carol, 'carol'),
    ];
    await settle();
    expect(log, ['bob 1 starts', 'carol starts', 'carol ends']);

    first.complete();

    expect(await Future.wait(answers), ['bob 1', 'bob 2', 'carol']);
    expect(log.skip(3), ['bob 1 ends', 'bob 2 starts', 'bob 2 ends']);
  });

  test('a read that threw tells its caller and blocks nobody', () async {
    final failing = chains.run<void>(bob, () async => throw StateError('no'));
    final next = read(bob, 'next');

    await expectLater(failing, throwsStateError);
    expect(await next, 'next');
  });

  for (final kind in ReadReset.values) {
    test('a read queued before a ${kind.name} reset is stale, one queued after '
        'it is not, nor is anything outside a read', () async {
      final running = Completer<void>();
      final answers = [
        read(bob, 'running', until: running),
        read(bob, 'waiting'),
      ];
      await settle();
      chains.reset(kind);
      answers.add(read(carol, 'later'));
      expect(chains.stale, isFalse);
      await settle();

      running.complete();
      await Future.wait(answers);

      expect(log.where((line) => line.contains('ends')), [
        'later ends',
        'running ends, stale',
        'waiting ends, stale',
      ]);
    });
  }

  group('a step of a read', () {
    /// What a read of Bob is told of its [step], [before] it and [during] it.
    Future<String> told(
      Future<String> Function() step, {
      void Function()? before,
      void Function()? during,
    }) async {
      final gate = Completer<void>();
      final read = chains.run(bob, () async {
        before?.call();
        return chains.step(() async {
          log.add('step starts');
          await gate.future;
          return step();
        });
      });
      await settle();
      during?.call();
      gate.complete();
      return switch (await read) {
        StepDone(:final value) => 'done: $value',
        StepFailed(:final error) => 'failed: $error',
        ReadOutlived() => 'outlived',
      };
    }

    Future<String> opens() async => 'text';
    Future<String> fails() async => throw const FormatException('no');

    test('is told its answer and its error', () async {
      expect(await told(opens), 'done: text');
      expect(await told(fails), 'failed: FormatException: no');
    });

    for (final kind in ReadReset.values) {
      test('that a ${kind.name} reset overtook has outlived its session, '
          'whatever it came to', () async {
        void end() => chains.reset(kind);

        expect(await told(opens, during: end), 'outlived');
        expect(await told(fails, during: end), 'outlived');
      });

      test('is not begun after a ${kind.name} reset', () async {
        expect(
          await told(opens, before: () => chains.reset(kind)),
          'outlived',
        );
        expect(log, isEmpty);
      });
    }
  });

  test('after a sign-out a read waits for none queued before it, after a '
      'fresh connect it still does', () async {
    for (final (kind, waits) in [
      (ReadReset.freshConnect, true),
      (ReadReset.signOut, false),
    ]) {
      log.clear();
      final old = Completer<void>();
      final answers = [read(bob, 'old', until: old)];
      await settle();
      chains.reset(kind);
      answers.add(read(bob, 'new'));
      await settle();

      expect(log.contains('new starts'), !waits, reason: kind.name);
      old.complete();
      await Future.wait(answers);
    }
  });
}
