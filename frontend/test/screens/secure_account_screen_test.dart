import 'dart:async';

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/screens/recovery_key_screen.dart';
import 'package:fireplace/screens/secure_account_screen.dart';
import 'package:fireplace/services/device_link/identity_backup.dart';
import 'package:fireplace/services/device_link/link_ceremony_controller.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/recovery_phrase.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/utils/account_lock_arming.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/l10n.dart' as support;
import '../support/lock_server.dart';
import '../support/passcode_fakes.dart';

/// Lock by default (0.2.114), items 5 + 6: the "Zabezpiecz konto" screen of an
/// existing, not-locked account. The sequences themselves (H1-H3, the stored
/// copy that holds other keys, a failed fetch) are pinned in
/// `test/utils/keep_words_arming_test.dart` and `account_lock_arming_test.dart`;
/// here the screen's choices and what it shows.
class _FakeAuthProvider extends AuthProvider {
  @override
  UserModel? get currentUser =>
      UserModel(id: 9, username: 'Marta', tag: '0009');

  @override
  String? get token => 'test-token';
}

class _FakeConnection extends ConnectionProvider {
  _FakeConnection(this.server);

  final FakeLockServer server;
  final List<String> emitted = [];
  ProvisioningEventSink? sink;

  @override
  int? get currentUserId => 9;

  @override
  void registerProvisioningSink(ProvisioningEventSink s) {
    sink = s;
    server.controller = s as LinkCeremonyController;
  }

  @override
  void unregisterProvisioningSink(ProvisioningEventSink s) => sink = null;

  @override
  void emit(String event, dynamic data) {
    emitted.add(event);
    server.fromController(event, data);
  }
}

