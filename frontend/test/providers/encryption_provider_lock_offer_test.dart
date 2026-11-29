import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/utils/account_lock_arming.dart';
import 'package:fireplace/utils/web_display_mode.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Lock by default (0.2.114), item 5: the offer needs THIS install's identity
/// to be the one the account publishes. The signal is the server's ack of this
/// install's own key-bundle upload (`upsertKeyBundle` stores exactly the
/// uploaded identity), cleared by a refused upload, by `ownIdentityReplaced`
/// and by every new connection. The stored-keys branch of
/// `ownIdentityPublished` is true on a device another login replaced, so it
/// is NOT the signal.
void main() {
  late EncryptionProvider encryption;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final service = EncryptionService();
    await service.initialize(
      9,
      checkServerIdentity: () async =>
          const ServerIdentityGuard(exists: false),
    );
    encryption = EncryptionProvider(service: service)
      ..markE2EInitialized()
      ..onOwnKeyBundleStatus(const {'exists': true, 'linkingEnabled': false});
  });

  tearDown(() => debugInstalledDisplayModeOverride = null);

  test('before the own upload of this install is acked the offer is not due, '
      'whatever else the server said', () {
    expect(encryption.ownIdentityConfirmedPublished, isFalse);
    expect(lockOfferPending(encryption), isFalse);
  });

  test('the ack of the own upload of this install makes the offer due', () {
    encryption.onKeyBundleUploaded(const {'success': true});
    expect(encryption.ownIdentityConfirmedPublished, isTrue);
    expect(lockOfferPending(encryption), isTrue);
  });

  test('another login replacing the identity withdraws it', () {
    encryption
      ..onKeyBundleUploaded(const {'success': true})
      ..onOwnIdentityReplaced(const {});
    expect(encryption.ownIdentityConfirmedPublished, isFalse);
    expect(lockOfferPending(encryption), isFalse);
  });

  test('a refused upload (identity_locked) withdraws it', () {
    encryption
      ..onKeyBundleUploaded(const {'success': true})
      ..onKeyBundleUploaded(const {
        'success': false,
        'error': 'identity_locked',
      });
    expect(lockOfferPending(encryption), isFalse);
  });

  test('a new connection proves nothing until its own ack', () async {
    encryption.onKeyBundleUploaded(const {'success': true});
    await encryption.initializeE2E(9);
    expect(encryption.ownIdentityConfirmedPublished, isFalse);
    encryption.onKeyBundleUploaded(const {'success': true});
    expect(encryption.ownIdentityConfirmedPublished, isTrue);
  });

  test('a locked account, or one whose lock state is unknown, is not '
      'offered the lock (H2: a linked device lives only on a locked account)',
      () {
    encryption
      ..onKeyBundleUploaded(const {'success': true})
      ..onOwnKeyBundleStatus(const {'exists': true, 'linkingEnabled': true});
    expect(lockOfferPending(encryption), isFalse);

    final unknown = EncryptionProvider(service: EncryptionService())
      ..markE2EInitialized()
      ..onKeyBundleUploaded(const {'success': true});
    expect(unknown.accountLocked, isNull);
    expect(lockOfferPending(unknown), isFalse);
  });

  test('H4: a plain browser tab is never offered the lock', () {
    encryption.onKeyBundleUploaded(const {'success': true});
    debugInstalledDisplayModeOverride = false;
    expect(lockOfferPending(encryption), isFalse);
    debugInstalledDisplayModeOverride = true;
    expect(lockOfferPending(encryption), isTrue);
  });
}
