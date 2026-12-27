import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../providers/connection_provider.dart';
import '../providers/conversations_provider.dart';
import '../providers/encryption_provider.dart';
import '../services/backup/history_backup.dart';
import '../services/backup/history_backup_service.dart';
import '../services/contacts/contact_store.dart';

/// The history backup over the app's own stores, for every screen that offers
/// it. The providers are read from [context] now, not when they are needed: a
/// caller goes on across awaits, and reading one off a disposed element would
/// throw there.
HistoryBackupService historyBackupOf(
  BuildContext context, {
  HistoryBackupCodec? codec,
}) {
  final encryption = context.read<EncryptionProvider>().encryptionService;
  final conversations = context.read<ConversationsProvider>();
  final connection = context.read<ConnectionProvider>();
  return HistoryBackupService(
    open: () => encryption.contentKv,
    codec: codec,
    allocateLocalIds: (count) async =>
        conversations.contactStore?.allocateLocalIds(count),
    tombstones: encryption.boxTombstoneSnapshot,
    restoreContacts: (contacts) async =>
        conversations.contactStore?.restoreFromFile(contacts),
    onImported: () {
      encryption.forgetWireClaims();
      connection.historyArrived();
    },
  );
}