void main() {
  const userId = 9;
  final words = RecoveryPhrase.generate();
  final phrase = RecoveryPhrase.normalize(words.join(' '));

  late EncryptionService service;
  late EncryptionProvider encryption;
  late SettingsProvider settings;
  late _FakeConnection connection;
  late IdentityBackupCodec codec;
  late Map<String, dynamic> backupAnswer;
  late FakeLockServer server;
  late List<String> encEvents;
  final results = <bool?>[];

  setUp(() {
    resetAccountLockLatch();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    results.clear();
  });
  tearDown(resetAccountLockLatch);

  Future<void> pump(
    WidgetTester tester, {
    Map<String, dynamic> status = const {},
    String? sealedUnder,
    String? sealedIdentity,
  }) async {
    codec = IdentityBackupCodec(
      kdf: FakePasscodeKdf(),
      sealer: FakeContentSealer(),
    );
    service = EncryptionService();
    await service.initialize(
      userId,
      checkServerIdentity: () async =>
          const ServerIdentityGuard(exists: false),
    );
    encryption = EncryptionProvider(service: service)..markE2EInitialized();
    encEvents = [];
    backupAnswer = const {'exists': false};
    if (sealedUnder != null) {
      final own = await service.exportIdentityForBackup();
      final sealed = await codec.seal(
        IdentityBackupPayload(
          userId: userId,
          identity: sealedIdentity ?? own.identity,
          dak: null,
        ),
        sealedUnder,
      );
      backupAnswer = {'exists': true, ...sealed.toWire()};
    }
    server = FakeLockServer(userId: userId)
      ..encryption = encryption
      ..statusExtras = {
        for (final e in status.entries)
          if (e.key != 'linkingEnabled') e.key: e.value,
      };
    encryption.setEmitCallback((event, data) {
      if (event != 'getIdentityBackup' && event != 'setRecoveryKey') {
        server.fromEncryption(event, data);
        return;
      }
      encEvents.add(event);
      if (event == 'getIdentityBackup') {
        scheduleMicrotask(() => encryption.onIdentityBackup(backupAnswer));
      }
      if (event == 'setRecoveryKey') {
        scheduleMicrotask(
          () => encryption.onRecoveryKeySet(const {'success': true}),
        );
      }
    });
    connection = _FakeConnection(server);
    encryption
      ..onOwnKeyBundleStatus({
        'exists': true,
        'linkingEnabled': false,
        ...status,
      })
      ..onKeyBundleUploaded(const {'success': true});
    settings = SettingsProvider(initialThemePreference: 'light');
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>(
            create: (_) => _FakeAuthProvider(),
          ),
          ChangeNotifierProvider<ConnectionProvider>.value(value: connection),
          ChangeNotifierProvider<EncryptionProvider>.value(value: encryption),
          ChangeNotifierProvider<SettingsProvider>.value(value: settings),
        ],
        child: MaterialApp(
          theme: RpgTheme.themeDataLight,
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open'),
                  onPressed: () async {
                    final locked = await Navigator.of(context).push<bool>(
                      MaterialPageRoute(
                        builder: (_) => SecureAccountScreen(codec: codec),
                      ),
                    );
                    results.add(locked);
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open')));
    await tester.pumpAndSettle();
  }

  const haveWords = Key('secure-account-have-words');
  const newWords = Key('secure-account-new-words');
  const start = Key('secure-account-start');
  const field = Key('secure-account-words-field');
  const submit = Key('secure-account-keep-submit');

  // The busy spinner animates for ever while a dialog waits, so
  // `pumpAndSettle` would time out: a fixed run of short frames instead.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> typeAndKeep(WidgetTester tester, String typed) async {
    await tester.tap(find.byKey(haveWords));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(field), typed);
    await tester.tap(find.byKey(submit));
    await settle(tester);
  }

  /// A real identity record of ANOTHER install: parseable, so the copy that
  /// holds it is compared and found to hold OLDER keys.
  Future<String> otherIdentity() async {
    final other = EncryptionService();
    await other.initialize(
      77,
      checkServerIdentity: () async =>
          const ServerIdentityGuard(exists: false),
    );
    return (await other.exportIdentityForBackup()).identity;
  }

  testWidgets('an account with no words: two sentences and ONE way forward',
      (tester) async {
    await pump(tester, status: {'hasRecoveryPhrase': false});

    expect(find.text(support.l10n.secureAccountBody), findsOneWidget);
    expect(find.byKey(start), findsOneWidget);
    expect(find.byKey(haveWords), findsNothing);
    expect(find.byKey(newWords), findsNothing);
    expect(find.byKey(const Key('secure-account-replaces-existing')),
        findsNothing);
  });

  testWidgets('an account with words and a stored copy: type them, or take '
      'new ones with the "old words stop working" warning', (tester) async {
    await pump(
      tester,
      status: {'hasRecoveryPhrase': true, 'hasIdentityBackup': true},
      sealedUnder: phrase,
    );

    expect(find.byKey(haveWords), findsOneWidget);
    expect(find.byKey(newWords), findsOneWidget);
    expect(find.text(support.l10n.recoveryKeyReplacesExisting), findsOneWidget);
    expect(find.byKey(start), findsNothing);
  });

  testWidgets('legacy: words with no copy anyone can open get ONLY new words',
      (tester) async {
    await pump(
      tester,
      status: {
        'hasRecoveryPhrase': true,
        'hasIdentityBackup': false,
        'recoveryKeyLegacy': true,
      },
    );

    expect(find.byKey(haveWords), findsNothing);
    expect(find.byKey(newWords), findsOneWidget);
  });

  testWidgets('a phrase whose verifier has no sealed copy: only new words',
      (tester) async {
    await pump(
      tester,
      status: {'hasRecoveryPhrase': true, 'hasIdentityBackup': false},
    );
    expect(find.byKey(haveWords), findsNothing);
    expect(find.byKey(newWords), findsOneWidget);
  });

  testWidgets('"Później" postpones the offer and leaves; nothing is sent',
      (tester) async {
    await pump(tester, status: {'hasRecoveryPhrase': false});
    expect(settings.lockOfferPostponedAt, isNull);

    await tester.tap(find.byKey(const Key('secure-account-later')));
    await tester.pumpAndSettle();

    expect(find.byType(SecureAccountScreen), findsNothing);
    expect(results, [false]);
    expect(settings.lockOfferPostponedAt, isNotNull);
    expect(encEvents, isEmpty);
    expect(connection.emitted, isEmpty);
  });

  testWidgets('new words open the words screen (with the replace warning when '
      'words exist)', (tester) async {
    await pump(
      tester,
      status: {'hasRecoveryPhrase': true, 'hasIdentityBackup': true},
      sealedUnder: phrase,
    );

    await tester.tap(find.byKey(newWords));
    await tester.pumpAndSettle();

    expect(find.byType(RecoveryKeyScreen), findsOneWidget);
    expect(find.byKey(const Key('recovery-key-replaces-existing')),
        findsOneWidget);
    expect(encEvents, isEmpty, reason: 'nothing is sent before the confirm');
  });

  testWidgets('keep my words, right: the account ends locked and the screen '
      'closes with true', (tester) async {
    await pump(
      tester,
      status: {'hasRecoveryPhrase': true, 'hasIdentityBackup': true},
      sealedUnder: phrase,
    );
    expect(find.byKey(field), findsNothing);

    await typeAndKeep(tester, words.join(' '));
    await tester.pump(const Duration(seconds: 3));

    expect(find.byType(SecureAccountScreen), findsNothing);
    expect(results, [true]);
    expect(encryption.accountLocked, isTrue);
    expect(connection.emitted, contains('enrollDeviceAuthority'));
  });

  testWidgets('keep my words, WRONG: an error on the field and nothing sent '
      'but the fetch', (tester) async {
    await pump(
      tester,
      status: {'hasRecoveryPhrase': true, 'hasIdentityBackup': true},
      sealedUnder: phrase,
    );

    await typeAndKeep(
      tester,
      RecoveryPhrase.generate().join(' '),
    );

    expect(find.text(support.l10n.secureAccountWrongWords), findsOneWidget);
    expect(find.byType(SecureAccountScreen), findsOneWidget);
    expect(encEvents, ['getIdentityBackup']);
    expect(connection.emitted, isEmpty);
    expect(encryption.accountLocked, isFalse);
  });

  testWidgets('keep my words, fetch fails: an error on the screen, never new '
      'words and never a mint', (tester) async {
    await pump(
      tester,
      status: {'hasRecoveryPhrase': true, 'hasIdentityBackup': true},
      sealedUnder: phrase,
    );
    backupAnswer = const {'exists': false, 'error': 'server_busy'};

    await typeAndKeep(tester, words.join(' '));

    expect(find.byKey(const Key('secure-account-error')), findsOneWidget);
    expect(find.text(support.l10n.secureAccountFetchFailed), findsOneWidget);
    expect(find.byType(RecoveryKeyScreen), findsNothing);
    expect(encEvents, ['getIdentityBackup']);
    expect(connection.emitted, isEmpty);
  });

  testWidgets('keep my words, copy holds older keys: it is said, Cancel is the '
      'default and sends nothing', (tester) async {
    await pump(
      tester,
      status: {'hasRecoveryPhrase': true, 'hasIdentityBackup': true},
      sealedUnder: phrase,
      sealedIdentity: await otherIdentity(),
    );

    await typeAndKeep(tester, words.join(' '));

    expect(find.text(support.l10n.secureAccountOlderCopyTitle),
        findsOneWidget);
    await tester.tap(find.byKey(const Key('secure-account-replace-cancel')));
    await settle(tester);

    expect(encEvents, ['getIdentityBackup']);
    expect(connection.emitted, isEmpty);
    expect(find.byType(SecureAccountScreen), findsOneWidget);
  });

  testWidgets('keep my words, copy holds older keys, confirmed: locked with '
      'the same words', (tester) async {
    await pump(
      tester,
      status: {'hasRecoveryPhrase': true, 'hasIdentityBackup': true},
      sealedUnder: phrase,
      sealedIdentity: await otherIdentity(),
    );

    await typeAndKeep(tester, words.join(' '));
    await tester.tap(find.byKey(const Key('secure-account-replace-confirm')));
    await settle(tester);
    await tester.pump(const Duration(seconds: 3));

    expect(results, [true]);
    expect(encEvents, contains('setRecoveryKey'));
  });

  testWidgets('P3-5: a copy whose keys cannot be compared is not called '
      '"older keys"', (tester) async {
    await pump(
      tester,
      status: {'hasRecoveryPhrase': true, 'hasIdentityBackup': true},
      sealedUnder: phrase,
      sealedIdentity: 'not-an-identity-record',
    );

    await typeAndKeep(tester, words.join(' '));

    expect(find.text(support.l10n.secureAccountUnreadableCopyTitle),
        findsOneWidget);
    expect(find.text(support.l10n.secureAccountOlderCopyTitle), findsNothing);
    expect(find.text(support.l10n.secureAccountUnreadableCopyBody),
        findsOneWidget);
  });

  testWidgets('P3-4: locked by another install: the screen says the key is '
      'not on this device, not "nothing protects it yet"', (tester) async {
    await pump(
      tester,
      status: {'hasRecoveryPhrase': true, 'hasIdentityBackup': true},
      sealedUnder: phrase,
    );
    server.authorization = FakeLockServer.otherInstallAuthorization(
      userId: userId,
      identityKeyPair: await encryption.linkGateway().ownIdentityKeyPair(),
    );

    await typeAndKeep(tester, words.join(' '));
    await tester.pump(const Duration(seconds: 3));

    expect(find.text(support.l10n.secureAccountLockedNoKey), findsOneWidget);
    expect(find.text(support.l10n.accountLockFailedBody), findsNothing);
    expect(connection.emitted, isNot(contains('enrollDeviceAuthority')),
        reason: 'nothing is enrolled over a lock that is not ours');
  });

  testWidgets('P3-4: the account got locked while the screen was open: done, '
      'not a failure', (tester) async {
    await pump(tester, status: {'hasRecoveryPhrase': false});
    encryption.onOwnKeyBundleStatus(const {
      'exists': true,
      'linkingEnabled': true,
    });

    await tester.tap(find.byKey(start));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));

    expect(find.byType(SecureAccountScreen), findsNothing);
    expect(results, [true]);
  });

  testWidgets('P2-1: another run is in flight: the action says so and starts '
      'nothing', (tester) async {
    await pump(tester, status: {'hasRecoveryPhrase': false});
    accountLockInFlight.value = true;

    await tester.tap(find.byKey(start));
    await tester.pumpAndSettle();

    expect(find.text(support.l10n.secureAccountBusy), findsOneWidget);
    expect(find.byType(RecoveryKeyScreen), findsNothing);
    expect(connection.emitted, isEmpty);
  });
}
