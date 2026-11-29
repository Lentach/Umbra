import '../l10n/app_localizations.dart';
import 'account_lock_arming.dart';

/// The ONE place that turns how an arming run ended into words for the
/// person, so the lock screen, the registration door and the Devices screen
/// never disagree about what happened. Null for [AccountLockStatus.armed] and
/// [AccountLockStatus.cancelled]: nothing to report.
///
/// [accountLocked] is the provider's current state: a run that ended
/// [AccountLockStatus.notEligible] on an account that IS locked is not a
/// failure to report as "nothing protects the account yet".
String? accountLockMessage(
  AppLocalizations l10n,
  AccountLockStatus status, {
  required bool? accountLocked,
}) => switch (status) {
  AccountLockStatus.armed || AccountLockStatus.cancelled => null,
  AccountLockStatus.notEligible =>
    accountLocked == true ? l10n.secureAccountDone : l10n.accountLockFailedBody,
  AccountLockStatus.busy => l10n.secureAccountBusy,
  AccountLockStatus.lockStateUnknown => l10n.secureAccountStateUnknown,
  AccountLockStatus.lockedWithoutKey => l10n.secureAccountLockedNoKey,
  AccountLockStatus.wrongWords => l10n.secureAccountWrongWords,
  AccountLockStatus.fetchFailed => l10n.secureAccountFetchFailed,
  AccountLockStatus.noStoredCopy => l10n.secureAccountNoCopy,
  AccountLockStatus.storeFailed => l10n.secureAccountStoreFailed,
  AccountLockStatus.mintFailed ||
  AccountLockStatus.publishTimeout ||
  AccountLockStatus.enrolFailed => l10n.accountLockFailedBody,
};

/// The dialog title for a run that did not arm: "not locked yet" is only
/// right when the account really is not locked.
String accountLockTitle(AppLocalizations l10n, AccountLockStatus status) =>
    switch (status) {
      AccountLockStatus.lockedWithoutKey => l10n.accountLockLockedNoKeyTitle,
      AccountLockStatus.lockStateUnknown => l10n.accountLockStateUnknownTitle,
      _ => l10n.accountLockFailedTitle,
    };
