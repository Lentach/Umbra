import 'package:flutter/material.dart';
import '../../l10n/app_localizations.dart';
import '../glass/glass_dialog.dart';

/// What the person chose at logout.
enum LogoutChoice {
  /// The default: end the session, keep this device's keys and history.
  keepData,

  /// Also remove everything Umbra keeps in this browser (every account that
  /// used it: the erase is the whole-origin wipe).
  eraseBrowserData,
}

/// Web logout prompt (metadata audit 2026-12-14, item g1). A plain browser tab
/// may be shared, and logout alone keeps history, Signal keys, contacts and
/// attachment copies by design, so the person can opt in to removing them.
///
/// The checkbox starts UNCHECKED: keeping the keys is the owner's rule (an
/// accidental erase loses history), and the opt-in carries the warning that it
/// takes every account of this browser. Null = cancelled.
Future<LogoutChoice?> showLogoutDialog(BuildContext context) =>
    showDialog<LogoutChoice>(
      context: context,
      builder: (_) => const _LogoutDialog(),
    );

class _LogoutDialog extends StatefulWidget {
  const _LogoutDialog();

  @override
  State<_LogoutDialog> createState() => _LogoutDialogState();
}

class _LogoutDialogState extends State<_LogoutDialog> {
  bool _erase = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return GlassDialog(
      title: Text(l10n.logoutConfirmTitle),
      // Not a ListTile: the dialog's glass surface paints its own background,
      // which hides a ListTile's ink (and trips its debug assertion).
      content: MergeSemantics(
        child: GestureDetector(
          key: const Key('logout-erase-browser-data'),
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _erase = !_erase),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Checkbox(
                value: _erase,
                onChanged: (v) => setState(() => _erase = v ?? false),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.logoutEraseBrowserData,
                        style: textTheme.titleSmall,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        l10n.logoutEraseBrowserDataDetail,
                        style: textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('logout-confirm'),
          onPressed: () => Navigator.of(context).pop(
            _erase ? LogoutChoice.eraseBrowserData : LogoutChoice.keepData,
          ),
          style: _erase
              ? FilledButton.styleFrom(
                  backgroundColor: colorScheme.error,
                  foregroundColor: colorScheme.onError,
                )
              : null,
          child: Text(_erase ? l10n.logoutEraseAction : l10n.logout),
        ),
      ],
    );
  }
}
