import 'dart:async';

import 'package:bip39_mnemonic/bip39_mnemonic.dart' show Language;
import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/screens/recovery_key_screen.dart';
import 'package:fireplace/services/device_link/identity_backup.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/recovery_phrase.dart';
import 'package:fireplace/services/recovery_phrase_export.dart';
import 'package:fireplace/services/device_link/dak_store.dart';
import 'package:fireplace/services/device_list/device_authority_engine.dart';
import 'package:fireplace/utils/account_lock_arming.dart';
import 'package:fireplace/utils/recovery_clipboard_wipe.dart';
import 'package:fireplace/utils/recovery_phrase_picture.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/l10n.dart' as support;
import '../support/lock_server.dart';
import '../support/passcode_fakes.dart';

/// A codec whose `seal` waits for the test, so the "saving" window can be held
/// open while the user (or the app) tries to leave.
class _GatedCodec extends IdentityBackupCodec {
  _GatedCodec()
    : super(kdf: FakePasscodeKdf(), sealer: FakeContentSealer());

  final Completer<void> gate = Completer<void>();

  @override
  Future<SealedIdentityBackup> seal(
    IdentityBackupPayload payload,
    String phrase,
  ) async {
    await gate.future;
    return super.seal(payload, phrase);
  }
}

/// The (lxxviii) clause-4 enrolment screen: words → one-random-word confirm
/// → export + seal + `setRecoveryKey {phrase, backup}` → pop(true) ONLY on
/// the server's success. The pop contract is what F9 rides on: the devices
/// screen calls `enableLinking` only on a `true` result.
void main() {
  setUp(RecoveryClipboardWipe.instance.reset);
  tearDown(RecoveryClipboardWipe.instance.reset);
  const userId = 9;

  late EncryptionProvider provider;
  late List<(String, dynamic)> emitted;

  Future<void> pumpScreen(
    WidgetTester tester, {
    required List<bool?> results,
    void Function(String event, dynamic data)? onEmit,
    bool e2eReady = true,
    bool deferrable = false,
    bool mandatory = false,
    RecoveryPhraseExport? export,
    Future<Uint8List> Function(List<String> words)? pictureRenderer,
    IdentityBackupCodec? codec,
    bool locked = false,
  }) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final service = EncryptionService();
    await service.initialize(
      userId,
      checkServerIdentity: () async =>
          const ServerIdentityGuard(exists: false),
    );
    provider = EncryptionProvider(service: service);
    // The real flow reaches this screen with `_initializeE2EInner` done;
    // (lxxxiii) clause 2 gates the generate button on exactly that.
    if (e2eReady) provider.markE2EInitialized();
    emitted = [];
    provider
      ..setEmitCallback((event, data) {
        emitted.add((event, data));
        onEmit?.call(event, data);
      })
      ..onOwnKeyBundleStatus({'exists': true, 'linkingEnabled': locked});

    await tester.pumpWidget(
      ChangeNotifierProvider<EncryptionProvider>.value(
        value: provider,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: RpgTheme.themeDataLight,
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open-screen'),
                  onPressed: () async {
                    final saved = await Navigator.of(context).push<bool>(
                      MaterialPageRoute(
                        builder: (_) => RecoveryKeyScreen(
                          deferrable: deferrable,
                          mandatory: mandatory,
                          // The production export asks the Android channel
                          // first; under test that has no handler, so the
                          // fake (plain clipboard) stands in by default.
                          export: export ?? _FakeExport(),
                          pictureRenderer: pictureRenderer,
                          codec:
                              codec ??
                              IdentityBackupCodec(
                                kdf: FakePasscodeKdf(),
                                sealer: FakeContentSealer(),
                              ),
                        ),
                      ),
                    );
                    results.add(saved);
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-screen')));
    await tester.pumpAndSettle();
  }

  /// Generates the phrase and walks to the confirm step; returns the words.
  Future<List<String>> walkToConfirm(WidgetTester tester) async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.tap(find.text(l10n.recoveryKeyGenerateAction));
    await tester.pumpAndSettle();
    final words = tester
        .widget<SelectableText>(find.byType(SelectableText))
        .data!
        .split(RegExp(r'\s+'));
    expect(words, hasLength(12));
    await tester.tap(find.text(l10n.recoveryKeySavedAction));
    await tester.pumpAndSettle();
    return words;
  }

  int promptedIndex(WidgetTester tester) {
    final prompt = tester
        .widgetList<Text>(find.textContaining('#'))
        .map((t) => t.data!)
        .firstWhere((t) => t.contains('#'));
    return int.parse(RegExp(r'#(\d+)').firstMatch(prompt)!.group(1)!) - 1;
  }

  // The person writes the words down before anything is stored, so whether
  // they can work is found out before they are shown.
  testWidgets('locked, and the device list cannot be had: no words, and the '
      'person is told why', (tester) async {
    await pumpScreen(
      tester,
      results: <bool?>[],
      locked: true,
      onEmit: (event, _) {
        // The socket drops: every pending ask fails at once.
        if (event == 'getDeviceList') scheduleMicrotask(provider.onDisconnect);
      },
    );
    await provider.initializeE2E(userId);

    await tester.tap(find.byKey(const Key('recovery-key-generate')));
    await tester.pumpAndSettle();

    expect(emitted.map((e) => e.$1), contains('getDeviceList'));
    expect(find.byType(SelectableText), findsNothing);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.text(l10n.recoveryKeyLockKeyMissing), findsOneWidget);
    // The button is there for another try.
    expect(
      tester
          .widget<FilledButton>(find.byKey(const Key('recovery-key-generate')))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('the network goes away after the words were written down: the '
      'page says that they do not work', (tester) async {
    Map<String, dynamic>? served;
    await pumpScreen(
      tester,
      results: <bool?>[],
      locked: true,
      onEmit: (event, _) {
        if (event != 'getDeviceList') return;
        scheduleMicrotask(
          () => served == null
              ? provider.onDisconnect()
              : provider.onDeviceList(
                  {'userId': userId, 'authorization': served},
                ),
        );
      },
    );
    await provider.initializeE2E(userId);
    final authority = DeviceAuthorityEngine();
    served = FakeLockServer.authorizationFrom(
      authority.mintEnrollment(
        userId: userId,
        identity: await provider.encryptionService.identityKeyPairForLinking(),
        createdAtMs: 1755600000000,
      ),
    );
    final dak = authority.exportDakForPersistence();
    await DakStore().persistArmed(
      DakRecord(
        userId: userId,
        dakPub: dak['dakPub']!,
        dakPriv: dak['dakPriv']!,
        createdAtMs: 1755600000000,
      ),
    );
    final words = await walkToConfirm(tester);
    served = null;

    await tester.enterText(
      find.byKey(const Key('recovery-key-confirm-field')),
      words[promptedIndex(tester)],
    );
    await tester.tap(find.byKey(const Key('recovery-key-confirm-action')));
    await tester.pumpAndSettle();

    expect(emitted.map((e) => e.$1), isNot(contains('setRecoveryKey')));
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.text(l10n.recoveryKeySaveFailed), findsWidgets);
    expect(find.text(l10n.recoveryKeyLockKeyMissing), findsNothing);
    // Drain the snackbar's auto-dismiss timer.
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('locked with a key another phone holds: no words, and the person '
      'is sent there', (tester) async {
    late Map<String, dynamic> served;
    await pumpScreen(
      tester,
      results: <bool?>[],
      locked: true,
      onEmit: (event, _) {
        if (event != 'getDeviceList') return;
        scheduleMicrotask(
          () => provider.onDeviceList(
            {'userId': userId, 'authorization': served},
          ),
        );
      },
    );
    await provider.initializeE2E(userId);
    served = FakeLockServer.otherInstallAuthorization(
      userId: userId,
      identityKeyPair: await provider.encryptionService
          .identityKeyPairForLinking(),
    );

    await tester.tap(find.byKey(const Key('recovery-key-generate')));
    await tester.pumpAndSettle();

    expect(find.byType(SelectableText), findsNothing);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.text(l10n.recoveryKeyOnMainPhone), findsOneWidget);
  });

  testWidgets('at the sign-up door, where nobody says whether the account is '
      'locked: the person can leave', (tester) async {
    final results = <bool?>[];
    await pumpScreen(tester, results: results, mandatory: true);
    provider.clearAll();
    provider.markE2EInitialized();
    await tester.pump();

    await tester.tap(find.byKey(const Key('recovery-key-generate')));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pump(kLockStatusWait);
    await tester.pumpAndSettle();

    expect(find.byType(SelectableText), findsNothing);
    await tester.tap(find.byKey(const Key('recovery-key-leave')));
    await tester.pumpAndSettle();
    expect(results, [false]);
  });

  testWidgets('shows no phrase until one is explicitly generated; generating '
      'shows twelve real BIP39 words', (tester) async {
    await pumpScreen(tester, results: <bool?>[]);
    expect(find.byType(SelectableText), findsNothing);

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.tap(find.text(l10n.recoveryKeyGenerateAction));
    await tester.pumpAndSettle();
    final shown = tester.widget<SelectableText>(find.byType(SelectableText));
    final phrase = RecoveryPhrase.normalize(shown.data ?? '');
    expect(phrase.split(' ').length, 12);
    expect(
      RecoveryPhrase.isValid(phrase),
      isTrue,
      reason: 'a phrase the server cannot verify is worse than none',
    );
  });

  testWidgets('a wrong confirm word shows the mismatch and uploads NOTHING',
      (tester) async {
    final results = <bool?>[];
    await pumpScreen(tester, results: results);
    final words = await walkToConfirm(tester);
    final index = promptedIndex(tester);

    // Any word that is guaranteed not to be the demanded one.
    final wrong = words[(index + 1) % words.length] == words[index]
        ? 'zebra'
        : words[(index + 1) % words.length];
    await tester.enterText(
      find.byKey(const Key('recovery-key-confirm-field')),
      wrong,
    );
    await tester.tap(find.byKey(const Key('recovery-key-confirm-action')));
    await tester.pumpAndSettle();

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.text(l10n.recoveryKeyConfirmMismatch), findsOneWidget);
    expect(emitted, isEmpty, reason: 'no upload before a passed confirm');

    // Retry with the RIGHT word from the same prompt succeeds.
    provider.onOwnKeyBundleStatus(const {'exists': true});
    await tester.enterText(
      find.byKey(const Key('recovery-key-confirm-field')),
      words[index],
    );
    await tester.tap(find.byKey(const Key('recovery-key-confirm-action')));
    await tester.pump();
    // Let export + seal run, then answer the server ack and drain the poll.
    for (var i = 0; i < 5 && emitted.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(emitted.map((e) => e.$1), contains('setRecoveryKey'));
    provider.onRecoveryKeySet(const {'success': true});
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    final payload =
        emitted.firstWhere((e) => e.$1 == 'setRecoveryKey').$2 as Map;
    // Plan B7: the phrase itself is never in the emitted payload; the server
    // gets the derived proof and a v2 backup sealed under an HKDF key.
    expect(payload.containsKey('phrase'), isFalse);
    expect(payload['authSecret'], RecoveryPhrase.deriveAuthSecret(words.join(' ')));
    expect(payload.toString(), isNot(contains(words.join(' '))));
    final backup = payload['backup'] as Map;
    expect(backup['version'], 2);
    expect(backup['iterations'], 0);
    expect(backup['blob'], isA<String>());
    expect(backup['salt'], isA<String>());
    expect(results, [true], reason: 'a landed backup pops true');
    // The phrase is never written to local storage: it would be destroyed by
    // exactly the event it exists to recover from.
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys()) {
      expect(
        prefs.get(key).toString(),
        isNot(contains(words.join(' '))),
        reason: 'storing the phrase loses it with the device',
      );
    }
    // Drain the success snackbar's auto-dismiss timer.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('F9: a refused backup upload stays on screen and never pops true',
      (tester) async {
    final results = <bool?>[];
    await pumpScreen(
      tester,
      results: results,
      onEmit: (event, data) {
        if (event == 'setRecoveryKey') {
          provider.onRecoveryKeySet(const {'success': false});
        }
      },
    );
    final words = await walkToConfirm(tester);
    final index = promptedIndex(tester);
    await tester.enterText(
      find.byKey(const Key('recovery-key-confirm-field')),
      words[index],
    );
    await tester.tap(find.byKey(const Key('recovery-key-confirm-action')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.text(l10n.recoveryKeySaveFailed), findsWidgets);
    expect(find.byType(RecoveryKeyScreen), findsOneWidget,
        reason: 'the screen must not pretend success');
    expect(results, isEmpty,
        reason: 'no result yet — and never true, so enableLinking stays uncalled');
    // Drain the failure snackbar's auto-dismiss timer.
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    // The snackbar is gone; the reason must still be on the screen.
    expect(
      find.byKey(const Key('recovery-key-save-failed-note')),
      findsOneWidget,
    );
  });

  // CONT-13: the answer to `setRecoveryKey` has no request id, so silence is
  // UNKNOWN. The server's own copy decides; unreadable says "could not
  // confirm", never "saved" and never a flat "not saved".
  testWidgets('CONT-13: no answer and an unreadable server copy says it could '
      'not confirm, and never pops true', (tester) async {
    final results = <bool?>[];
    await pumpScreen(
      tester,
      results: results,
      onEmit: (event, data) {
        if (event == 'getIdentityBackup') {
          provider.onIdentityBackup(const {
            'exists': false,
            'error': 'backup_failed',
          });
        }
      },
    );
    final words = await walkToConfirm(tester);
    final index = promptedIndex(tester);
    await tester.enterText(
      find.byKey(const Key('recovery-key-confirm-field')),
      words[index],
    );
    await tester.tap(find.byKey(const Key('recovery-key-confirm-action')));
    // The wait for the answer, then the read of the server's copy.
    await tester.pump(const Duration(seconds: 7));
    await tester.pump(const Duration(seconds: 1));

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.text(l10n.recoveryKeySaveUnconfirmed), findsWidgets);
    expect(find.text(l10n.recoveryKeySaveFailed), findsNothing);
    expect(find.text(l10n.recoveryKeySaved), findsNothing);
    expect(find.byType(RecoveryKeyScreen), findsOneWidget);
    expect(results, isEmpty, reason: 'never true on an unconfirmed save');
    // The enrolled phrase is held for 15 s; let that timer run out.
    await tester.pump(const Duration(seconds: 8));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('recovery-key-save-failed-note')),
      findsOneWidget,
    );
  });

  testWidgets('CONT-13: no answer, but the server holds exactly the copy just '
      'sent, is saved', (tester) async {
    final results = <bool?>[];
    Map<dynamic, dynamic>? sentBackup;
    await pumpScreen(
      tester,
      results: results,
      onEmit: (event, data) {
        if (event == 'setRecoveryKey') {
          sentBackup = (data as Map)['backup'] as Map;
        }
        if (event == 'getIdentityBackup') {
          provider.onIdentityBackup({'exists': true, ...?sentBackup});
        }
      },
    );
    final words = await walkToConfirm(tester);
    final index = promptedIndex(tester);
    await tester.enterText(
      find.byKey(const Key('recovery-key-confirm-field')),
      words[index],
    );
    await tester.tap(find.byKey(const Key('recovery-key-confirm-action')));
    await tester.pump(const Duration(seconds: 7));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(results, [true], reason: 'a positive state read is a save');
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('(lxxxiii) clause 2: the generate button is disabled until E2E '
      'is ready and enables when it becomes ready', (tester) async {
    await pumpScreen(tester, results: <bool?>[], e2eReady: false);
    final button = find.byKey(const Key('recovery-key-generate'));
    expect(tester.widget<FilledButton>(button).onPressed, isNull,
        reason: 'exportIdentityForBackup throws before initialize() ran');

    provider.markE2EInitialized();
    provider.notifyListeners();
    await tester.pump();
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
  });

  testWidgets('(lxxxiii) clause 1: "Later" exists only on the deferrable door '
      'and pops false', (tester) async {
    final results = <bool?>[];
    await pumpScreen(tester, results: results);
    expect(find.byKey(const Key('recovery-key-later')), findsNothing,
        reason: 'Settings/Devices/nudge doors have no "later"');
    await tester.pageBack();
    await tester.pumpAndSettle();

    results.clear();
    await pumpScreen(tester, results: results, deferrable: true);
    await tester.tap(find.byKey(const Key('recovery-key-later')));
    await tester.pumpAndSettle();
    expect(results, [false]);
    expect(emitted, isEmpty, reason: 'declining uploads nothing');
  });

  /// Walks to confirm, types the right word and taps confirm, then pumps
  /// until the screen is "saving" (spinner up) with the seal still gated.
  Future<List<String>> startSavingWithGatedSeal(WidgetTester tester) async {
    final words = await walkToConfirm(tester);
    await tester.enterText(
      find.byKey(const Key('recovery-key-confirm-field')),
      words[promptedIndex(tester)],
    );
    await tester.tap(find.byKey(const Key('recovery-key-confirm-action')));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    return words;
  }

  /// Opens the seal gate and lets the export + emit run.
  Future<void> finishSave(WidgetTester tester, _GatedCodec codec) async {
    codec.gate.complete();
    for (var i = 0; i < 5 && emitted.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  void answerSuccess(String event, dynamic data) {
    if (event == 'setRecoveryKey') {
      provider.onRecoveryKeySet(const {'success': true});
    }
  }

  testWidgets('A2-AUTH-03: the back arrow does nothing while the phrase is '
      'being saved', (tester) async {
    final codec = _GatedCodec();
    final results = <bool?>[];
    await pumpScreen(
      tester,
      results: results,
      codec: codec,
      onEmit: answerSuccess,
    );
    await startSavingWithGatedSeal(tester);

    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(RecoveryKeyScreen), findsOneWidget,
        reason: 'leaving mid-save hides the outcome from the user');
    expect(results, isEmpty);

    await finishSave(tester, codec);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(results, [true], reason: 'the save still lands and pops true');
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('A2-AUTH-03: system back does nothing while the phrase is '
      'being saved', (tester) async {
    final codec = _GatedCodec();
    final results = <bool?>[];
    await pumpScreen(
      tester,
      results: results,
      codec: codec,
      onEmit: answerSuccess,
    );
    await startSavingWithGatedSeal(tester);

    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(RecoveryKeyScreen), findsOneWidget);
    expect(results, isEmpty);

    await finishSave(tester, codec);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(results, [true]);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('A2-AUTH-03: a screen closed during the seal never sends the '
      'phrase to the server', (tester) async {
    final codec = _GatedCodec();
    final results = <bool?>[];
    await pumpScreen(tester, results: results, codec: codec);
    await startSavingWithGatedSeal(tester);

    // The app closes the route under it (not a user back tap).
    tester.state<NavigatorState>(find.byType(Navigator).last).pop();
    await tester.pumpAndSettle();
    expect(find.byType(RecoveryKeyScreen), findsNothing);

    await finishSave(tester, codec);
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      emitted.map((e) => e.$1),
      isNot(contains('setRecoveryKey')),
      reason: 'a phrase the user can no longer see must not replace theirs',
    );
  });

  /// A system clipboard behind the platform channel. `text` is what a paste
  /// would give; null models an empty clipboard.
  String? clipboardText;

  /// What a READ of the clipboard gives: Android 10+ returns nothing to an app
  /// that is not in the foreground, and a web page without focus throws.
  var clipboardRead = _Read.normal;

  void mockClipboard(WidgetTester tester) {
    clipboardRead = _Read.normal;
    clipboardText = null;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        switch (call.method) {
          case 'Clipboard.setData':
            clipboardText = (call.arguments as Map)['text'] as String?;
            return null;
          case 'Clipboard.getData':
            switch (clipboardRead) {
              case _Read.empty:
                return null;
              case _Read.throws:
                throw PlatformException(code: 'no_focus');
              case _Read.normal:
                return clipboardText == null
                    ? null
                    : <String, dynamic>{'text': clipboardText};
            }
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
  }

  /// Generates the phrase and taps Copy; returns the words, still on the
  /// words step.
  Future<List<String>> generateAndCopy(WidgetTester tester) async {
    await tester.tap(find.text(support.l10n.recoveryKeyGenerateAction));
    await tester.pumpAndSettle();
    final words = tester
        .widget<SelectableText>(find.byType(SelectableText))
        .data!
        .split(RegExp(r'\s+'));
    await tester.tap(find.text(support.l10n.recoveryKeyCopyAction));
    await tester.pump();
    expect(clipboardText, words.join(' '), reason: 'Copy fills the clipboard');
    await tester.pump(const Duration(seconds: 3));
    return words;
  }

  testWidgets('A2-AUTH-02: a saved phrase is wiped from the clipboard once '
      'enrolment succeeds', (tester) async {
    mockClipboard(tester);
    final results = <bool?>[];
    await pumpScreen(tester, results: results, onEmit: (event, data) {
      if (event == 'setRecoveryKey') {
        provider.onRecoveryKeySet(const {'success': true});
      }
    });
    final words = await generateAndCopy(tester);

    await tester.tap(find.text(support.l10n.recoveryKeySavedAction));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('recovery-key-confirm-field')),
      words[promptedIndex(tester)],
    );
    await tester.tap(find.byKey(const Key('recovery-key-confirm-action')));
    for (var i = 0; i < 5 && emitted.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 300));
    expect(results, [true]);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    expect(
      clipboardText ?? '',
      isEmpty,
      reason: 'the 12 words must not outlive the enrolment in the clipboard',
    );
  });

  testWidgets('A2-AUTH-02: leaving the screen wipes the copied phrase',
      (tester) async {
    mockClipboard(tester);
    await pumpScreen(tester, results: <bool?>[]);
    await generateAndCopy(tester);

    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.byType(RecoveryKeyScreen), findsNothing);

    expect(clipboardText ?? '', isEmpty);
  });

  testWidgets('A2-AUTH-02: leaving while the copy is still being written '
      'still wipes the phrase', (tester) async {
    final firstWrite = Completer<void>();
    var writes = 0;
    clipboardText = null;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        switch (call.method) {
          case 'Clipboard.setData':
            clipboardText = (call.arguments as Map)['text'] as String?;
            // The platform takes its time over the user's Copy only.
            if (writes++ == 0) await firstWrite.future;
            return null;
          case 'Clipboard.getData':
            return clipboardText == null
                ? null
                : <String, dynamic>{'text': clipboardText};
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await pumpScreen(tester, results: <bool?>[]);
    await tester.tap(find.text(support.l10n.recoveryKeyGenerateAction));
    await tester.pumpAndSettle();
    await tester.tap(find.text(support.l10n.recoveryKeyCopyAction));
    await tester.pump();
    expect(clipboardText, isNotEmpty, reason: 'the write is under way');

    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.byType(RecoveryKeyScreen), findsNothing);
    firstWrite.complete();
    await tester.pumpAndSettle();

    expect(clipboardText ?? '', isEmpty);
  });

  testWidgets('A2-AUTH-02: something the user copied since is left alone',
      (tester) async {
    mockClipboard(tester);
    await pumpScreen(tester, results: <bool?>[]);
    await generateAndCopy(tester);
    clipboardText = 'a shopping list';

    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();

    expect(clipboardText, 'a shopping list');
  });

  testWidgets('A2-AUTH-02: a clipboard the screen never filled is not touched',
      (tester) async {
    mockClipboard(tester);
    clipboardText = 'unrelated';
    await pumpScreen(tester, results: <bool?>[]);
    await tester.tap(find.text(support.l10n.recoveryKeyGenerateAction));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();

    expect(clipboardText, 'unrelated');
  });

  Future<List<String>> generateWords(WidgetTester tester) async {
    await tester.tap(find.text(support.l10n.recoveryKeyGenerateAction));
    await tester.pumpAndSettle();
    return tester
        .widget<SelectableText>(find.byType(SelectableText))
        .data!
        .split(RegExp(r'\s+'));
  }

  final fakePng = Uint8List.fromList(const [137, 80, 78, 71, 1, 2]);

  group('0.2.114: save as picture, safer copy, advice', () {
    testWidgets('one advice line sits under the words: paper or a password '
        'manager', (tester) async {
      await pumpScreen(tester, results: <bool?>[]);
      expect(find.byKey(const Key('recovery-key-advice')), findsNothing,
          reason: 'no words yet, no advice');
      await generateWords(tester);
      expect(
        tester
            .widget<Text>(find.byKey(const Key('recovery-key-advice')))
            .data,
        support.l10n.recoveryKeyAdvice,
      );
    });

    testWidgets('nothing is rendered or written before the warning is '
        'confirmed; Cancel is the default and a tap outside is Cancel',
        (tester) async {
      final export = _FakeExport();
      var rendered = 0;
      await pumpScreen(
        tester,
        results: <bool?>[],
        export: export,
        pictureRenderer: (words) async {
          rendered++;
          return fakePng;
        },
      );
      await generateWords(tester);

      await tester.tap(find.byKey(const Key('recovery-key-save-picture')));
      await tester.pumpAndSettle();
      expect(find.text(support.l10n.recoveryKeySavePictureWarningBody),
          findsOneWidget);
      expect(
        tester
            .widget<TextButton>(
              find.byKey(const Key('recovery-key-picture-cancel')),
            )
            .autofocus,
        isTrue,
        reason: 'Cancel is the default action',
      );
      expect(rendered, 0, reason: 'the dialog alone renders nothing');
      expect(export.pictures, isEmpty);

      await tester.tap(find.byKey(const Key('recovery-key-picture-cancel')));
      await tester.pumpAndSettle();
      expect(rendered, 0);
      expect(export.pictures, isEmpty);

      await tester.tap(find.byKey(const Key('recovery-key-save-picture')));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(find.text(support.l10n.recoveryKeySavePictureWarningBody),
          findsNothing);
      expect(rendered, 0, reason: 'a tap outside the dialog is Cancel');
      expect(export.pictures, isEmpty);
    });

    testWidgets('confirming renders the twelve words and hands the PNG to '
        'the system under a neutral name', (tester) async {
      final export = _FakeExport();
      List<String>? renderedWords;
      await pumpScreen(
        tester,
        results: <bool?>[],
        export: export,
        pictureRenderer: (words) async {
          renderedWords = words;
          return fakePng;
        },
      );
      final words = await generateWords(tester);

      await tester.tap(find.byKey(const Key('recovery-key-save-picture')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('recovery-key-picture-confirm')));
      await tester.pumpAndSettle();

      expect(renderedWords, words);
      expect(export.pictures, hasLength(1));
      expect(export.pictures.single.$1, fakePng);
      expect(export.pictures.single.$2, kRecoveryPictureFileName);
      expect(find.text(support.l10n.recoveryKeyPictureSaved), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('a refused save says so', (tester) async {
      final export = _FakeExport()..pictureResult = false;
      await pumpScreen(
        tester,
        results: <bool?>[],
        export: export,
        pictureRenderer: (words) async => fakePng,
      );
      await generateWords(tester);
      await tester.tap(find.byKey(const Key('recovery-key-save-picture')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('recovery-key-picture-confirm')));
      await tester.pumpAndSettle();

      expect(find.text(support.l10n.recoveryKeyPictureFailed), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('the real renderer draws a PNG from the words and the app '
        'name only', (tester) async {
      final words = List<String>.generate(12, (i) => 'word${i + 1}');
      final png = (await tester.runAsync(
        () => renderRecoveryPhrasePicture(words),
      ))!;
      expect(png.sublist(0, 8), [137, 80, 78, 71, 13, 10, 26, 10],
          reason: 'a PNG signature');
      expect(png.length, greaterThan(2000), reason: 'something was drawn');
      expect(kRecoveryPictureFileName, isNot(contains(RegExp(r'\d{4}'))),
          reason: 'no tag or date in the name');
    });

    testWidgets('the picture text is EXACTLY the app name and the twelve '
        'numbered words', (tester) async {
      final words = RecoveryPhrase.generate();
      final layout = layoutRecoveryPhrasePicture(words);
      addTearDown(layout.dispose);

      expect(layout.texts, [
        'Umbra',
        for (var i = 0; i < 12; i++) '${i + 1}. ${words[i]}',
      ], reason: 'nothing else is drawn: no username, tag or date');
    });

    testWidgets('the worst case never clips or overlaps a word: the longest '
        'words of the list at the two-digit numbers', (tester) async {
      final list = Language.english.list;
      final longest = [...list]..sort((a, b) => b.length.compareTo(a.length));
      expect(longest.first.length, 8, reason: "the list's longest word");
      final cases = <String, List<String>>{
        'the 12 longest words of the list': longest.take(12).toList(),
        'the widest glyphs, 8 letters': List.filled(12, 'mmmmmmmm'),
        'the shortest words': [for (final w in list.where((w) => w.length == 3).take(12)) w],
      };
      for (final entry in cases.entries) {
        final layout = layoutRecoveryPhrasePicture(entry.value);
        addTearDown(layout.dispose);
        final canvas = Offset.zero & layout.size;
        for (final item in layout.items) {
          expect(item.painter.width, lessThanOrEqualTo(item.cell.width),
              reason: '${entry.key}: "${item.text}" is wider than its cell');
          expect(canvas.contains(item.textRect.topLeft) &&
              canvas.contains(item.textRect.bottomRight), isTrue,
              reason: '${entry.key}: "${item.text}" leaves the picture');
          expect(item.cell.contains(item.textRect.topLeft) &&
              item.cell.contains(item.textRect.bottomRight - const Offset(0.01, 0.01)), isTrue,
              reason: '${entry.key}: "${item.text}" leaves its cell');
        }
        for (var i = 0; i < layout.items.length; i++) {
          for (var j = i + 1; j < layout.items.length; j++) {
            expect(
              layout.items[i].cell.overlaps(layout.items[j].cell),
              isFalse,
              reason: '${entry.key}: cells of "${layout.items[i].text}" and '
                  '"${layout.items[j].text}" overlap',
            );
          }
        }
      }
    });

    testWidgets('the mandatory door has no later, no back arrow and no '
        'system back', (tester) async {
      await pumpScreen(tester, results: <bool?>[], mandatory: true);
      expect(find.byKey(const Key('recovery-key-later')), findsNothing);
      expect(find.byIcon(Icons.arrow_back), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(RecoveryKeyScreen), findsOneWidget);
    });

    testWidgets('Copy goes through the export seam and the clipboard is '
        'taken back after 60 s while it still holds exactly the words',
        (tester) async {
      mockClipboard(tester);
      final export = _FakeExport();
      await pumpScreen(tester, results: <bool?>[], export: export);
      final words = await generateWords(tester);
      await tester.tap(find.byKey(const Key('recovery-key-copy')));
      await tester.pump();
      expect(export.copies, [words.join(' ')]);
      expect(kRecoveryClipboardClear, const Duration(seconds: 60));

      await tester.pump(const Duration(seconds: 59));
      expect(clipboardText, words.join(' '), reason: 'not yet');
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(clipboardText ?? '', isEmpty,
          reason: 'the words must not stay on the clipboard for ever');
    });

    testWidgets('after 60 s something the person copied since is left alone',
        (tester) async {
      mockClipboard(tester);
      await pumpScreen(tester, results: <bool?>[], export: _FakeExport());
      await generateWords(tester);
      await tester.tap(find.byKey(const Key('recovery-key-copy')));
      await tester.pump();
      clipboardText = 'a shopping list';

      await tester.pump(const Duration(seconds: 61));
      await tester.pump();
      expect(clipboardText, 'a shopping list');
    });
  });

  group('P1-2: the confirm step can go back to the SAME words', () {
    for (final mandatory in [false, true]) {
      testWidgets('${mandatory ? "mandatory" : "normal"} screen: '
          '"show the words again" returns to the same twelve words',
          (tester) async {
        await pumpScreen(tester, results: <bool?>[], mandatory: mandatory);
        final words = await generateWords(tester);
        await tester.tap(find.text(support.l10n.recoveryKeySavedAction));
        await tester.pumpAndSettle();
        // A wrong word first: the person is stuck on the confirm step.
        await tester.enterText(
          find.byKey(const Key('recovery-key-confirm-field')),
          'wrongword',
        );
        await tester.tap(find.byKey(const Key('recovery-key-confirm-action')));
        await tester.pumpAndSettle();
        expect(find.byType(SelectableText), findsNothing,
            reason: 'the words are gone on the confirm step');

        await tester.tap(find.byKey(const Key('recovery-key-show-again')));
        await tester.pumpAndSettle();

        expect(
          tester
              .widget<SelectableText>(find.byType(SelectableText))
              .data!
              .split(RegExp(r'\s+')),
          words,
          reason: 'the SAME words, not new ones',
        );
        expect(find.byKey(const Key('recovery-key-confirm-field')),
            findsNothing);
        expect(emitted, isEmpty);
      });
    }
  });

  group('P1-3: the clipboard wipe is not lost when the read cannot see it '
      'and the blind clear is unavailable (no native half; the Android '
      'blind clear itself: recovery_clipboard_wipe_test.dart)', () {
    Future<List<String>> copyWords(WidgetTester tester) async {
      final words = await generateWords(tester);
      await tester.tap(find.byKey(const Key('recovery-key-copy')));
      await tester.pump();
      expect(clipboardText, words.join(' '));
      return words;
    }

    void background(WidgetTester tester) {
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
        ..handleAppLifecycleStateChanged(AppLifecycleState.paused);
    }

    void foreground(WidgetTester tester) {
      tester.binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }

    testWidgets('the 60 s timer fires while the app is in the background '
        '(the read would be empty): the words stay tracked and the next '
        'resume wipes them', (tester) async {
      mockClipboard(tester);
      await pumpScreen(tester, results: <bool?>[], export: _FakeExport());
      await copyWords(tester);

      background(tester);
      clipboardRead = _Read.empty;
      await tester.pump(const Duration(seconds: 61));
      await tester.pump();
      expect(RecoveryClipboardWipe.instance.pending, isTrue,
          reason: 'an empty background read proves nothing');
      expect(clipboardText, isNotEmpty);

      clipboardRead = _Read.normal;
      foreground(tester);
      await tester.pump();
      await tester.pump();

      expect(clipboardText ?? '', isEmpty,
          reason: 'the resume finishes the wipe the timer could not');
      expect(RecoveryClipboardWipe.instance.pending, isFalse);
      addTearDown(() => background(tester));
    });

    testWidgets('Android with the native half: the background timer tries a '
        'blind clear, which is not proof, and the resume still wipes',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final blindCalls = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlatformRecoveryPhraseExport.channel,
        (call) async {
          blindCalls.add(call.method);
          if (call.method == 'clearClipboard') {
            // MIUI: the background write is dropped, the answer is still true.
            return true;
          }
          return null;
        },
      );
      try {
        mockClipboard(tester);
        await pumpScreen(tester, results: <bool?>[], export: _FakeExport());
        await copyWords(tester);

        background(tester);
        clipboardRead = _Read.empty;
        await tester.pump(const Duration(seconds: 61));
        await tester.pump();

        expect(blindCalls, ['scheduleClipboardWipe', 'clearClipboard']);
        expect(clipboardText, isNotEmpty, reason: 'the system ignored it');
        expect(RecoveryClipboardWipe.instance.pending, isTrue,
            reason: 'a blind clear is never proof');

        clipboardRead = _Read.normal;
        foreground(tester);
        await tester.pump();
        await tester.pump();
        expect(clipboardText ?? '', isEmpty);
        expect(RecoveryClipboardWipe.instance.pending, isFalse);
        expect(blindCalls.last, 'cancelClipboardWipe');
      } finally {
        debugDefaultTargetPlatformOverride = null;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformRecoveryPhraseExport.channel,
          null,
        );
      }
    });

    for (final mode in [_Read.empty, _Read.throws]) {
      testWidgets('the timer fires in the foreground but the read gives '
          '${mode.name}: nothing is forgotten, the next resume wipes',
          (tester) async {
        mockClipboard(tester);
        await pumpScreen(tester, results: <bool?>[], export: _FakeExport());
        await copyWords(tester);

        clipboardRead = mode;
        await tester.pump(const Duration(seconds: 61));
        await tester.pump();
        expect(RecoveryClipboardWipe.instance.pending, isTrue);
        expect(clipboardText, isNotEmpty);

        clipboardRead = _Read.normal;
        background(tester);
        foreground(tester);
        await tester.pump();
        await tester.pump();

        expect(clipboardText ?? '', isEmpty);
      });
    }

    testWidgets('the later confirm still wipes after a 60 s read that gave '
        "nothing (the review's scenario)", (tester) async {
      mockClipboard(tester);
      await pumpScreen(
        tester,
        results: <bool?>[],
        export: _FakeExport(),
        onEmit: (event, data) {
          if (event == 'setRecoveryKey') {
            provider.onRecoveryKeySet(const {'success': true});
          }
        },
      );
      final words = await copyWords(tester);
      clipboardRead = _Read.empty;
      await tester.pump(const Duration(seconds: 61));
      await tester.pump();
      expect(clipboardText, isNotEmpty, reason: 'nothing could be wiped yet');

      clipboardRead = _Read.normal;
      await tester.tap(find.text(support.l10n.recoveryKeySavedAction));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('recovery-key-confirm-field')),
        words[promptedIndex(tester)],
      );
      await tester.tap(find.byKey(const Key('recovery-key-confirm-action')));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(seconds: 3));

      expect(clipboardText ?? '', isEmpty,
          reason: 'confirm must still take the words back');
    });

    testWidgets('leaving the screen while the app is in the background: the '
        'wipe is finished on resume, after the screen is gone',
        (tester) async {
      mockClipboard(tester);
      await pumpScreen(tester, results: <bool?>[], export: _FakeExport());
      await copyWords(tester);

      // Not resumed, but frames still run (a window without input focus,
      // which is what blanks the clipboard read on Android 10+).
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      clipboardRead = _Read.empty;
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      expect(find.byType(RecoveryKeyScreen), findsNothing);
      expect(clipboardText, isNotEmpty);
      expect(RecoveryClipboardWipe.instance.pending, isTrue,
          reason: 'it outlives the screen');

      clipboardRead = _Read.normal;
      foreground(tester);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));

      expect(clipboardText ?? '', isEmpty);
    });

    testWidgets('on resume something the person copied since is left alone '
        'and forgotten', (tester) async {
      mockClipboard(tester);
      await pumpScreen(tester, results: <bool?>[], export: _FakeExport());
      await copyWords(tester);
      background(tester);
      clipboardRead = _Read.empty;
      await tester.pump(const Duration(seconds: 61));
      clipboardText = 'a shopping list';

      clipboardRead = _Read.normal;
      foreground(tester);
      await tester.pump();
      await tester.pump();

      expect(clipboardText, 'a shopping list');
      expect(RecoveryClipboardWipe.instance.pending, isFalse);
    });
  });

  group('0.2.114 follow-ups: the mandatory screen never traps; the picture '
      'button follows the platform', () {
    testWidgets('happy path: no "Później", no leave, no back arrow',
        (tester) async {
      await pumpScreen(tester, results: <bool?>[], mandatory: true);
      expect(find.byKey(const Key('recovery-key-leave')), findsNothing);
      expect(find.byKey(const Key('recovery-key-later')), findsNothing);
      expect(find.byIcon(Icons.arrow_back), findsNothing);
      await generateWords(tester);
      expect(find.byKey(const Key('recovery-key-leave')), findsNothing);
    });

    testWidgets('a failed save opens a way out to the app', (tester) async {
      final results = <bool?>[];
      await pumpScreen(
        tester,
        results: results,
        mandatory: true,
        onEmit: (event, data) {
          if (event == 'setRecoveryKey') {
            provider.onRecoveryKeySet(const {'success': false});
          }
        },
      );
      final words = await walkToConfirm(tester);
      await tester.enterText(
        find.byKey(const Key('recovery-key-confirm-field')),
        words[promptedIndex(tester)],
      );
      await tester.tap(find.byKey(const Key('recovery-key-confirm-action')));
      await tester.pumpAndSettle(const Duration(milliseconds: 200));

      expect(find.byKey(const Key('recovery-key-leave')), findsOneWidget);
      await tester.tap(find.byKey(const Key('recovery-key-leave')));
      await tester.pumpAndSettle();
      expect(find.byType(RecoveryKeyScreen), findsNothing);
      expect(results, [false]);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('E2E not ready: the person is not stuck on a dead button',
        (tester) async {
      final results = <bool?>[];
      await pumpScreen(
        tester,
        results: results,
        mandatory: true,
        e2eReady: false,
      );
      await tester.tap(find.byKey(const Key('recovery-key-leave')));
      await tester.pumpAndSettle();
      expect(results, [false]);
    });

    testWidgets('a non-mandatory screen never shows the leave action',
        (tester) async {
      await pumpScreen(tester, results: <bool?>[], e2eReady: false);
      expect(find.byKey(const Key('recovery-key-leave')), findsNothing);
    });

    testWidgets('API 24-28: no "save as picture" button, not a failure',
        (tester) async {
      await pumpScreen(
        tester,
        results: <bool?>[],
        export: _FakeExport()..canSave = false,
      );
      await generateWords(tester);
      expect(find.byKey(const Key('recovery-key-save-picture')), findsNothing);
      expect(find.byKey(const Key('recovery-key-copy')), findsOneWidget);
    });

    testWidgets('where the picture can be saved the button is there',
        (tester) async {
      await pumpScreen(tester, results: <bool?>[]);
      await generateWords(tester);
      expect(
        find.byKey(const Key('recovery-key-save-picture')),
        findsOneWidget,
      );
    });
  });

  group('PlatformRecoveryPhraseExport (the Dart half of the Android channel)',
      () {
    const export = PlatformRecoveryPhraseExport();
    final calls = <MethodCall>[];
    String? clip;

    void mockChannels({
      bool native = true,
      bool picture = true,
      bool canSave = true,
    }) {
      calls.clear();
      clip = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        ..setMockMethodCallHandler(
          PlatformRecoveryPhraseExport.channel,
          native
              ? (call) async {
                  calls.add(call);
                  if (call.method == 'canSaveImage') return canSave;
                  return call.method == 'saveImage' ? picture : null;
                }
              : null,
        )
        ..setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clip = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
    }

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        ..setMockMethodCallHandler(PlatformRecoveryPhraseExport.channel, null)
        ..setMockMethodCallHandler(SystemChannels.platform, null);
    });

    test('Android: the copy asks for a SENSITIVE clip, not a plain one',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      mockChannels();
      await export.copyWords('alpha beta');
      expect(calls.single.method, 'copySensitive');
      expect(calls, hasLength(1));
      expect(calls.single.arguments, {'text': 'alpha beta'},
          reason: 'exactly the words and nothing else: the native half sets '
              'the sensitive flag itself');
      expect(clip, isNull, reason: 'the plain clipboard path is not used');
    });

    test('Android without the native half falls back to the plain clip',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      mockChannels(native: false);
      await export.copyWords('alpha beta');
      expect(clip, 'alpha beta');
    });

    test('iPhone: the copy asks for a clip that expires by itself', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      mockChannels();
      await export.copyWords('alpha beta');
      expect(calls.single.method, 'copySensitive');
      expect(calls.single.arguments, {
        'text': 'alpha beta',
        'lifetimeMs': kRecoveryClipboardClear.inMilliseconds,
      });
      expect(clip, isNull, reason: 'the plain clip goes to other devices');
    });

    test('elsewhere the plain clipboard is used and the channel is not asked',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      mockChannels();
      await export.copyWords('alpha beta');
      expect(clip, 'alpha beta');
      expect(calls, isEmpty);
    });

    test('Android: the picture goes to MediaStore through the channel',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      mockChannels();
      final png = Uint8List.fromList(const [1, 2, 3]);
      expect(await export.savePicture(png, 'x.png'), isTrue);
      expect(calls.single.method, 'saveImage');
      final args = calls.single.arguments as Map;
      expect(args['name'], 'x.png');
      expect(args['bytes'], png);
    });

    test('Android: the capability is asked of the native side ONCE and a '
        'channel that says no hides the picture', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      PlatformRecoveryPhraseExport.resetCapabilityCache();
      addTearDown(PlatformRecoveryPhraseExport.resetCapabilityCache);
      mockChannels(canSave: false);
      expect(await export.canSavePicture(), isFalse);
      expect(await export.canSavePicture(), isFalse);
      expect(calls.where((c) => c.method == 'canSaveImage'), hasLength(1));
    });

    test('Android 10+: the capability is true', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      PlatformRecoveryPhraseExport.resetCapabilityCache();
      addTearDown(PlatformRecoveryPhraseExport.resetCapabilityCache);
      mockChannels();
      expect(await export.canSavePicture(), isTrue);
    });

    test('Android without the native half cannot save the picture', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      PlatformRecoveryPhraseExport.resetCapabilityCache();
      addTearDown(PlatformRecoveryPhraseExport.resetCapabilityCache);
      mockChannels(native: false);
      expect(await export.canSavePicture(), isFalse);
    });

    test('native but not Android (iOS): no picture button and a refused '
        'save, never a file in app Documents', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      mockChannels();
      expect(await export.canSavePicture(), isFalse);
      expect(
        await export.savePicture(Uint8List.fromList(const [1]), 'x.png'),
        isFalse,
      );
      expect(calls, isEmpty);
    });

    test('Android: a channel that says no is a failed save', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      mockChannels(picture: false);
      expect(
        await export.savePicture(Uint8List.fromList(const [1]), 'x.png'),
        isFalse,
      );
    });
  });
}

/// How a read of the system clipboard answers (`mockClipboard`).
enum _Read { normal, empty, throws }

/// Records what the screen hands out, and when.
class _FakeExport implements RecoveryPhraseExport {
  final List<(Uint8List, String)> pictures = [];
  final List<String> copies = [];
  bool pictureResult = true;
  bool canSave = true;

  @override
  Future<bool> canSavePicture() async => canSave;

  @override
  Future<bool> savePicture(Uint8List png, String filename) async {
    pictures.add((png, filename));
    return pictureResult;
  }

  @override
  Future<void> copyWords(String text) async {
    copies.add(text);
    await Clipboard.setData(ClipboardData(text: text));
  }
}
