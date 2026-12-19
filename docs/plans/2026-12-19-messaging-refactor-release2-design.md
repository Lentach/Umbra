# Messaging refactor: release 2 design gate (step 2.2)

**Written:** 2026-12-19, master `777188e7` (web 0.2.130 live). **Status:** owner's go on 2026-12-19 (program §2.1 item 25): leftover in §4 accepted, step 2.2-1 next. Code wins over this file; the program doc and the plan win on rules.

## 0. Verdict

Release 2 is three PRs, as the plan says, with three changes to the plan's rows: the receipt module also takes the peer's typing indicator, the retry ladder is its own small module inside PR 2.2-2, and the photo module takes only the sending half (no `PeopleSink`, no signal). Expected after release 2 (estimates by counted line ranges; measured on each PR's baseline diff):

| Number | Now (`777188e7`, measured) | After 2.2-1 | After 2.2-2 | After 2.2-3 | Target |
|---|---|---|---|---|---|
| S state fields | 66 | 54 | 50 | **43** | ≤ 48 |
| W wiring fields | 10 | 9 | 9 | **9** | never up |
| M module references | 7 | 8 | 10 | **11** | each with its logic |
| P public members | 119 | 119 | 119 | **119** | never up |
| L library lines | 11,420 | ≈ 11,040 | ≈ 10,700 | **≈ 10,455** | ≤ 10,500 |

- L on master is 11,420, not the 11,411 of program §6 (measured on `525638a5`; F3 added the rest). The L margin is about 45 lines, inside the ±50 error of the estimates. **Stop rule:** if 2.2-1 and 2.2-2 together measure above 10,745, 2.2-3 cannot close the gap; the lead reports to the owner then, not at the release (program §3.4).
- Every module keeps its notifications where they are; no behaviour, wire, stored-key or composer change.
- One owner decision is needed (§6): the photo module still calls three sealing functions of the old class until release 5.

## 1. How it was decided

- Six designs, two per PR, each written independently under an opposite constraint from the same brief (`messaging-refactor-archive/release-2-gate/brief.md`): narrow vs deep receipts, ladder inside vs outside, photo with vs without a signal.
- Two Opus reviewers stress-tested all six: one against the program's rules, one against the code (behaviour drift, reset tables cell by cell, whether each named test really goes red under its mutant). Both files are in the same folder (`review-rules.md`, `review-code.md`).
- Neither reviewer found a behaviour change in any design's MOVE. They found two blockers (a module asking the shell to rewrite rows; a bare-wrapper port), about 10 mutants whose named test could not go red, one false "equivalent mutant", and one test pattern that cannot see `clearAll` (§5).
- Process note: five of the six designers ran on a smaller model than set (the result header says so, the model switch did not stick). That is why every claim below comes from a reviewer who re-opened the code, not from a designer.

## 2. PR 2.2-1: `SignalSender` (receipts, typing, voice indicator)

**Chosen:** `design-SigNarrow.md` plus the peer's typing and voice indicator from `design-SigDeep.md` (review-rules §1, §4). Not taken from SigDeep: the read-report row scan, the inbound receipt take and the test override, because they make the module ask the shell to rewrite rows and claim send guards (program §2.1 item 3); both belong to `InboundReader` (2.4).

```dart
// services/messaging/shell_notice.dart: the ONE rule-4 notice type of the program
final class ShellNotice {             // one listener (the shell's notifyListeners), no try, same stack
  void listen(void Function() listener);   // asserts a single listener
  void raise();
}

// services/messaging/signal_sender.dart
enum SignalReset { freshConnect, reconnect, disconnect, signOut, dispose }

abstract interface class OwedReceiptStore {   // implemented by EncryptionSignalPort (the one holder)
  bool get isWired;
  Future<Map<int, Map<String, int>>> owedDelivered(int own);
  Future<void>? oweDelivered(int own, int peer, String wire);         // provider?. : a missing provider stays a no-op
  Future<void> dropOwedDelivered(int own, int peer, List<String> wires);
}

Iterable<List<String>> receiptChunks(List<String> wireIds);   // used by the module and the shell's read report

final class SignalSender {
  SignalSender({required AccountView account, required FrameSender frames,
      required BoxLinkSource box, required OwedReceiptStore owed, Random? random});
  bool Function() receiptsAndTyping;        // the device-local switch, read at every check
  Random random;                            // test seam (today boxOwedRandom)
  final ShellNotice indicatorsChanged;
  // arrival confirmations (rcpt d)
  void onReadsIdle(); void owe(MessageModel msg);
  Future<void> flushOwed({int? onlyPeer, bool includeWaiting = false});
  void retryOwed({int? peer}); void forgetPeer(int friend);
  // read-report dedupe (the scan itself stays in the shell until 2.4)
  bool markReadReported(int peer, String wire); void unmarkReadReported(int peer, String wire);
  // our typing and voice
  void typing(int peer, int conversationId);
  void recordingVoice(int peer, int conversationId, {required bool isRecording});
  Future<bool> send(int peer, Map<String, dynamic> envelope, BoxSendMode mode);
  // the peer's typing and voice
  void showTyping(int conversationId, E2eTyping typing);   // today _showBoxTyping, 3 notifications → raise()
  void peerMessageArrived(int conversationId);             // today history.dart:117-123
  bool isPeerTyping(int conversationId); bool isPeerRecordingVoice(int conversationId);
  void reset(SignalReset kind);
}
```

- **Leaves the class:** `boxOwedRandom`, `_boxOwedTimer`, `_boxOwedDue`, `_boxOwedFlushing`, `_boxOwedRerun`, `_boxReadReported`, `_boxTypingSentAt`, `_boxVoiceResends`, `_boxVoiceTimers`, `_typingStatus`, `_typingTimers`, `_partnerRecordingVoice` (S −12) and `receiptsAndTyping` (W −1). `_cancelBoxVoiceTimers` stays one function, inside the module.
- **Stays on the shell by name** (P 0, no test body edited): `receiptsAndTyping` and `boxOwedRandom` as get/set forwards (a pair counts once in P; `@visibleForTesting` on the getter only), `onBoxReadsIdle` (torn off by `connection_provider.dart:596`, 22 test calls), `isPartnerTyping` / `isPartnerRecordingVoice` (a test fake overrides them). The composer members `sendTypingIndicator` / `sendRecordingVoiceIndicator` (`send.dart:533-546`) stay byte-identical: `_sendBoxTyping` and `_sendBoxRecordingVoice` remain as one-line private forwards, so mutant E05 keeps its anchor and no composer question arises.
- **Stays in the shell until 2.4:** `_takeBoxSignal` (calls `showTyping`), `_takeBoxReceipt`, the read-report scan `_sendBoxReadReceipt` / `_reportBoxRead` / `_markBoxRead`, `_boxSeenMarked`.
- **Additions to release-1 interfaces:** `AccountView.disposed` (`AccountScope` already has it).
- **Reset table** (one call per site, at the site's first moved line; every line crossed is synchronous):

| Kind (site) | Clears (today's lines) | Keeps |
|---|---|---|
| freshConnect (`onConnect(false)`) | typing status, typing timers, both voice timer maps, peer voice (`MP:1012-1018`); owed timer + due + rerun, read-reported, typing-sent-at (`MP:1035,1036,1038`) | flushing set, switch, random |
| reconnect (`onConnect(true)`) | `MP:1058-1064` | owed batch, read-reported, throttle |
| disconnect (`onDisconnect`) | typing timers, both voice timer maps (`MP:1085-1089`) | **typing status and peer voice** (today's quirk: the dots stay until a connect) |
| signOut (`clearAll`) | `MP:1095-1101`, `MP:1130,1131,1133` | flushing set, switch, random |
| dispose | owed timer (`MP:1176`); the rest through `onDisconnect()` at `MP:1175`, after `_account.dispose()` | |

- **Notifications:** the three in `_showBoxTyping` (`rcpt:530,540,546`) become `indicatorsChanged.raise()` at the same lines; the shell registers `notifyListeners` once. Commit 1 already makes that change (behaviour equal), so the commit-2 tests observe the notice through the adapter. Library `notifyListeners()` sites 64 → 61. `peerMessageArrived` must NOT raise: `history.dart:124` stays in the shell after it and is the one notification of an arrival.
- **Placement:** the disconnect call sits after `MP:1084` (the first moved line), which keeps mutant U06's anchor.
- **Still reaching the shell at merge:** nothing new. Inherited: `FrameSender`'s `_boxLists` (plan row 2.1-3, removed in 2.4). Co-owned invariant named for 2.4: the read-report dedupe set is written by the shell's scan through `mark`/`unmarkReadReported`.
- **Mutants for commit 2:** SigNarrow G01-G09, G11-G15; G10 rewritten as "a `full` answer to a typing frame pauses nothing" (a `peerOnly` route never targets a paused device, `frame_sender.dart:204-207`); G03 holds `deliverOne`, not the store read. Indicator faults: the raise at `rcpt:546` removed (one notification per typing frame taken), the disconnect reset clearing typing status (the quirk), `history:117-123` not clearing the dots on arrival, the voice expiry timer not removed. A raise added inside `peerMessageArrived` (the inbound notification-count test goes red). Shell: G16 (`clearAll`'s kind swapped to `reconnect`) through the §5 pattern. Re-point N02 and N03 (`history:123-124`).
- **ΔL ≈ −380** (SigNarrow −307, indicators ≈ −81, composer forwards +8; the code reviewer recounts −385).

## 3. PR 2.2-2: `OwedFrameLadder` + `ActionSender` (one PR, two modules)

**Chosen:** `design-ActLadderOut.md`. Both ladder designs are behaviour-equivalent; the ladder goes OUT because message frames already owe through it (`'msg|…'` keys, `box_send.dart:240-249`) and the big outbox PR (2.3-1) should not have to cut it out of the action module later. This closes the plan's open question (plan §2.1 B).

```dart
// services/messaging/owed_frames.dart
abstract interface class OwedFrames {
  int nextSeq();     // the ONE counter of actions and messages (box_actions:174, box_send:242)
  void owe(String key, {required int seq, required int peer, required bool message,
      required String json, required String copyJson, required Set<int> peerDevices, required Set<int> siblings});
  void drop(String key);
  void retryNow();
  void reset(SendReset kind);
}
final class OwedFrameLadder implements OwedFrames {
  OwedFrameLadder({required AccountView account, required BoxLinkSource box, required FrameSender frames});
}

// services/messaging/action_sender.dart
final class ActionSender {
  ActionSender({required AccountView account, required BoxLinkSource box, required ChatDirectory chats,
      required FrameSender frames, required OwedFrames owed});
  Future<bool> send(int conversationId, String type, WireKey target,
      {required DateTime sentAt, String? emoji, bool? on, String content = ''});
  Stream<BoxActionFailure> get failures;
  void reportFailure(BoxActionFailure failure);
  void reset(SendReset kind);
}
// ChatDirectory gains: int? peerOf(int conversationId, {required int own});
```

- **Leaves the class:** `_boxActionRetries`, `_boxActionSendSeq` (ladder), `_boxActionSends`, `_boxActionFailures` (ActionSender): S −4, M +2.
- **Stays:** `boxActionFailures` as a one-line forward (the chat screen and one test setUp read it; 0 screen lines instead of the plan's 1). The five optimistic wrappers (react, edit, delete, pin, unpin) and their six failure reports stay in the shell until 2.4, so each snackbar still comes after its revert.
- **Resets:** sign-out at `MP:1135` = ladder then actions (today's order); dispose: ladder at `MP:1178`, actions (clear + stream close) at `MP:1183`, the close in its exact place. The seq is never reset. Nothing on fresh connect, reconnect or disconnect; one no-op fresh-connect call at `MP:1033` exists so a call-site swap is a killable mutant.
- **Still reaching the shell at merge:** nothing (inherited `_boxLists` only).
- **Mutants:** L01-L10, A01-A07, R-OW from the design, with the review's fixes: "supersede map not cleared on sign-out" is NOT equivalent (an action in flight across `clearAll` + sign-in kills it) and gets its test; A04 needs a live sibling; L04 gives account 2 a chat with the peer, or the mutant sends nothing either way; commit 1 switches `_sendBoxAction`'s chat lookup to `_chats.peerOf` (same two calls behind it), so A07 runs on the commit-2 tree; shell test (b) re-adds the friend after sign-in and clears `refuse` first; a shell test for ActionSender's sign-out row (the failure stream stays open). Re-point U03 (`mut:434`).
- **ΔL ≈ −340.**

## 4. PR 2.2-3: `ProfileSync` (the sending half)

**Chosen:** `design-ProfNoSignal.md`. Every notification and every friends/chat-list call of the photo code sits in the READ half (`profile.dart:286-331`), which holds none of the seven fields; it stays in the shell as a dispatch arm of the reader and moves with `InboundReader` in 2.4. So no signal and no `PeopleSink` port. ProfSignal was rejected: its `PeopleSink` wraps `onBoxContactsChanged` while 10 of 11 uses stay in the shell (a bare wrapper, owner item 18), it moved code in commit 1, and its `provider!` port would throw where today's code returns quietly.

```dart
// services/messaging/profile_sync.dart
enum ProfileReset { freshConnect, signOut }
abstract interface class ProfileSync {
  Future<ProfilePhotoOutcome> setOwn(Uint8List picked);
  Future<ProfilePhotoOutcome> removeOwn();
  Future<void> sync();
  Future<void> refreshIfStale();
  ProfilePhotoScale get scale; set scale(ProfilePhotoScale f);   // test seam
  void reset(ProfileReset kind);
}
final class BoxProfileSync implements ProfileSync {
  BoxProfileSync({required AccountView account, required SignalPort signal, required BoxLinkSource box,
      required FrameSender frames, required OwnDeviceEncrypt sealOwn, required OwnLiveDevices ownDevices,
      required FriendSeal sealFriend, ProfilePhotoScale scale});
}
// SignalPort gains: bool get isE2EReady  =>  provider?.isE2EReady ?? false
```

- **Leaves the class:** the seven profile fields (S −7, M +1). `setOwnProfilePhoto`, `removeOwnProfilePhoto`, `syncOwnPhoto` and `profilePhotoScaler` stay as non-`async` forwards (P 0, no test body edited).
- **Resets:** fresh connect `MP:1050-1051`, sign-out `MP:1113-1114`; nothing else.
- **Still reaching the shell at merge (owner question, §6):** three sealing functions handed in as tear-offs, the same ones `ConnectionProvider` already hands `BoxSession` (`connection_provider.dart:566-569`): `encryptForOwnDevice`, `ownLiveDevices`, `_sealFriend`. They also serve first contact, sibling sync and the box session; they move in release 5 (2.5) or the connection rework (3.2).
- **Debt, not a shell dependency:** the module keeps a 6-line private copy of `_deliverFriend` (`FrameSender.deliverOne` differs for a null permit on a gated outbox), so first-contact delivery is not touched by a photo PR; the two copies become one `FrameSender` member in 2.5. If the L margin is short at 2.2-3, moving it into `FrameSender` in commit 3 instead saves about 13 lines.
- **Mutants:** Q01-Q09, Q11-Q14; Q10 asserts that the announce completes (`ownPending` false), not "no frame"; Q05 sets `uploadedAt` in real time (`profile.dart:150` reads `DateTime.now()`). Shell faults R-Q1, R-Q2 through `clearAll` + `reconnect`. Re-point U04 (`mut:438`) and P01 (`mut:510`).
- **ΔL ≈ −245.**

## 5. Rules for all three PRs

- **The `clearAll` shell test pattern:** `messaging.clearAll(); shell..reconnect()..refreshDeviceLists()` (as `messaging_shell_frame_sender_test.dart:47-50`). Going through `signIn` runs a fresh connect after `clearAll` that clears the same state, so a mutant that removes the `clearAll` line survives. Three designs had this wrong.
- **Ports keep today's null behaviour:** every new port member over `EncryptionProvider` is `provider?.x` or checks `isWired` first, where today's code reads `_encryptionProvider?.` or returns on `enc == null`.
- **One of each:** one notice type (`ShellNotice`), one "peer of a chat" member (`ChatDirectory.peerOf`), `AccountView.disposed` added by the first PR that needs it.
- Every PR fixes its plan row (plan §3 step 2.2) in the same commit, and counts each mutant `find` before the ledger run (handbook §2).
- Each PR follows the handbook as release 1 did: three commits, commit-2 ledger in a detached worktree, code-review skill before the merge ask, device drive before merge, owner OK per merge.

## 6. Owner question

1. **Photo module leftover.** "The new photo part will still ask the old code to lock each photo message (3 calls) until release 5 moves that locking code. It is the same kind of leftover you accepted for the sending part in release 1. Accept it?" Recommended: **yes**. The alternative is a fourth PR before it that moves the locking code first contact and linked devices also use: more risk on the friend-request paths, for no visible gain.
2. **Go for release 2** with this design (3 PRs, each merged only on his OK after its device drive; the release itself on his OK after the full device script).

Not asked (technical, allowed by the rules): ladder placement, signal or no signal, the kept forwards. Already decided (program §2.1 item 9): one APK is published after release 2, gated by the smoke test on the owner's phone.
