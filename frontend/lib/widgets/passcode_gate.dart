import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../providers/auth_provider.dart';
import '../providers/connection_provider.dart';
import '../providers/encryption_provider.dart';
import '../providers/passcode_provider.dart';
import '../screens/passcode_unlock_screen.dart';
import '../screens/storage_loss_screen.dart';
import '../services/backup/storage_loss.dart';
import '../services/local_data_eraser.dart';
import '../utils/e2e_diag_log.dart';
import '../utils/erase_this_device.dart';
import '../utils/privacy_curtain.dart';
import 'input/composer_keyboard_signals.dart';
import 'passcode_curtain.dart';

/// Wraps the whole app below `MaterialApp.builder`, so the lock covers every
/// pushed route and the bottom nav — not just the shell.
///
/// The guarded subtree is hidden with [Offstage], never unmounted: tearing
/// down `MainShell` would drop the socket, the active conversation and any
/// in-flight send, and this app's reconnect path is where its worst field bugs
/// have lived. Offstage skips paint, hit-testing and semantics, so the content
/// is unreachable while its state stays intact.
///
/// It tells the lock that the app is left and comes back, because it stands
/// from the first frame on. `MainShell` does not: it waits for the sign-in to
/// be restored, and the app can be left before that.
class PasscodeGate extends StatefulWidget {
  const PasscodeGate({super.key, required this.child, LocalDataEraser? eraser})
    : _eraser = eraser;

  final Widget child;

  /// Injectable so widget tests can prove the destructive path runs without
  /// wiping the test host's own stores.
  final LocalDataEraser? _eraser;

  @override
  State<PasscodeGate> createState() => _PasscodeGateState();
}

