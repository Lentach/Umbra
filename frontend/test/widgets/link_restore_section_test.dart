import 'dart:async';

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/screens/link_restore_section.dart';
import 'package:fireplace/services/device_link/identity_backup.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/recovery_phrase.dart';
import 'package:fireplace/widgets/input/composer_keyboard_signals.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/passcode_fakes.dart';

/// The gate's (lxxviii) restore door: collapsed button → inline phrase field
/// with the reset prompt's local BIP39 validation → the provider's restore
/// machine, with per-reason failure copy.
void main() {
  late _Provider provider;
  late List<String> emitted;

  /// What the server says of the words; null = it has not said it yet.
  void wordsWork(bool? work) => provider.onOwnKeyBundleStatus({
    'exists': true,
    'linkingEnabled': true,
    'hasRecoveryPhrase': ?work,
  });

  Future<void> pumpSection(
    WidgetTester tester, {
    bool? work = true,
    bool startsFresh = false,
  }) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    provider = _Provider(
      startsFresh: startsFresh,
      service: EncryptionService(),
      backupCodec: IdentityBackupCodec(
        kdf: FakePasscodeKdf(),
        sealer: FakeContentSealer(),
      ),
    );
    // Seeds `_currentUserId` the way the gate does: an init pass that could
    // not ask the server (no emit wired yet).
    await provider.initializeE2E(9);
    emitted = [];
    provider.setEmitCallback((event, data) {
      emitted.add(event);
      if (event == 'getIdentityBackup') {
        scheduleMicrotask(
          () => provider.onIdentityBackup({'exists': false}),
        );
      }
    });
    wordsWork(work);
    await tester.pumpWidget(
      ChangeNotifierProvider<EncryptionProvider>.value(
        value: provider,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(
            body: SingleChildScrollView(
              child: LinkRestoreSection(opensItself: false),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('collapsed → expand → malformed phrase never reaches the wire',
      (tester) async {
    await pumpSection(tester);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    expect(find.byKey(const Key('link-gate-restore-field')), findsNothing);
    await tester.tap(find.byKey(const Key('link-gate-restore')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('link-gate-restore-field')), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('link-gate-restore-field')),
      'definitely not twelve bip39 words',
    );
    await tester.tap(find.byKey(const Key('link-gate-restore-submit')));
    await tester.pumpAndSettle();

    expect(find.text(l10n.recoveryPhraseMalformed), findsOneWidget);
    expect(emitted, isEmpty,
        reason: 'a local checksum failure spends no server round trip');
    expect(provider.restoreStage, IdentityRestoreStage.idle);
  });

  testWidgets('a valid phrase runs the machine; noBackup gets its own copy',
      (tester) async {
    await pumpSection(tester);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    await tester.tap(find.byKey(const Key('link-gate-restore')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('link-gate-restore-field')),
      RecoveryPhrase.generate().join(' '),
    );
    await tester.tap(find.byKey(const Key('link-gate-restore-submit')));
    await tester.pumpAndSettle();

    expect(emitted, contains('getIdentityBackup'));
    expect(provider.restoreFailure, IdentityRestoreFailure.noBackup);
    expect(find.text(l10n.linkGateRestoreNoBackup), findsOneWidget);
  });

  testWidgets('while the words run, leaving the app does not lock it: a code '
      'typed in between would start the keys a second time beside the move', (
    tester,
  ) async {
    addTearDown(() => linkCeremonyActive.value = false);
    await pumpSection(tester);
    provider.setEmitCallback((_, _) {});
    await tester.tap(find.byKey(const Key('link-gate-restore')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('link-gate-restore-field')),
      RecoveryPhrase.generate().join(' '),
    );
    expect(linkCeremonyActive.value, isFalse, reason: 'nothing runs yet');

    final submit = find.byKey(const Key('link-gate-restore-submit'));
    await tester.tap(submit);
    await tester.tap(submit);
    await tester.pump();
    expect(linkCeremonyActive.value, isTrue);

    await tester.pumpWidget(const SizedBox());
    expect(linkCeremonyActive.value, isTrue, reason: 'it runs without its page');

    provider.onIdentityBackup({'exists': false});
    await tester.pump();
    expect(linkCeremonyActive.value, isFalse, reason: 'it failed and is over');
  });

  // A3-MISC-9 (the gate's copy of the phrase field).
  testWidgets('the phrase field is closed to autocorrect and IME learning',
      (tester) async {
    await pumpSection(tester);

    await tester.tap(find.byKey(const Key('link-gate-restore')));
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(const Key('link-gate-restore-field')),
        matching: find.byType(TextField),
      ),
    );
    expect(field.autocorrect, isFalse);
    expect(field.enableSuggestions, isFalse);
    expect(field.enableIMEPersonalizedLearning, isFalse);
  });

  // What the words cost is said before they are typed, and words that cannot
  // work are not taken: they would cost this phone its texts for nothing.
  group('before the words are typed', () {
    late AppLocalizations l10n;
    setUpAll(() async {
      l10n = await AppLocalizations.delegate.load(const Locale('en'));
    });

    Future<void> open(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('link-gate-restore')));
      await tester.pump();
    }

    final field = find.byKey(const Key('link-gate-restore-field'));
    final submit = find.byKey(const Key('link-gate-restore-submit'));

    testWidgets('a new phone: save the history on the old one first', (
      tester,
    ) async {
      await pumpSection(tester);
      await open(tester);

      expect(field, findsOneWidget);
      final line = find.text(l10n.linkGateSaveHistoryFirst);
      expect(
        tester.getBottomLeft(line).dy,
        lessThan(tester.getTopLeft(field).dy),
      );
      expect(find.text(l10n.linkGateWordsStartFresh), findsNothing);
    });

    testWidgets('an old phone found again: its texts go, and the phone in use '
        'is signed out', (tester) async {
      await pumpSection(tester, startsFresh: true);
      await open(tester);

      expect(field, findsOneWidget);
      expect(find.text(l10n.linkGateWordsStartFresh), findsOneWidget);
      expect(find.text(l10n.linkGateSaveHistoryFirst), findsNothing);
    });

    testWidgets('no words work: the page says so and takes none, until the '
        'server says that new ones do', (tester) async {
      await pumpSection(tester, work: false);
      await open(tester);
      wordsWork(false);
      await tester.pumpAndSettle();

      expect(find.text(l10n.linkGateWordsOutdated), findsOneWidget);
      expect(field, findsNothing);
      expect(submit, findsNothing);

      emitted.clear();
      await tester.tap(find.text(l10n.linkGateCheckAgain));
      expect(emitted, ['checkOwnKeyBundle']);
      wordsWork(true);
      await tester.pump();

      expect(find.text(l10n.linkGateWordsOutdated), findsNothing);
      expect(field, findsOneWidget);
    });

    testWidgets('a "no" from before is asked again when the page is opened: '
        'the old phone may have made new words since', (tester) async {
      await pumpSection(tester, work: false);
      emitted.clear();
      await open(tester);

      expect(emitted, ['checkOwnKeyBundle']);
      expect(find.text(l10n.linkGateWordsOutdated), findsNothing);
      wordsWork(true);
      await tester.pump();
      expect(field, findsOneWidget);
    });

    testWidgets('"check again" is seen to check, and to end without an answer',
        (tester) async {
      await pumpSection(tester, work: false);
      await open(tester);
      wordsWork(false);
      await tester.pumpAndSettle();

      await tester.tap(find.text(l10n.linkGateCheckAgain));
      await tester.pump();
      expect(find.text(l10n.linkGateWordsChecking), findsOneWidget);
      expect(find.text(l10n.linkGateCheckAgain), findsNothing);

      await tester.pump(const Duration(seconds: 10));
      await tester.pump();
      expect(find.text(l10n.linkGateWordsOutdated), findsOneWidget);
      expect(find.text(l10n.linkGateCheckAgain), findsOneWidget);
    });

    testWidgets('the page is left while it still waits: nobody asks any more',
        (tester) async {
      await pumpSection(tester, work: null);
      await open(tester);
      emitted.clear();
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 30));

      expect(emitted, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('nobody has said yet whether they work: no field, and it asks '
        'again by itself', (tester) async {
      await pumpSection(tester, work: null);
      emitted.clear();
      await open(tester);

      expect(field, findsNothing);
      expect(submit, findsNothing);
      expect(find.text(l10n.linkGateWordsOutdated), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(emitted, ['checkOwnKeyBundle']);

      await tester.pump(const Duration(seconds: 10));
      expect(emitted, hasLength(2));

      wordsWork(true);
      await tester.pump();
      expect(field, findsOneWidget);
      await tester.pump(const Duration(seconds: 30));
      expect(emitted, hasLength(2), reason: 'answered: nothing more is asked');
    });

    testWidgets('a reset runs: the words end it, but only words that work', (
      tester,
    ) async {
      await pumpSection(tester);
      provider.pendingUntil = DateTime.now().add(const Duration(hours: 5));
      await tester.pump();
      expect(find.text(l10n.linkGateResetPendingWords), findsOneWidget);
      await open(tester);
      expect(find.text(l10n.linkGateResetPendingWords), findsOneWidget);

      wordsWork(false);
      await tester.pump();
      expect(find.text(l10n.linkGateResetPendingWords), findsNothing);
    });

    testWidgets('a restore that runs keeps its field, whatever is said of the '
        'words meanwhile', (tester) async {
      await pumpSection(tester);
      await open(tester);
      provider.stage = IdentityRestoreStage.rebinding;
      wordsWork(false);
      await tester.pump();

      expect(field, findsOneWidget);
      expect(find.text(l10n.linkGateRestoring), findsOneWidget);
      expect(find.text(l10n.linkGateWordsOutdated), findsNothing);
    });
  });
}

/// The states a test cannot reach without a whole server.
class _Provider extends EncryptionProvider {
  _Provider({required this.startsFresh, super.service, super.backupCodec});
  final bool startsFresh;
  DateTime? _pendingUntil;
  IdentityRestoreStage? _stage;

  set pendingUntil(DateTime until) {
    _pendingUntil = until;
    notifyListeners();
  }

  set stage(IdentityRestoreStage stage) {
    _stage = stage;
    notifyListeners();
  }

  @override
  bool get restoreMayStartFresh => startsFresh;
  @override
  DateTime? get identityResetDeadline => _pendingUntil;
  @override
  IdentityRestoreStage get restoreStage => _stage ?? super.restoreStage;
}
