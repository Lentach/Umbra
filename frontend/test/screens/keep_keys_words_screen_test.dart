import 'dart:async';
import 'dart:convert';

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/screens/keep_keys_words_screen.dart';
import 'package:fireplace/services/device_link/identity_backup.dart';
import 'package:fireplace/services/device_link/link_ceremony_controller.dart';
import 'package:fireplace/services/device_list/device_list_canonical.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/recovery_phrase.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/utils/account_lock_arming.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:fireplace/utils/web_display_mode.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/l10n.dart' as support;
import '../support/lock_server.dart';
import '../support/passcode_fakes.dart';

/// Lock by default (0.2.114), items 10-13: the keep-keys screen of a fresh
/// install of a NOT-locked account whose keys the server holds sealed under
/// the 12 words. The provider half (stale copy, proof, refusal, restart) is in
/// `test/providers/encryption_provider_keep_keys_test.dart`; here what the
/// person sees and what each platform does afterwards: a lock platform arms
/// the lock with the same words (typed once), a plain tab arms NOTHING.
class _FakeAuthProvider extends AuthProvider {
  @override
  UserModel? get currentUser =>
      UserModel(id: 9, username: 'Marta', tag: '0009');

  @override
  String? get token => 'test-token';
}

class _FakeConnection extends ConnectionProvider {
  _FakeConnection(this.server, this.log);

  final FakeLockServer server;
  final List<(String, dynamic)> log;

  @override
  int? get currentUserId => 9;

  @override
  void registerProvisioningSink(ProvisioningEventSink s) {
    server.controller = s as LinkCeremonyController;
  }

  @override
  void unregisterProvisioningSink(ProvisioningEventSink s) {}

  @override
  void emit(String event, dynamic data) {
    log.add((event, data));
    server.fromController(event, data);
  }
}

