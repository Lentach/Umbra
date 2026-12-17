import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/messaging/account_scope.dart';
import 'package:flutter_test/flutter_test.dart';

/// The account as a module reads it (PR 2.1-3 of the messaging refactor,
/// owner item 19): work started for an account may write only while that
/// account is still the one signed in and the shell is not disposed. Each
/// test is red under a recorded mutant (`scripts/messaging-mutants.mjs`, ids
/// P06 and S28).
void main() {
  late AccountView account;
  late void Function(int user) signIn;
  late void Function() signOut;
  late void Function() disposeShell;

  setUp(() {
    final provider = MessagingProvider();
    addTearDown(() {
      if (!provider.isDisposed) provider.dispose();
    });
    account = provider.accountForTest;
    signIn = provider.setCurrentUserId;
    signOut = provider.clearAll;
    disposeShell = provider.dispose;
  });

  test('the account signed in is live, and only it', () {
    signIn(1);
    final first = (account.userId, account.isLive(1), account.isLive(2));
    signIn(2);

    expect(first, (1, true, false));
    expect(account.userId, 2);
    expect(account.isLive(1), isFalse);
    expect(account.isLive(2), isTrue);
  });

  test('no account is live after a sign-out', () {
    signIn(1);
    signOut();

    expect(account.userId, isNull);
    expect(account.isLive(1), isFalse);
  });

  test('no account is live once the shell is disposed', () {
    signIn(1);
    disposeShell();

    expect(account.isLive(1), isFalse);
  });
}
