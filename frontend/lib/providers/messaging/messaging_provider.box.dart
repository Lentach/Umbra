part of '../messaging_provider.dart';

/// Box deliveries as the shell still holds them: the name the box inbox
/// calls for each journaled delivery ([InboundReader] reads it), and the
/// calm hold of a friend frame under a foreign key (plan B3, [ForeignHolds]).
///
/// The send side lives in [MessageOutbox].
extension MessagingBox on MessagingProvider {
  /// Reads one journaled delivery from [peer] ([InboundReader.consume]). True
  /// when finished with it; false to be offered again (`BoxInbox.drain`).
  Future<bool> consumeBoxEntry(BoxInboxEntry entry, ContactRecord? peer) =>
      _outbox.holding(() => _inbound.consume(entry, peer));

  /// What a calm hold of [peerId] shows, or null when none waits.
  CalmHoldState? calmHoldState(int peerId) => _holds.stateOf(peerId);

  /// The tap on [peerId]'s calm line ([ForeignHolds.confirm]).
  Future<void> confirmCalmHold(int peerId) => _holds.confirm(peerId);

  /// [peerId] stops being a friend (unfriend, block, their goodbye): a calm
  /// line goes with it, and what waited to be sent becomes ordinary failed
  /// rows ([conversationIds] names chats already taken off the list).
  void onFriendshipEnded(
    int peerId, {
    Iterable<int> conversationIds = const [],
  }) {
    _holds.end(peerId);
    unawaited(_outbox.endFriend(peerId, conversationIds));
  }
}
