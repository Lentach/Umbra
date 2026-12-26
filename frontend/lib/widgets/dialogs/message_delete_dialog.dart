import 'dart:async';

import 'package:flutter/material.dart';
import '../../l10n/app_localizations.dart';
import '../../models/message_model.dart';
import '../../providers/messaging_provider.dart';
import '../../utils/message_ids.dart';
import '../glass/glass_dialog.dart';

/// Asks how [message] is to be deleted, and does it.
///
/// The dialog says and offers what was true when it opened. An unsent message
/// may be tried or go out while it is open: "for me" would then delete here
/// what the friend has, unsaid. It asks again instead.
Future<void> askToDeleteMessage(
  BuildContext context,
  MessagingProvider messaging,
  MessageModel message, {
  required bool isMine,
}) {
  final asked = messaging.rowNow(message);
  // The bubble may be another one by then; the navigator stays.
  final above = Navigator.of(context, rootNavigator: true).context;
  return showMessageDeleteDialog(
    context: context,
    isMine: isMine,
    messageId: asked.id,
    wireId: asked.wireId,
    mayHaveArrived: asked.triedAt != null,
    onDeleteForMe: () {
      final now = messaging.rowNow(asked);
      final went = now.id != asked.id;
      if (!went && (now.triedAt == null || asked.triedAt != null)) {
        messaging.deleteMessage(asked.id, forEveryone: false);
      } else if (above.mounted) {
        unawaited(askToDeleteMessage(above, messaging, now, isMine: isMine));
      }
    },
    onDeleteForEveryone: () =>
        messaging.deleteMessage(asked.id, forEveryone: true),
  );
}

Future<void> showMessageDeleteDialog({
  required BuildContext context,
  required bool isMine,
  required int messageId,
  required VoidCallback onDeleteForMe,
  required VoidCallback onDeleteForEveryone,
  String? wireId,
  bool mayHaveArrived = false,
}) {
  final l10n = AppLocalizations.of(context);
  // A server row, or a box message named by its wire id (item 4).
  final showForEveryone = isMine && hasActionTarget(messageId, wireId: wireId);
  return showDialog<void>(
    context: context,
    builder: (ctx) => GlassDialog(
      title: Text(l10n.messageDeleteDialogTitle),
      content: mayHaveArrived ? Text(l10n.messageDeleteMayHaveArrived) : null,
      actions: [
        TextButton(
          onPressed: () {
            Navigator.pop(ctx);
            onDeleteForMe();
          },
          child: Text(l10n.messageDeleteForMe),
        ),
        if (showForEveryone)
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              onDeleteForEveryone();
            },
            child: Text(
              l10n.messageDeleteForEveryone,
              style: TextStyle(color: Theme.of(ctx).colorScheme.error),
            ),
          ),
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(MaterialLocalizations.of(ctx).cancelButtonLabel),
        ),
      ],
    ),
  );
}
