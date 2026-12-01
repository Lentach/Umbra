import 'dart:async';

import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/services/device_link/identity_backup.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/recovery_phrase.dart';
import 'package:fireplace/utils/account_lock_arming.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/passcode_fakes.dart';

/// CONT-13: the answer to `setRecoveryKey` carries no request id, so "no answer
/// in time" is UNKNOWN, not "not stored". The server's own copy
/// (`getIdentityBackup`) decides; the words are never reported saved without a
/// positive answer or a copy that is byte-for-byte the one just sent.
void main() {
  const userId = 9;
  final phrase = RecoveryPhrase.normalize(RecoveryPhrase.generate().join(' '));

  late EncryptionProvider encryption;
  late IdentityBackupCodec codec;
  late List<String> events;
  late Map<String, dynamic> sent;

  /// What the server answers to `setRecoveryKey`; null = never.
  bool? setAnswer;

  /// The server's answer to `getIdentityBackup`, given what was sent; null =
  /// never answers.
  Map<String, dynamic>? Function(Map<String, dynamic> sent)? stateAnswer;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    codec = IdentityBackupCodec(
      kdf: FakePasscodeKdf(),
      sealer: FakeContentSealer(),
    );
    final service = EncryptionService();
    await service.initialize(
      userId,
      checkServerIdentity: () async =>
          const ServerIdentityGuard(exists: false),
    );
    encryption = EncryptionProvider(service: service)..markE2EInitialized();
    events = [];
    sent = {};
    setAnswer = null;
    stateAnswer = null;
    encryption.setEmitCallback((event, data) {
      events.add(event);
      if (event == 'setRecoveryKey') {
        sent = Map<String, dynamic>.from((data as Map)['backup'] as Map);
        final answer = setAnswer;
        if (answer != null) {
          scheduleMicrotask(() => encryption.onRecoveryKeySet({'success': answer}));
        }
      }
      if (event == 'getIdentityBackup') {
        final answer = stateAnswer?.call(sent);
        if (answer != null) {
          scheduleMicrotask(() => encryption.onIdentityBackup(answer));
        }
      }
    });
  });

  Future<BackupStoreOutcome> store() => sealAndStoreBackup(
    encryption: encryption,
    codec: codec,
    phrase: phrase,
    storeWait: const Duration(milliseconds: 50),
  );

  test('a positive answer is stored, and the state is never read', () async {
    setAnswer = true;

    expect(await store(), BackupStoreOutcome.stored);
    expect(events, isNot(contains('getIdentityBackup')));
  });

  test('a real negative answer is notStored, and the state is never read',
      () async {
    setAnswer = false;
    // Even a copy that looks right must not overrule the server's "no".
    stateAnswer = (sent) => {'exists': true, ...sent};

    expect(await store(), BackupStoreOutcome.notStored);
    expect(events, isNot(contains('getIdentityBackup')));
  });

  test('no answer, but the server holds exactly the copy just sent: stored',
      () async {
    stateAnswer = (sent) => {'exists': true, ...sent};

    expect(await store(), BackupStoreOutcome.stored);
    expect(events, contains('getIdentityBackup'));
  });

  test('no answer and the server holds NO copy: notStored', () async {
    stateAnswer = (_) => {'exists': false};

    expect(await store(), BackupStoreOutcome.notStored);
  });

  test('no answer and the server holds an OLDER copy: never reported stored',
      () async {
    stateAnswer = (sent) => {
      'exists': true,
      ...sent,
      'blob': '${sent['blob']}-older',
    };

    expect(await store(), BackupStoreOutcome.notStored);
  });

  test('no answer and the state read fails on the server: unconfirmed',
      () async {
    stateAnswer = (_) => {'exists': false, 'error': 'backup_failed'};

    expect(await store(), BackupStoreOutcome.unconfirmed);
  });

  test('no answer and the state read gets no answer either: unconfirmed',
      () async {
    stateAnswer = null;

    expect(await store(), BackupStoreOutcome.unconfirmed);
  });

  test('a copy that matches only in the blob (another salt) is not ours',
      () async {
    stateAnswer = (sent) => {
      'exists': true,
      ...sent,
      'salt': '${sent['salt']}x',
    };

    expect(await store(), BackupStoreOutcome.notStored);
  });
}
