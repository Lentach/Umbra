// Amendment (lxxiii) clause 3 — an enrolled account that lost its keys meets
// a GATE, not a banner.
//
// AuthGate's logged-in branch renders DeviceLinkGateScreen ABOVE MainShell,
// which stays MOUNTED but Offstage: the socket, the guard's round trip and
// the reset hydration all live under the shell. The gate is ONE screen whose
// states are chosen by provider state, never by navigation.
//
// Falsification contract (spec F5-F7): removing the gate mount turns the
// first test RED (a visible MainShell on a keyless enrolled install);
// removing the reset-pending state turns the countdown/cancel test RED;
// removing the UNKNOWN state turns the retry test RED.

import 'package:fireplace/config/app_version_info.dart';
import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/main.dart' show AuthGate;
import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/friends_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/providers/passcode_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/screens/device_link_gate_screen.dart';
import 'package:fireplace/screens/link_restore_section.dart';
import 'package:fireplace/screens/main_shell.dart';
import 'package:fireplace/services/device_link/link_ceremony_controller.dart'
    show ProvisioningEventSink;
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/passcode_fakes.dart';

class _FakeAuth extends AuthProvider {
  int logoutCalls = 0;

  @override
  bool get isLoggedIn => true;

  @override
  bool get isRestoringSession => false;

  @override
  UserModel? get currentUser => UserModel(id: 7, username: 'qa', tag: '0001');

  @override
  String? get token => 'jwt';

  @override
  Future<void> ensureSessionReady() async {}

  @override
  Future<bool> logout() async {
    logoutCalls++;
    return true;
  }
}

class _FakeConnection extends ConnectionProvider {
  final List<String> emitted = [];
  final List<ProvisioningEventSink> sinks = [];

  @override
  int? get currentUserId => 7;

  @override
  void emit(String event, dynamic data) => emitted.add(event);

  @override
  void registerProvisioningSink(ProvisioningEventSink sink) {
    sinks.add(sink);
    super.registerProvisioningSink(sink);
  }

  @override
  Future<void> connect(
    int userId,
    String token,
    String baseUrl, {
    bool immediate = false,
  }) async {}
}

class _FakeEncryption extends EncryptionProvider {
  _FakeEncryption({
    this.incomplete = false,
    this.unavailable = false,
    this.deadline,
    this.answer,
    this.clearsAnswer = false,
    this.wordsWork = true,
    this.startsFresh = false,
    this.lockRefused = false,
  });

  /// What the server says of the account's words; null = not said yet.
  bool? wordsWork;
  bool startsFresh;
  bool lockRefused;
  IdentityRestoreStage stage = IdentityRestoreStage.idle;
  int asked = 0;

  void change(void Function() how) {
    how();
    notifyListeners();
  }

  @override
  bool? get hasRecoveryPhrase => wordsWork;

  @override
  bool get restoreMayStartFresh => startsFresh;

  @override
  bool get identityUploadLocked => lockRefused;

  @override
  IdentityRestoreStage get restoreStage => stage;

  @override
  Future<bool?> requestAccountLockStatus(Duration wait) async {
    asked++;
    return null;
  }

  bool incomplete;
  bool unavailable;
  DateTime? deadline;
  String? answer;
  int retryCalls = 0;
  int cancelCalls = 0;

  /// Whether [clearIdentityResetRequestStatus] consumes [answer], as the real
  /// provider does.
  final bool clearsAnswer;

  @override
  bool get identityIncomplete => incomplete;

  @override
  bool get identityCheckUnavailable => unavailable;

  @override
  DateTime? get identityResetDeadline => deadline;

  @override
  String? get identityResetRequestStatus => answer;

  @override
  Future<void> retryE2EInit() async {
    retryCalls++;
  }

  @override
  void clearIdentityResetRequestStatus() {
    if (!clearsAnswer || answer == null) return;
    answer = null;
    notifyListeners();
  }

  @override
  void cancelIdentityReset() {
    cancelCalls++;
    deadline = null;
    notifyListeners();
  }
}

