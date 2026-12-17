import 'package:fireplace/providers/messaging_provider.dart';
import 'package:flutter_test/flutter_test.dart';

/// `isDisposed` is what a caller that outlives the provider (the chat
/// screen's teardown-deferred `clearMessages`) checks before it touches it;
/// PR 2.1-3 moved the flag into the account scope. Red under mutant S29
/// (`scripts/messaging-mutants.mjs`).
void main() {
  test('a disposed provider says so', () {
    final provider = MessagingProvider()..setCurrentUserId(1);
    final before = provider.isDisposed;

    provider.dispose();

    expect(before, isFalse);
    expect(provider.isDisposed, isTrue);
  });
}
