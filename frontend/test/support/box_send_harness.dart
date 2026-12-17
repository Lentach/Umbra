import 'dart:async';

import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/box/box_frame.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'box_links.dart';
import 'box_send_fakes.dart';
import 'chat_seed.dart';

export 'box_send_fakes.dart';

/// `encryptForFriend` as a friend sealer calls it: under a permit taken
/// first, in the same step (null while the gate is closed).
extension FriendSeal on MessagingProvider {
  Future<BoxFrame?> sealForFriend(
    int userId,
    int deviceId,
    String json, {
    bool fresh = false,
  }) {
    final permit = friendPermitForTest(userId);
    if (permit == null) return Future.value();
    return encryptForFriend(
      userId,
      deviceId,
      json,
      fresh: fresh,
      permit: permit,
    );
  }
}

/// One chat (id 10) between user 1 (this device's account) and Bob (2), a
/// [MessagingProvider] over a fake box, and every socket emit it makes.
class BoxSendHarness {
  BoxSendHarness._(
    this.conversations,
    this.encryption,
    this.outbox,
    this.crypto,
    this.emitted,
  ) {
    provider = newProvider();
  }

  /// The provider under test; a restart test replaces it with
  /// [newProvider].
  late MessagingProvider provider;
  final ConversationsProvider conversations;
  final SendEncryption encryption;
  final SendOutbox outbox;
  final ReversingMediaCrypto crypto;

  /// Every event the provider emitted on the account socket.
  final List<String> emitted;

  /// [timer]: the chat's disappearing timer, in seconds. [encryption] and
  /// [outbox] swap in a scripted fake ([ScriptedSendEncryption],
  /// [ScriptedSendOutbox]); the caller keeps its own typed reference.
  static Future<BoxSendHarness> create({
    int? timer,
    SendEncryption Function(EncryptionService store)? encryption,
    SendOutbox? outbox,
  }) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final service = EncryptionService();
    await service.initialize(
      1,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    // Box-ready a moment ago: a held peer list is kept (decision 51).
    await service.markBoxListsReady(DateTime.now().millisecondsSinceEpoch);
    final conversations = ConversationsProvider()..setCurrentUserId(1);
    seedConversations(conversations, [boxSendConversation(timer: timer)]);
    conversations.openConversation(10);
    return BoxSendHarness._(
      conversations,
      encryption?.call(service) ?? SendEncryption(service),
      outbox ?? SendOutbox(),
      ReversingMediaCrypto(),
      [],
    );
  }

  /// A provider over this harness's fakes: the first one, or the app
  /// started again on the same device.
  MessagingProvider newProvider() => MessagingProvider()
    ..setConversationsProvider(conversations)
    ..setEncryptionProvider(encryption)
    ..setCurrentUserId(1)
    ..setToken('tok')
    ..setIncomingMessageSoundEnabledForTest(false)
    ..onConnect(false)
    ..setActiveConversationIdForTest(10)
    ..setEmitCallback((event, data) => emitted.add(event))
    ..boxLinks.wire(outbox: outbox)
    ..setMediaCryptoForTest(crypto);

  /// Bob (2) on devices [live]; every one of [addressed] (default: all of
  /// them) handed us a queue.
  void bob(List<int> live, {List<int>? addressed}) {
    encryption.lists[2] = enrolledList([...live]);
    outbox.addresses[2] = {for (final d in addressed ?? live) d: boxAddress(d)};
    provider.refreshBoxDeviceLists();
  }

  Future<void> pump([int turns = 40]) async {
    for (var i = 0; i < turns; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  void dispose() => provider.dispose();
}
