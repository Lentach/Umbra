import '../services/box/box_session.dart';
import '../services/contacts/contact_store.dart';
import 'messaging_provider.dart';

/// All that a box [session] asks of the messaging side, and tells it: every
/// delivery is read by [messaging], which knows the peer only through its
/// contact record, and what [messaging] sends goes through the same session.
///
/// The one place. The app wires its session here (`ConnectionProvider`, which
/// adds what needs its other providers), and so does a test that runs a
/// [MessagingProvider] over a real session: a wire added for the one is there
/// for the other. [onEachReady] is what else happens at every box ready.
void wireMessagingToBox(
  BoxSession session,
  MessagingProvider messaging,
  ContactStore contacts, {
  void Function()? onEachReady,
}) {
  session
    ..consumer = ((entry) => messaging.consumeBoxEntry(
      entry,
      contacts.byUserId(entry.peerUserId),
    ))
    ..encryptForOwnDevice = messaging.encryptForOwnDevice
    ..ownLiveDevices = messaging.ownLiveDevices
    // Item 5: existing friendships move onto the box.
    ..encryptForFriend = messaging.encryptForFriend
    // Option C: a calm hold closes the friend write gate (the red
    // key-change bar never does: owner decision 2026-11-27).
    ..calmHeld = messaging.hasCalmHold
    ..friendLiveDevices = messaging.friendLiveDevices
    ..cachedFriendLiveDevices = messaging.cachedFriendLiveDevices
    ..friendSessionUsable = messaging.friendSessionUsable
    // E114b: a friend's request queues come from a handle lookup.
    ..friendAddressLookup = messaging.lookupFriendAddresses
    // Slice (e): a new device's handoff carries its account's list.
    ..ownDeviceList = messaging.ownDeviceList
    ..friendRevokedDevices = messaging.friendRevokedDevices
    ..onBoxReady = messaging.onBoxReady
    // E19n: a box connection that came back on its own sends again
    // what a device is still owed. What waits in line goes once the inbox of
    // that connection is read (#479).
    ..onEachReady = () {
      messaging
        ..resendOwedFrames()
        ..kickSendPumps();
      onEachReady?.call();
    }
    // What the box held is read: the line of waiting messages goes.
    ..onCaughtUp = messaging.onBoxCaughtUp
    // The journal was judged: the last clause of the gate.
    ..onJournalJudged = messaging.kickSendPumps
    // The labelling of untagged addresses ended: what waited for it
    // goes out by itself (review P2-1).
    ..onAddressesLabelled = messaging.kickSendPumps
    // Slice (g): one delivered receipt per drain (E61d).
    ..onReadsIdle = messaging.onBoxReadsIdle;
}