void main() {
  const userId = 9;
  final words = RecoveryPhrase.generate();
  final phrase = RecoveryPhrase.normalize(words.join(' '));
  final otherWords = RecoveryPhrase.normalize(
    RecoveryPhrase.generate().join(' '),
  );

  late IdentityBackupCodec codec;
  late EncryptionProvider encryption;
  late FakeLockServer server;
  late _FakeConnection connection;
  late List<(String, dynamic)> log;
  late Map<String, dynamic> backupAnswer;
  late String publishedIdentity;
  late Map<String, dynamic> Function(Map<String, dynamic>) restoreAck;
  var wireBackup = const <String, dynamic>{};

  List<String> events() => [for (final e in log) e.$1];
  bool recorded(String name) =>
      E2ePersistentDiag.entries.any((e) => e.contains(name));

  Map<String, dynamic> newServerAck(Map<String, dynamic> _) => {
    'success': true,
    'identityChanged': false,
    'restored': true,
  };

  setUp(() {
    resetAccountLockLatch();
    debugInstalledDisplayModeOverride = null;
    restoreAck = newServerAck;
    log = [];
    wireBackup = const {};
  });
  tearDown(() {
    resetAccountLockLatch();
    debugInstalledDisplayModeOverride = null;
  });

  Future<void> pump(
    WidgetTester tester, {
    bool tab = false,
    bool staleCopy = false,
    bool enrolled = false,
  }) async {
    await tester.runAsync(() async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      await E2ePersistentDiag.clear();
      await E2ePersistentDiag.init();
      codec = IdentityBackupCodec(
        kdf: FakePasscodeKdf(),
        sealer: FakeContentSealer(),
      );
      final original = EncryptionService();
      await original.initialize(
        userId,
        checkServerIdentity: () async =>
            const ServerIdentityGuard(exists: false),
      );
      final payload = await original.exportIdentityForBackup();
      publishedIdentity = original.backupIdentityPublicKey(payload)!;
      if (staleCopy) {
        FlutterSecureStorage.setMockInitialValues({});
        final newer = EncryptionService();
        await newer.initialize(
          userId,
          checkServerIdentity: () async =>
              const ServerIdentityGuard(exists: false),
        );
        publishedIdentity = newer.backupIdentityPublicKey(
          await newer.exportIdentityForBackup(),
        )!;
      }
      final sealed = await codec.seal(payload, phrase);
      backupAnswer = {'exists': true, ...sealed.toWire()};
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      await E2ePersistentDiag.clear();
      await E2ePersistentDiag.init();
    });
    if (tab) debugInstalledDisplayModeOverride = false;

    encryption = EncryptionProvider(
      service: EncryptionService(),
      backupCodec: codec,
    );
    server = FakeLockServer(userId: userId)
      ..encryption = encryption
      ..statusExtras = {
        'hasIdentityBackup': true,
        'hasRecoveryPhrase': true,
        if (enrolled) 'linkingEnabled': true,
      };
    connection = _FakeConnection(server, log);
    encryption.setEmitCallback((event, data) {
      if (event == 'checkOwnKeyBundle') {
        server.fromEncryption(event, data);
        return;
      }
      log.add((event, data));
      switch (event) {
        case 'getIdentityBackup':
          scheduleMicrotask(() => encryption.onIdentityBackup(backupAnswer));
        case 'fetchPreKeyBundle':
          scheduleMicrotask(
            () => encryption.onPreKeyBundleResponse({
              'userId': userId,
              'deviceId': 1,
              'bundle': {'identityPublicKey': publishedIdentity},
            }),
          );
        case 'getRegistrationLockNonce':
          scheduleMicrotask(
            () => encryption.onRegistrationLockNonce({
              'nonce': base64Encode([1, 2, 3]),
            }),
          );
        case 'uploadKeyBundle':
          final upload = data as Map<String, dynamic>;
          scheduleMicrotask(
            () => encryption.onKeyBundleUploaded(
              upload.containsKey('restoreSignature')
                  ? restoreAck(upload)
                  : {'success': true, 'identityChanged': false},
            ),
          );
        case 'setRecoveryKey':
          wireBackup = (data as Map)['backup'] as Map<String, dynamic>;
          scheduleMicrotask(
            () => encryption.onRecoveryKeySet(const {'success': true}),
          );
      }
    });
    await tester.runAsync(() => encryption.initializeE2E(userId));
    expect(
      encryption.keepKeysPending,
      isTrue,
      reason: 'precondition: the screen is what the person meets',
    );
    log.clear();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>(
            create: (_) => _FakeAuthProvider(),
          ),
          ChangeNotifierProvider<ConnectionProvider>.value(value: connection),
          ChangeNotifierProvider<EncryptionProvider>.value(value: encryption),
        ],
        child: MaterialApp(
          theme: RpgTheme.themeDataLight,
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: KeepKeysWordsScreen(codec: codec),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  const field = Key('keep-keys-field');
  const submit = Key('keep-keys-submit');
  const without = Key('keep-keys-continue-without');

  // The progress spinner animates for ever: `pumpAndSettle` would time out.
  Future<void> settle(WidgetTester tester, {int frames = 40}) async {
    for (var i = 0; i < frames; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> typeAndKeep(WidgetTester tester, String typed) async {
    await tester.enterText(find.byKey(field), typed);
    await tester.tap(find.byKey(submit));
    await settle(tester);
  }

  testWidgets('item 12: the screen says to use this only if the old phone or '
      'browser is gone, and offers both ways', (tester) async {
    await pump(tester);

    expect(find.text(support.l10n.keepKeysTitle), findsOneWidget);
    expect(find.text(support.l10n.keepKeysOnlyIfGone), findsOneWidget);
    expect(find.byKey(field), findsOneWidget);
    expect(find.byKey(without), findsOneWidget);
    expect(
      find.text(support.l10n.keepKeysContinueWithout),
      findsOneWidget,
    );
    expect(log, isEmpty, reason: 'nothing is sent while the screen is up');
  });

  // Mutation: drop `isLockPlatform()` from `_afterRestore`, or the whole
  // `armAfterKeptKeys` call.
  testWidgets('item 11: on a lock platform the right words keep the keys AND '
      'lock the account with the same words, typed once', (tester) async {
    await pump(tester);

    await typeAndKeep(tester, words.join(' '));
    await settle(tester, frames: 80);

    expect(recorded('IDENTITY_GUARD_UNLOCKED_REMINT'), isFalse);
    expect(
      events(),
      containsAllInOrder([
        'getIdentityBackup',
        'fetchPreKeyBundle',
        'getRegistrationLockNonce',
        'uploadKeyBundle',
        'setRecoveryKey',
        'enrollDeviceAuthority',
      ]),
      reason: 'H1: the re-sealed copy is stored BEFORE the enrolment',
    );
    final proofUploads = log.where(
      (e) =>
          e.$1 == 'uploadKeyBundle' &&
          (e.$2 as Map).containsKey('restoreSignature'),
    );
    expect(proofUploads, hasLength(1));
    // Sealed under the SAME words, with the DAK the enrolment then used.
    final opened = await tester.runAsync(
      () => codec.unseal(
        blob: wireBackup['blob'] as String,
        salt: wireBackup['salt'] as String,
        iterations: wireBackup['iterations'] as int,
        phrase: phrase,
        version: 2,
      ),
    );
    expect(opened!.dak, isNotNull);
    expect(encryption.accountLocked, isTrue);
    expect(server.authorization, isNotNull);
    expect(encryption.keepKeysPending, isFalse);
    expect(encryption.owedEnrolment, isNull);
    expect(
      events().where((e) => e == 'updateDeviceList'),
      isEmpty,
      reason: 'the ack has no deviceId: no list to publish',
    );
  });

  // Mutation: remove the `isLockPlatform()` guard (H4).
  testWidgets('H4/item 11: in a plain tab the right words keep the keys and '
      'arm NOTHING: no sealed re-upload, no enrolment', (tester) async {
    await pump(tester, tab: true);
    expect(isLockPlatform(), isFalse, reason: 'precondition');

    await typeAndKeep(tester, words.join(' '));
    await settle(tester, frames: 80);

    expect(recorded('IDENTITY_GUARD_UNLOCKED_REMINT'), isFalse);
    expect(events(), contains('uploadKeyBundle'));
    expect(events(), isNot(contains('enrollDeviceAuthority')));
    expect(events(), isNot(contains('setRecoveryKey')));
    expect(server.enrolments, 0);
    expect(server.authorization, isNull);
    expect(encryption.accountLocked, isFalse);
    expect(
      encryption.keepKeysPending,
      isFalse,
      reason: 'the decision is over, the shell takes over',
    );
  });

  testWidgets('wrong words: an error on the field, nothing sent but the '
      'fetch, still on the screen', (tester) async {
    await pump(tester);

    await typeAndKeep(tester, otherWords);

    expect(find.text(support.l10n.secureAccountWrongWords), findsOneWidget);
    expect(events(), ['getIdentityBackup']);
    expect(encryption.keepKeysPending, isTrue);
    expect(find.byType(KeepKeysWordsScreen), findsOneWidget);
  });

  testWidgets('words that are not twelve words: an error, nothing sent',
      (tester) async {
    await pump(tester);

    await typeAndKeep(tester, 'abandon ability');

    expect(find.text(support.l10n.recoveryPhraseMalformed), findsOneWidget);
    expect(log, isEmpty);
  });

  testWidgets('a fetch that fails: an error on the screen, never a mint',
      (tester) async {
    await pump(tester);
    backupAnswer = const {'exists': false, 'error': 'server_busy'};

    await typeAndKeep(tester, words.join(' '));

    expect(find.byKey(const Key('keep-keys-error')), findsOneWidget);
    expect(find.text(support.l10n.keepKeysFetchFailed), findsOneWidget);
    expect(events(), ['getIdentityBackup']);
    expect(recorded('IDENTITY_MINTED'), isFalse);
    expect(encryption.keepKeysPending, isTrue);
  });

  testWidgets('item 10/2: a copy of OLDER keys is said so and only the mint '
      'is offered; nothing is uploaded', (tester) async {
    await pump(tester, staleCopy: true);

    await typeAndKeep(tester, words.join(' '));

    expect(find.text(support.l10n.keepKeysStale), findsOneWidget);
    expect(find.byKey(field), findsNothing);
    expect(find.byKey(submit), findsNothing);
    expect(find.byKey(without), findsOneWidget);
    expect(events(), isNot(contains('uploadKeyBundle')));
    expect(events(), isNot(contains('getRegistrationLockNonce')));
  });

  testWidgets('a refusal: an honest error, the screen stays, no mint',
      (tester) async {
    await pump(tester);
    restoreAck = (_) => {'success': false, 'error': 'restore_refused'};

    await typeAndKeep(tester, words.join(' '));

    expect(find.text(support.l10n.keepKeysRefused), findsOneWidget);
    expect(find.byType(KeepKeysWordsScreen), findsOneWidget);
    expect(recorded('IDENTITY_MINTED'), isFalse);
    expect(encryption.keepKeysPending, isTrue);
    expect(events(), isNot(contains('enrollDeviceAuthority')));
  });

  testWidgets('"Kontynuuj bez słów": exactly today\'s silent mint, no proof, '
      'and the item-5 lock offer follows on a lock platform', (tester) async {
    await pump(tester);

    await tester.tap(find.byKey(without));
    await settle(tester);

    expect(encryption.keepKeysPending, isFalse);
    expect(recorded('IDENTITY_GUARD_UNLOCKED_REMINT'), isTrue);
    final upload = log.firstWhere((e) => e.$1 == 'uploadKeyBundle').$2 as Map;
    expect(upload, isNot(contains('restoreSignature')));
    expect(isLockPlatform(), isTrue);
    expect(
      lockOfferPending(encryption),
      isTrue,
      reason: 'item 5 follows a mint on a lock platform',
    );
  });

  // Mutation: stop holding the owed offer (`holdOwedEnrolmentOffer`) or arm
  // in a tab.
  testWidgets("item 13, plain tab: an OLD server's teardown ack keeps the "
      'keys, enrols NOTHING and says plainly that the lock is turned on in '
      'Settings → Devices', (tester) async {
    await pump(tester, tab: true);
    restoreAck = (_) => {
      'success': true,
      'identityChanged': false,
      'restored': true,
      'deviceId': 3,
      'access_token': 'a',
      'refresh_token': 'r',
      'nextListVersion': 1,
    };

    await typeAndKeep(tester, words.join(' '));
    await settle(tester);

    expect(find.text(support.l10n.keepKeysNeedsLockInApp), findsOneWidget);
    // P3-1: a tab is told to install the app first, and a NEW server's owed
    // offer is not blamed on "this server version".
    expect(support.l10n.keepKeysNeedsLockInApp, isNot(contains('server')));
    expect(support.l10n.keepKeysNeedsLockInApp, contains('Install'));
    expect(events(), isNot(contains('enrollDeviceAuthority')));
    expect(events(), isNot(contains('setRecoveryKey')));
    expect(server.authorization, isNull);
    expect(encryption.owedEnrolment, (deviceId: 3, version: 1));
    await tester.tap(find.byKey(const Key('keep-keys-done')));
    await tester.pump();
    expect(encryption.keepKeysPending, isFalse);
  });

  testWidgets("item 13, lock platform: an OLD server's teardown ack is armed "
      'through the arming sequence at the OFFERED device and version, words '
      'sealed first', (tester) async {
    await pump(tester);
    restoreAck = (_) => {
      'success': true,
      'identityChanged': false,
      'restored': true,
      'deviceId': 3,
      'access_token': 'a',
      'refresh_token': 'r',
      'nextListVersion': 1,
    };

    await typeAndKeep(tester, words.join(' '));
    await settle(tester, frames: 80);

    final order = events();
    expect(
      order,
      containsAllInOrder(['uploadKeyBundle', 'setRecoveryKey', 'enrollDeviceAuthority']),
    );
    final enrol =
        log.firstWhere((e) => e.$1 == 'enrollDeviceAuthority').$2 as Map;
    final list = parseCanonicalDeviceList(
      base64Decode(enrol['listCanonical'] as String),
    );
    expect(list.version, 1);
    expect(list.devices.single.deviceId, 3);
    expect(encryption.accountLocked, isTrue);
    expect(encryption.owedEnrolment, isNull, reason: 'spent');
  });

  testWidgets('a lock platform whose arming fails keeps the keys, says the '
      'account is not locked yet, and leaves by "Continue"', (tester) async {
    await pump(tester);
    server.enrolRefusal = {'success': false, 'error': 'enroll_refused'};

    await typeAndKeep(tester, words.join(' '));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    // The server refuses the enrolment: the sequence ends not locked.
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }

    expect(find.text(support.l10n.keepKeysDone), findsOneWidget);
    expect(find.byKey(const Key('keep-keys-notice')), findsOneWidget);
    expect(encryption.accountLocked, isFalse);
    expect(encryption.keepKeysPending, isTrue);
    await tester.tap(find.byKey(const Key('keep-keys-done')));
    await tester.pump();
    expect(encryption.keepKeysPending, isFalse);
  });
}