final field = find.byKey(const Key('link-gate-restore-field'));
final openButton = find.byKey(const Key('link-gate-restore'));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    AppVersionInfo.debugResetForTest();
    PackageInfo.setMockInitialValues(
      appName: 'fireplace',
      packageName: 'com.fireplace.app',
      version: '0.0.2',
      buildNumber: '42',
      buildSignature: '',
    );
  });

  /// The gate and shell both animate (spinners, skeletons), so pumpAndSettle
  /// never quiesces.
  Future<void> pumpFrames(WidgetTester tester, [int frames = 8]) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Disposes the tree so the screens' periodic timers cannot outlive the
  /// test body.
  Future<void> teardown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  /// The full logged-in AuthGate, the way FireplaceApp mounts it.
  Widget authGateHost(_FakeEncryption encryption, _FakeAuth auth) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>.value(value: auth),
        ChangeNotifierProvider<SettingsProvider>(
          create: (_) => SettingsProvider(),
        ),
        ChangeNotifierProvider<EncryptionProvider>.value(value: encryption),
        ChangeNotifierProvider<FriendsProvider>(
          create: (_) => FriendsProvider(),
        ),
        ChangeNotifierProvider<ConversationsProvider>(
          create: (_) => ConversationsProvider(),
        ),
        ChangeNotifierProvider<MessagingProvider>(
          create: (_) => MessagingProvider(),
        ),
        ChangeNotifierProvider<ConnectionProvider>(
          create: (_) => _FakeConnection(),
        ),
        // The Chats header carries the Passcode Lock padlock, so the shell
        // this host mounts needs the provider; a memory-backed one keeps the
        // suite off disk.
        ChangeNotifierProvider<PasscodeProvider>(
          create: (_) => PasscodeProvider(
            store: MemoryPasscodeStore(),
            kdf: FakePasscodeKdf(),
          ),
        ),
      ],
      child: MaterialApp(
        theme: RpgTheme.themeDataLight,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const AuthGate(),
      ),
    );
  }

  /// The gate alone, for its per-state contracts.
  Widget gateHost(
    _FakeEncryption encryption, {
    _FakeAuth? auth,
    _FakeConnection? connection,
  }) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AuthProvider>.value(value: auth ?? _FakeAuth()),
        ChangeNotifierProvider<ConnectionProvider>(
          create: (_) => connection ?? _FakeConnection(),
        ),
        ChangeNotifierProvider<EncryptionProvider>.value(value: encryption),
      ],
      child: MaterialApp(
        theme: RpgTheme.themeDataLight,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const DeviceLinkGateScreen(),
      ),
    );
  }

  testWidgets(
    'keyless enrolled install: the gate covers the shell, and the shell '
    'stays MOUNTED but offstage',
    (tester) async {
      final auth = _FakeAuth();
      await tester.pumpWidget(
        authGateHost(_FakeEncryption(incomplete: true), auth),
      );
      await pumpFrames(tester);

      expect(find.byKey(const Key('device-link-gate')), findsOneWidget);
      // F5: no VISIBLE shell on a keyless install…
      expect(find.byType(MainShell), findsNothing);
      // …but the shell is still in the tree — the socket and the guard's own
      // round trip live under it.
      expect(find.byType(MainShell, skipOffstage: false), findsOneWidget);

      await teardown(tester);
    },
  );

  testWidgets('a healthy install renders the shell and never the gate', (
    tester,
  ) async {
    // Holds its identity: a keyless install waits behind the honeycomb.
    FlutterSecureStorage.setMockInitialValues({
      'e2e_7_identity_record_v1': '{}',
    });
    await tester.pumpWidget(authGateHost(_FakeEncryption(), _FakeAuth()));
    await pumpFrames(tester);

    expect(find.byKey(const Key('device-link-gate')), findsNothing);
    expect(find.byType(MainShell), findsOneWidget);

    await teardown(tester);
  });

  testWidgets(
    'a keyless install paints no chat list before its verdict, then the gate',
    (tester) async {
      final encryption = _FakeEncryption();
      await tester.pumpWidget(authGateHost(encryption, _FakeAuth()));
      await pumpFrames(tester);

      // Issue #208: a password login on a new device painted the chat list
      // for seconds before the gate.
      expect(find.byType(MainShell), findsNothing);
      expect(find.byKey(const Key('device-link-gate')), findsNothing);

      encryption
        ..incomplete = true
        ..notifyListeners();
      await pumpFrames(tester);
      expect(find.byKey(const Key('device-link-gate')), findsOneWidget);

      await teardown(tester);
    },
  );

  testWidgets('the UNKNOWN outcome gates too — never a keyless shell', (
    tester,
  ) async {
    await tester.pumpWidget(
      authGateHost(_FakeEncryption(unavailable: true), _FakeAuth()),
    );
    await pumpFrames(tester);

    expect(find.byKey(const Key('device-link-gate')), findsOneWidget);
    expect(find.byType(MainShell), findsNothing);

    await teardown(tester);
  });

  testWidgets(
    'a phone without keys leads with the words, open without a tap, and never '
    'starts a link',
    (tester) async {
      final connection = _FakeConnection();
      await tester.pumpWidget(
        gateHost(_FakeEncryption(incomplete: true), connection: connection),
      );
      await pumpFrames(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      expect(find.text(l10n.linkGateScanBody), findsOneWidget);
      expect(field, findsOneWidget);
      expect(find.text(l10n.linkGateOldPhoneHint), findsOneWidget);
      // The page used to open a ceremony by itself and to take the account's
      // ONE slot for its answers (the lock needs that slot).
      expect(connection.emitted, isEmpty);
      expect(connection.sinks, isEmpty);
      expect(find.text(l10n.linkGateNoPrimaryQuestion), findsOneWidget);
      expect(find.byKey(const Key('link-gate-start-reset')), findsOneWidget);
      expect(find.byKey(const Key('link-gate-logout')), findsOneWidget);

      await teardown(tester);
    },
  );

  testWidgets(
    'reset-pending state: countdown + cancel, start-reset HIDDEN, the words '
    'still there',
    (tester) async {
      final encryption = _FakeEncryption(
        incomplete: true,
        deadline: DateTime.now().add(const Duration(hours: 71, minutes: 30)),
      );
      await tester.pumpWidget(gateHost(encryption));
      await pumpFrames(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      expect(find.text(l10n.linkGateResetPendingTitle), findsOneWidget);
      // The countdown rides the body copy (coarse hours, never seconds).
      expect(
        find.text(l10n.linkGateResetPendingBody(l10n.identityResetHoursLeft(71))),
        findsOneWidget,
      );
      expect(find.byKey(const Key('link-gate-cancel-reset')), findsOneWidget);
      // (lxxii) two-buttons rule: a running ceremony hides the start door.
      expect(find.byKey(const Key('link-gate-start-reset')), findsNothing);
      // The words may turn up, and they end the reset.
      expect(field, findsOneWidget);

      await tester.tap(find.byKey(const Key('link-gate-cancel-reset')));
      await pumpFrames(tester);
      expect(encryption.cancelCalls, 1);

      await teardown(tester);
    },
  );

  testWidgets('a phrase_too_new answer names why the wait is 72 h', (
    tester,
  ) async {
    final encryption = _FakeEncryption(
      incomplete: true,
      deadline: DateTime.now().add(const Duration(hours: 71)),
      answer: EncryptionProvider.identityResetPhraseTooNewStatus,
    );
    await tester.pumpWidget(gateHost(encryption));
    await pumpFrames(tester);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    expect(find.text(l10n.linkGateResetPhraseTooNew), findsOneWidget);

    await teardown(tester);
  });

  // A3-MISC-6: under the real AuthGate the Offstage shell keeps its reset
  // banner mounted, and the banner consumes the answer (clears it) in a
  // post-frame callback. The gate's lasting line must not vanish with it.
  testWidgets('the phrase_too_new line outlives the banner under the shell', (
    tester,
  ) async {
    final encryption = _FakeEncryption(
      incomplete: true,
      deadline: DateTime.now().add(const Duration(hours: 71)),
      answer: EncryptionProvider.identityResetPhraseTooNewStatus,
      clearsAnswer: true,
    );
    await tester.pumpWidget(authGateHost(encryption, _FakeAuth()));
    await pumpFrames(tester);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    expect(find.text(l10n.linkGateResetPhraseTooNew), findsOneWidget);

    await teardown(tester);
  });

  testWidgets(
    'UNKNOWN state: spinner + retry re-runs the init, no words asked for',
    (tester) async {
      final encryption = _FakeEncryption(unavailable: true);
      await tester.pumpWidget(gateHost(encryption));
      await pumpFrames(tester);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));

      expect(find.text(l10n.linkGateCheckingTitle), findsOneWidget);
      // F7: an unknown verdict must not ask for words it cannot justify.
      expect(field, findsNothing);
      expect(encryption.asked, 0);

      await tester.tap(find.byKey(const Key('link-gate-retry')));
      await pumpFrames(tester);
      expect(encryption.retryCalls, 1);

      await teardown(tester);
    },
  );

  testWidgets('logout is available from the gate and reaches the provider', (
    tester,
  ) async {
    final auth = _FakeAuth();
    await tester.pumpWidget(
      gateHost(_FakeEncryption(incomplete: true), auth: auth),
    );
    await pumpFrames(tester);

    await tester.ensureVisible(find.byKey(const Key('link-gate-logout')));
    await tester.tap(find.byKey(const Key('link-gate-logout')));
    await pumpFrames(tester);

    expect(auth.logoutCalls, 1);

    await teardown(tester);
  });

  testWidgets(
    'the phrase door renders ABOVE the reset door: the option that keeps the '
    'keys comes before the one that destroys them',
    (tester) async {
      // Pixel_7, 2026-09-22 (Run C): the restore section was the LAST item,
      // below the fold and below "Rozpocznij reset", so a wiped user read
      // "new keys after 6 h, old history lost" before finding the door that
      // restores the same identity in seconds.
      await tester.pumpWidget(gateHost(_FakeEncryption(incomplete: true)));
      await pumpFrames(tester);

      final restoreTop = tester.getTopLeft(find.byType(LinkRestoreSection)).dy;
      final resetTop = tester
          .getTopLeft(find.byKey(const Key('link-gate-start-reset')))
          .dy;
      expect(restoreTop, lessThan(resetTop));

      await teardown(tester);
    },
  );

  group('the words on the whole page', () {
    late AppLocalizations l10n;
    setUpAll(() async {
      l10n = await AppLocalizations.delegate.load(const Locale('en'));
    });

    testWidgets('checking, then the verdict: they open by themselves', (
      tester,
    ) async {
      final encryption = _FakeEncryption(unavailable: true);
      await tester.pumpWidget(gateHost(encryption));
      await pumpFrames(tester);
      expect(field, findsNothing);

      encryption.change(() {
        encryption
          ..unavailable = false
          ..incomplete = true;
      });
      await pumpFrames(tester);
      expect(field, findsOneWidget);

      await teardown(tester);
    });

    testWidgets(
      'nobody has said whether they work: no field, asked every ten seconds '
      'by ONE timer, and never again once the page is gone',
      (tester) async {
        final encryption = _FakeEncryption(incomplete: true, wordsWork: null);
        await tester.pumpWidget(gateHost(encryption));
        await pumpFrames(tester);
        expect(field, findsNothing);
        expect(find.text(l10n.linkGateWordsChecking), findsOneWidget);
        expect(encryption.asked, 1);

        // The page is built anew by anything; that must not ask anew.
        encryption.change(() {});
        await pumpFrames(tester);
        expect(encryption.asked, 1);
        await tester.pump(const Duration(seconds: 10));
        expect(encryption.asked, 2);

        await teardown(tester);
        await tester.pump(const Duration(seconds: 40));
        expect(encryption.asked, 2);
      },
    );

    testWidgets('none work: the page says so once, without the hint that says '
        'the same', (tester) async {
      final encryption = _FakeEncryption(incomplete: true, wordsWork: false);
      await tester.pumpWidget(gateHost(encryption));
      await pumpFrames(tester);

      expect(find.text(l10n.linkGateWordsOutdated), findsOneWidget);
      expect(find.text(l10n.linkGateOldPhoneHint), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(field, findsNothing);

      // New ones were made on the old phone meanwhile.
      encryption.change(() => encryption.wordsWork = true);
      await pumpFrames(tester);
      expect(field, findsOneWidget);

      await teardown(tester);
    });

    // An old phone found again after a start over on another one. Its only
    // other door is the reset, which would sign that other phone out.
    testWidgets('none work and this phone has old messages: it says so all the '
        'same, and new words made meanwhile still wait for a tap', (
      tester,
    ) async {
      final encryption = _FakeEncryption(
        startsFresh: true,
        incomplete: true,
        wordsWork: false,
      );
      await tester.pumpWidget(gateHost(encryption));
      await pumpFrames(tester);

      expect(find.text(l10n.linkGateStaleBody), findsOneWidget);
      expect(find.text(l10n.linkGateWordsOutdated), findsOneWidget);
      expect(field, findsNothing);

      encryption.change(() => encryption.wordsWork = true);
      await pumpFrames(tester);
      expect(field, findsNothing);
      expect(openButton, findsOneWidget);

      await teardown(tester);
    });

    testWidgets(
      'a phone found again, with no reset running: where to make words and '
      'when to start over speak of the OTHER phone, not of the one in the hand',
      (tester) async {
        await tester.pumpWidget(
          gateHost(_FakeEncryption(startsFresh: true, incomplete: true)),
        );
        await pumpFrames(tester);

        expect(find.text(l10n.linkGateOtherPhoneHint), findsOneWidget);
        expect(find.text(l10n.linkGateNoOtherPhoneQuestion), findsOneWidget);
        expect(find.text(l10n.linkGateNoPrimaryQuestion), findsNothing);

        await teardown(tester);
      },
    );

    testWidgets(
      'this phone has old messages: it says that they go, and takes no words '
      'before a tap, also while a reset counts down',
      (tester) async {
        final encryption = _FakeEncryption(
          startsFresh: true,
          incomplete: true,
          deadline: DateTime.now().add(const Duration(hours: 5)),
        );
        await tester.pumpWidget(gateHost(encryption));
        await pumpFrames(tester);

        expect(find.text(l10n.linkGateStaleBody), findsOneWidget);
        expect(find.text(l10n.linkGateScanBody), findsNothing);
        expect(field, findsNothing);
        expect(encryption.asked, 0);
        // The old phone is the one in the hand here.
        expect(find.text(l10n.linkGateOldPhoneHint), findsNothing);
        expect(find.text(l10n.linkGateOtherPhoneHint), findsOneWidget);

        await tester.ensureVisible(openButton);
        await tester.tap(openButton);
        await pumpFrames(tester);
        expect(field, findsOneWidget);
        expect(find.text(l10n.linkGateWordsStartFresh), findsOneWidget);

        await teardown(tester);
      },
    );

    testWidgets(
      'it turns out late that messages would go: the field closes, and what '
      'was typed is still there after the tap',
      (tester) async {
        final encryption = _FakeEncryption(incomplete: true);
        await tester.pumpWidget(gateHost(encryption));
        await pumpFrames(tester);
        await tester.enterText(field, 'abandon ability');

        encryption.change(() => encryption.startsFresh = true);
        await pumpFrames(tester);
        expect(field, findsNothing);

        await tester.ensureVisible(openButton);
        await tester.tap(openButton);
        await pumpFrames(tester);
        expect(find.text('abandon ability'), findsOneWidget);

        await teardown(tester);
      },
    );

    testWidgets(
      'the server only refused these keys: nothing is erased, so nothing is '
      'said of it and the words are open',
      (tester) async {
        await tester.pumpWidget(gateHost(_FakeEncryption(lockRefused: true)));
        await pumpFrames(tester);

        expect(find.text(l10n.linkGateStaleBody), findsNothing);
        expect(find.text(l10n.linkGateScanBody), findsOneWidget);
        expect(field, findsOneWidget);

        await teardown(tester);
      },
    );

    testWidgets('typed words outlive a countdown that comes and goes', (
      tester,
    ) async {
      final encryption = _FakeEncryption(incomplete: true);
      await tester.pumpWidget(gateHost(encryption));
      await pumpFrames(tester);
      await tester.enterText(field, 'abandon ability');

      encryption.change(
        () => encryption.deadline = DateTime.now().add(
          const Duration(hours: 5),
        ),
      );
      await pumpFrames(tester);
      expect(find.text('abandon ability'), findsOneWidget);
      encryption.change(() => encryption.deadline = null);
      await pumpFrames(tester);
      expect(find.text('abandon ability'), findsOneWidget);

      await teardown(tester);
    });

    testWidgets('a restore that runs is seen, whatever is learned meanwhile', (
      tester,
    ) async {
      final encryption = _FakeEncryption(incomplete: true);
      await tester.pumpWidget(gateHost(encryption));
      await pumpFrames(tester);

      encryption.change(() {
        encryption
          ..stage = IdentityRestoreStage.rebinding
          ..startsFresh = true
          ..wordsWork = false;
      });
      await pumpFrames(tester);
      expect(find.text(l10n.linkGateRestoring), findsOneWidget);

      await teardown(tester);
    });
  });
}