class _PasscodeGateState extends State<PasscodeGate>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Left before this gate stood (during the splash): nobody heard it, and the
    // next signal would be the one of coming back. After the build, because the
    // lock may answer by redrawing.
    final now = WidgetsBinding.instance.lifecycleState;
    if (now != null && now != AppLifecycleState.resumed) {
      scheduleMicrotask(() {
        if (mounted) didChangeAppLifecycleState(now);
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final passcode = context.read<PasscodeProvider>();
    unawaited(
      _tell(
        state == AppLifecycleState.resumed
            ? passcode.evaluateOnForeground
            : passcode.noteBackgrounded,
      ),
    );
  }

  /// A store that fails is recorded, never thrown into the frame: the state as
  /// it stands goes on covering the app, or not.
  Future<void> _tell(Future<void> Function() signal) async {
    try {
      await signal();
    } on Object catch (e) {
      E2eDiagLog.add('PASSCODE_LIFECYCLE_FAIL', {
        'errorType': e.runtimeType.toString(),
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final passcode = context.watch<PasscodeProvider>();
    return ValueListenableBuilder<bool>(
      valueListenable: composerNativePickerActive,
      builder: (context, pickerActive, _) => ValueListenableBuilder<bool>(
        // The link ceremony is the picker's twin (amendment (lxxvi) clause 2):
        // its scanner/permission surfaces hide the page, and a DOM curtain
        // over the QR would flash mid-ceremony exactly like one over the
        // composer. Listened here so an arm/disarm happens on the flip, not
        // on the next unrelated rebuild.
        valueListenable: linkCeremonyActive,
        builder: (context, ceremonyActive, _) =>
            _body(context, passcode, pickerActive || ceremonyActive),
      ),
    );
  }

  Widget _body(
    BuildContext context,
    PasscodeProvider passcode,
    bool departureExempt,
  ) {
    final state = passcode.state;
    // `unknown` counts as covered: the credential has not been read yet, and
    // painting the shell for one frame on every cold start of a locked app
    // would defeat the point.
    final covered =
        state == PasscodeLockState.locked || state == PasscodeLockState.unknown;
    // The curtain is painted OVER the app rather than Offstage-ing it: the
    // subtree may hold a pending `<input type=file>` (the attach picker), and
    // un-painting it mid-pick is the (2026-08-21) lost-pick shape again.
    final curtained = !covered && passcode.curtained;

    // The DOM curtain (web/index.html) is shown by the page itself on blur —
    // no Flutter frame needed — and at boot when a passcode is enabled. It is
    // lifted HERE, after a frame that paints the state replacing it: the lock
    // screen, or the app once the return verdict said "still inside the
    // window". Lifting any earlier is the chat-for-one-frame flash again.
    // Disarmed for the attach picker span (`composerNativePickerActive`) and
    // for a live link ceremony (`linkCeremonyActive`): the OS sheet / scanner
    // hides the page, and a curtain would flash when it closes — the same
    // exemption the immediate lock has.
    armDomCurtain(passcode.isEnabled && !departureExempt);
    if (state != PasscodeLockState.unknown && !curtained) {
      WidgetsBinding.instance.addPostFrameCallback((_) => hideDomCurtain());
    }
    return Stack(
      children: [
        Positioned.fill(
          child: Offstage(offstage: covered, child: widget.child),
        ),
        // BELOW the lock layers, and Offstage under the same `covered` flag
        // that hides the app. Paint order alone would already keep it behind
        // an opaque lock screen; the Offstage is the second half, so a locked
        // device cannot leak this surface through a hit test, a semantics
        // walk, or a lock layer that is ever less than fully opaque. The
        // storage-loss notice names what this account lost — it is content,
        // and content lives behind the passcode.
        Positioned.fill(
          child: Offstage(offstage: covered, child: const _StorageLossLayer()),
        ),
        if (covered)
          Positioned.fill(
            child: state == PasscodeLockState.unknown
                ? const PasscodeCurtain()
                : PasscodeUnlockScreen(onErase: () => _erase(context)),
          ),
        if (curtained) const Positioned.fill(child: PasscodeCurtain()),
      ],
    );
  }

  /// The only way past a forgotten code (owner ruling 2026-09-04): sign out,
  /// destroy every local store, and only then lift the gate
  /// ([eraseThisDevice] holds the order). A login that cannot be removed keeps
  /// the gate down and everything as it is; the person can try again.
  Future<LocalDataEraseReport> _erase(BuildContext context) {
    final auth = context.read<AuthProvider>();
    final connection = context.read<ConnectionProvider>();
    final passcode = context.read<PasscodeProvider>();
    final l10n = AppLocalizations.of(context);
    return eraseThisDevice(
      signOut: auth.logoutForErase,
      disconnect: () => connection.disconnect(isLogout: true),
      forgetKeys: passcode.forgetKeysForErase,
      eraser: widget._eraser ?? DeviceLocalDataEraser(),
      reportPartial: () => auth.showNotice(
        kIsWeb ? l10n.logoutErasePartial : l10n.erasePartialDevice,
      ),
      rereadPasscode: passcode.initialize,
    );
  }
}

/// Holds the storage-loss surface on screen for exactly as long as the boot
/// latch stands, and only for a signed-in account.
///
/// A [ValueListenableBuilder] rather than a per-build read of a static: the
/// latch is set while the content store opens, which is strictly AFTER this
/// layer first mounts, and a widget that read a false static registered no
/// dependency on anything — nothing would ever ask it to look again, and a
/// `const` instance is not even rebuilt when its parent is.
class _StorageLossLayer extends StatelessWidget {
  const _StorageLossLayer();

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: StorageLoss.listenable,
    builder: (context, lost, _) {
      if (!lost) return const SizedBox.shrink();
      // No account, nothing to name a loss against: a signed-out user is
      // looking at a login screen, and a full-screen accusation there is
      // about a device state they cannot act on yet. Watched, not read, so
      // the surface appears the moment they do sign in.
      final userId = context.watch<AuthProvider>().currentUser?.id;
      if (userId == null) return const SizedBox.shrink();
      // The device-link gate outranks this notice. This layer sits above the
      // WHOLE navigator — `AuthGate`'s gate included — and a Keystore-only
      // loss takes the Signal identity down with the store, so the boot
      // latches the loss and opens the gate in the same second (Pixel_7,
      // 2026-09-22, Run C′). Painted first, this file-only screen covered the
      // gate's phrase door — the ONE path that brings the account keys back —
      // with copy that never mentioned the identity. The latch is process-
      // scoped, so yielding costs nothing: the notice appears the moment the
      // gate releases, which is exactly when history is the next question.
      final gated = context.select<EncryptionProvider, bool>(
        (e) =>
            e.needsDeviceLink || e.identityCheckUnavailable || e.keepKeysPending,
      );
      if (gated) return const SizedBox.shrink();
      // `acknowledge()` writes the same notifier, so the dismiss needs no
      // callback of its own — the builder simply runs again with false.
      return StorageLossScreen(userId: userId, onDismiss: () {});
    },
  );
}
