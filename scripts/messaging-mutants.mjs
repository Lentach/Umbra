#!/usr/bin/env node
/**
 * The mutant ledger of the messaging refactor program
 * (docs/plans/2026-12-15-messaging-refactor-program.md §7): hand-made faults,
 * each ONE exact text replacement in app code, and the test files that must
 * go red under it. "Green" proves little on its own; this is how a test is
 * shown to notice the fault it exists for.
 *
 *   node scripts/messaging-mutants.mjs                 every mutant that names tests
 *   node scripts/messaging-mutants.mjs M11 R04         these ones
 *   node scripts/messaging-mutants.mjs --pr 2.0-2      the ones a PR added or took over
 *   node scripts/messaging-mutants.mjs --list          the table, nothing run
 *   node scripts/messaging-mutants.mjs --check         every fault still applies once, nothing run (a second)
 *   (ids or one --pr, never both: the call is refused)
 *
 * Per mutant: the replacement is applied (it must match exactly once), the
 * named test files are run with `flutter test`, the file is restored. KILLED
 * = a test failed. A compile error is NOT a kill. Exit 1 when a mutant
 * survives, does not apply any more or does not compile.
 *
 * A mutant with no `tests` is OWED: no test notices it yet, and `owed` names
 * the PR that must. A mutant with `survives` is one a run showed no test can
 * see, with the reason written down; it is run and must still survive (a
 * kill means the note is stale).
 *
 * Not a CI step (minutes of Flutter time per run): a PR that adds tests or
 * moves code runs it and pastes the table. When code moves, `find` no longer
 * matches and the run fails "NOT APPLIED" (`--check` says so in a second):
 * re-point the mutant at the new place in the same PR, so the fault stays
 * covered across the move.
 * Never run it with uncommitted work in a file a mutant edits: it refuses.
 */
import { spawnSync } from 'node:child_process';
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import path from 'node:path';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const frontend = path.join(root, 'frontend');

const MP = 'frontend/lib/providers/messaging_provider.dart';
const PART = 'frontend/lib/providers/messaging/messaging_provider.';
const BOX = 'frontend/lib/services/box/';
const T = 'test/providers/';
const BEGINS = 'frontend/lib/services/messaging/friendship_start.dart';
const WE_ASK = 'frontend/lib/services/messaging/friend_requests.dart';
const BEGIN_TESTS = ['test/services/messaging/friendship_start_test.dart'];
// PR 2.4-3: the read chains and the alerts, which older faults name too.
const CHAINS_FILE = 'frontend/lib/services/messaging/read_chains.dart';
const ARRIVED = 'frontend/lib/services/messaging/arrived_messages.dart';
const FAILED = 'frontend/lib/services/messaging/failed_reads.dart';
const SIBLING_READER = 'frontend/lib/services/messaging/sibling_reader.dart';
const INBOUND = 'frontend/lib/services/messaging/inbound_reader.dart';
const ALERTS_FILE = 'frontend/lib/services/messaging/arrival_alerts.dart';
const RESETS = [`${T}messaging_shell_resets_test.dart`];
const HOLDERS = [`${T}messaging_shell_holders_test.dart`];
const NOTIFY = [`${T}messaging_shell_notifications_test.dart`];
const ORDER = [`${T}messaging_shell_order_test.dart`];
const UNRUN = [`${T}messaging_shell_unrun_test.dart`];
const DEFECTS = [`${T}messaging_shell_suspected_defects_test.dart`];
const RECEIPTS = [`${T}messaging_provider_box_receipts_test.dart`];
const TIMELINE_TESTS = ['test/services/messaging/timeline_test.dart'];
const SHELL_TIMELINE = [`${T}messaging_shell_timeline_test.dart`];
// The box slot (PR 2.1-2): its module test, its shell test, and the existing
// tests whose bodies changed how they wire the box (program §7 ledger rows).
const SLOT = 'frontend/lib/services/messaging/box_link_holder.dart';
const SLOT_TESTS = ['test/services/messaging/box_link_slot_test.dart'];
const SHELL_SLOT = [`${T}messaging_shell_box_links_test.dart`];
const FIRST_CONTACT = [`${T}messaging_provider_box_first_contact_test.dart`];
const RESEND = [`${T}messaging_provider_box_resend_test.dart`];
const PRIVACY_ROW = ['test/screens/privacy_safety_receipts_row_test.dart'];
const LISTS = [`${T}messaging_provider_box_lists_test.dart`];
// The frame sender (PR 2.1-3): its module test, the account view's, the shell
// test of its resets, and the provider's `isDisposed`.
const FRAMES_TESTS = ['test/services/messaging/frame_sender_test.dart'];
const ACCOUNT_TESTS = ['test/services/messaging/account_scope_test.dart'];
const SHELL_FRAMES = [`${T}messaging_shell_frame_sender_test.dart`];
const DISPOSE = [`${T}messaging_provider_dispose_test.dart`];
const FRAMES = 'frontend/lib/services/messaging/frame_sender.dart';
const ACCOUNT = 'frontend/lib/services/messaging/account_scope.dart';
// The signal sender (PR 2.2-1): its module test and the shell test of its
// resets.
const SIGNAL_TESTS = ['test/services/messaging/signal_sender_test.dart'];
const SHELL_SIGNALS = [`${T}messaging_shell_signals_test.dart`];
const SIG = 'frontend/lib/services/messaging/signal_sender.dart';
// The retry ladder and the action sender (PR 2.2-2): their module tests and
// the shell test of their resets.
const LADDER_TESTS = ['test/services/messaging/owed_frame_ladder_test.dart'];
const ACTION_TESTS = ['test/services/messaging/action_sender_test.dart'];
const SHELL_OWED = [`${T}messaging_shell_owed_frames_test.dart`];
const SHELL_KEPT = [`${T}messaging_shell_kept_actions_test.dart`];
const T_BOX_ACTIONS = [`${T}messaging_provider_box_actions_test.dart`];
const KEPT = 'frontend/lib/services/messaging/kept_actions.dart';
const FS_KEPT = 'frontend/lib/services/messaging/frame_sender.dart';
const LADDER = 'frontend/lib/services/messaging/owed_frames.dart';
const ACT = 'frontend/lib/services/messaging/action_sender.dart';
const CHATS = 'frontend/lib/services/messaging/chat_directory.dart';
// F5 (#365): a box frame whose answer never came (`BoxSendOutcome.unknown`).
const SESSION = 'frontend/lib/services/box/box_session.dart';
const SESSION_TESTS = ['test/services/box/box_session_test.dart'];
const SHELL_UNANSWERED = [`${T}messaging_shell_unanswered_actions_test.dart`];
const SEND_TESTS = [`${T}messaging_provider_box_send_test.dart`];
const ALIVE_TESTS = [`${T}messaging_provider_box_alive_test.dart`];
const SYNC_TESTS = [`${T}messaging_provider_box_sync_test.dart`];
// The F5 follow-up (E19n): a re-send at every box ready, and the file of a
// delete only our own devices took left to the box's expiry.
const CP = 'frontend/lib/providers/connection_provider.dart';
const CP_BOX_TESTS = [`${T}connection_provider_box_test.dart`];
// The §6.2 reset re-enrolment (#379): it goes out only from the socketReady
// handler, once, and a lost socket keeps the pending DAK.
const RR = 'frontend/lib/providers/connection/connection_provider.reset_rebind.dart';
const RR_TESTS = [`${T}connection_provider_reset_rebind_test.dart`];
const ACTIONS_TESTS = [`${T}messaging_provider_box_actions_test.dart`];
const DELETE_FILE = '    final removal = delivery == ActionDelivery.peerTook\n';
const PEER_TOOK = '        answers.take(route.targets.length).contains(BoxSendOutcome.taken)\n';
// The profile sync (PR 2.2-3): its module test and the shell test of its
// resets.
const PROFILE_TESTS = ['test/services/messaging/profile_sync_test.dart'];
// The reset-call-site PR (program §2.1 item 32): the shell's calls from
// onDisconnect and dispose.
const DISCONNECT_TIMERS =
  '        // they always did: only the timers stop.\n        for (final t in _typingTimers.values) {\n          t.cancel();\n        }\n        _typingTimers.clear();\n        _cancelBoxVoiceTimers();\n';
const SHELL_RESET_CALLS = [`${T}messaging_shell_reset_calls_test.dart`];
const SHELL_PROFILE = [`${T}messaging_shell_profile_sync_test.dart`];
const PROF = 'frontend/lib/services/messaging/profile_sync.dart';
const PROF_GUARD = '    if (photos == null || !_signal.isE2EReady || _account.disposed) return;\n';
const PROF_REFRESH = '      if (await photos.refreshIfDue() == ProfilePhotoOutcome.done) {\n        unawaited(_announce());\n      }\n';
// PR 2.3-1: the stored records (release-3 design §2).
const SR = ['test/services/messaging/stored_records_test.dart'];
const SR_FILE = 'frontend/lib/services/messaging/stored_records.dart';
// PR 2.3-2: the outbox (release-3 design §3): since its commit 3 the send
// code, its fields and the reset arms live in the module.
const OBX = 'frontend/lib/services/messaging/message_outbox.dart';
/** The outbox's notice once an upload gave the row its box url (N07, K17). */
const UPLOAD_DONE_RAISE = '    changeRow(tempId, (m) => m.copyWith(mediaUrl: url));\n';
const UPLOAD_DONE_SILENT = '    _change(tempId, (m) => m.copyWith(mediaUrl: url));\n';
const MO = ['test/services/messaging/message_outbox_test.dart'];
const KEPT_PURGE = [`${T}messaging_provider_box_chat_purge_test.dart`];
// PR 2.4-0 (tests only, before the receive side moves): how the read chains
// nest, and the receive side's cells of the shell's reset lists and dispose.
const CHAINS = [`${T}messaging_shell_read_chains_test.dart`];
const READ_RESETS = [`${T}messaging_shell_read_resets_test.dart`];
const INBOX_TESTS = ['test/services/box/box_inbox_test.dart'];
const SO = [`${T}messaging_shell_outbox_test.dart`];
// `reset`'s switch in OBX (commit 3: the module): one arm's `case` line, and
// each of its statements. Commit 3 re-points every reset-table mutant (LR,
// R01-R03, O06, K05, K14) by editing LR_FILE, LR_M (the field owner, '' in
// the module) and LR_STORE (the kept-copy store as the module reads it).
const LR_FILE = OBX;
const LR_M = '';
const LR_STORE = '_rows.';
const LR_P = `        ${LR_M}`;
const ARM = (kind) => `      case OutboxReset.${kind}:\n`;
/** The reconnect arm's wire-id cell: it keeps the ids of the sends that reached the box. */
const LR_KEEP_BOXED = `${LR_P}_sendTokenByTempId.removeWhere(\n          (tempId, _) =>\n              !${LR_M}_boxTempIds.contains(tempId) && !${LR_M}_keptIn.containsKey(tempId),\n        );\n`;
/** The four arms as LR_FILE writes them: a string is a cell's statement, `{ text }` is not a cell, `{ gone }` keeps the number of one that is no more. */
const LR_ARMS = {
  freshConnect: [
    `${LR_P}_emittedSendTempIds.clear();\n`,
    `${LR_P}_identityRefusedSendTempIds.clear();\n`,
    { text: '        // The rows and the held attachment bytes are gone with this clear; a\n        // pump running for the same account goes on (it reads the records).\n' },
    { gone: 'the line in memory, #455' },
    `${LR_P}_sendNeverGoes.clear();\n`,
    `${LR_P}_sendTokenByTempId.clear();\n`,
    `${LR_P}_boxTempIds.clear();\n`,
    `${LR_P}_keptIn.clear();\n`,
    `${LR_P}_boxMediaBodies.clear();\n`,
    { text: `${LR_P}_confirmedMeanwhile.clear();\n${LR_P}_rowsHeld.clear();\n` },
    `${LR_P}_cancelDelayedRetryIfAny();\n`,
  ],
  reconnect: [
    { text: '        // One whose send still runs keeps its latch, or a second try would\n        // seal the message again.\n' },
    `${LR_P}_emittedSendTempIds.removeWhere((tempId) => !${LR_M}_isRunning(tempId));\n`,
    `${LR_P}_identityRefusedSendTempIds.clear();\n`,
    { text: "        // A box send's retry must reuse its wire id, or a device the failed\n        // attempt reached shows the message twice. A kept one goes under the\n        // id its copy says: a reply may be named after it.\n" },
    LR_KEEP_BOXED,
    `${LR_P}_cancelDelayedRetryIfAny();\n`,
  ],
  disconnect: [`${LR_P}_cancelDelayedRetryIfAny();\n`],
  signOut: [
    `${LR_P}_emittedSendTempIds.clear();\n`,
    `${LR_P}_identityRefusedSendTempIds.clear();\n`,
    `${LR_P}_pumping.clear();\n`,
    `${LR_P}_pumpAgain.clear();\n`,
    `${LR_P}_pumpOwned.clear();\n`,
    { gone: 'the line in memory, #455' },
    `${LR_P}_sendNeverGoes.clear();\n`,
    `${LR_P}_userDeletedTempIds.clear();\n`,
    `${LR_P}_timerOwed.clear();\n`,
    `${LR_P}_boxResendDue.clear();\n`,
    `${LR_P}_boxSentSeq.clear();\n`,
    `${LR_P}_sendTokenByTempId.clear();\n`,
    `${LR_P}_boxTempIds.clear();\n`,
    `${LR_P}_keptIn.clear();\n`,
    { text: `${LR_P}_goneQuotes.clear();\n${LR_P}_confirmedMeanwhile.clear();\n${LR_P}_confirmed.clear();\n${LR_P}_rowsHeld.clear();\n` },
    { text: `        // A message nobody sent must not wait on this device for the next\n        // sign-in (decision 104).\n        final signedOut = ${LR_M}_account.userId;\n        if (signedOut != null) {\n` },
    '          _kept.clear(signedOut).ignore();\n',
    { text: '        }\n' },
    `${LR_P}_boxMediaBodies.clear();\n`,
    `${LR_P}_cancelDelayedRetryIfAny();\n`,
  ],
};
/**
 * LR01-LR31: each deletes one cell's statement; the find runs from its arm's `case` line, so it is unique.
 * An arm left with no statement gets `break;`: an empty Dart 3 case falls through to the next arm.
 */
const RESET_CELLS = Object.entries(LR_ARMS).flatMap(([kind, parts]) =>
  parts.flatMap((part, i) => {
    if (typeof part !== 'string') return part.gone ? [null] : [];
    const before = ARM(kind) + parts.slice(0, i).map((p) => (typeof p === 'string' ? p : p.text ?? '')).join('');
    const emptied = parts.filter((p) => typeof p === 'string').length === 1;
    const replace = emptied ? `${before}${LR_P.match(/^ */)[0]}break;\n` : before;
    return [{ kind, find: before + part, replace, line: part.trim().split('\n')[0] }];
  }),
).flatMap((c, i) => (c === null ? [] : [{
  id: `LR${String(i + 1).padStart(2, '0')}`, pr: '2.3-2', file: LR_FILE,
  what: `the ${c.kind} reset keeps what it clears: ${c.line}`,
  find: c.find, replace: c.replace, tests: MO,
}]));

// Anchors in `MessagingProvider.onConnect` / `clearAll` that several mutants share.
const FRESH = '      // Fresh connect or switch user: clear ALL message state\n      _timeline.reset(TimelineReset.freshConnect);\n';
const RECONNECT_END = '      _lists.reset(ListReset.reconnect);\n      _outbox.reset(OutboxReset.reconnect);\n    }\n\n    notifyListeners();\n';
const CLEAR_ALL = '  void clearAll() {\n    _timeline.reset(TimelineReset.signOut);\n';
// The timeline's rules (PR 2.1-1): the reset table and the row, cache and unsaved writes.
const TIMELINE = 'frontend/lib/services/messaging/open_chat_timeline.dart';
const ROWS = (scope) => `      case TimelineReset.${scope}:\n        _rows = [];\n`;
const inReconnect = (line) => RECONNECT_END.replace('      _outbox.reset(OutboxReset.reconnect);', `      ${line}\n      _outbox.reset(OutboxReset.reconnect);`);
/** One line of a reset list deleted: `before` and `after` are its neighbours, which make the text unique. */
const cell = (id, what, before, line, after, tests = READ_RESETS) => ({
  id, pr: '2.4-0', file: MP, what, find: `${before}${line}\n${after}`, replace: `${before}${after}`, tests,
});

// PR 2.4-1: the device lists and the seals that may build a session. The
// reset cells of the lists at the shell's four calls are RC01, RC02, RC16,
// RC17, RC21, RC24 and RC31.
const DL_TESTS = ['test/services/messaging/device_lists_test.dart'];
const DS_TESTS = ['test/services/messaging/device_seals_test.dart'];
const SHELL_LISTS = [`${T}messaging_shell_device_lists_test.dart`];
const DEVL = 'frontend/lib/services/messaging/device_lists.dart';
const DEVS = 'frontend/lib/services/messaging/device_seals.dart';
const PORT = 'frontend/lib/services/messaging/signal_port.dart';
const dl = (id, what, find, replace, tests = DL_TESTS, file = DEVL) => ({ id, pr: '2.4-1', file, what, find, replace, tests });
const ds = (id, what, find, replace) => dl(id, what, find, replace, DS_TESTS, DEVS);
const DEVICE_MODULES = [
  dl('DL01', 'a frame of a sender whose list is held asks the server for it all the same', '    if (cached != null) return judge(cached);\n', ''),
  dl('DL02', 'a frame of a device the held list does not name live is read',
    '    if (cached != null) return judge(cached);\n', '    if (cached != null) return OriginVerdict.live;\n'),
  dl('DL03', 'a frame of a revoked device waits instead of being finished', '          ? OriginVerdict.revoked\n', '          ? OriginVerdict.undecided\n'),
  dl('DL04', 'a frame of a device not named yet is finished as if it were revoked', '          : OriginVerdict.undecided;\n', '          : OriginVerdict.revoked;\n'),
  dl('DL05', 'a frame looks up the list of a friend made over the box',
    '      if (held == null && (_source.listIsByHandle(user) || isBoxOnly(user))) {\n', '      if (held == null && _source.listIsByHandle(user)) {\n'),
  dl('DL06', 'a frame looks up the list of a friend only a handle search finds',
    '      if (held == null && (_source.listIsByHandle(user) || isBoxOnly(user))) {\n', '      if (held == null && isBoxOnly(user)) {\n'),
  dl('DL07', "our live devices are named before the server confirmed this device's id",
    '    if (own == null || !_signal.isE2EReady || !_signal.ownDeviceIdConfirmed) {\n', '    if (own == null || !_signal.isE2EReady) {\n'),
  dl('DL08', "a friend's live devices are named as revoked", '        if (d.revokedAtMs != null) d.deviceId,\n', '        d.deviceId,\n'),
  dl('DL09', 'the quiet handoff pass asks the server for a list',
    '    return _signal.cachedDeviceList(user)?.liveDeviceIds.toSet();\n', '    return (await _source.getVerifiedDeviceList(user)).liveDeviceIds.toSet();\n'),
  // DL10 was the pending rebuild in a second copy of the session rule: S14 now.
  dl('DL11', 'the session of a revoked device counts as usable for a handoff', '          list.isLiveDevice(device) &&\n', ''),
  dl('DL12', 'the older-app notice shows while this device is not on the box',
    '    if (link == null || _box.outbox == null || !link.onBox) return false;\n', '    if (link == null || _box.outbox == null) return false;\n'),
  dl('DL13', 'the older-app notice shows for a person who is no friend', '    if (link.contactOf(peer)?.state != ContactState.friend) return false;\n', ''),
  dl('DL14', 'the older-app notice shows for a friend whose list is not held',
    '    return list == null || boxCoversLive(list.liveDeviceIds, addresses);\n', '    return list != null && boxCoversLive(list.liveDeviceIds, addresses);\n'),
  dl('DL15', 'a chat opened before the encryption layer is wired throws', '    final list = _held(peer);\n', '    final list = _signal.cachedDeviceList(peer);\n'),
  dl('DL16', 'a handoff pass before the encryption layer is wired throws', '    final list = _held(user);\n', '    final list = _signal.cachedDeviceList(user);\n'),
  dl('DL17', 'a connect takes the held list of our own devices for current',
    '      await _source.getVerifiedDeviceList(user, forceRefresh: true);\n', '      await _source.getVerifiedDeviceList(user);\n'),
  dl('DL18', "a connect never asks for a friend's list the server owes", '        forceRefresh: _source.peerListOwedByServer(user),\n', ''),
  dl('DL19', "every connect asks the server for every friend's list",
    '        forceRefresh: _source.peerListOwedByServer(user),\n', '        forceRefresh: true,\n'),
  dl('DL20', 'the pre-build builds a session with this device itself', '      if (user == own && device == _signal.ownDeviceId) continue;\n', ''),
  dl('DL21', 'one device that cannot be built keeps the rest from being tried', '        failure ??= (e, st);\n', '        rethrow;\n'),
  dl('DL22', 'a pass whose session could not be built counts as gone through',
    '    if (failure != null) Error.throwWithStackTrace(failure.$1, failure.$2);\n', ''),
  dl('DL23', "a friend's new device gets no session on this connect", '    _lookups.invalidate(user);\n    refresh();\n', '    refresh();\n'),
  dl('DL24', "a friend's list that moved sends nothing owed again",
    '    _lookups.invalidate(user);\n    refresh();\n', '    _lookups.invalidate(user);\n    _lookups.refresh();\n', SHELL_LISTS),
  dl('DL25', "a friend's revoke carried to us is not told to the caller", '    return before.any((d) => !after.contains(d));\n', '    return false;\n'),
  dl('DL26', 'a carried list that was refused starts a new pass',
    '    if (outcome != CarriedListOutcome.adopted &&\n        outcome != CarriedListOutcome.refetched) {\n      return false;\n    }\n', ''),
  dl('DL27', 'a revoke counts as announced although the box refused a frame',
    '      if (await link.announceOwnList(auth)) {\n', '      await link.announceOwnList(auth);\n      {\n'),
  dl('DL28', 'after one announced revoke no other is announced', '    } finally {\n      _announcing = false;\n    }\n', '    } finally {}\n'),
  dl('DL29', 'an old view of our list is answered at every frame',
    "    if (!_staleViewsAnswered.add('$peer:$device:$version')) return;\n", "    _staleViewsAnswered.add('$peer:$device:$version');\n"),
  dl('DL30', 'an old view whose answer the box did not take is never answered',
    "        if (!sent) _staleViewsAnswered.remove('$peer:$device:$version');\n", ''),
  dl('DL31', 'a current view of our list is answered too', ' || claimedVersion >= version) return;\n', ') return;\n'),
  dl('DL32', 'the shell does not hear that a list went through: what waited for it stays', '        ..ready.listen(_onListsReady)\n', '', RECEIPTS, MP),
  dl('DL33', 'the shell does not hear that a pass over the lists began: nothing owed goes again',
    '        ..refreshed.listen(_onListsRefreshed);\n', ';\n', SHELL_OWED, MP),
  dl('DL34', 'no reset forgets the lookups of the connect', '    _lookups.reset();\n    switch (kind) {\n', '    switch (kind) {\n'),
  dl('DL35', 'no reset forgets which old views were answered', '        _staleViewsAnswered.clear();\n', '        break;\n'),
  dl('DL36', 'a reconnect and the dispose forget which old views were answered',
    '      case ListReset.dispose:\n        break;\n', '      case ListReset.dispose:\n        _staleViewsAnswered.clear();\n'),
  dl('DL37', 'a friend that claims an older list than the one verified leaves no trace',
    '      case SenderListInfoOutcome.peerListFrozen:\n', '      case SenderListInfoOutcome.peerListFrozen:\n        if (claim.ownVersion != null) return;\n'),
  dl('DL38', 'every such claim takes a row, so a forger flushes the record',
    "        E2ePersistentDiag.recordDeduped(\n          'SENDER_LIST_INFO_FROZEN',\n          {\n            'senderId': sender,\n            'claimedVersion': claim.ownVersion,\n            'ourVersion': ourPeerView?.version,\n          },\n          matchAll: ['senderId: $sender,'],\n        );\n",
    "        E2ePersistentDiag.record('SENDER_LIST_INFO_FROZEN', {\n          'senderId': sender,\n          'claimedVersion': claim.ownVersion,\n        });\n"),
  dl('DL39', 'a revoke learned while the lookup was failing leaves the frame waiting',
    '      return refused();\n    }\n  }\n', '      return OriginVerdict.undecided;\n    }\n  }\n'),
  dl('DL40', 'a reset lets a second announcement of the same revoke start', '    _lookups.reset();\n    switch (kind) {\n', '    _lookups.reset();\n    _announcing = false;\n    switch (kind) {\n'),
  dl('DL41', 'a list carried as text is not read', '    if (json is String) {\n', '    if (json is String && json.isEmpty) {\n'),

  ds('DS01', 'a frame for a friend is sealed without a permit',
    "    if (permit == null) {\n      e2eFlowLog('BOX_FRIEND_NO_PERMIT', {'peer': user, 'device': device});\n      return null;\n    }\n",
    '    permit ??= FriendPermit.ungated(user);\n'),
  ds('DS02', "a frame is sealed for a friend's revoked device",
    "      e2eFlowLog('BOX_FRIEND_NOT_LIVE', {'peer': user, 'device': device});\n      return null;\n",
    "      e2eFlowLog('BOX_FRIEND_NOT_LIVE', {'peer': user, 'device': device});\n"),
  ds('DS03', 'a frame is sealed for a revoked device of ours',
    '      if (device == _signal.ownDeviceId || !verified.isLiveDevice(device)) {\n', '      if (device == _signal.ownDeviceId) {\n'),
  ds('DS04', 'a frame is sealed for this device itself',
    '      if (device == _signal.ownDeviceId || !verified.isLiveDevice(device)) {\n', '      if (!verified.isLiveDevice(device)) {\n'),
  ds('DS05', 'the gate is asked only after Signal sealed the frame',
    '    final permit = _frames.permitFor(user, to: [to], goodbye: exemptJournal);\n    if (permit == null) return (frame: null, permit: null);\n    final frame = await friend(user, device, json, permit: permit);\n',
    '    final frame = await friend(user, device, json, permit: FriendPermit.ungated(user));\n    final permit = _frames.permitFor(user, to: [to], goodbye: exemptJournal);\n    if (permit == null) return (frame: null, permit: null);\n'),
  ds('DS06', 'the account-delete goodbye waits for the journal like any other frame', 'to: [to], goodbye: exemptJournal);\n', 'to: [to]);\n'),
  ds('DS07', 'a frame is sealed on a session of another identity than the permit', '          admit: permit.admitsSession,\n', '          admit: (_) => true,\n'),
  ds('DS08', "a re-key of a friend's device keeps the old session", '      if (fresh) _source.markSessionRebuild(user, deviceId: device);\n', ''),
  ds('DS09', 'a re-key of our own device keeps the old session', '      if (fresh) _source.markSessionRebuild(own, deviceId: device);\n', ''),
  ds('DS10', 'the session a re-key started is not noted as ours',
    '          fresh || !await _signal.hasSessionWith(user, deviceId: device);\n', '          !await _signal.hasSessionWith(user, deviceId: device);\n'),
  ds('DS11', 'every frame for a friend notes a session as started',
    '          fresh || !await _signal.hasSessionWith(user, deviceId: device);\n', '          true;\n'),
  ds('DS12', 'a seal for a friend that fails throws at the caller',
    "      e2eFlowLog('BOX_FRIEND_ENCRYPT_FAILED', {\n        'peer': user,\n        'device': device,\n        'error': e.runtimeType.toString(),\n      });\n      return null;\n",
    '      rethrow;\n'),
  ds('DS13', 'a seal for our own device that fails throws at the caller',
    "      e2eFlowLog('BOX_SIBLING_ENCRYPT_FAILED', {\n        'device': device,\n        'error': e.runtimeType.toString(),\n      });\n      return null;\n",
    '      rethrow;\n'),
  ds('DS14', 'a frame for a friend is sealed before E2E is ready', '    if (!_signal.isE2EReady) return null;\n    // Fails closed', '    // Fails closed'),
  ds('DS15', 'a frame for our own device is sealed before E2E is ready', '    if (own == null || !_signal.isE2EReady) return null;\n', '    if (own == null) return null;\n'),
  ds('DS16', 'a handoff never tells the friend that this device relays', '          E2eEnvelope.toFriend(json, relays: _frames.vouchesRelay),\n', '          json,\n'),
];

// PR 2.4-2: the chat rows. The reset calls of the shell are RC03 and RC18;
// that the shell notifies for them is N11, N14, N15 and N19.
const CR_TESTS = ['test/services/messaging/chat_rows_test.dart'];
const ROWS_FILE = 'frontend/lib/services/messaging/chat_rows.dart';
const cr = (id, what, find, replace, tests = CR_TESTS, file = ROWS_FILE) => ({ id, pr: '2.4-2', file, what, find, replace, tests });
// Removing and blocking beside each other, on a slow line (#468).
const RB_FC = ['test/providers/messaging_provider_box_first_contact_test.dart'];
const RB_FP = ['test/providers/friends_provider_test.dart'];
const RB_UC = ['test/screens/user_card_screen_test.dart'];
const RB_SH = ['test/providers/messaging_shell_friendship_test.dart'];
const rb = (id, what, file, tests, find, replace) => ({ id, pr: '468', file, what, find, replace, tests });
const REMOVE_BLOCK = [
  rb('RB01', 'two ends of one person run side by side', 'frontend/lib/providers/friends_provider.dart', RB_FP,
    '      if (before != null) await before;\n', ''),
  rb('RB02', 'an end that waited runs for the next account', 'frontend/lib/providers/friends_provider.dart', RB_FP,
    '      if (!_isLiveFor(account)) return true;\n      return await _end(', '      return await _end('),
  rb('RB03', 'a removal takes a block back', 'frontend/lib/providers/friends_provider.dart', RB_FP,
    '    if (record?.state == ContactState.blocked) return true;\n', ''),
  rb('RB04', 'a block of one removed before it is dropped and reported as done', 'frontend/lib/providers/friends_provider.dart', RB_FP,
    '      return !block ||\n          end == null ||\n', '      return true ||\n          end == null ||\n'),
  rb('RB05', 'an end that is over still counts as running', 'frontend/lib/providers/friends_provider.dart', RB_FP,
    '        _ends.remove(userId);\n', ''),
  rb('RB06', 'a removal under a waiting block hides it', 'frontend/lib/providers/friends_provider.dart', RB_FP,
    '    final line => line.blocks > 0 ? ContactEnd.block : ContactEnd.remove,\n', '    _ => ContactEnd.remove,\n'),
  rb('RB07', 'a removal ends the invitation that came meanwhile, and a block', 'frontend/lib/services/box/box_session.dart', RB_FC,
    '              began != null && !current.sameContactAs(began))) {\n', '              false)) {\n'),
  rb('RB08', 'a block of one who is gone by then writes nothing', 'frontend/lib/services/box/box_session.dart', RB_FC,
    '        if (!block || who == null) return null;\n', '        if (who == null || current == null) return null;\n'),
  rb('RB09', 'a friend made in this session cannot be removed: finer time in memory than on disk', 'frontend/lib/services/contacts/contact_record.dart', RB_FC,
    '      boxOrigin?.at.millisecondsSinceEpoch ==\n          other.boxOrigin?.at.millisecondsSinceEpoch;\n', '      boxOrigin?.at == other.boxOrigin?.at;\n'),
  rb('RB10', 'our other device ignores the block of one it removed', 'frontend/lib/services/messaging/friendship_end.dart', RB_FC,
    '    final blocksAnyway = block && onQueue == null && name != null;\n', '    const blocksAnyway = false;\n'),
  rb('RB11', 'the name in the copy of a block is not read', 'frontend/lib/services/messaging/sibling_reader.dart', RB_FC,
    '            name: E2eEnvelope.goodbyeName(plaintext),\n', ''),
  rb('RB12', 'the copy of a block says no name', 'frontend/lib/services/messaging/friendship_end.dart', RB_SH,
    '          name: name ?? record?.name,\n', ''),
  rb('RB13', 'blocking one who was removed tells nobody', 'frontend/lib/services/messaging/friendship_end.dart', RB_SH,
    '    if (!(block && gone) && !(record?.onBoxRoute ?? false)) return;\n', '    if (!(record?.onBoxRoute ?? false)) return;\n'),
  rb('RB14', 'the card goes from under its open question', 'frontend/lib/screens/user_card_screen.dart', RB_UC,
    '    if (_ended && !_asking && friends.endingOf(userId) == null) {\n', '    if (_ended && friends.endingOf(userId) == null) {\n'),
  rb('RB15', 'the card goes before the block that waits is done', 'frontend/lib/screens/user_card_screen.dart', RB_UC,
    '    if (_ended && !_asking && friends.endingOf(userId) == null) {\n', '    if (_ended && !_asking) {\n'),
  rb('RB16', 'a removal can be asked twice', 'frontend/lib/screens/user_card_screen.dart', RB_UC,
    '                            onTap: ending == null\n', '                            onTap: ending != ContactEnd.block\n'),
  rb('RB17', 'the block is not on offer during a removal', 'frontend/lib/screens/user_card_screen.dart', RB_UC,
    '                            onTap: ending == ContactEnd.block\n', '                            onTap: ending != null\n'),
  rb('RB18', 'the chat of one who is gone closes what lies over it', 'frontend/lib/screens/chat_detail_screen.dart', ['test/screens/chat_detail_auto_pop_test.dart'],
    '        if (!closeOwnRoute(context)) return;\n', '        Navigator.pop(context);\n'),
  rb('RB19', 'a removal on our other device takes the block here back', 'frontend/lib/services/box/box_session.dart', RB_FC,
    '          (current.state == ContactState.blocked ||\n', '          (false ||\n'),
  rb('RB20', 'the card closes what lies over it', 'frontend/lib/screens/user_card_screen.dart', RB_UC,
    '      closeOwnRoute(context);\n', '      Navigator.pop(context);\n'),
  rb('RB21', 'an end asked for while the contacts are closed counts as done', 'frontend/lib/providers/friends_provider.dart', RB_FP,
    '    if (store == null) return false;\n    final record = store.byUserId(userId);\n', '    if (store == null) return true;\n    final record = store.byUserId(userId);\n'),
];

const CHAT_ROWS = [
  cr('CR01', 'an action finds a message by its wire id, whoever sent it',
    '        m.senderId == wire.senderId &&\n        m.wireId == wire.wireId &&\n        isLocal', '        m.wireId == wire.wireId &&\n        isLocal'),
  cr('CR02', "an action finds another chat's message on screen or in a cache",
    '        m.conversationId == conversationId &&\n        m.senderId == wire.senderId &&\n        m.wireId == wire.wireId &&\n        isLocal', '        m.senderId == wire.senderId &&\n        m.wireId == wire.wireId &&\n        isLocal'),
  cr('CR03', 'a row under an id that is not local is a target',
    '        isLocalMessageId(m.id) &&\n        !_timeline.isDeleted(m.id);\n', '        !_timeline.isDeleted(m.id);\n'),
  cr('CR04', 'an action finds a message deleted here that a cache or the unsaved rows still have',
    '        isLocalMessageId(m.id) &&\n        !_timeline.isDeleted(m.id);\n', '        isLocalMessageId(m.id);\n'),
  // CR05 and CR06 were CR04 and CR03 for a row found in its record: the same
  // question judges both since row 27.
  cr('CR07', "an action finds another chat's record",
    '      if (record == null ||\n          record[PlaintextRecordCodec.conversationIdKey] != conversationId) {\n        return null;\n      }\n      final row = _records.rowOf(\n', '      if (record == null) {\n        return null;\n      }\n      final row = _records.rowOf(\n'),
  cr('CR08', "a message found in its record has lost its sender's name",
    '        record,\n        _chats.chat(conversationId),\n      );\n', '        record,\n        null,\n      );\n'),
  cr('CR09', 'an action changes the record and nothing on screen',
    '    _timeline.replaceEverywhere(updated);\n', ''),
  cr('CR10', 'the quotes of an edited message keep its old words',
    '    if (!_waits(updated)) _rows.cacheDecryption(updated.id, updated);\n', ''),
  cr('CR11', 'the chat list keeps the words from before an edit',
    '    if (_chats.lastMessage(updated.conversationId)?.id == updated.id) {\n', '    if (updated.id < 0) {\n'),
  cr('CR12', "an action on an old message makes it the chat's last one",
    '    if (_chats.lastMessage(updated.conversationId)?.id == updated.id) {\n', '    {\n'),
  cr('CR13', 'the replies on screen keep the words from before an edit',
    '    reEnrichQuotes();\n    changed.raise();\n    return updated;\n', '    changed.raise();\n    return updated;\n'),
  cr('CR14', 'an action read before a delete brings the deleted message back',
    '    if (_timeline.isDeleted(found.id)) return;\n', ''),
  cr('CR15', 'an action is gone after a restart',
    '    if (updated != null) await _records.persist(updated);\n', ''),
  cr('CR16', 'an action that cannot be read is offered again for ever',
    "      e2eFlowLog('BOX_ACTION_UNREADABLE', {'t': parsed.type});\n      return true;\n", "      e2eFlowLog('BOX_ACTION_UNREADABLE', {'t': parsed.type});\n      return false;\n"),
  cr('CR17', 'an action from a clock that runs ahead wins over every later one',
    '    final at = sentAt == null || sentAt.isAfter(receivedAt)\n', '    final at = sentAt == null\n'),
  cr('CR18', 'a friend deletes our message for everyone',
    '    if ((type == E2eEnvelope.typeDelete || type == E2eEnvelope.typeEdit) &&\n', '    if (type == E2eEnvelope.typeEdit &&\n'),
  cr('CR19', 'a friend edits our message',
    '    if ((type == E2eEnvelope.typeDelete || type == E2eEnvelope.typeEdit) &&\n', '    if (type == E2eEnvelope.typeDelete &&\n'),
  cr('CR20', 'an edit puts words on a photo',
    '          if (row.messageType != MessageType.text) {\n', '          if (row.id < 0) {\n'),
  cr('CR21', 'an edit empties a message',
    '          } else if (content.trim().isEmpty ||\n              !isMessageWithinByteLimit(content)) {\n', '          } else if (!isMessageWithinByteLimit(content)) {\n'),
  cr('CR22', 'an edit longer than a message may be is taken',
    '          } else if (content.trim().isEmpty ||\n              !isMessageWithinByteLimit(content)) {\n', '          } else if (content.trim().isEmpty) {\n'),
  cr('CR23', 'an edit is taken any time after the send',
    '        } else if (!at.isBefore(row.createdAt.add(kMessageEditWindow))) {\n', '        } else if (at.year < 0) {\n'),
  cr('CR24', 'an older edit that comes late wins',
    '        } else if (lastEdit != null && !at.isAfter(lastEdit)) {\n', '        } else if (at.year < 0) {\n'),
  cr('CR25', 'of two edits at one time the later to arrive wins, so two devices disagree',
    '        } else if (lastEdit != null && !at.isAfter(lastEdit)) {\n', '        } else if (lastEdit != null && at.isBefore(lastEdit)) {\n'),
  cr('CR26', 'taking one emoji off takes whatever reaction is there',
    '  final off = before == emoji || (last != null && time > last);\n', '  final off = true;\n'),
  cr('CR27', 'a reaction repeated writes the record again',
    '  if (after == before && time == last) return null;\n', ''),
  cr('CR28', 'one person has several reactions on one message',
    '        if (u != reactor) u,\n', '        u,\n'),
  cr('CR29', 'an action on a message of neither party waits here',
    '    if ((wire.senderId != peer && wire.senderId != _account.userId) ||\n        _timeline.rows', '    if (_timeline.rows'),
  cr('CR30', 'an action on a row that is no box message waits though its message is on screen',
    '        _timeline.rows.any(names) ||\n', ''),
  cr('CR31', 'an action on a row that is no box message waits though its message is in the warm cache',
    '        _timeline.cacheAny(conversationId, names) ||\n', ''),
  cr('CR32', "an action on another chat's stored message waits here",
    '        await _rows.wireHolder(wire) != null ||\n', ''),
  cr('CR33', 'an action on a message deleted for everyone waits here',
    '        await _rows.wireHolder(wire) != null ||\n        await _rows.boxTombstoned(wire) == true) {\n', '        await _rows.wireHolder(wire) != null) {\n'),
  cr('CR34', 'an action parked while its message was being stored is not applied',
    '    final target = await held(wire, conversationId);\n    if (target != null) await _apply(take, target, wire);\n', ''),
  cr('CR35', "the actions that waited are applied newest first: a person's older reaction stays",
    '      ..sort((a, b) => a.at.compareTo(b.at));\n', '      ..sort((a, b) => b.at.compareTo(a.at));\n'),
  cr('CR36', 'the actions that waited are applied again at every store',
    '    await _rows.dropParkedBoxActions(conversationId, wire);\n', ''),
  cr('CR37', 'of the actions that waited each forgets what the one before did',
    '    for (final take in takes) {\n      // Looked for anew: outside RAM only the record has what the one before\n      // left.\n      final target = await held(wire, conversationId);\n', '    final target = await held(wire, conversationId);\n    for (final take in takes) {\n'),
  cr('CR38', 'an older pin that comes late wins',
    '    if (!_chats.isWired || !next.supersedes(_chats.boxPinOf(conversationId))) {\n', '    if (!_chats.isWired) {\n'),
  cr('CR39', "a chat's pin is written again at every open",
    '    if (shownId != null && isLocalMessageId(shownId)) return;\n', ''),
  cr('CR40', 'a copy that comes after the delete brings the message back',
    '    await _rows.addBoxTombstone(wire);\n', ''),
  cr('CR41', 'the delete is noted only after the message is gone',
    '    await _rows.addBoxTombstone(wire);\n    // One of ours may still stand here unsent, or be on its way.\n    await _outbox.withdrawWire(conversationId, wire);\n    final target = await held(wire, conversationId);\n    if (target != null) {\n      _timeline.releaseUnsaved(target.id);\n      // The local path of delete-for-me: purge (media copy included via\n      // `onBoxMediaDestroyed`) and drop the row.\n      deleteHere(target.id, conversationId);\n    }\n', '    final target = await held(wire, conversationId);\n    if (target != null) {\n      _timeline.releaseUnsaved(target.id);\n      deleteHere(target.id, conversationId);\n    }\n    await _rows.addBoxTombstone(wire);\n'),
  cr('CR42', 'a message deleted before it was stored is stored after all',
    '      _timeline.releaseUnsaved(target.id);\n', ''),
  cr('CR43', 'the replies keep the words of a message this device never held',
    '    await _clearQuotes(conversationId, wire);\n    final pin', '    final pin'),
  cr('CR44', 'the pin of a deleted message stays',
    '      _chats.applyBoxPin(conversationId, BoxPin(at: pin.at));\n', ''),
  cr('CR45', 'deleting one message unpins another',
    '    if (pin != null && pin.names(wire)) {\n', '    if (pin != null) {\n'),
  cr('CR46', 'a later pin written before the delete came loses',
    '      _chats.applyBoxPin(conversationId, BoxPin(at: pin.at));\n', '      _chats.applyBoxPin(conversationId, BoxPin(at: DateTime.now().toUtc()));\n'),
  cr('CR47', 'a delete takes the words out of a quote of another sender',
    '        r.senderId == wire.senderId &&\n        r.wireId == wire.wireId &&\n        (r.id', '        r.wireId == wire.wireId &&\n        (r.id'),
  cr('CR48', 'the quote of a deleted message stays on screen until something else redraws',
    '    if (shown.isNotEmpty) changed.raise();\n', ''),
  cr('CR49', 'after a restart the replies quote the deleted message again',
    '        await _records.persist(\n          quotes(row.replyTo) ? cleared(row) : row,\n        );\n', ''),
  cr('CR50', 'a reply deleted meanwhile comes back',
    '      if (_timeline.isDeleted(id)) continue;\n', '', ACTIONS_TESTS),
  cr('CR51', "a deleted message's record stays on the device",
    '    final purge = _rows.purgeLocalPlaintext([messageId]);\n    if (purge != null) firePurge(purge);\n', ''),
  cr('CR52', 'a deleted message stays on screen',
    '    _timeline.removeWhere((m) => m.id == messageId);\n', ''),
  cr('CR53', 'the chat list keeps the words of a deleted message',
    '    if (_chats.lastMessage(conversationId)?.id == messageId) {\n', '    if (messageId < 0) {\n'),
  cr('CR54', 'deleting any message rewrites the preview of its chat',
    '    if (_chats.lastMessage(conversationId)?.id == messageId) {\n', '    {\n'),
  cr('CR55', 'the chat list then shows the oldest message left',
    'row.createdAt.compareTo(held.createdAt)', 'held.createdAt.compareTo(row.createdAt)'),
  cr('CR56', 'replies keep the words of a message deleted for me',
    '      firePurge(_clearQuotes(conversationId, wire));\n    }\n', '    }\n'),
  cr('CR57', 'a hidden app tells the friend his messages were read',
    '    if (_chats.isClientVisible == false) return;\n    if (conversationId != _viewing) return;\n    final peer', '    if (conversationId != _viewing) return;\n    final peer'),
  cr('CR58', 'a chat that is not on screen is reported read',
    '    if (conversationId != _viewing) return;\n    final peer', '    final peer'),
  cr('CR59', 'the read report names our own messages',
    '          m.senderId != peer ||\n          !isLocal', '          !isLocal'),
  cr('CR60', 'a message read before a restart is reported again',
    '          !isLocalMessageId(m.id) ||\n          m.deliveryStatus == MessageDeliveryStatus.read) {\n', '          !isLocalMessageId(m.id)) {\n'),
  cr('CR61', 'the switch is off and the friend is told all the same',
    '      on\n          ? _sendReport(conversationId, peer, wires)\n          : _rowsRead(conversationId, peer, wires),\n', '      _sendReport(conversationId, peer, wires),\n'),
  cr('CR62', 'turning the switch on later reports what was read while it was off',
    '    unawaited(\n      on\n', '    if (!on) return;\n    unawaited(\n      on\n'),
  cr('CR63', 'a chat shown twice in a moment is reported twice',
    '      if (!on || _signals.markReadReported(peer, wire)) {\n', '      _signals.markReadReported(peer, wire);\n      {\n'),
  cr('CR64', 'a read report no device took is never sent again',
    '          _signals.unmarkReadReported(peer, wire);\n', ''),
  cr('CR65', 'one refused report keeps the next hundred from being sent',
    '        continue;\n      }\n      // Read says it arrived', '        return;\n      }\n      // Read says it arrived'),
  cr('CR66', 'a message reported read is confirmed as arrived as well',
    '        await _owed.dropOwedDelivered(own, peer, chunk);\n', ''),
  cr('CR67', 'a message reported read is reported again at every launch',
    '      await _rowsRead(conversationId, peer, chunk);\n', ''),
  cr('CR68', 'a disappearing message runs out while the app is hidden',
    '    if (_chats.isClientVisible == false) return;\n    if (conversationId != _viewing) return;\n    final own', '    if (conversationId != _viewing) return;\n    final own'),
  cr('CR69', 'a disappearing message runs out in a chat nobody opened',
    '    if (conversationId != _viewing) return;\n    final own', '    final own'),
  cr('CR70', 'our own disappearing message starts again when we look at it',
    '          m.senderId == own ||\n          ttl == null ||\n', '          ttl == null ||\n'),
  cr('CR71', 'every look at a chat gives a disappearing message its whole time again',
    '          m.expiresAt != null ||\n', ''),
  cr('CR72', 'a message past its unread day gets its whole time when looked at',
    '          m.expiresAt != null ||\n          isMessageExpired(m, now)) {\n', '          m.expiresAt != null) {\n'),
  cr('CR73', 'a message stored late has lost the start of its countdown',
    '      _timeline.patchUnsaved(shown);\n', ''),
  cr('CR74', 'a restart forgets when a countdown started',
    '      unawaited(_records.persist(shown));\n    }\n    if (!started)', '    }\n    if (!started)'),
  cr('CR75', 'a chat opened again shows the countdown from before it started',
    '(conversationId, last);\n    _timeline.refreshCacheIfWarm(conversationId, DateTime.now());\n', '(conversationId, last);\n'),
  cr('CR76', 'a countdown that started is not drawn',
    '    _timeline.refreshCacheIfWarm(conversationId, DateTime.now());\n    changed.raise();\n  }\n', '    _timeline.refreshCacheIfWarm(conversationId, DateTime.now());\n  }\n'),
  cr('CR77', 'every look at a chat redraws it',
    '    if (!started) return;\n', ''),
  cr('CR78', 'a chat open in a hidden app loses its badge at the restart',
    '    if (own == null || _chats.isClientVisible == false) return;\n', '    if (own == null) return;\n'),
  cr('CR79', 'a chat that is not on screen loses its badge at the restart',
    '    if (conversationId != _viewing) return;\n    _chats.markHeldSeen(conversationId);\n', '    _chats.markHeldSeen(conversationId);\n'),
  cr('CR80', 'our own later message hides an unread one',
    '          !isLocalMessageId(m.id) ||\n          m.senderId == own) {\n', '          !isLocalMessageId(m.id)) {\n'),
  cr('CR81', 'a chat read to the end has a badge after a restart',
    '      if (upTo == null || m.createdAt.isAfter(upTo)) upTo = m.createdAt;\n', '      if (upTo == null || m.createdAt.isBefore(upTo)) upTo = m.createdAt;\n'),
  cr('CR82', 'every look at a chat writes its seen mark',
    '    if ((_seenMarked[conversationId] ?? -1) >= ms) return;\n', ''),
  cr('CR83', 'no reset forgets which seen marks were written',
    '    _seenMarked.clear();\n    _leftOut.clear();\n', '    _leftOut.clear();\n'),
  cr('CR84', 'a chat being read is reported before its countdowns start',
    '    startCountdowns(conversationId);\n    _report(conversationId);\n', '    _report(conversationId);\n    startCountdowns(conversationId);\n'),
  cr('CR85', 'the stored rows start their countdowns before they are reported',
    '    _report(conversationId);\n    _markSeen(conversationId);\n    // Shown now: a disappearing one not started yet starts (decision 41).\n    startCountdowns(conversationId);\n', '    startCountdowns(conversationId);\n    _report(conversationId);\n    _markSeen(conversationId);\n'),
  cr('CR86', 'the stored rows are drawn after the shell is gone',
    '    if (_account.disposed) return;\n    final now = DateTime.now();\n    final lives = [\n', '    final now = DateTime.now();\n    final lives = [\n'),
  cr('CR87', 'the stored rows of one chat join another opened meanwhile',
    '    if (_viewing != conversationId) return;\n', ''),
  cr('CR88', 'a message deleted here is back in its chat until the purge ends',
    '        if (!_timeline.isDeleted(row.id) && !isMessageExpired(row, now)) row,\n', '        if (!isMessageExpired(row, now)) row,\n'),
  cr('CR89', 'a message whose time is up is shown again',
    '        if (!_timeline.isDeleted(row.id) && !isMessageExpired(row, now)) row,\n', '        if (!_timeline.isDeleted(row.id)) row,\n'),
  cr('CR90', 'a photo whose download the app closed on never comes',
    '        unawaited(media.prefetchIfMissing(user, id, receivedAt: row.createdAt));\n', ''),
  cr('CR91', 'a message on screen joins its chat a second time',
    '        if (!heldIds.contains(row.id)) row,\n', '        row,\n'),
  cr('CR92', "a chat's warm cache misses its stored messages",
    '        ..merge(missing)\n        ..refreshCacheIfWarm(conversationId, DateTime.now());\n', '        ..merge(missing);\n'),
  cr('CR93', "a chat's pin is gone after a restart",
    '    await _resolvePin(conversationId);\n', ''),
  cr('CR94', 'a photo is not fetched when it arrives',
    '    _box.media?.prefetch(user, id, receivedAt: receivedAt);\n', ''),
  cr('CR95', "a photo's download is given up counting from the wrong moment",
    '    _box.media?.prefetch(user, id, receivedAt: receivedAt);\n', '    _box.media?.prefetch(user, id, receivedAt: DateTime.now().toUtc());\n'),
  cr('CR96', 'the app looked at again does not report the chat on screen',
    '      ..onClientVisible = _chatRows.shownAgain\n', '', RECEIPTS, MP),
  cr('CR97', 'a chat shown before the device lists landed is never reported',
    '    _chatRows.reportShown();\n    unawaited(syncOwnPhoto());\n', '    unawaited(syncOwnPhoto());\n', RECEIPTS, MP),
  cr('CR98', 'the shell does not hear that a row changed: nothing of it is drawn',
    '  )..changed.listen(notifyListeners);\n\n  /// The quiet frames', '  );\n\n  /// The quiet frames', NOTIFY, MP),
  cr('CR99', 'a hidden app runs the three steps of a chat being read',
    '  void markRead(int conversationId) {\n    if (_chats.isClientVisible == false) return;\n', '  void markRead(int conversationId) {\n'),
  cr('CR100', 'an unpin that names another message than the pinned one does nothing',
    '      if (!takePin(conversationId, BoxPin(at: at))) dropped(', '      if (_chats.boxPinOf(conversationId)?.names(wire) != true || !takePin(conversationId, BoxPin(at: at))) dropped('),
  cr('CR101', 'a message deleted here is back when its chat is opened again',
    '    // Reflect deletion in a warm cache; an emptied chat loses its entry\n    // ([Timeline.cacheChat]).\n    _timeline.refreshCacheIfWarm(conversationId, DateTime.now());\n', ''),
  cr('CR102', 'after a restart a message that did not go out is not in its chat',
    '      for (final row in stillUnsent)\n        if (!heldTempIds.contains(row.tempId)) row,\n', '', SEND_TESTS),
  cr('CR103', "a reaction to our message that comes before our other device's copy of it is lost",
    '    if ((wire.senderId != peer && wire.senderId != _account.userId) ||\n', '    if (wire.senderId != peer ||\n', ACTIONS_TESTS),
  cr('CR104', 'a chat just opened is not on screen until the chat list names it',
    '      _chats.activeConversationId ?? _timeline.openConversationId;\n', '      _chats.activeConversationId ?? -1;\n'),
  cr('CR105', 'the chat opened last is on screen though the chat list names another',
    '      _chats.activeConversationId ?? _timeline.openConversationId;\n', '      _timeline.openConversationId;\n'),
  cr('CR106', 'one damaged action that waited keeps the others from being applied',
    '    E2eEnvelope.typeReact => emoji is String && on is bool,\n', '    E2eEnvelope.typeReact => true,\n'),
  // An empty chat says so only once its kept messages were read (#456).
  cr('CR107', 'a read before the records open counts as one',
    '    final known =\n        open && _account.userId == reader && live.length == lives.length;\n', '    final known = _account.userId == reader && live.length == lives.length;\n'),
  cr('CR108', 'the read of the account signed in before counts for this one',
    '    final known =\n        open && _account.userId == reader && live.length == lives.length;\n', '    final known = open && live.length == lives.length;\n'),
  cr('CR109', 'a chat opened after another counts as read',
    '    if (conversationId != _openConversationId) _storedRead = false;\n', '', CR_TESTS, 'frontend/lib/services/messaging/open_chat_timeline.dart'),
  cr('CR110', 'messages a later read finds in the open chat are not told',
    '    if (missing.isNotEmpty || read || waitMoved) changed.raise();\n', '    if (read || waitMoved) changed.raise();\n'),
  cr('CR111', 'nobody hears that a chat was read and is empty',
    '      if (read || waitMoved) changed.raise();\n', '      if (waitMoved) changed.raise();\n'),
  cr('CR112', 'the read of a chat left meanwhile counts for the open one',
    '    if (_storedRead || conversationId != _openConversationId) return false;\n', '    if (_storedRead) return false;\n', CR_TESTS, 'frontend/lib/services/messaging/open_chat_timeline.dart'),
  cr('CR113', 'a chat not read yet says that it is empty',
    '      _ when widget.read => l10n.noMessagesYet,\n', '      _ => l10n.noMessagesYet,\n', ['test/screens/chat_detail_empty_chat_test.dart'], 'frontend/lib/widgets/empty_chat_note.dart'),
  cr('CR114', 'the word that it loads comes at once',
    '_quiet = Duration(seconds: 1)', '_quiet = Duration.zero', ['test/screens/chat_detail_empty_chat_test.dart'], 'frontend/lib/widgets/empty_chat_note.dart'),
  cr('CR115', 'a chat read without a connection says that it waits for one',
    '      _ when _offline && widget.offline != null => widget.offline,\n', '      _ when _offline => widget.offline ?? l10n.chatLoadOffline,\n', ['test/screens/chat_detail_empty_chat_test.dart'], 'frontend/lib/widgets/empty_chat_note.dart'),
  cr('CR116', 'the line is back and the chat goes quiet again',
    '    if (_offline && !offline) _loading();\n', '    if (_offline && !offline) _begin();\n', ['test/screens/chat_detail_empty_chat_test.dart'], 'frontend/lib/widgets/empty_chat_note.dart'),
  cr('CR117', 'the first attempt that fails is taken for a wanted disconnect',
    '      if (_connectGeneration != generation || _connectionLost) return;\n', '      if (_intentionalDisconnect || _connectionLost) return;\n', ['test/providers/connection_provider_socket_ready_test.dart'], 'frontend/lib/providers/connection_provider.dart'),
  cr('CR118', 'a failed attempt after the sign-out counts',
    '      if (_connectGeneration != generation || _connectionLost) return;\n', '      if (_connectionLost) return;\n', ['test/providers/connection_provider_socket_ready_test.dart'], 'frontend/lib/providers/connection_provider.dart'),
  cr('CR119', 'a dropped connection does not count as lost',
    '      if (!_intentionalDisconnect) _connectionLost = true;\n', '', ['test/providers/connection_provider_socket_ready_test.dart'], 'frontend/lib/providers/connection_provider.dart'),
  cr('CR120', 'a connection that stands again stays lost',
    '    _isConnected = true;\n    _connectionLost = false;\n', '    _isConnected = true;\n', ['test/providers/connection_provider_socket_ready_test.dart'], 'frontend/lib/providers/connection/connection_provider.lifecycle.dart'),
  cr('CR121', 'a fresh connect keeps the open chat read',
    '        _deleted.clear();\n        _storedRead = false;\n', '        _deleted.clear();\n', CR_TESTS, 'frontend/lib/services/messaging/open_chat_timeline.dart'),
  cr('CR122', 'the first frame of a chat takes the last opening for its own',
    '      _timeline.openConversationId == conversationId && _timeline.storedRead;\n', '      _timeline.storedRead;\n'),
];

// Rows 23 and 24: a row is changed as it is when it is written, never written
// back as it was found; and the error of a failed purge ends where it is noted.
// RW07 to RW09 are row 27's: an action over a sign-in.
const rw = (id, pr, what, find, replace) => ({ id, pr, file: ROWS_FILE, what, find, replace, tests: CR_TESTS });
const WRITTEN_BACK = [
  rw('RW01', 'row 24', 'the error of a failed purge that answers a value escapes unhandled',
    "    purge.then<void>(\n      (_) {},\n      onError: (Object error) {\n        E2ePersistentDiag.record('PLAINTEXT_PURGE_THREW', {'error': '$error'});\n      },\n    ),\n",
    "    purge.catchError((Object error) {\n      E2ePersistentDiag.record('PLAINTEXT_PURGE_THREW', {'error': '$error'});\n    }),\n"),
  rw('RW02', 'row 24', 'a failed purge is not on record',
    "        E2ePersistentDiag.record('PLAINTEXT_PURGE_THREW', {'error': '$error'});\n", ''),
  rw('RW03', 'row 23', 'a row is written back as it was found: a countdown started meanwhile is gone',
    '    final updated = to(_inRam(found.id, found.conversationId) ?? found);\n', '    final updated = to(found);\n'),
  rw('RW04', 'row 23', 'a pin looked up is put back over a newer one',
    '    final same = current?.at == pin.at && current?.wire == wire;\n', '    final same = current != null;\n'),
  rw('RW05', 'row 23', 'a pin looked up is put on the chat of the account signed in meanwhile, over an older one',
    '    final same = current?.at == pin.at && current?.wire == wire;\n', '    final same = current != null && !current.supersedes(pin);\n'),
  rw('RW06', 'row 23', "a reply's record is written as the reply was before the scan of the records",
    '          _inRam(id, conversationId) ??\n', '          shown[id] ??\n'),
  rw('RW07', 'row 27', "an action looked up over a sign-in takes the other account's message of that local id",
    '    if (row == null || _chains.stale || !names(row)) return null;\n', '    if (row == null || _chains.stale) return null;\n'),
  rw('RW08', 'row 27', "an action whose message was found before the sign-in is done to the other account's",
    '    if (row == null || _chains.stale || !names(row)) return null;\n', '    if (row == null || !names(row)) return null;\n'),
  rw('RW09', 'row 27', "an edit read over a sign-in waits, with its words, in the other account's store",
    '    if (_chains.stale) return;\n    await _rows.parkBoxAction(\n', '    await _rows.parkBoxAction(\n'),
];

// PR 2.4-3: the read chains, the alerts, the holds, the relay and the alive
// frames. The shell's reset calls are M11, M12, P01, P02, RC06, RC07, RC14 and
// RC15, and CH10, CH11, AA08 and AA09 where one asks for the wrong kind; that
// the reader alerts, relays and settles at the right moment is watched by the
// provider's box tests.
const CH_TESTS = ['test/services/messaging/read_chains_test.dart'];
const AA_TESTS = ['test/services/messaging/arrival_alerts_test.dart'];
const FH_TESTS = ['test/services/messaging/foreign_holds_test.dart'];
const SR_TESTS = ['test/services/messaging/sibling_relay_test.dart'];
const SA_TESTS = ['test/services/messaging/sibling_alive_test.dart'];
const SHELL_GROUND = [`${T}messaging_shell_receive_ground_test.dart`];
const HOLDS = 'frontend/lib/services/messaging/foreign_holds.dart';
const RELAY = 'frontend/lib/services/messaging/sibling_relay.dart';
const ALIVE = 'frontend/lib/services/messaging/sibling_alive.dart';
const ground = (id, file, tests, what, find, replace) => ({ id, pr: '2.4-3', file, what, find, replace, tests });
const READS = [
  ground('CH01', CHAINS_FILE, CH_TESTS, 'two reads of one sender run side by side',
    '    final previous = _tails[sender] ?? Future<void>.value();\n', '    final previous = Future<void>.value();\n'),
  ground('CH02', CHAINS_FILE, CH_TESTS, "one sender's read waits for another's",
    '    final previous = _tails[sender] ?? Future<void>.value();\n', '    final previous = _tails.values.lastOrNull ?? Future<void>.value();\n'),
  ground('CH03', CHAINS_FILE, CH_TESTS, 'a read that waited over a sign-out belongs to the new account',
    'zoneValues: {_sessionKey: session}', 'zoneValues: {_sessionKey: _session}'),
  ground('CH04', CHAINS_FILE, CH_TESTS, 'after a read that failed nothing more of that sender is read',
    '    _tails[sender] = result.then<void>((_) {}, onError: (_) {});\n', '    _tails[sender] = result.then<void>((_) {});\n'),
  ground('CH05', CHAINS_FILE, CH_TESTS, "a person's own accept is refused as stale",
    '    return queuedIn != null && queuedIn != _session;\n', '    return queuedIn != _session;\n'),
  ground('CH06', CHAINS_FILE, CH_TESTS, "after a sign-out the new account's reads wait for the old one's",
    '      case ReadReset.signOut:\n        _tails.clear();\n', '      case ReadReset.signOut:\n        break;\n'),
  ground('CH07', CHAINS_FILE, CH_TESTS, 'after a fresh connect a read overtakes one still running',
    '      case ReadReset.freshConnect:\n        break;\n', '      case ReadReset.freshConnect:\n        _tails.clear();\n'),
  ground('CH08', CHAINS_FILE, CH_TESTS, 'a read queued before a sign-out may still write',
    '    _session++;\n', '    if (kind != ReadReset.signOut) _session++;\n'),
  ground('CH09', CHAINS_FILE, CH_TESTS, 'a read queued before a fresh connect may still write',
    '    _session++;\n', '    if (kind != ReadReset.freshConnect) _session++;\n'),
  ground('CH10', MP, SHELL_GROUND, 'a fresh connect resets the chains as a sign-out does: a read overtakes one still running',
    '      _chains.reset(ReadReset.freshConnect);\n', '      _chains.reset(ReadReset.signOut);\n'),
  ground('CH11', MP, RESETS, "a sign-out resets the chains as a fresh connect does: the new account's reads wait for the old one's",
    '    _chains.reset(ReadReset.signOut);\n', '    _chains.reset(ReadReset.freshConnect);\n'),
  ground('AA01', ALERTS_FILE, AA_TESTS, 'a ping the box hands over again shows again',
    '    if (_pingsShown.add(id)) _pingShowing = true;\n', '    _pingShowing = true;\n'),
  ground('AA02', ALERTS_FILE, AA_TESTS, 'our own ping does not show',
    '  void showPing() => _pingShowing = true;\n', '  void showPing() {}\n'),
  ground('AA03', ALERTS_FILE, AA_TESTS, 'a ping that was played stays on the screen',
    '  void clearPing() => _pingShowing = false;\n', '  void clearPing() {}\n'),
  ground('AA04', ALERTS_FILE, AA_TESTS, 'a fresh connect ends a ping that shows',
    '      case AlertReset.freshConnect:\n        break;\n', '      case AlertReset.freshConnect:\n        _pingShowing = false;\n'),
  ground('AA05', ALERTS_FILE, AA_TESTS, 'a ping still shows after a sign-out',
    '      case AlertReset.signOut:\n        _pingShowing = false;\n', '      case AlertReset.signOut:\n        break;\n'),
  ground('AA06', ALERTS_FILE, AA_TESTS, 'no reset lets a ping fire again',
    '    _pingsShown.clear();\n', ''),
  ground('FH01', HOLDS, FH_TESTS, 'a frame of the key we know ends the line of another key',
    '    if (_calm[msg.senderId]?.identity ==\n        preKeyIdentityOf(msg.encryptedContent!)) {\n', '    if (_calm.containsKey(msg.senderId)) {\n'),
  ground('FH02', HOLDS, FH_TESTS, 'what waited behind a line that settled is not sent',
    '      // Settled: the row is no longer waiting for the tap.\n      _outbox.kick(msg.senderId);\n', ''),
  ground('FH03', HOLDS, FH_TESTS, 'the line stays although its key is ours now',
    '      _calm.remove(msg.senderId);\n      // Settled', '      // Settled'),
  ground('FH04', HOLDS, FH_TESTS, "a new install's frame is not known as one once its key is accepted",
    '    return remint;\n', '    return false;\n'),
  ground('FH05', HOLDS, FH_TESTS, "a frame is taken for a new install's a second time",
    '_marks.remove(msg.id) ?? false', '_marks[msg.id] ?? false'),
  ground('FH06', HOLDS, FH_TESTS, "a frame that was opened is still marked as a new install's",
    '  void opened(int id) => _marks.remove(id);\n', '  void opened(int id) {}\n'),
  ground('FH07', HOLDS, FH_TESTS, 'a frame that names no key is offered again for ever',
    "      e2eFlowLog('BOX_FOREIGN_FRAME_UNPARSEABLE', {'peer': msg.senderId});\n      return true;\n", "      e2eFlowLog('BOX_FOREIGN_FRAME_UNPARSEABLE', {'peer': msg.senderId});\n      return false;\n"),
  ground('FH08', HOLDS, FH_TESTS, 'a frame of somebody who is no friend any more is held',
    '    if (_ended(peer)) return _drop(msg);\n    final identity', '    final identity'),
  ground('FH09', HOLDS, FH_TESTS, 'a second key joins the line of the first',
    '    if ((held == null || held.identity == identity) &&\n        await', '    if (await'),
  ground('FH10', HOLDS, FH_TESTS, 'a frame of a verified friend, or with warnings on, waits calmly',
    '        await _keys.calmHoldEligible(msg.senderId)) {\n', '        msg.senderId > 0) {\n'),
  ground('FH11', HOLDS, FH_TESTS, 'another frame of the same key takes the line from a running tap',
    '      if (held == null) {\n        _calm[msg.senderId]', '      if (held == null || held.device > 0) {\n        _calm[msg.senderId]'),
  ground('FH12', HOLDS, FH_TESTS, 'the key change is dated after a message that came before it',
    '        held.firstReceivedAt = receivedAt;\n', ''),
  ground('FH13', HOLDS, FH_TESTS, 'the calm line is not drawn',
    '      changed.raise();\n      await _announce(msg, receivedAt);\n      return false;\n', '      await _announce(msg, receivedAt);\n      return false;\n'),
  ground('FH14', HOLDS, FH_TESTS, 'the person is told of a frame before its line is drawn',
    '      changed.raise();\n      await _announce(msg, receivedAt);\n      return false;\n', '      await _announce(msg, receivedAt);\n      changed.raise();\n      return false;\n'),
  ground('FH15', HOLDS, FH_TESTS, 'the encryption layer does not know that a frame waits',
    '      _keys.holdCalm(msg.senderId);\n', ''),
  ground('FH16', HOLDS, FH_TESTS, 'what waited is sent before the red bar is up',
    '    await _holdVisibly(msg, remint: remint, receivedAt: receivedAt);\n    if (_calm.remove(msg.senderId) != null) _outbox.kick(msg.senderId);\n    return false;\n', '    if (_calm.remove(msg.senderId) != null) _outbox.kick(msg.senderId);\n    await _holdVisibly(msg, remint: remint, receivedAt: receivedAt);\n    if (_calm.remove(msg.senderId) != null) _outbox.kick(msg.senderId);\n    return false;\n'),
  ground('FH17', HOLDS, FH_TESTS, 'the line stays under the red bar and holds what is sent',
    '    await _holdVisibly(msg, remint: remint, receivedAt: receivedAt);\n    if (_calm.remove(msg.senderId) != null) _outbox.kick(msg.senderId);\n    return false;\n', '    await _holdVisibly(msg, remint: remint, receivedAt: receivedAt);\n    return false;\n'),
  ground('FH18', HOLDS, FH_TESTS, 'what waited for the line is not sent once the red bar is up',
    '    await _holdVisibly(msg, remint: remint, receivedAt: receivedAt);\n    if (_calm.remove(msg.senderId) != null) _outbox.kick(msg.senderId);\n    return false;\n', '    await _holdVisibly(msg, remint: remint, receivedAt: receivedAt);\n    _calm.remove(msg.senderId);\n    return false;\n'),
  ground('FH19', HOLDS, FH_TESTS, "a new install's frame that waited calmly is not known as one",
    '      _marks[msg.id] = remint;\n      _keys.holdCalm', '      _marks[msg.id] = false;\n      _keys.holdCalm'),
  ground('FH20', HOLDS, FH_TESTS, "a new install's frame behind the red bar is not known as one",
    '    _marks[msg.id] = remint;\n    if (fresh)', '    _marks[msg.id] = false;\n    if (fresh)'),
  ground('FH21', HOLDS, FH_TESTS, 'every offer of a frame that waits calmly fills the log',
    "      if (fresh) {\n        e2eFlowLog('BOX_FOREIGN_IDENTITY_CALM'", "      if (fresh || !fresh) {\n        e2eFlowLog('BOX_FOREIGN_IDENTITY_CALM'"),
  ground('FH22', HOLDS, FH_TESTS, 'every offer of a frame behind the red bar fills the log',
    '    if (fresh) _logHeld(msg);\n', '    _logHeld(msg);\n'),
  ground('FH23', HOLDS, FH_TESTS, 'every offer of a message behind a held frame fills the log',
    '    if (!_marks.containsKey(msg.id)) {\n      _marks[msg.id] = false;\n', '    if (msg.id > 0) {\n      _marks[msg.id] = false;\n'),
  ground('FH24', HOLDS, FH_TESTS, 'a frame of the last session is announced in this one',
    '    if (_chains.stale) return;\n', ''),
  ground('FH25', HOLDS, FH_TESTS, 'the same frame is announced at every connect',
    '    if (claim == null || !await claim) return;\n', '    if (claim == null) return;\n    await claim;\n'),
  ground('FH26', HOLDS, FH_TESTS, 'the chat does not move to the held frame',
    '    if (chat != 0) _chats.noteHeldArrival(chat, receivedAt);\n', ''),
  ground('FH27', HOLDS, FH_TESTS, 'a chat that does not exist moves in the list',
    '    if (chat != 0) _chats.noteHeldArrival(chat, receivedAt);\n', '    _chats.noteHeldArrival(chat, receivedAt);\n'),
  ground('FH28', HOLDS, FH_TESTS, 'a muted chat posts the native card',
    '    if (!_chats.isMuted(chat)) _alerts.nativeCard();\n', '    _alerts.nativeCard();\n'),
  ground('FH29', HOLDS, FH_TESTS, 'a friend with no chat here is counted unread in no chat',
    '    if (chat == 0) return;\n', ''),
  ground('FH30', HOLDS, FH_TESTS, 'a chat deleted here does not come back with a held frame',
    '    _chats.revealChat(chat);\n', ''),
  ground('FH31', HOLDS, FH_TESTS, 'the chat on screen gets an unread mark',
    '    if (chat != _chats.activeConversationId) {\n      _chats.countHeldUnread(chat, msg.id);\n    }\n', '    _chats.countHeldUnread(chat, msg.id);\n'),
  ground('FH32', HOLDS, FH_TESTS, 'a held frame counts as unread twice, now and when it is read',
    '_chats.countHeldUnread(chat, msg.id);', '_chats.countHeldUnread(chat, DateTime.now().microsecondsSinceEpoch);'),
  ground('FH33', HOLDS, FH_TESTS, 'a hidden page gets no card for a held frame',
    '    _chats.postHiddenArrivalCard(chat);\n', ''),
  ground('FH34', HOLDS, FH_TESTS, 'the card of a hidden page counts one message too few',
    '    if (chat != _chats.activeConversationId) {\n      _chats.countHeldUnread(chat, msg.id);\n    }\n    _chats.postHiddenArrivalCard(chat);\n', '    _chats.postHiddenArrivalCard(chat);\n    if (chat != _chats.activeConversationId) {\n      _chats.countHeldUnread(chat, msg.id);\n    }\n'),
  ground('FH35', HOLDS, FH_TESTS, 'a frame for a chat that is not on screen makes a sound',
    '    if (chat == (_chats.activeConversationId ?? _timeline.openConversationId)) {\n      if (_chats.isClientVisible != false) _chats.markHeldSeen(chat);\n      _alerts.sound();\n    }\n', '    _alerts.sound();\n'),
  ground('FH36', HOLDS, FH_TESTS, 'a frame for the chat just opened makes no sound until the chat list names it',
    '    if (chat == (_chats.activeConversationId ?? _timeline.openConversationId)) {\n      if (_chats.isClientVisible != false) _chats.markHeldSeen(chat);\n', '    if (chat == _chats.activeConversationId) {\n      if (_chats.isClientVisible != false) _chats.markHeldSeen(chat);\n'),
  ground('FH37', HOLDS, FH_TESTS, 'a second tap spends a second pre-key of the friend',
    '    if (hold.state == CalmHoldState.checking) return;\n', ''),
  ground('FH38', HOLDS, FH_TESTS, 'a tap shows nothing until it is answered',
    '    hold.state = CalmHoldState.checking;\n    changed.raise();\n', '    hold.state = CalmHoldState.checking;\n'),
  ground('FH39', HOLDS, FH_TESTS, 'a tap accepts the key of a friend verified meanwhile',
    '    final eligible = await _keys.calmHoldEligible(peer);\n', '    await _keys.calmHoldEligible(peer);\n    const eligible = true;\n'),
  ground('FH40', HOLDS, FH_TESTS, 'a tap whose line went while it looked puts the red bar up',
    '    if (!identical(_calm[peer], hold)) return;\n    if (!eligible) return _turnVisible(peer, hold);\n', '    if (!eligible) return _turnVisible(peer, hold);\n'),
  ground('FH41', HOLDS, FH_TESTS, 'no red bar for a friend verified before the tap',
    '    if (!eligible) return _turnVisible(peer, hold);\n', '    if (!eligible) {\n      _calm.remove(peer);\n      _outbox.kick(peer);\n      return changed.raise();\n    }\n'),
  ground('FH42', HOLDS, FH_TESTS, 'what waited is sent before the red bar is up (the key refused, or its friend verified meanwhile)',
    '    await _keys.holdForeignFrame(peer, hold.ciphertext);\n    if (identical(_calm[peer], hold)) {\n      _calm.remove(peer);\n      _outbox.kick(peer);\n    }\n', '    _calm.remove(peer);\n    _outbox.kick(peer);\n    await _keys.holdForeignFrame(peer, hold.ciphertext);\n'),
  ground('FH43', HOLDS, FH_TESTS, 'the red bar of an old tap ends the line of a newer frame (the key refused, or its friend verified meanwhile)',
    '    await _keys.holdForeignFrame(peer, hold.ciphertext);\n    if (identical(_calm[peer], hold)) {\n      _calm.remove(peer);\n      _outbox.kick(peer);\n    }\n', '    await _keys.holdForeignFrame(peer, hold.ciphertext);\n    if (peer > 0) {\n      _calm.remove(peer);\n      _outbox.kick(peer);\n    }\n'),
  ground('FH44', HOLDS, FH_TESTS, 'what waited is not sent once the red bar is up (the key refused, or its friend verified meanwhile)',
    '    await _keys.holdForeignFrame(peer, hold.ciphertext);\n    if (identical(_calm[peer], hold)) {\n      _calm.remove(peer);\n      _outbox.kick(peer);\n    }\n', '    await _keys.holdForeignFrame(peer, hold.ciphertext);\n    if (identical(_calm[peer], hold)) {\n      _calm.remove(peer);\n    }\n'),
  ground('FH45', HOLDS, FH_TESTS, 'the line is still drawn once the red bar is up (the key refused, or its friend verified meanwhile)',
    '    await _keys.holdForeignFrame(peer, hold.ciphertext);\n    if (identical(_calm[peer], hold)) {\n      _calm.remove(peer);\n      _outbox.kick(peer);\n    }\n    changed.raise();\n', '    await _keys.holdForeignFrame(peer, hold.ciphertext);\n    if (identical(_calm[peer], hold)) {\n      _calm.remove(peer);\n      _outbox.kick(peer);\n    }\n'),
  ground('FH46', HOLDS, FH_TESTS, "a tap checks the key against another device's",
    '      hold.device,\n', '      1,\n'),
  ground('FH47', HOLDS, FH_TESTS, 'the key change is drawn below the first message under it',
    'hold.firstReceivedAt.millisecondsSinceEpoch - 1', 'hold.firstReceivedAt.millisecondsSinceEpoch'),
  ground('FH48', HOLDS, FH_TESTS, 'the answer to an old tap settles the line of a newer frame',
    '    if (!identical(_calm[peer], hold)) return;\n    switch (result) {\n', '    switch (result) {\n'),
  ground('FH49', HOLDS, FH_TESTS, 'a confirmed key leaves its line',
    '        _calm.remove(peer);\n      case CalmConfirm.refused:\n', '        break;\n      case CalmConfirm.refused:\n'),
  ground('FH50', HOLDS, FH_TESTS, 'a key the server refutes shows no red bar',
    '      case CalmConfirm.refused:\n        return _turnVisible(peer, hold);\n', '      case CalmConfirm.refused:\n        _calm.remove(peer);\n        _outbox.kick(peer);\n'),
  ground('FH54', HOLDS, FH_TESTS, 'a tap nobody answered can never be made again',
    '        hold.state = CalmHoldState.failed;\n', '        break;\n'),
  ground('FH55', HOLDS, FH_TESTS, 'what a tap ended with is not drawn',
    '    changed.raise();\n    if (result == CalmConfirm.confirmed) {\n', '    if (result == CalmConfirm.confirmed) {\n'),
  ground('FH56', HOLDS, FH_TESTS, 'the held frames are not read once their key is confirmed',
    '      _keys.drainReleasedFrames(peer).ignore();\n', ''),
  ground('FH57', HOLDS, FH_TESTS, 'what waited is not sent once the key is confirmed',
    '      _keys.drainReleasedFrames(peer).ignore();\n      _outbox.kick(peer);\n', '      _keys.drainReleasedFrames(peer).ignore();\n'),
  ground('FH58', HOLDS, FH_TESTS, 'a message behind a held frame is lost',
    '      _marks[msg.id] = false;\n      _logHeld(msg);\n    }\n    return false;\n', '      _marks[msg.id] = false;\n      _logHeld(msg);\n    }\n    return true;\n'),
  ground('FH59', HOLDS, FH_TESTS, 'a message behind the frame of somebody who is no friend any more waits for ever',
    '    if (_ended(peer)) return _drop(msg);\n    if (!_marks', '    if (!_marks'),
  ground('FH60', HOLDS, FH_TESTS, 'the line of somebody who is no friend any more stays',
    '    _marks.remove(msg.id);\n    end(msg.senderId);\n', '    _marks.remove(msg.id);\n'),
  ground('FH61', HOLDS, FH_TESTS, "a discarded frame is still marked as a new install's",
    '    _marks.remove(msg.id);\n    end(msg.senderId);\n', '    end(msg.senderId);\n'),
  ground('FH62', HOLDS, FH_TESTS, 'what waited for a friendship that ended waits for ever',
    '    unawaited(_outbox.endFriend(peer, const []));\n', ''),
  ground('FH63', HOLDS, FH_TESTS, 'the encryption layer still holds the frames of a friendship that ended',
    '    _keys.releaseCalm(peer);\n', ''),
  ground('FH64', HOLDS, FH_TESTS, 'the line of a friendship that ended is still drawn',
    '    _keys.releaseCalm(peer);\n    changed.raise();\n', '    _keys.releaseCalm(peer);\n'),
  ground('FH65', HOLDS, FH_TESTS, 'a refused frame of a friend with no line fails what waits for him',
    '    if (_calm.remove(peer) == null) return;\n', '    _calm.remove(peer);\n'),
  ground('FH66', HOLDS, FH_TESTS, "a sign-out keeps which frames were a new install's",
    '    _marks.clear();\n', '    if (kind != HoldReset.signOut) _marks.clear();\n'),
  ground('FH67', HOLDS, FH_TESTS, "a fresh connect keeps which frames were a new install's",
    '    _marks.clear();\n', '    if (kind != HoldReset.freshConnect) _marks.clear();\n'),
  ground('FH68', HOLDS, FH_TESTS, 'a sign-out keeps the calm lines',
    '    _calm.clear();\n', '    if (kind != HoldReset.signOut) _calm.clear();\n'),
  ground('FH69', HOLDS, FH_TESTS, 'a fresh connect keeps the calm lines',
    '    _calm.clear();\n', '    if (kind != HoldReset.freshConnect) _calm.clear();\n'),
  ground('FH71', HOLDS, FH_TESTS, 'a frame that waits for the tap is finished, and lost',
    '      changed.raise();\n      await _announce(msg, receivedAt);\n      return false;\n', '      changed.raise();\n      await _announce(msg, receivedAt);\n      return true;\n'),
  ground('FH72', HOLDS, FH_TESTS, 'a frame behind the red bar is finished, and lost',
    '    if (_calm.remove(msg.senderId) != null) _outbox.kick(msg.senderId);\n    return false;\n', '    if (_calm.remove(msg.senderId) != null) _outbox.kick(msg.senderId);\n    return true;\n'),
  ground('FH70', INBOUND, SHELL_GROUND, 'the line of a new install stays once its key is accepted another way',
    '          final heldAsRemint = _holds.settle(msg);\n          newIdentity = newIdentity || heldAsRemint;\n', '          newIdentity = newIdentity || _holds.settle(msg);\n'),
  ground('AA07', `${PART}send.dart`, SHELL_GROUND, 'our own ping plays no effect',
    '    _alerts.showPing();\n', ''),
  ground('AA08', MP, SHELL_GROUND, 'a fresh connect resets the alerts as a sign-out does: a ping that shows ends',
    '      _alerts.reset(AlertReset.freshConnect);\n', '      _alerts.reset(AlertReset.signOut);\n'),
  ground('AA09', MP, READ_RESETS, 'a sign-out resets the alerts as a fresh connect does: a ping still shows after it',
    '    _alerts.reset(AlertReset.signOut);\n', '    _alerts.reset(AlertReset.freshConnect);\n'),
  ground('SR01', RELAY, SR_TESTS, "a friend device's word is written again with every frame",
    '    if (held != null && held.relays == relays) return;\n', ''),
  ground('SR02', RELAY, SR_TESTS, 'the word of a friend device with no address yet is lost',
    '    if (held != null && held.relays == relays) return;\n', '    if (held == null || held.relays == relays) return;\n'),
  ground('SR03', RELAY, SR_TESTS, "a handoff that does not parse takes a friend device's word back",
    '    } on Object {\n      return;\n    }\n    noteFriend(', '    } on Object {\n      return noteFriend(user, device, relays: false);\n    }\n    noteFriend('),
  ground('SR04', RELAY, SR_TESTS, "a handoff's word is not noted",
    '    noteFriend(user, device, relays: parsed.relays);\n', ''),
  ground('SR05', RELAY, SR_TESTS, 'an edit of our message, not his to make, is passed on',
    '        action.type == E2eEnvelope.typeEdit ||\n', ''),
  ground('SR06', RELAY, SR_TESTS, 'a delete of our message, not his to make, is passed on',
    '        action.type == E2eEnvelope.typeEdit ||\n        action.type == E2eEnvelope.typeDelete;\n', '        action.type == E2eEnvelope.typeEdit;\n'),
  ground('SR07', RELAY, SR_TESTS, 'a reaction to our message does not reach our other devices',
    '    if (senderOnly && action.targetSender != msg.senderId) return;\n', '    if (action.targetSender != msg.senderId) return;\n'),
  ground('SR08', RELAY, SR_TESTS, 'this device is on record as one that missed the message',
    'if (d != _signal.ownDeviceId && !addressed.contains(d)) d,', 'if (!addressed.contains(d)) d,'),
  ground('SR09', RELAY, SR_TESTS, 'a device the friend wrote to gets the message twice',
    'if (d != _signal.ownDeviceId && !addressed.contains(d)) d,', 'if (d != _signal.ownDeviceId) d,'),
  ground('SR10', RELAY, SR_TESTS, 'with no list held a relay looks ours up, and a revoked device is tried',
    "    if (ownList == null) {\n      e2eFlowLog('BOX_RELAY_SKIPPED', {'peer': friend, 'why': 'no_own_list'});\n      return;\n    }\n    final selfQueues = outbox.siblingAddresses();\n    final missing = [\n      for (final d in ownList.liveDeviceIds)\n", '    final selfQueues = outbox.siblingAddresses();\n    final missing = [\n      for (final d in ownList?.liveDeviceIds ?? selfQueues.keys)\n'),
  ground('SR11', RELAY, SR_TESTS, "our other device shows the message as from another of the friend's devices",
    '      device: origin,\n', '      device: _signal.ownDeviceId,\n'),
  ground('SR12', RELAY, SR_TESTS, 'a relay builds a session, and spends a pre-key, at the moment of the message',
    '        if (!usable) {\n', '        if (!usable && device < 0) {\n'),
  ground('SR13', RELAY, SR_TESTS, 'a device that does not read is sealed to with every message',
    '        if (!_frames.admit(own, device)) {\n', '        if (!_frames.admit(own, device) && device < 0) {\n'),
  ground('SR14', RELAY, SR_TESTS, 'a device with no session spends the one try its full queue gets',
    '        final usable = await _frames.sessionUsable(own, device);\n', '        if (_frames.isPaused(own, device) && !_frames.admit(own, device)) {\n          continue;\n        }\n        final usable = await _frames.sessionUsable(own, device);\n'),
  ground('SR15', RELAY, SR_TESTS, 'a frame longer than the box takes is handed over',
    '        } else if (frame.signal.length > BoxFrame.maxSignalBytes) {\n', '        } else if (frame.signal.isEmpty) {\n'),
  ground('SR16', RELAY, SR_TESTS, 'a relay wakes our closed device with a card that has no message',
    '        peerFrames: 0,\n        message: false,\n', '        peerFrames: frames.length,\n        message: true,\n'),
  ground('SR17', RELAY, SR_TESTS, 'a device whose box did not take the message is on no record',
    "        if (!answers[i].takenOrFull) failed(device, 'deliver');\n", ''),
  ground('SR18', RELAY, SR_TESTS, 'a full queue fills the record a person copies',
    "        if (!answers[i].takenOrFull) failed(device, 'deliver');\n", "        if (answers[i] != BoxSendOutcome.taken) failed(device, 'deliver');\n"),
  ground('SR19', RELAY, SR_TESTS, 'a message every device of ours was addressed with is passed on all the same',
    '    final addressed = parsed.addressed;\n', '    final addressed = parsed.addressed ?? const <int>[];\n'),
  ground('SR20', RELAY, SR_TESTS, 'a device whose seal failed is on no record',
    "        if (frame == null) {\n          failed(device, 'encrypt');\n        } else if", '        if (frame == null) {\n        } else if'),
  ground('SR21', RELAY, SR_TESTS, 'one device that gave us no queue keeps the message from the others',
    "        'devices': missing.length - targets.length,\n      });\n    }\n", "        'devices': missing.length - targets.length,\n      });\n      return;\n    }\n"),
  ground('SR22', RELAY, SR_TESTS, 'a device that gave us no queue is on no record',
    '    if (targets.length != missing.length) {\n', '    if (targets.length > missing.length) {\n'),
  ground('SA01', ALIVE, SA_TESTS, 'an alive wakes our closed device',
    '            mode: BoxSendMode.quiet,\n', ''),
  ground('SA02', ALIVE, SA_TESTS, 'an alive builds a session',
    '          if (!await _frames.sessionUsable(own, device)) continue;\n', ''),
  ground('SA03', ALIVE, SA_TESTS, 'every connect sends an alive',
    '          if (outcome.takenOrFull) await alive.aliveSent(device);\n', ''),
  ground('SA04', ALIVE, SA_TESTS, 'an alive the box did not take counts as sent',
    '          if (outcome.takenOrFull) await alive.aliveSent(device);\n', '          await alive.aliveSent(device);\n'),
  ground('SA05', ALIVE, SA_TESTS, 'a device whose queue is full is owed an alive at every connect',
    '          if (outcome.takenOrFull) await', "          if (outcome.name == 'taken') await"),
  ground('SA06', ALIVE, SA_TESTS, 'a device whose queue answered full is not paused',
    '          _frames.noteAnswer(own, device, outcome);\n', ''),
  ground('SA07', ALIVE, SA_TESTS, 'an alive is sealed for a device that does not read',
    '        if (_frames.isPaused(own, device)) continue;\n', ''),
  ground('SA08', ALIVE, SA_TESTS, 'two passes at once send two',
    '    if (!alive.beginPass()) return;\n', '    alive.beginPass();\n'),
  ground('SA09', ALIVE, SA_TESTS, 'only the first pass of a session ever runs',
    '      alive.endPass();\n', ''),
  ground('SA10', ALIVE, SA_TESTS, 'a device revoked before this connect still gets an alive',
    '        await _lists.readyFor(own);\n', ''),
  ground('SA11', ALIVE, SA_TESTS, 'a lookup that failed ends the pass',
    '      } on Object {\n        // Looked up below', '      } on Object {\n        if (own > 0) rethrow;\n        // Looked up below'),
  ground('SA12', ALIVE, SA_TESTS, 'one device that fails keeps the others from their alive',
    "        } on Object catch (e) {\n          e2eFlowLog('BOX_SIBLING_ALIVE_FAILED', {\n", "        } on Object catch (e) {\n          if (device > 0) rethrow;\n          e2eFlowLog('BOX_SIBLING_ALIVE_FAILED', {\n"),
  ground('SA13', ALIVE, SA_TESTS, 'an alive goes out though nothing can be remembered of it',
    '      if (!await alive.known(siblings)) return;\n', '      await alive.known(siblings);\n'),
  ground('SA14', ALIVE, SA_TESTS, 'a pass writes down who is there after the shell went',
    '      if (mine == null || _account.disposed) return;\n', '      if (mine == null) return;\n'),
  ground('SA15', ALIVE, SA_TESTS, 'a pass writes to the next device after the shell went',
    '        if (to == null || _account.disposed) continue;\n', '        if (to == null) continue;\n'),
  ground('SA16', ALIVE, SA_TESTS, 'the line asks about a device revoked during the pass until something else is drawn',
    '      if (!_account.disposed && toUnlink != before) changed.raise();\n', ''),
  ground('SA17', ALIVE, SA_TESTS, 'every pass draws the chat list again',
    '      if (!_account.disposed && toUnlink != before) changed.raise();\n', '      if (!_account.disposed) changed.raise();\n'),
  ground('SA18', ALIVE, SA_TESTS, 'a pass draws after the shell went',
    '      if (!_account.disposed && toUnlink != before) changed.raise();\n', '      if (toUnlink != before) changed.raise();\n'),
  ground('SA19', ALIVE, SA_TESTS, 'a device asks to unlink others before the server confirmed which one it is',
    '    if (!_signal.isE2EReady || !_signal.ownDeviceIdConfirmed) return null;\n', '    if (!_signal.isE2EReady) return null;\n'),
  ground('SA20', ALIVE, SA_TESTS, 'the line asks while this device cannot read',
    '    if (!_signal.isE2EReady || !_signal.ownDeviceIdConfirmed) return null;\n', '    if (!_signal.ownDeviceIdConfirmed) return null;\n'),
  ground('SA21', ALIVE, SA_TESTS, 'a linked device asks to unlink the others',
    '      self: _signal.ownDeviceId,\n', '      self: 1,\n'),
  ground('SA22', ALIVE, SA_TESTS, 'two nameless devices of one kind look the same in the line',
    "entry.name ?? '${entry.platform} · #${entry.deviceId}'", 'entry.name ?? entry.platform'),
  ground('SA23', ALIVE, SA_TESTS, 'the line stays after Keep',
    '    await alive.keep(device);\n    if (!_account.disposed) changed.raise();\n', '    await alive.keep(device);\n'),
  ground('SA24', ALIVE, SA_TESTS, 'the line is drawn before Keep is written',
    '    await alive.keep(device);\n    if (!_account.disposed) changed.raise();\n', '    final kept = alive.keep(device);\n    if (!_account.disposed) changed.raise();\n    await kept;\n'),
  ground('SA25', ALIVE, SA_TESTS, 'Keep draws after the shell went',
    '    await alive.keep(device);\n    if (!_account.disposed) changed.raise();\n', '    await alive.keep(device);\n    changed.raise();\n'),
  ground('SA26', ALIVE, SA_TESTS, 'the line still asks about a device that was heard',
    '        if (moved && asked && !_account.disposed) changed.raise();\n', ''),
  ground('SA27', ALIVE, SA_TESTS, 'every device heard draws the chat list again',
    '        if (moved && asked && !_account.disposed) changed.raise();\n', '        if (moved && !_account.disposed) changed.raise();\n'),
  ground('SA28', ALIVE, SA_TESTS, 'a device heard draws after the shell went',
    '        if (moved && asked && !_account.disposed) changed.raise();\n', '        if (moved && asked) changed.raise();\n'),
  ground('SA29', ALIVE, SA_TESTS, 'that a device reads relays is written with every frame',
    '    if (alive.allReadRelays([device])) return;\n', ''),
  ground('FH73', MP, SHELL_GROUND, 'the shell does not hear the holds: a calm line is not drawn',
    '    outbox: _outbox,\n  )..changed.listen(notifyListeners);\n\n  /// A friend', '    outbox: _outbox,\n  );\n\n  /// A friend'),
  ground('SA30', MP, ALIVE_TESTS, 'the shell does not hear the alive frames: the unlink line stays after Keep',
    '    seals: _seals,\n  )..changed.listen(notifyListeners);\n', '    seals: _seals,\n  );\n'),
];

// PR 2.5-1: catch-up between our own devices. Rules the older box_sync test
// already watches are RO12, RO13, UN35, F510, F511, and CU47 to CU51 here; the
// shell's reset calls are RC19, RC26 and CU45.
const CU_FILE = 'frontend/lib/services/messaging/sibling_catch_up.dart';
const CU_READER = `${PART}box.dart`;
const CU_STATE = 'frontend/lib/services/box/box_catch_up.dart';
const CU_TESTS = ['test/services/messaging/sibling_catch_up_test.dart'];
const CU_SHELL = [`${T}messaging_shell_catch_up_test.dart`];
const cu = (id, what, find, replace, tests = CU_TESTS, file = CU_FILE) => ({ id, pr: '2.5-1', file, what, find, replace, tests });
const CU_READY = '    if (outbox == null || !_signal.isE2EReady) return false;\n';
const CU_WIRED = '    if (!_rows.isWired || !_chats.isWired) return null;\n';
const CU_QUOTED = '      final row = rebuilt.copyWith(\n        replyTo: await _catchUpQuote(rebuilt.replyTo, moved),\n      );\n';
const CU_LAST_LOOK = '      // The store may be another account\'s by now, and the ids are ours: a\n      // record there under one of them would be lost (program §10 row 27).\n      if (_chains.stale) return null;\n';
const CU_ANSWER = '        return _catchUp.takeResponse(device, plaintext);\n';
// The tick from its claim to its end: CU70 changes three places of it at once.
const CU_TICK = [
  '    if (!catchUp.claimTick()) return;',
  '    try {',
  '      catchUp.keepBeating(() => unawaited(tick()));',
  '      final now = clock.now().toUtc();',
  '      final mark = await catchUp.load(_stamps, user);',
  '      final since = catchUpSince(lastOnline: mark.at, now: now);',
  '      final owed = switch ((mark.owed, since)) {',
  '        (final held?, final fresh?) => fresh.isBefore(held) ? fresh : held,',
  '        (final held, final fresh) => held ?? fresh,',
  '      };',
  '      if (user != _account.userId) return;',
  '      if (!await catchUp.save(_stamps, user, (at: now, owed: owed))) {',
  "        e2eFlowLog('BOX_SYNC_STAMP_REFUSED', const {});",
  '        return;',
  '      }',
  '      if (owed == null) return;',
  '      if (await _askSiblingToCatchUp(user, catchUpFloor(owed, now)) &&',
  '          user == _account.userId) {',
  '        await catchUp.save(_stamps, user, (at: now, owed: null));',
  '      }',
  '    } on Object catch (e) {',
  "      e2eFlowLog('BOX_SYNC_TICK_FAILED', {'error': e.runtimeType.toString()});",
  '    } finally {',
  '      catchUp.endTick();',
  '    }',
  '',
].join('\n');
const CATCH_UP = [
  cu('CU01', 'the device heard last is not asked first',
    '      lastHeard: _alive.lastHeard,\n', ''),
  cu('CU02', 'a full queue ends the tick: the next device is not asked',
    '        case BoxSendOutcome.full:\n          anyFull = true;\n', '        case BoxSendOutcome.full:\n          return false;\n'),
  cu('CU03', 'a request builds a session',
    '      if (!await _frames.sessionUsable(user, device)) continue;\n', ''),
  cu('CU04', 'a device without a queue keeps the others from being asked',
    '      addressed: addresses.keys.toSet(),\n', '      addressed: siblings.toSet(),\n'),
  cu('CU05', 'a device revoked before this connect is still asked',
    '      await _lists.readyFor(user);\n', ''),
  cu('CU06', 'two ticks at once ask twice',
    '    if (!catchUp.claimTick()) return;\n', '    catchUp.claimTick();\n'),
  cu('CU07', 'of two absences the later one is asked from: what the first one missed is lost',
    'fresh.isBefore(held) ? fresh : held', 'fresh.isBefore(held) ? held : fresh'),
  cu('CU08', 'a catch-up owed while the box is not there is forgotten',
    CU_READY, `    if (outbox == null) return true;\n${CU_READY}`),
  cu('CU09', 'a catch-up owed before E2E is ready is forgotten',
    CU_READY, `    if (_signal.isWired && !_signal.isE2EReady) return true;\n${CU_READY}`),
  cu('CU10', 'a catch-up owed before our own list is there is forgotten',
    '    if (mine == null || _account.disposed) return false;\n', '    if (mine == null || _account.disposed) return true;\n'),
  cu('CU11', 'a request that could not be sealed counts as sent',
    '      if (frame == null) return BoxSendOutcome.failed;\n', '      if (frame == null) return BoxSendOutcome.taken;\n'),
  cu('CU12', 'a request the box did not take counts as asked',
    '        case BoxSendOutcome.failed:\n        case BoxSendOutcome.unknown:\n', '        case BoxSendOutcome.failed:\n          return true;\n        case BoxSendOutcome.unknown:\n'),
  cu('CU13', 'a catch-up is owed for ever by the only device of an account',
    "      e2eFlowLog('BOX_SYNC_NO_SIBLING', const {});\n      return true;\n", "      e2eFlowLog('BOX_SYNC_NO_SIBLING', const {});\n      return false;\n"),
  cu('CU14', "a tick goes on for the account that left: the new one's devices are asked",
    '      if (user != _account.userId) return;\n', ''),
  cu('CU15', 'the debt of the account that left is cleared',
    '          user == _account.userId) {\n', '          true) {\n'),
  cu('CU16', 'a shell that is gone goes on ticking',
    '    if (user == null || _account.disposed) return;\n', '    if (user == null) return;\n'),
  cu('CU17', "an answer holds up our devices' next frame until its blob is uploaded",
    '    unawaited(_answerCatchUp(device, catchUpFloor(since, now)));\n',
    '    unawaited(\n      _chains.run(\n        _account.userId!,\n        () => _answerCatchUp(device, catchUpFloor(since, now)),\n      ),\n    );\n'),
  cu('CU18', 'an answer reaches back as far as it was asked to',
    '_answerCatchUp(device, catchUpFloor(since, now))', '_answerCatchUp(device, since)'),
  cu('CU19', 'a message deleted for everyone is handed to a sibling',
    '        tombstoned: (await _rows.boxTombstoneSnapshot())!,\n', '        tombstoned: (_) => false,\n'),
  cu('CU20', 'an empty blob is uploaded when there is nothing to hand over',
    '      if (records.isEmpty || user != _account.userId) {\n', '      if (user != _account.userId) {\n'),
  cu('CU21', "the messages of the account that left are handed to the new one's device",
    '      if (records.isEmpty || user != _account.userId) {\n', '      if (records.isEmpty) {\n'),
  cu('CU22', 'a blob is uploaded for a sibling without a session',
    '      if (!await _frames.sessionUsable(user, device)) {\n', '      if (false) {\n'),
  cu('CU23', 'a request that found no session is not answered when it comes again',
    "        e2eFlowLog('BOX_SYNC_NO_SESSION', {'device': device});\n        state.forgetAnswer(device);\n", "        e2eFlowLog('BOX_SYNC_NO_SESSION', {'device': device});\n"),
  cu('CU24', 'a request whose upload went unanswered is not answered when it comes again',
    "            'reason': reason.name,\n          });\n          state.forgetAnswer(device);\n", "            'reason': reason.name,\n          });\n"),
  cu('CU25', 'a request read before the encryption layer was there is not answered when it comes again',
    "      e2eFlowLog('BOX_SYNC_NO_ROUTE', {'device': device});\n      state.forgetAnswer(device);\n", "      e2eFlowLog('BOX_SYNC_NO_ROUTE', {'device': device});\n      if (_rows.isWired) state.forgetAnswer(device);\n"),
  cu('CU26', 'an answer names another blob than the one uploaded',
    '          media: boxB64(id),\n', '          media: boxB64(Uint8List(kBoxMediaIdBytes)),\n'),
  cu('CU27', 'an answer names a key that does not open its blob',
    '          key: sealed.keyBase64,\n', '          key: base64Encode(Uint8List(32)),\n'),
  cu('CU28', 'an answer names an IV that does not open its blob',
    '          iv: sealed.ivBase64,\n', '          iv: base64Encode(Uint8List(12)),\n'),
  cu('CU29', 'an answer read while nobody is signed in is lost',
    '    if (outbox == null || user == null) return false;\n', '    if (outbox == null || user == null) return true;\n'),
  cu('CU30', 'an answer whose download went unanswered is lost',
    '      case BoxRefused(code: BoxCode.rateLimited) || BoxUnknown():\n        return false;\n',
    '      case BoxRefused(code: BoxCode.rateLimited):\n        return false;\n      case BoxUnknown():\n        return true;\n'),
  cu('CU31', 'an answer whose download was put off is lost',
    '      case BoxRefused(code: BoxCode.rateLimited) || BoxUnknown():\n', '      case BoxUnknown():\n'),
  cu('CU32', 'an answer is lost when the store cannot say what it holds',
    '      if (held == null) return null;\n', '      if (held == null) continue;\n'),
  cu('CU33', 'an answer is lost when no local ids are to be had',
    "      e2eFlowLog('BOX_SYNC_NO_IDS', {'count': fresh.length});\n      return null;\n", "      e2eFlowLog('BOX_SYNC_NO_IDS', {'count': fresh.length});\n      return 0;\n"),
  cu('CU34', 'an answer read before the encryption layer was there is lost',
    CU_WIRED, `    if (!_rows.isWired) return 0;\n${CU_WIRED}`),
  cu('CU35', 'an answer read before the chat list was there is lost',
    CU_WIRED, `    if (!_chats.isWired) return 0;\n${CU_WIRED}`),
  cu('CU36', 'an answer whose blob is gone is offered for ever',
    "        e2eFlowLog('BOX_SYNC_GONE', {'device': device, 'code': code.wire});\n        return true;\n", "        e2eFlowLog('BOX_SYNC_GONE', {'device': device, 'code': code.wire});\n        return false;\n"),
  cu('CU37', 'an answer whose blob does not open is offered for ever',
    "    } on Object {\n      e2eFlowLog('BOX_SYNC_UNREADABLE', {'device': device});\n      return true;\n", "    } on Object {\n      e2eFlowLog('BOX_SYNC_UNREADABLE', {'device': device});\n      return false;\n"),
  cu('CU38', "an answer holding another account's messages is offered for ever",
    "    if (records == null) {\n      e2eFlowLog('BOX_SYNC_UNREADABLE', {'device': device});\n      return true;\n", "    if (records == null) {\n      e2eFlowLog('BOX_SYNC_UNREADABLE', {'device': device});\n      return false;\n"),
  cu('CU39', 'an answer that names no blob is offered for ever',
    "        't': E2eEnvelope.typeSyncResponse,\n      });\n      return true;\n", "        't': E2eEnvelope.typeSyncResponse,\n      });\n      return false;\n"),
  cu('CU40', "a message handed over is stored under the sibling's id, over another message here",
    ' entry.id: first + i,\n', ' entry.id: entry.id,\n'),
  cu('CU41', 'what was read before a message handed over is not done to it',
    '        await _chatRows.applyParked(row);\n', ''),
  cu('CU42', 'the attachment of a message handed over is not fetched',
    '      _chatRows.prefetch(row, now);\n', ''),
  cu('CU43', "a list lookup starts no catch-up", '    unawaited(_catchUp.tick());\n', '', CU_SHELL, MP),
  cu('CU44', 'getting on the box starts no catch-up', '    unawaited(_catchUp.tick());\n', '', CU_SHELL, `${PART}box_friend_read.dart`),
  cu('CU45', 'a dispose leaves the heartbeat running',
    '    _frames.reset(SendReset.dispose);\n    _catchUp.reset();\n', '    _frames.reset(SendReset.dispose);\n', CU_SHELL, MP),
  cu('CU46', 'the heartbeat asks nobody',
    '      catchUp.keepBeating(() => unawaited(tick()));\n', '      catchUp.keepBeating(() {});\n', CU_SHELL),
  cu('CU47', 'a request the box took is asked again at every tick',
    "            'since': since.millisecondsSinceEpoch,\n          });\n          return true;\n", "            'since': since.millisecondsSinceEpoch,\n          });\n          return false;\n", SYNC_TESTS),
  cu('CU48', 'a device whose queue is full is sealed to at every tick',
    '      if (_frames.isPaused(user, device)) {\n', '      if (false) {\n', SYNC_TESTS),
  cu('CU49', 'a request whose upload was refused is not answered when it comes again',
    "            'code': code.wire,\n          });\n          state.forgetAnswer(device);\n", "            'code': code.wire,\n          });\n", SYNC_TESTS),
  cu('CU50', 'a second blob is uploaded for a queue that is full',
    '      if (!outcome.takenOrFull) state.forgetAnswer(device);\n', '      if (outcome != BoxSendOutcome.taken) state.forgetAnswer(device);\n', SYNC_TESTS),
  // The readers hold no alerts since 2.4-4: the two are planted where a read's answer comes back to the shell.
  cu('CU51', 'history raises the card of a hidden app', '      _inbound.consume(entry, peer);\n', '      _inbound.consume(entry, peer).whenComplete(_alerts.nativeCard);\n', SYNC_TESTS, CU_READER),
  cu('CU52', 'history plays the arrival sound', '      _inbound.consume(entry, peer);\n', '      _inbound.consume(entry, peer).whenComplete(_alerts.sound);\n', CU_SHELL, CU_READER),
  cu('CU53', 'history asks the web page for a card',
    '      stored.add(row);\n', '      stored.add(row);\n      _chats.postHiddenArrivalCard(row.conversationId);\n'),
  cu('CU54', 'history owes its sender an arrival receipt',
    '      stored.add(row);\n', '      stored.add(row);\n      await (_signal as EncryptionSignalPort).oweDelivered(user, row.senderId, row.wireId!);\n'),
  cu('CU55', 'a reply loses the message handed over with it',
    '    var id = moved[quote.id];\n', '    int? id;\n'),
  cu('CU56', 'a reply loses the message held here',
    '    if (id == null && wireId != null && senderId != null) {\n', '    if (id == null && wireId != null && senderId != null && false) {\n'),
  cu('CU57', 'a reply to a message this device never had quotes another one',
    '      id: id ?? 0,\n', '      id: id ?? quote.id,\n'),
  cu('CU58', 'a reply to a message from before the box loses it',
    '    if (quote == null || !isLocalMessageId(quote.id)) return quote;\n', '    if (quote == null) return quote;\n'),
  cu('CU59', 'a message older than what was seen here counts as unread',
    '              (marks.chats[chat] ?? marks.base)) {\n', '              -1) {\n'),
  cu('CU60', 'a chat this device does not list gets a last message',
    '      if (_chats.chat(chat) == null) continue;\n', ''),
  cu('CU61', 'an open chat the list does not name yet does not show what was handed over',
    '_chats.activeConversationId ?? _timeline.openConversationId;\n', '_chats.activeConversationId ?? -1;\n'),
  cu('CU62', 'what was handed over is stored for the account signed in while its ids were handed out',
    '    if (first == null || user != _account.userId) {\n', '    if (first == null) {\n'),
  cu('CU63', 'an import whose session ended is stored when the same account signed in again',
    CU_LAST_LOOK, CU_LAST_LOOK.replace('_chains.stale', 'user != _account.userId')),
  cu('CU64', 'the last look before a message is stored comes before its quote is looked up',
    `${CU_QUOTED}${CU_LAST_LOOK}`, `${CU_LAST_LOOK}${CU_QUOTED}`),
  cu('CU65', 'an import whose session ended is shown when the same account signed in again',
    '    if (_chains.stale) return null;\n    if (stored.isNotEmpty &&', '    if (user != _account.userId) return null;\n    if (stored.isNotEmpty &&'),
  cu('CU66', 'a reset starts a heartbeat of its own',
    '    _heartbeat = null;\n    _answered.clear();\n', '    _heartbeat = Timer.periodic(kCatchUpHeartbeat, (_) {});\n    _answered.clear();\n', CU_SHELL, CU_STATE),
  cu('CU69', 'an answer whose import could not be done now is lost',
    '    if (stored == null) return false;\n', '    if (stored == null) return true;\n'),
  // CU70 to CU74 are the overseer's own: what a person would see, and CU01 to CU69 did not name.
  cu('CU70', 'a tick that fails is never ended: no catch-up until the app is started again',
    CU_TICK,
    CU_TICK
      .replace('return;\n    try {', 'return;\n    var failed = false;\n    try {')
      .replace("      e2eFlowLog('BOX_SYNC_TICK_FAILED'", "      failed = true;\n      e2eFlowLog('BOX_SYNC_TICK_FAILED'")
      .replace('      catchUp.endTick();', '      if (!failed) catchUp.endTick();')),
  cu('CU71', 'a message whose record is not proven in the store is shown all the same',
    "{'msgId': id});\n        continue;\n", "{'msgId': id});\n"),
  cu('CU72', 'a parked action that fails ends the import: the messages after it are missing',
    "        e2eFlowLog('BOX_PARKED_APPLY_FAILED', {'error': e.runtimeType});\n", "        e2eFlowLog('BOX_PARKED_APPLY_FAILED', {'error': e.runtimeType});\n        rethrow;\n"),
  cu('CU73', 'a message that is twice in one answer is stored twice',
    "      if (!seen.add(wire) ||\n          entry.record['senderId']", "      if (entry.record['senderId']"),
  cu('CU74', 'a request that cannot be read is offered at every start',
    "        't': E2eEnvelope.typeSyncRequest,\n      });\n      return true;", "        't': E2eEnvelope.typeSyncRequest,\n      });\n      return false;"),
];

// Row 1 (program §10): when a device was last on the box is a row of the
// content store. A phone's store takes every `e2e_` row out of
// SharedPreferences at each start and keeps the first value it ever took, so
// a row without the store's mark counts only while SharedPreferences holds
// the very same row.
const SM_TESTS = ['test/services/box/box_catch_up_stamp_test.dart'];
const SM_BOTH = [...SM_TESTS, ...CU_TESTS];
const SM_BELIEVED = '        if (row[_viaStoreKey] == _viaStore ||\n            (await SharedPreferences.getInstance()).getString(key) == raw) {\n';
const SM_FORGET = '      return await (await open()).remove(markKey(userId));\n';
const SM_REFUSED = "      if (!await catchUp.save(_stamps, user, (at: now, owed: owed))) {\n        e2eFlowLog('BOX_SYNC_STAMP_REFUSED', const {});\n        return;\n      }\n";
const sm = (id, what, find, replace, tests = SM_BOTH, file = CU_STATE) => ({ id, pr: 'row 1', file, what, find, replace, tests });
const STAMP = [
  sm('SM01', 'the stamp a phone\'s store kept from a build before the mark is believed: a sibling is asked for up to 30 days',
    SM_BELIEVED, '        if (true) {\n'),
  sm('SM02', 'a stamp from a build before the mark counts nowhere: the web forgets at the update when it was last here',
    SM_BELIEVED, '        if (row[_viaStoreKey] == _viaStore) {\n'),
  sm('SM03', 'a stamp is written without the mark: a phone has none after its next start',
    '      _viaStoreKey: _viaStore,\n', ''),
  sm('SM04', 'a stamp without the mark counts when SharedPreferences holds another one',
    '.getString(key) == raw) {\n', '.containsKey(key)) {\n', SM_TESTS),
  sm('SM05', 'the stamp is read from SharedPreferences, not from the store',
    '    final raw = (await open()).getString(key);\n', '    final raw = (await SharedPreferences.getInstance()).getString(key);\n'),
  sm('SM06', 'the stamp is written to SharedPreferences, not to the store',
    '  ) async => (await open()).setString(\n', '  ) async => (await SharedPreferences.getInstance()).setString(\n'),
  sm('SM07', 'a stamp is forgotten in SharedPreferences only: the store keeps it',
    SM_FORGET, '      return (await SharedPreferences.getInstance()).remove(markKey(userId));\n', SM_TESTS),
  sm('SM08', 'a stamp counts as forgotten though its store did not open',
    `${SM_FORGET}    } on Object {\n      return false;\n`, `${SM_FORGET}    } on Object {\n      return true;\n`, SM_TESTS),
  sm('SM09', 'a stamp the store did not take is asked from all the same: a full storage asks at every tick',
    SM_REFUSED, '      await catchUp.save(_stamps, user, (at: now, owed: owed));\n', CU_TESTS, CU_FILE),
  sm('SM10', 'the shell hands catch-up no store: no tick asks',
    '    stamps: () => _encryptionProvider!.encryptionService.contentKv,\n', "    stamps: () async => throw StateError('no store'),\n", CU_SHELL, MP),
  sm('SM11', 'a new device life keeps the stamp of the old one',
    "    if (userId != null &&\n        !await BoxCatchUp.forget(\n          () => _encryptionProvider!.encryptionService.contentKv,\n          userId,\n        )) {\n      throw StateError('fresh device life: catch-up mark kept');\n    }\n",
    '', CP_BOX_TESTS, CP),
];

// Row 27: a box read that outlived its session. "Its own chains" in RO04 to
// RO07 is a decrypt nobody asks: fresh chains never saw the session end.
const OUTLIVED_TESTS = [`${T}messaging_shell_outlived_reads_test.dart`];
const ro = (id, file, what, find, replace, tests = OUTLIVED_TESTS) => ({ id, pr: 'row 27', file, what, find, replace, tests });
const OUTLIVED = [
  ro('RO01', CHAINS_FILE, 'a read whose session ended during its decrypt is given the text',
    '    return stale ? _outlived() : came;\n', '    return came;\n', CH_TESTS),
  ro('RO02', CHAINS_FILE, 'a read whose session ended during its decrypt is told that it failed',
    '      return stale ? _outlived() : StepFailed(e);\n', '      return StepFailed(e);\n', CH_TESTS),
  ro('RO03', CHAINS_FILE, 'a frame of the last account is decrypted under the one signed in now',
    '    if (stale) return _outlived();\n', '', [...CH_TESTS, ...OUTLIVED_TESTS]),
  ro('RO04', INBOUND, "a friend's message: its decrypt is asked through its own chains",
    'await _chains.step(\n      () => _reads.decrypt(\n        msg.senderId,', 'await ZonedReadChains().step(\n      () => _reads.decrypt(\n        msg.senderId,'),
  ro('RO05', INBOUND, "a friend's queue on the request queue: the same",
    'await _chains.step(\n      () => _reads.decrypt(\n        user,', 'await ZonedReadChains().step(\n      () => _reads.decrypt(\n        user,'),
  ro('RO06', SIBLING_READER, "a frame of our other device: the same",
    'await _chains.step(', 'await ZonedReadChains().step('),
  ro('RO07', BEGINS, 'a request that crossed ours: the same',
    'await _chains.step(', 'await ZonedReadChains().step('),
  ro('RO08', INBOUND, "a read that outlived its session takes the other account's replay row with it, and is finished",
    '    if (!finished || _chains.stale) return false;\n', '    if (!finished) return false;\n'),
  ro('RO09', ARRIVED, "a second copy is confirmed to the friend in the other account's name",
    '      if (_chains.stale) return false;\n      if (tombstone != null) {\n', '      if (tombstone != null) {\n'),
  { ...ro('RO10', RELAY, "a friend's message goes on to a device of the other account",
    '    if (_chains.stale) return;\n    final addressed', '    final addressed', [...SR_TESTS, ...OUTLIVED_TESTS]),
    survives: 'the check before each seal stops the same relay after its first lookup (RO11); this one only saves the lookups' },
  ro('RO12', CU_FILE, "the rest of an import goes into the other account's store",
    '      if (_chains.stale) return null;\n      _rows.cacheDecryption(id, row);\n', '      _rows.cacheDecryption(id, row);\n', SYNC_TESTS),
  ro('RO13', CU_FILE, "an import is shown in the other account's chat list",
    '    if (_chains.stale) return null;\n    if (stored.isNotEmpty &&', '    if (stored.isNotEmpty &&', SYNC_TESTS),
  ro('RO11', RELAY, 'a relay is sealed by the account signed in meanwhile',
    '        if (_chains.stale) return;\n        if (!usable) {\n', '        if (!usable) {\n', SR_TESTS),
];

// Row 36: a send that outlived the sign-out of the account that began it.
const CIB = 'frontend/lib/widgets/input/chat_input_bar/';
const CIB_TESTS = ['test/widgets/input/chat_input_bar_attachment_test.dart'];
const NOTE_TESTS = ['test/services/secret_note_account_switch_test.dart'];
const SWITCH_TESTS = [`${T}messaging_shell_account_switch_test.dart`];
const so = (id, what, find, replace, tests = MO, file = OBX) => ({ id, pr: 'row 36', file, what, find, replace, tests });
const SIGN_OUT_CELLS = '        _emittedSendTempIds.clear();\n        _identityRefusedSendTempIds.clear();\n        _pumping.clear();\n';
const SEND_OUTLIVED = [
  so('SO01', 'a message is sealed by the account signed in when its waits are over',
    '    if (_abandoned(tempId)) return false;\n    _boxInFlight.add(tempId);\n', '    _boxInFlight.add(tempId);\n'),
  so('SO02', "a send that failed at the sign-out writes its friend's number to the log",
    '      if (_abandoned(tempId)) return false;\n      _signal.clearPendingPreKeyFetch(recipientId);\n', '      _signal.clearPendingPreKeyFetch(recipientId);\n'),
  so('SO04', 'an attachment whose friend was looked up over a sign-out is uploaded',
    '      if (_abandoned(tempId)) return false;\n      if (ciphertext == null', '      if (ciphertext == null'),
  so('SO05', 'the own copy of an attachment is filed after its account signed out',
    '        if (!_abandoned(tempId)) await keep();\n', '        await keep();\n'),
  so('SO06', 'the encrypted file of a signed-out account is held for a retry',
    '    if (_abandoned(tempId)) return held;\n    if (!_hasEntry(tempId))', '    if (!_hasEntry(tempId))'),
  so('SO07', "a send of a signed-out account joins the next account's line",
    // Either check alone keeps it out: at a sign-out its entry goes too.
    '    if (_abandoned(tempId)) return;\n    final own = _account.userId;\n    if (own == null || !_hasEntry(tempId)) {\n',
    '    final own = _account.userId;\n    if (own == null) {\n'),
  so('SO08', 'the plaintext recording of a stopped voice note stays on the device',
    '      if (_abandoned(tempId)) await _deleteRecording(tempId, recording);\n', ''),
  so('SO09', 'a voice note tried again does not say whose it is while its recording is read',
    '        final noted = _noteRunningSend(tempId, message.conversationId);\n', '        const noted = false;\n'),
  so('SO10', 'a sign-out forgets whose sends are running',
    SIGN_OUT_CELLS, `${SIGN_OUT_CELLS}        _runningSends.clear();\n`),
  so('SO17', 'the same, as the shell sees it',
    SIGN_OUT_CELLS, `${SIGN_OUT_CELLS}        _runningSends.clear();\n`, SWITCH_TESTS),
  so('SO11', 'a send of the same account signed in again is stopped too',
    SIGN_OUT_CELLS, `${SIGN_OUT_CELLS}        _runningSends.updateAll((_, s) => (own: -1, chat: s.chat));\n`),
  so('SO18', 'the same, as the shell sees it',
    SIGN_OUT_CELLS, `${SIGN_OUT_CELLS}        _runningSends.updateAll((_, s) => (own: -1, chat: s.chat));\n`, SWITCH_TESTS),
  so('SO12', 'an attachment may reach the outbox without saying when it started',
    '      _runningSends.containsKey(tempId),\n', '      true,\n'),
  so('SO14', 'an attachment that went up over a sign-out is sent by the account signed in now',
    '    if (_abandoned(tempId)) return false;\n    // Not on the box yet', '    // Not on the box yet'),
  so('SO15', "a stopped text uses up the next account's one try at a full device",
    '      // gets.\n      if (_abandoned(tempId)) return false;\n', '      // gets.\n'),
  so('SO16', "a stopped attachment uses up the next account's one try at a full device",
    '      // The route spends the one try a full device gets.\n      if (_abandoned(tempId)) return false;\n', ''),
  // SO23 (the recording of a note that is tried again) went with #455: it is
  // gone once its encrypted copy is held (US10).
  so('SO19', 'a recording that was being stopped over a sign-in is sent by the account signed in now',
    '      if (_accountLeft) {\n', '      if (_accountLeft && false) {\n', CIB_TESTS, `${CIB}send.dart`),
  so('SO20', 'the plaintext of a recording nobody may send stays on the device',
    '          await file_utils.deleteFileIfExists(localAudioPath);\n', '', CIB_TESTS, `${CIB}send.dart`),
  so('SO21', 'the caption of a staged picture is sent by the account signed in now',
    '      if (caption.isNotEmpty && !_accountLeft) {\n', '      if (caption.isNotEmpty) {\n', CIB_TESTS, `${CIB}send.dart`),
  so('SO24', 'the recording of an account that signed out stays while nobody is signed in',
    '    return own != null && _conversationsProvider?.currentUserId != own;\n', '    final now = _conversationsProvider?.currentUserId;\n    return own != null && now != null && now != own;\n', CIB_TESTS, `${CIB}core.dart`),
  so('SO22', 'a recording is dropped although its own account is signed in again',
    '    return own != null && _conversationsProvider?.currentUserId != own;\n', '    return !mounted || (own != null && _conversationsProvider?.currentUserId != own);\n', CIB_TESTS, `${CIB}core.dart`),
  { ...so('SO13', 'a secret note stored over a sign-out is sent by the account signed in now',
    '    if (!_account.isLive(own)) return;\n', '', NOTE_TESTS, `${PART}send.dart`),
    survives: 'only without the native webcrypto library (this PC): its test is skipped then. The services leg of CI builds the library, and there it is red' },
];

// Row 25: the last line of a chat in the list, when its message is deleted or runs out.
const CONVS = 'frontend/lib/providers/conversations_provider.dart';
const LL_START = [`${T}messaging_provider_box_last_message_test.dart`];
const CONV_TESTS = [`${T}conversations_provider_test.dart`];
const ll = (id, what, find, replace, tests = CR_TESTS, file = ROWS_FILE) => ({ id, pr: 'row 25', file, what, find, replace, tests });
const LL_SIGN_OUT = '    _currentUserId = null;\n    _lastMessages.clear();\n';
const LL_CONNECT = '      _activeConversationId = null;\n      _lastMessages.clear();\n';
const LAST_LINE = [
  ll('LL01', 'a chat that is not open loses its line although older messages are stored',
    '    if (questions.isNotEmpty) unawaited(_answerFromStore(questions));\n', ''),
  ll('LL02', 'the words of the deleted message stay in the list until the store answers',
    '    final went = _lastMessages.remove(conversationId);\n', '    final went = _lastMessages[conversationId];\n', CR_TESTS, CONVS),
  ll('LL03', 'the open chat asks the store and shows no line meanwhile',
    '      if (left != null) {\n        _chats.updateLastMessage(chat, left);\n', '      if (left != null && left.id < 0) {\n        _chats.updateLastMessage(chat, left);\n'),
  ll('LL04', 'a message deleted here comes back as the last line',
    '      if (_timeline.isDeleted(row.id) || isMessageExpired(row, now)) {\n', '      if (isMessageExpired(row, now)) {\n'),
  ll('LL05', 'a message that ran out comes back as the last line',
    '      if (_timeline.isDeleted(row.id) || isMessageExpired(row, now)) {\n', '      if (_timeline.isDeleted(row.id)) {\n', [...CR_TESTS, ...LL_START]),
  ll('LL06', 'a message deleted for everyone comes back when its record outlived that',
    '      return wire == null || !tombstoned(wire);\n', '      return true;\n', [...CR_TESTS, ...LL_START]),
  ll('LL07', 'the line of a last message that ran out is not replaced',
    '    _chatRows.showLastLeft(chats ?? const []);\n', '', LL_START, `${PART}actions.dart`),
  ll('LL08', 'the store is read every second',
    '    if (questions.isNotEmpty) unawaited', '    unawaited', LL_START),
  ll('LL09', 'the screens are drawn anew every second',
    '    if (expired) notifyListeners();\n', '    notifyListeners();\n', LL_START, `${PART}actions.dart`),
  ll('LL10', 'the old line comes after one that arrived meanwhile, or into a cleared chat',
    '    _lastSought.remove(conversationId);\n    if (message != null) {\n', '    if (message != null) {\n', CR_TESTS, CONVS),
  ll('LL11', 'the store is not heard',
    '    _lastSought[conversationId] = question;\n', '', CR_TESTS, CONVS),
  ll('LL12', 'an old line comes back after all messages were wiped',
    '    _lastMessages.clear();\n    _lastSought.clear();\n    _boxPinShown', '    _lastMessages.clear();\n    _boxPinShown', CR_TESTS, CONVS),
  ll('LL13', 'an old line comes back after a sign-out',
    `${LL_SIGN_OUT}    _lastSought.clear();\n`, LL_SIGN_OUT, CR_TESTS, CONVS),
  ll('LL14', 'an old line comes back under the account signed in next',
    `${LL_CONNECT}      _lastSought.clear();\n`, LL_CONNECT, CR_TESTS, CONVS),
  ll('LL15', 'an old line comes back in a chat deleted meanwhile',
    '    _lastSought.remove(convId);\n', '', CR_TESTS, CONVS),
  ll('LL16', 'the last text, the badge and the pin of a removed friend come back with the next friendship',
    '    }..forEach(_removeConversationById);\n', '    };\n    _conversations.removeWhere((c) => removed.contains(c.id));\n', [...CR_TESTS, ...CONV_TESTS], CONVS),
  ll('LL17', 'an answer to an older question settles the newer one',
    '    if (!identical(_lastSought[conversationId], question)) return;\n', '    if (!_lastSought.containsKey(conversationId)) return;\n', CR_TESTS, CONVS),
  ll('LL18', 'the store takes the place of a newer line a catch-up brought',
    '      applyNewerLastMessages({conversationId: message});\n', '      updateLastMessage(conversationId, message);\n', CR_TESTS, CONVS),
  ll('LL19', 'a message that runs out during the read is shown',
    'showable(records, DateTime.now(), tombstoned, latest)', 'showable(records, DateTime.now().subtract(const Duration(seconds: 1)), tombstoned, latest)'),
  ll('LL20', 'a cleared message comes back while its chat is being cleared',
    'if (_cleared[chat] case final over?) {', 'if (_cleared[-1] case final over?) {', LL_START),
  ll('LL25', 'a chat being cleared never gets a last line again',
    '          unawaited(over.then((_) => _answerFromStore({chat: question})));\n', '', LL_START),
  ll('LL21', 'nobody tells the lookup that a chat is being cleared',
    '    for (final chat in targets) {\n      _cleared[chat] = over;\n    }\n', '', [...LL_START, ...CR_TESTS], ROWS_FILE),
  ll('LL22', 'a disappearing message runs out in the chat and stays in the list for a day',
    '    if (last != null) _chats.updateLastMessage(conversationId, last);\n', ''),
  ll('LL23', 'of two messages of one time the list shows the one before',
    ' || (later == 0 && row.id > held!.id)', ''),
  ll('LL26', 'the row jumps to the day the chat was made while the store is read',
    '        _lastMessages[conversationId]?.createdAt ??\n        _lastSought[conversationId]?.at;\n', '        _lastMessages[conversationId]?.createdAt;\n', CR_TESTS, CONVS),
  ll('LL27', 'the row keeps the place of a message that went, for nobody says that none is left',
    '      _chats.offerLastMessage(question, chat, left[chat]);\n', '      if (left[chat] != null) {\n        _chats.offerLastMessage(question, chat, left[chat]);\n      }\n'),
  ll('LL28', 'the list is not drawn anew when no message is left',
    '    if (message == null) {\n      notifyListeners();\n', '    if (message == null) {\n', CR_TESTS, CONVS),
  ll('LL29', 'the pinned text of an erased chat comes back with it',
    '    _boxPinShown.remove(convId);\n', '', CONV_TESTS, CONVS),
  ll('LL30', 'an unpin that did not go out brings the pinned text of an erased chat back',
    '    _prePinState.remove(convId);\n', '', CONV_TESTS, CONVS),
  ll('LL31', 'an older pin that comes late wins in a chat deleted here',
    '    _prePinState.remove(convId);\n', '    _prePinState.remove(convId);\n    _boxPins.remove(convId);\n', CONV_TESTS, CONVS),
  ll('LL32', 'of several chats that lose their line in one moment only the first gets another',
    'in questions.entries) {', 'in questions.entries.take(1)) {'),
  ll('LL33', 'a purge that fails leaves the cleared chat without a last line',
    'removal.then<void>((_) {}, onError: (Object _) {})', 'removal'),
  ll('LL34', 'of several chats cleared together only the first is waited for',
    '    for (final chat in targets) {\n      _cleared[chat] = over;', '    for (final chat in targets.take(1)) {\n      _cleared[chat] = over;'),
  ll('LL35', 'a countdown that starts on an older message puts that one into the list',
    '      if (shown.id == lastId) last = shown;\n', '      last = shown;\n'),
  ll('LL36', 'the row does not move to a newer message a catch-up brings during the read',
    '        _lastMessages[conversationId]?.createdAt ??\n        _lastSought[conversationId]?.at;\n', '        _lastSought[conversationId]?.at ??\n        _lastMessages[conversationId]?.createdAt;\n', CR_TESTS, CONVS),
];

// Row 47: a restore tells "taken out here" from "lost here" by a mark beside the contact rows.
const CS = 'frontend/lib/services/contacts/contact_store.dart';
const CSE = 'frontend/lib/services/contacts/contact_store_ended.dart';
const CSL = 'frontend/lib/services/contacts/contact_store_lookups.dart';
const CBS = 'frontend/lib/services/contacts/contact_backup_service.dart';
const BFC = `${BOX}box_first_contact.dart`;
const CS_TESTS = ['test/services/contacts/contact_store_test.dart'];
const CBS_TESTS = ['test/services/contacts/contact_backup_service_test.dart'];
const BFC_TESTS = ['test/services/box/box_first_contact_test.dart'];
const FRIENDS_TESTS = [`${T}friends_provider_test.dart`];
const rs = (id, what, find, replace, tests = CS_TESTS, file = CSE) => ({ id, pr: 'row 47', file, what, find, replace, tests });
const REMOVED = [
  rs('RS01', 'a mark counts for nothing: everybody not here is lost',
    '    return at == null || (copied.boxOrigin?.at.isAfter(at) ?? false);\n', '    return true;\n', [...CBS_TESTS, `${T}messaging_provider_box_first_contact_test.dart`]),
  rs('RS02', 'the restore goes by the view of this tab, not by the disk',
    '        final ended = _LookupBook.decode(rows[bookKey])?.ended ?? const {};\n', '        final ended = _lookupRow.book.ended;\n'),
  rs('RS03', 'a record that landed meanwhile loses to the copy',
    '          var record = held.record;\n', '          ContactRecord? record;\n'),
  rs('RS04', 'a friendship made again after the end stays hidden',
    'at == null || (copied.boxOrigin?.at.isAfter(at) ?? false);', 'at == null;', [...CS_TESTS, ...CBS_TESTS]),
  rs('RS05', 'a friendship from before the box outlives its mark',
    'isAfter(at) ?? false', 'isAfter(at) ?? true'),
  rs('RS06', 'a clock that stood in the future when they met undoes the mark',
    '      gone.userId: began != null && began.isAfter(now) ? began : now,\n', '      gone.userId: now,\n'),
  rs('RS07', 'a hidden record in an older copy is restored',
    '      for (final record in payload.contacts)\n        if (record.state != ContactState.former) record,\n', '      for (final record in payload.contacts) record,\n', CBS_TESTS, CBS),
  rs('RS08', 'a mark goes at the next start, too early for our other device',
    '        now.difference(at) <= kBoxRedeliveryWindow ||\n', ''),
  rs('RS09', 'an old mark goes although the copy still names the person',
    '        now.difference(at) <= kBoxRedeliveryWindow ||\n        stillNamed.contains(peerId) &&\n            _records[peerId]?.state != ContactState.friend;\n', '        now.difference(at) <= kBoxRedeliveryWindow;\n', [...CS_TESTS, ...CBS_TESTS]),
  rs('RS10', 'the mark of a friend made again stays for ever',
    '        stillNamed.contains(peerId) &&\n            _records[peerId]?.state != ContactState.friend;\n', '        stillNamed.contains(peerId);\n'),
  rs('RS11', 'a mark is never forgotten',
    '    await store.forgetEnded(stillNamed: {for (final c in copied) c.userId});\n', '', CBS_TESTS, CBS),
  rs('RS12', 'the start forgets a mark whatever the copy says',
    'stillNamed: {for (final c in copied) c.userId}', 'stillNamed: const {}', CBS_TESTS, CBS),
  rs('RS13', 'a copy that still names a person taken out is never written again',
    '    if (copied.any(store.endedHere)) scheduleUpload();\n', '', CBS_TESTS, CBS),
  rs('RS14', 'that copy is written at once: its moment tells when',
    '    if (copied.any(store.endedHere)) scheduleUpload();\n', '    if (copied.any(store.endedHere)) _dirty = true;\n', CBS_TESTS, CBS),
  rs('RS15', 'every start draws a new delay: short starts never upload',
    '    if (copied.any(store.endedHere)) scheduleUpload();\n', '    if (copied.any(store.endedHere)) {\n      _dueAtMs = null;\n      scheduleUpload();\n    }\n', CBS_TESTS, CBS),
  rs('RS16', 'the copy names a hidden record',
    '          if (record.state != ContactState.former) record,\n', '          record,\n', CBS_TESTS, CBS),
  rs('RS17', 'a lookup of a friend forgets who was taken out',
    '    return book.withLookups({...book.at, userId: at});\n', '    return _LookupBook({...book.at, userId: at});\n', CS_TESTS, CSL),
  rs('RS18', 'the prune of the lookups forgets who was taken out',
    '        : book.withLookups({\n', '        : _LookupBook({\n', CS_TESTS, CSL),
  rs('RS19', 'the marks do not survive a restart',
    "        ended: _stampsFromJson(decoded['end']),\n", '', [...CS_TESTS, ...CBS_TESTS], CSL),
  rs('RS20', 'forgetting a mark forgets the lookups',
    '          : book.withEnded({\n', '          : _LookupBook(const {}, ended: {\n'),
  rs('RS21', 'a removal leaves no mark',
    '        if (record != null) await _markEnded(kv, userId, generation, record);\n', '', [...CS_TESTS, ...CBS_TESTS], CS),
  rs('RS22', 'somebody nobody knew is marked',
    '        if (record != null) await _markEnded(kv, userId, generation, record);\n', "        await _markEnded(kv, userId, generation, record ?? ContactRecord(userId: peerUserId, username: '', tag: '', state: ContactState.former));\n", CS_TESTS, CS),
  rs('RS23', 'the record goes first: a kill leaves neither it nor the mark',
    '        if (record != null) await _markEnded(kv, userId, generation, record);\n        final ok = await kv.remove(recordKey(userId, peerUserId));\n', '        final ok = await kv.remove(recordKey(userId, peerUserId));\n        if (record != null) await _markEnded(kv, userId, generation, record);\n', CS_TESTS, CS),
  rs('RS24', 'a full disk keeps the friend: the mark throws into the removal',
    '    } on Object {\n      // A full localStorage throws.\n    }\n', '    } on FormatException {\n      // A full localStorage throws.\n    }\n'),
  rs('RS25', 'a mark that was not written counts in this session',
    '      if (!await kv.setString(key, next.encode())) return;\n', '      await kv.setString(key, next.encode());\n'),
  rs('RS26', 'a declined request comes back with an older copy',
    '          if (takenOut) await _markEnded(kv, userId, generation, gone);\n', '', BFC_TESTS, CS),
  rs('RS27', 'a flood of forged requests fills the store with marks',
    'await drop(evicted);', 'await drop(evicted, takenOut: true);', BFC_TESTS, BFC),
  rs('RS28', 'an ended friend whose queue the box did not delete leaves no mark',
    '            if (takenOut) await _markEnded(kv, userId, generation, next);\n', '', CS_TESTS, CS),
  rs('RS29', 'an unfriend that left a queue does not say that a person ended it',
    '    await _store.update(userId, takenOut: !block, (current) {\n', '    await _store.update(userId, (current) {\n', [`${T}messaging_provider_box_first_contact_test.dart`], `${BOX}box_session.dart`),
  rs('RS30', 'an unblock that left a queue does not say that a person ended it',
    '            takenOut: true,\n', '', FRIENDS_TESTS, 'frontend/lib/providers/friends_provider.dart'),
  rs('RS31', 'an expired request whose queue stays hides a friendship made on our other device',
    'await firstContact.drop([userId]);', 'await firstContact.drop([userId], takenOut: true);', [`${T}messaging_provider_box_first_contact_test.dart`], `${BOX}box_session.dart`),
  rs('RS32', "a newer build's row is written over by a restore",
    '            if (held.unsupported || !_mayReturn(copied, ended)) continue;\n', '            if (!_mayReturn(copied, ended)) continue;\n'),
  rs('RS33', 'a restore the disk refused passes for done: the next upload deletes who is missing here',
    '              ok = false;\n              continue;\n', '              continue;\n', [...CS_TESTS, ...CBS_TESTS]),
  rs('RS34', 'a mark wins over the record: a friend made again after an end keeps an upload owed at every start',
    '  bool endedHere(ContactRecord copied) =>\n      !_records.containsKey(copied.userId) &&\n', '  bool endedHere(ContactRecord copied) =>\n'),
  rs('RS35', 'somebody who is here counts as lost',
    '  bool lost(ContactRecord copied) =>\n      !_records.containsKey(copied.userId) &&\n', '  bool lost(ContactRecord copied) =>\n', [...CS_TESTS, ...CBS_TESTS]),
  rs('RS36', "a newer build's book is written over by a mark",
    '      );\n      if (book == null) return;\n', '      ) ?? _LookupBook.empty;\n'),
  rs('RS37', 'a mark lands in the account that signed in meanwhile',
    '      if (_generation == generation) _lookupRow.book = next;\n', '      _lookupRow.book = next;\n'),
  rs('RS38', 'a restore that waited runs for the account before',
    '        if (_generation != generation) return false;\n', ''),
  rs('RS39', 'a restored contact lands in the account that signed in meanwhile',
    '          if (_generation == generation) _records[copied.userId] = record;\n', '          _records[copied.userId] = record;\n'),
  rs('RS40', 'nobody hears that a restore changed the contacts',
    '            _mutated = true;\n', ''),
  rs('RS41', 'a declined request does not say that a person ended it',
    'await drop([userId], takenOut: true);', 'await drop([userId]);', BFC_TESTS, BFC),
  rs('RS42', 'an ended request drops the word that a person ended it',
    '      takenOut: takenOut,\n', '', BFC_TESTS, BFC),
  rs('RS43', 'one record that a person ended drops that word on its way',
    '    (_, current) => mutate(current),\n    takenOut: takenOut,\n', '    (_, current) => mutate(current),\n', CS_TESTS, CS),
  rs('RS44', 'every start owes an upload: the server learns of every start',
    '    if (copied.any(store.endedHere)) scheduleUpload();\n', '    scheduleUpload();\n', CBS_TESTS, CBS),
  rs('RS45', 'a hidden record is written before its mark',
    '            if (takenOut) await _markEnded(kv, userId, generation, next);\n            if (!await kv.setString(key, encoded)) {\n              ok = false;\n              return;\n            }\n',
    '            if (!await kv.setString(key, encoded)) {\n              ok = false;\n              return;\n            }\n            if (takenOut) await _markEnded(kv, userId, generation, next);\n', CS_TESTS, CS),
  rs('RS46', 'a swept record goes before its mark',
    '          if (takenOut) await _markEnded(kv, userId, generation, gone);\n          if (!await kv.remove(key)) {\n            ok = false;\n            return;\n          }\n',
    '          if (!await kv.remove(key)) {\n            ok = false;\n            return;\n          }\n          if (takenOut) await _markEnded(kv, userId, generation, gone);\n', CS_TESTS, CS),
  rs('RS47', 'a person whose row cannot be read any more goes without a mark',
    '        final record = _records[peerUserId];\n        if (record != null) await _markEnded', '        final record = _decode(kv.getString(recordKey(userId, peerUserId)), peerUserId).record;\n        if (record != null) await _markEnded', CS_TESTS, CS),
];

// Row 72: the copy of the contacts needs the server's answer, an open store and the keys of this install. Each can come last, and says so.
const nc = (id, what, file, find, replace = '') => ({ id, pr: 'row 72', file, what, find, replace, tests: CBS_TESTS });
const COPY_ASKED = [
  nc('NC01', 'the copy is asked for only when the profile has answered, long after the connect', 'frontend/lib/providers/auth/auth_provider.session.dart',
    '    if (userId != null) askForCopy?.call(userId);\n', '    if (userId != null && askForCopy != null) {\n      _api.fetchMe(access).then((_) => askForCopy(userId)).ignore();\n    }\n'),
  nc('NC02', 'a door that asks again makes a second key while the copy under the first is on its way', CBS,
    '      if (_state == ContactBackupState.ready) return;\n'),
  nc('NC03', 'an install that has not looked at its keys yet sends its empty view', 'frontend/lib/providers/connection_provider.dart',
    '          encryption.isE2EReady &&\n'),
  nc('NC04', 'nobody sends what is owed when the keys are in order', 'frontend/lib/providers/connection_provider.dart',
    '      // The copy of the contacts may go out only now (`mayPublish`).\n      unawaited(_settleContactBackup());\n'),
  nc('NC05', "the answer to a door's second try is taken in by nobody", CBS,
    '    await onAnswer?.call();\n'),
  nc('NC06', 'a question that waited goes on after a sign-out and stores the key again', CBS,
    '    if (session != _session && _userId != userId) return;\n'),
];

// Rows 32 and 34: the ids of the unread messages are the badge, and one rule takes them out again.
const JOURNAL = 'frontend/lib/services/contacts/contact_store_inbox.dart';
const JOURNAL_TESTS = ['test/services/contacts/contact_store_inbox_test.dart'];
const HELD_TESTS = [`${T}messaging_provider_box_test.dart`];
const LAST_TESTS = [`${T}messaging_provider_box_last_message_test.dart`];
const CACHE_TESTS = [`${T}messaging_provider_cache_test.dart`];
const un = (id, what, find, replace, tests = HELD_TESTS, file = CONVS) => ({ id, pr: 'rows 32, 34', file, what, find, replace, tests });
const UNREAD = [
  un('UN01', 'a text deleted for everyone before it was read counts on',
    '    _chats.messageGone(messageId);\n', '', LAST_TESTS, ROWS_FILE),
  un('UN02', 'an unread message that ran out counts on',
    '    _conversationsProvider?.messagesRanOut(now);\n', '', LAST_TESTS, `${PART}actions.dart`),
  un('UN03', 'a held text that was read stops counting although nobody saw it',
    '      _dropUnread((_, id, unread) => id == localId && unread.held);\n', '      _dropUnread((_, id, _) => id == localId);\n'),
  un('UN04', 'the list never hears that a frame is finished: a held receipt counts for good',
    '    store?.onInboxConsumed = _frameFinished;\n', ''),
  un('UN05', 'a frame whose end was not written is taken for finished',
    '    if (ok) onInboxConsumed?.call(entry.localId);\n', '    onInboxConsumed?.call(entry.localId);\n', JOURNAL_TESTS, JOURNAL),
  un('UN06', 'an opened chat counts its held frames again at every start',
    '      if (!entry.heldAnnounced || entry.heldSeen) continue;\n', '      if (!entry.heldAnnounced) continue;\n'),
  un('UN07', 'a start counts frames nobody was told of',
    '      if (!entry.heldAnnounced || entry.heldSeen) continue;\n', '      if (entry.heldSeen) continue;\n'),
  un('UN08', 'a blocked person counts in a chat that is not there',
    '      if (friend?.state != ContactState.friend || chat == null) continue;\n', '      if (chat == null) continue;\n'),
  un('UN09', 'a start counts no held frame',
    '\n        ..seedHeldUnread()', '', HELD_TESTS, `${PART}box_local_rows.dart`),
  un('UN10', 'a start with nothing stored forgets the held frames',
    '    final records = await enc.allLocalMessageRecords();\n', '    final records = await enc.allLocalMessageRecords();\n    if (records.isEmpty) return;\n', HELD_TESTS, `${PART}box_local_rows.dart`),
  un('UN11', 'the chat on screen gets a number at the start',
    '      conversationId != _activeConversationId &&\n', '', LAST_TESTS),
  un('UN12', 'a stored text turns held again: its number goes when its row is finished',
    '    ids.putIfAbsent(localId, () => (held: true, until: null));\n', '    ids[localId] = (held: true, until: null);\n'),
  un('UN13', 'a cleared chat forgets what waits for the key',
    '    (chat, _, unread) => chat == conversationId && !unread.held,\n', '    (chat, _, _) => chat == conversationId,\n'),
  un('UN14', 'a cleared chat keeps the number of what was erased',
    '      ..dropStoredUnread(conversationId)\n', '', HELD_TESTS, `${PART}events.dart`),
  un('UN15', 'a removed friend leaves the number behind',
    '    _unread.remove(convId);\n', ''),
  un('UN16', "a number that goes down is told to nobody: the app's icon keeps the old one",
    '    if (_takeUnread(gone)) notifyListeners();\n', '    _takeUnread(gone);\n', [...HELD_TESTS, ...LAST_TESTS]),
  un('UN17', "the list's timer draws the page every second",
    '    if (_takeUnread(gone)) notifyListeners();\n', '    _takeUnread(gone);\n    notifyListeners();\n', LAST_TESTS),
  un('UN18', 'opening the chat does not say that its held frames were seen',
    '    _chats.markHeldSeen(conversationId);\n', '', HELD_TESTS, ROWS_FILE),
  un('UN19', 'a frame that came into the chat on screen counts after a restart',
    '      if (_chats.isClientVisible != false) _chats.markHeldSeen(chat);\n', '', HELD_TESTS, HOLDS),
  un('UN20', 'a frame that came while the app was hidden is taken for seen',
    '      if (_chats.isClientVisible != false) _chats.markHeldSeen(chat);\n', '      _chats.markHeldSeen(chat);\n', HELD_TESTS, HOLDS),
  un('UN21', "opening one chat marks every friend's frames as seen",
    '      if (record.chatId == conversationId) {\n        unawaited(store.markHeldSeen', '      if (record.chatId != null) {\n        unawaited(store.markHeldSeen'),
  un('UN22', 'the ack drops the sign that the frame was seen',
    '    heldSeen: heldSeen ?? this.heldSeen,\n', '    heldSeen: heldSeen ?? false,\n', JOURNAL_TESTS, JOURNAL),
  un('UN23', 'the sign that the frame was seen does not survive a restart',
    "          heldSeen: json['seen'] == true,\n", '', JOURNAL_TESTS, JOURNAL),
  un('UN24', "another friend's frames are marked too",
    '        if (e.peerUserId == peerUserId && owed(e)) e,\n', '        if (owed(e)) e,\n', JOURNAL_TESTS, JOURNAL),
  un('UN25', 'a frame nobody was told of is marked as seen',
    'e.heldAnnounced && !e.heldSeen && !e.consumed;', '!e.heldSeen && !e.consumed;', JOURNAL_TESTS, JOURNAL),
  un('UN26', 'a frame read meanwhile comes back by its mark',
    '        (onDisk) => owed(onDisk) ? onDisk._with(heldSeen: true) : onDisk,\n', '        (onDisk) => entry._with(heldSeen: true),\n', JOURNAL_TESTS, JOURNAL),
  un('UN27', 'the row is written again each time the chat is shown',
    '            : identical(next, onDisk) ||\n                  await kv.setString', '            : await kv.setString', JOURNAL_TESTS, JOURNAL),
  un('UN28', 'a held text that was read stays held: its number goes with the row',
    '    ids[message.id] = (held: false, until: messageExpiryDeadline(message));\n', '    ids.putIfAbsent(message.id, () => (held: false, until: messageExpiryDeadline(message)));\n'),
  un('UN29', 'the deadline of an unread message is not known to its number',
    '(held: false, until: messageExpiryDeadline(message));', '(held: false, until: null);', LAST_TESTS),
  un('UN30', 'a chat deleted here gets a number at the start',
    '      !_hiddenLocalChat(conversationId);\n', '      true;\n', LAST_TESTS),
  un('UN31', 'opening a chat leaves its number',
    '    _activeConversationId = conversationId;\n    _unread.remove(conversationId);\n    _postActiveConversationToSw();\n', '    _activeConversationId = conversationId;\n    _postActiveConversationToSw();\n'),
  un('UN32', '"delete all" keeps the numbers of what was erased',
    '    _takeUnread((_, _, unread) => !unread.held);\n', '', CACHE_TESTS),
  un('UN33', 'a chat deleted here gets the number of its held frames at the start',
    '      if (_mayCount(chat) && _countHeld(chat, entry.localId)) changed = true;\n', '      if (_countHeld(chat, entry.localId)) changed = true;\n'),
  un('UN34', '"delete all" forgets what waits for the key',
    '    _takeUnread((_, _, unread) => !unread.held);\n', '    _unread.clear();\n', CACHE_TESTS),
  un('UN35', 'what a catch-up brought never counts',
    '        unread.add(row);\n', '', [`${T}messaging_provider_box_sync_test.dart`], CU_FILE),
  un('UN36', 'a chat opened beside the list keeps its number',
    '    _activeConversationId = conversationId;\n    _unread.remove(conversationId);\n    notifyListeners();\n', '    _activeConversationId = conversationId;\n    notifyListeners();\n', [`${T}conversations_provider_test.dart`]),
  un('UN37', 'the frames held for a chat that was deleted here count again once it is back',
    '    markHeldSeen(conversationId);\n    _removeConversationById(conversationId);\n', '    _removeConversationById(conversationId);\n'),
  un('UN38', 'the app looked at again reports the chat on screen, and the rest of the reading waits',
    '    if (open != null) markRead(open);\n', '    if (open != null) _report(open);\n', [...CR_TESTS, ...HELD_TESTS], ROWS_FILE),
  un('UN40', 'a chat that leaves the list while it is open stays the chat on screen: what comes in it next goes unseen',
    '    if (targets.contains(_timeline.openConversationId)) {\n      _timeline.reset(TimelineReset.chatClosed);\n    }\n', '', RECEIPTS, `${PART}events.dart`),
  un('UN42', 'a chat deleted from the list closes whatever chat is open',
    '    if (targets.contains(_timeline.openConversationId)) {\n      _timeline.reset(TimelineReset.chatClosed);\n    }\n', '    _timeline.reset(TimelineReset.chatClosed);\n', RECEIPTS, `${PART}events.dart`),
  un('UN41', 'a chat open at the sign-out is on screen for the next account that has the same friend',
    '      _messagingProvider?.clearMessages();\n', '', [`${T}connection_provider_box_test.dart`], 'frontend/lib/providers/connection/connection_provider.lifecycle.dart'),
  un('UN39', 'a chat that left the screen is read when the app is looked at again: its disappearing messages go unseen',
    '    final open = _chats.activeConversationId;\n    if (open != null) markRead(open);\n', '    markRead(_viewing);\n', CR_TESTS, ROWS_FILE),
];

// Row 26: a queue whose subscribe got no ok is owed, and BoxClient alone asks again.
const BXC = `${BOX}box_client.dart`;
const HANDOFF = `${BOX}box_friend_handoff.dart`;
const BXC_TESTS = ['test/services/box/box_client_test.dart'];
const BXF_TESTS = ['test/services/box/box_session_friends_test.dart'];
const BXS_TESTS = ['test/services/box/box_session_test.dart'];
const bo = (id, what, find, replace, tests = BXC_TESTS, file = BXC) => ({ id, pr: 'row 26', file, what, find, replace, tests });
const ASK_GUARD = '    if (_askTimer != null || _state != BoxState.ready) return;\n';
const DROPPED = '    _stopAsking();\n    _asked.clear();\n    for (final pending in _pending.toList()) {\n';
const FORGOTTEN = '    _set.clear();\n    _asked.clear();\n    _stopAsking();\n';
const BOX_OWED = [
  bo('BO01', 'a frame goes out under a hold',
    '          if (_subscribesHeld) return null;\n', ''),
  bo('BO02', 'the release of a hold asks before the time the box named',
    ASK_GUARD, '    if (_state != BoxState.ready) return;\n'),
  bo('BO03', 'the release of a hold asks while the set is still being re-signed',
    ASK_GUARD, '    if (_askTimer != null) return;\n'),
  bo('BO04', 'every queue is asked for again, not the owed ones alone',
    '        if (!_asked.containsKey(rid)) rid,\n', '        rid,\n'),
  bo('BO05', 'a queue the later question finds gone is not reported lost',
    '    if (owed.isNotEmpty) unawaited(_ask(owed, _lost.add));\n', '    if (owed.isNotEmpty) unawaited(_ask(owed));\n'),
  bo('BO06', 'the time the box named is not kept',
    '    final wait = named ? retryAfter : _nextWait;\n', '    final wait = _nextWait;\n'),
  bo('BO07', 'a limit with no time left is asked about at once, without end',
    'retryAfter != null && retryAfter > Duration.zero;\n', 'retryAfter != null;\n'),
  bo('BO08', 'misses that come together stretch the wait',
    '    if (!named && _askTimer != null) return;\n', ''),
  bo('BO09', 'a server that keeps failing is asked every 30 s',
    '      _nextWait = doubled < kBoxAskAgainMax ? doubled : kBoxAskAgainMax;\n', '      if (doubled < Duration.zero) _nextWait = doubled;\n'),
  bo('BO10', 'the wait grows without end',
    '      _nextWait = doubled < kBoxAskAgainMax ? doubled : kBoxAskAgainMax;\n', '      _nextWait = doubled;\n'),
  bo('BO11', 'a shorter wait ends before the time the box named',
    '    _askTimer?.cancel();\n    _askTimer = Timer(wait, () {\n', '    _askTimer = Timer(wait, () {\n'),
  bo('BO12', 'when the wait is over nothing is asked',
    '    _askTimer = Timer(wait, () {\n      _askTimer = null;\n', '    _askTimer = Timer(wait, () {\n'),
  bo('BO13', 'the wait outlives a closed box',
    '  void _stopAsking() {\n    _askTimer?.cancel();\n', '  void _stopAsking() {\n'),
  bo('BO14', "a lost connection's answers count on the next one",
    DROPPED, DROPPED.replace('    _asked.clear();\n', '')),
  bo('BO15', 'a lost connection leaves its wait behind',
    DROPPED, DROPPED.replace('    _stopAsking();\n', '')),
  bo('BO16', 'an ok does not start the waits over',
    '          _nextWait = kBoxAskAgain;\n', ''),
  bo('BO17', 'an answer is taken after its connection ended',
    '      if (!identical(_socket, socket)) {\n        return const BoxUnknown(BoxUnknownReason.disconnected);\n      }\n      // All of it was forgotten',
    '      // All of it was forgotten'),
  bo('BO18', 'a queue in a question on its way is asked for twice',
    '    for (final rid in rids) {\n      _asked.putIfAbsent(rid, () => _Asked.waiting);\n    }\n', ''),
  bo('BO19', 'a late answer brings a forgotten queue back',
    '    if (_set.containsKey(rid)) _asked[rid] = asked;\n', '    _asked[rid] = asked;\n'),
  bo('BO20', 'a queue past the cap of the socket counts as followed',
    '              _know(boxB64(refusal.rid), _Asked.capped);\n', ''),
  bo('BO21', 'the answered part of a long question is asked for again',
    '      if (_asked[rid] == _Asked.waiting) _asked.remove(rid);\n', '      _asked.remove(rid);\n'),
  bo('BO22', 'a refused queue is never asked for again',
    '          _owe(rids);\n          _askLater(code.wire, retryAfter);\n', '          _askLater(code.wire, retryAfter);\n'),
  bo('BO23', 'a queue without an answer is never asked for again',
    '          _owe(rids);\n          // Offline, nothing went out', '          // Offline, nothing went out'),
  bo('BO24', 'no answer at all starts no wait',
    '          if (reason == BoxUnknownReason.timeout ||\n              reason == BoxUnknownReason.malformed) {\n', '          if (reason == BoxUnknownReason.malformed) {\n'),
  bo('BO25', 'an unreadable answer starts no wait',
    '          if (reason == BoxUnknownReason.timeout ||\n              reason == BoxUnknownReason.malformed) {\n', '          if (reason == BoxUnknownReason.timeout) {\n'),
  bo('BO26', 'a question that never left starts a wait',
    '          if (reason == BoxUnknownReason.timeout ||\n              reason == BoxUnknownReason.malformed) {\n', '          if (reason != BoxUnknownReason.disconnected) {\n'),
  bo('BO27', 'a queue forgotten while its frame was signed is named in it',
    "              if (_set.containsKey(rid)) {'rid': rid, 'sig': sig},\n", "              {'rid': rid, 'sig': sig},\n"),
  bo('BO28', 'a hold that begins while a new connection signs its set ends that connection',
    'BoxUnknownReason.offline) when _subscribesHeld:\n', 'BoxUnknownReason.offline) when _subscribesHeld && _retired:\n'),
  bo('BO29', 'a queue subscribed while the set is re-signed is never asked for',
    '        // What was subscribed meanwhile, under a hold.\n        _askOwed();\n', ''),
  bo('BO30', 'a set forgotten while a new connection signs it ends that connection',
    '      if (!chunk.any(_set.containsKey)) continue;\n', ''),
  bo('BO31', 'a queue added while the wait runs is asked for early',
    '    if (_subscribesHeld || _askTimer != null) {\n      return const', '    if (_subscribesHeld) {\n      return const'),
  bo('BO32', 'a queue that was on its way when the device was revoked is subscribed',
    '    _retired = true;\n', ''),
  bo('BO33', 'the release of a hold asks for nothing',
    '    } else {\n      _askOwed();\n    }\n', '    }\n'),
  bo('BO34', 'a forgotten queue still counts as followed',
    '    _set.remove(key);\n    _asked.remove(key);\n', '    _set.remove(key);\n'),
  bo('BO35', 'a forgotten set still counts as followed',
    FORGOTTEN, FORGOTTEN.replace('    _asked.clear();\n', '')),
  bo('BO36', 'a forgotten set leaves its wait behind',
    FORGOTTEN, FORGOTTEN.replace('    _stopAsking();\n', '')),
  bo('BO37', 'nobody hears that a queue is followed now',
    '          onSubscribeAnswered?.call();\n', '', BXF_TESTS),
  bo('BO38', 'every miss of a long outage fills the durable log',
    '      _missLogged = true;\n', ''),
  bo('BO39', 'a device that gets no messages leaves no trace after a restart',
    "      E2ePersistentDiag.record('BOX_SUBSCRIBE_OWED', data);\n", "      E2eDiagLog.add('BOX_SUBSCRIBE_OWED', data);\n"),
  bo('BO40', 'a queue counts as followed as soon as it is in the set',
    '=> _asked[rid] == _Asked.followed;\n', '=> _set.containsKey(rid);\n', [...BXC_TESTS, ...BXF_TESTS]),
  bo('BO41', 'a pass that stops half way leaves its new queue unfollowed',
    '      await _box.subscribe(made);\n', '      if (plans != null) await _box.subscribe(made);\n', BXF_TESTS, HANDOFF),
  bo('BO42', 'a queue that was held back is never handed',
    '        _waitsForBox = true;\n', '', BXF_TESTS, HANDOFF),
  bo('BO43', 'every answered subscribe starts a pass',
    '    if (_waitsForBox) run();\n', '    run();\n', BXF_TESTS, HANDOFF),
  bo('BO44', 'after one wait every answered subscribe starts a pass',
    '    _waitsForBox = false;\n    final made', '    final made', BXF_TESTS, HANDOFF),
  bo('BO45', 'a queue the box does not follow is handed out',
    '      if (!_box.follows(plan.queue.rid)) {\n', '      if (plan.queue.rid.isEmpty) {\n', BXF_TESTS, HANDOFF),
  bo('BO46', 'a queue made because a friend revoked a device is never followed',
    '        if (QueueKeys.authOf(next) case final auth?) made.add(auth);\n', '', BXF_TESTS, HANDOFF),
  bo('BO47', 'a new queue for a friend is never followed',
    '            if (QueueKeys.authOf(queue) case final auth?) made.add(auth);\n', '', BXF_TESTS, HANDOFF),
  bo('BO48', 'a request queue found gone is not replaced before the next connection',
    '      _request = null;\n      unawaited(_ensure(gone: rid));\n', '      _request = null;\n', BXS_TESTS, `${BOX}box_session_queues.dart`),
  bo('BO49', 'a self-queue found gone is not replaced before the next connection',
    '      _self = null;\n      unawaited(_ensureSelf(gone: rid));\n', '      _self = null;\n', BXS_TESTS, `${BOX}box_session_queues.dart`),
  bo('BO50', 'the handoff is not told that a queue is followed now',
    '      _friends.subscribeAnswered();\n', '', BXF_TESTS, `${BOX}box_session.dart`),
  bo('BO51', 'the next row of misses leaves no line in the durable log',
    '          _missLogged = false;\n', ''),
  bo('BO52', 'the frames of a long question that never went out are not owed: the first was refused',
    '          _owe(rids);\n          _askLater(code.wire, retryAfter);\n', '          _owe(chunk);\n          _askLater(code.wire, retryAfter);\n'),
  bo('BO53', 'a followed queue counts as unanswered while it is asked for again',
    '      _asked.putIfAbsent(rid, () => _Asked.waiting);\n', '      _asked[rid] = _Asked.waiting;\n'),
  bo('BO54', 'a miss with a time stretches the wait of the next one without',
    '    if (!named) {\n      final doubled', '    if (wait > Duration.zero) {\n      final doubled'),
  bo('BO55', 'a time the box names does not replace the wait that runs',
    '    if (!named && _askTimer != null) return;\n', '    if (_askTimer != null) return;\n'),
  bo('BO56', 'after a closed connection a new queue still waits for the old time',
    '    _askTimer?.cancel();\n    _askTimer = null;\n  }\n', '    _askTimer?.cancel();\n  }\n'),
  bo('BO57', 'a connection whose set a hold kept back never re-signs it',
    '        _heldConnection = socket;\n      case BoxRefused() || BoxUnknown():\n', '        break;\n      case BoxRefused() || BoxUnknown():\n'),
  bo('BO58', 'a queue that is gone still counts as followed',
    '            forget(refusal.rid);\n', '            _set.remove(boxB64(refusal.rid));\n'),
  bo('BO59', 'a caller is not told that its queue is gone',
    '            refused.add(refusal);\n', '', ['test/services/box/queue_keys_test.dart']),
  bo('BO60', 'a queue is handed although the account was lost while it was subscribed',
    '      if (_disposed || !_accountReady) return;\n      if (!_box.follows', '      if (!_box.follows', BXF_TESTS, HANDOFF),
  bo('BO62', 'a queue subscribed under a hold overtakes the re-signing of the set',
    '    if (_subscribesHeld || _askTimer != null) {\n      return const', '    if (_askTimer != null) {\n      return const'),
  bo('BO61', 'an own queue the box ruled gone is asked for again first, and kept while a wait runs',
    '      if (gone != null && !await drop(gone)) return null;\n', '', BXS_TESTS, `${BOX}queue_keys.dart`),
  bo('BO63', 'the frames of a long question that never went out are not owed: the first got no answer',
    '          _owe(rids);\n          // Offline, nothing went out', '          _owe(chunk);\n          // Offline, nothing went out'),
  bo('BO64', 'a queue forgotten between two frames of a long question breaks the second',
    '              if (_set[rid] case final q?)\n', '              if (_set[rid]! case final q)\n'),
  bo('BO65', 'a refused re-signing leaves a line about a wait that never runs',
    '    if (_state != BoxState.ready) return;\n    final named', '    final named'),
  bo('BO67', 'an ok to one question ends the wait of another',
    '          _missLogged = false;\n', '          _missLogged = false;\n          _stopAsking();\n'),
  bo('BO68', 'one queue the box does not follow holds back every friend after it',
    '        _waitsForBox = true;\n        continue;\n', '        _waitsForBox = true;\n        return;\n', BXF_TESTS, HANDOFF),
  { ...bo('BO66', 'a new connection that answers offline without a hold is kept, never ready',
    'BoxUnknownReason.offline) when _subscribesHeld:\n', 'BoxUnknownReason.offline):\n'),
    survives: 'the hold must begin and end within the few microtasks between the check after signing and the answer; no caller does, and no test can place it there' },
];

// Row 65 (program §10): somebody who lost every device and started the account
// over has a new key and a new device number. A friend's app holds a frame of
// it for the person instead of waiting for a list it cannot believe, and the
// new device writes to the queues its friends made for the account, too.
const ST_BOX = INBOUND;
const ST_TESTS = [`${T}messaging_provider_box_test.dart`];
const ST_FOREIGN = '                FriendFrameIdentity.foreign) {\n          return _holds.hold(\n';
const ST_UNDECIDED = '      case OriginVerdict.undecided:\n';
const ST_ALONE = '    return devices.length == 1 && devices.single.deviceId > 1;\n';
const ST_WAITS = '        return DateTime.now().toUtc().difference(receivedAt) >\n            kBoxRedeliveryWindow;\n';
const ST_RING = '        if (target.viaRequest && !queue.handedAt.containsKey(device)) {\n';
const st = (id, what, find, replace, tests = BXF_TESTS, file = HANDOFF) => ({ id, pr: 'row 65', file, what, find, replace, tests });
const STARTED_OVER = [
  st('ST01', 'a new key from a number the held list does not name waits in silence for a list that never comes',
    ST_FOREIGN, ST_FOREIGN.replace('foreign', 'noAnchor'), [...ST_TESTS, `${T}messaging_provider_box_friend_crossing_test.dart`], ST_BOX),
  st('ST02', "a frame under the friend's OWN key is held too: his next device raises a line about changed keys",
    ` ==\n${ST_FOREIGN}`, ` !=\n${ST_FOREIGN.replace('foreign', 'noAnchor')}`, ST_TESTS, ST_BOX),
  st('ST03', 'a frame from a number the list names REVOKED is held instead of finished',
    `        return true;\n${ST_UNDECIDED}`, `        return _holds.hold(\n          msg,\n          peer,\n          remint: false,\n          receivedAt: receivedAt,\n        );\n${ST_UNDECIDED}`, ST_TESTS, ST_BOX),
  st('ST04', 'a new key that waited longer than the box keeps a message is finished without a word',
    ST_UNDECIDED, `${ST_UNDECIDED}        if (DateTime.now().toUtc().difference(receivedAt) >\n            kBoxRedeliveryWindow) {\n          return true;\n        }\n`, ST_TESTS, ST_BOX),
  st('ST05', 'a foreign key on the PUBLIC request queue puts the line into the chat',
    "        refused('foreign_identity');\n", "        refused('foreign_identity');\n        await (_signal as ForeignKeyPort).holdForeignFrame(user, signal);\n",
    [`${T}messaging_provider_box_friend_handoff_test.dart`], INBOUND),
  st('ST06', 'a device that started the account over writes to the public request queue alone: a friend hears of the new key with the first text',
    ST_RING, '        if (_disposed) {\n'),
  st('ST07', 'every device whose handoff was not answered writes to the held queue too, its key unchanged',
    ST_ALONE, '    return devices.isNotEmpty;\n'),
  st('ST08', 'a device restored with the words writes to the held queue too',
    ST_ALONE, '    final live = devices.where((d) => d.revokedAtMs == null);\n    return live.length == 1 && live.single.deviceId > 1;\n'),
  st('ST09', 'the first device an account ever had writes to the held queue too',
    ST_ALONE, '    return devices.length == 1;\n'),
  st('ST10', 'a device that started over writes to the held queue with every daily repeat: a card a day for a friend who leaves the question alone',
    ST_RING, '        if (target.viaRequest) {\n'),
  st('ST12', "a word to a friend's own queue goes right behind the handoff to his request queue, which names his account",
    '          _toRing.add(() => _ring(userId, device, handoff));\n', '          await _ring(userId, device, handoff);\n'),
  st('ST13', 'a frame under a foreign key from BELOW a number the held list names is held: a question about a dead key stands over a chat that works',
    '            named.every((d) => d.deviceId < device) &&\n', '            named.every((d) => d.deviceId < device || device > 0) &&\n', ST_TESTS, ST_BOX),
  st('ST14', 'the tap on a line of another number than 1 takes the key the server serves: accepted without the numbers, and the frame then waits in silence',
    '    if (hold.device != 1) {\n', '    if (hold.device < 0) {\n', FH_TESTS, HOLDS),
  st('ST15', 'that tap keeps the held list: what waited for it goes to the phone that is gone',
    '      _keys.dropDeviceList(peer);\n', '', FH_TESTS, HOLDS),
  st('ST16', "the list goes as an event's, not a person's: once the lookups of a friend are spent it stands",
    '      provider!.invalidateDeviceList(user, byPerson: true);\n', '      provider!.invalidateDeviceList(user);\n', FH_TESTS, PORT),
  st('ST11', 'a frame from a number no list names is read once its key is accepted: accepted by mistake, its sender is written to',
    ST_WAITS, `        if (preKey) break;\n${ST_WAITS}`, [`${T}messaging_provider_box_friend_crossing_test.dart`], ST_BOX),
];

// Row 54 (program §10): the box wakes with the account socket ([BoxClient.wake]), and the word to our
// other devices that somebody is a friend now waits for the box (`FriendshipNews.friendMade`).
const CPB_TESTS = ['test/providers/connection_provider_box_test.dart'];
const TELL = 'frontend/lib/services/messaging/friendship_news.dart';
const WAITS = '      // A box that is there and did not take it is not asked again.\n      while (!link.boxReady) {\n        if (!await link.whenBoxReady() || _chains.stale) return;\n        if (await _tellFriend(user, served)) return;\n      }\n';
const dv = (id, what, find, replace, tests = BXC_TESTS, file = BXC) => ({ id, pr: 'row 54', file, what, find, replace, tests });
const SECOND_DEVICE = [
  dv('SD01', 'the box is not woken with the account socket',
    '      ..releaseSubscribes()\n      ..wake();\n', '      ..releaseSubscribes();\n', CPB_TESTS, `${BOX}box_session_connection.dart`),
  dv('SD02', 'the wake opens nothing',
    'if (asked != null && clock.now().difference(asked) < kBoxAskAgain) return;\n    _open();\n',
    'if (asked != null && clock.now().difference(asked) < kBoxAskAgain) return;\n'),
  dv('SD03', 'every break of a bad line costs a subscribe',
    '    if (asked != null && clock.now().difference(asked) < kBoxAskAgain) return;\n    _open();\n', '    _open();\n'),
  dv('SD04', 'the last subscribe is not noted, so the floor never holds',
    '          _askedAt = clock.now();\n', ''),
  dv('SD05', 'the floor holds a moment too long',
    'difference(asked) < kBoxAskAgain) return;\n    _open();', 'difference(asked) <= kBoxAskAgain) return;\n    _open();'),
  dv('SD06', 'a wake replaces a connection that is up or being made',
    '    if (!_wanted || _socket != null) return;\n    if (asked',
    '    if (!_wanted) return;\n    if (_socket != null) _drop();\n    if (asked'),
  dv('SD07', 'a wake opens a box nobody wants, or one that was closed',
    '    if (!_wanted || _socket != null) return;\n    if (asked', '    if (_socket != null) return;\n    if (asked'),
  dv('SD08', 'the word is told at once, the box there or not',
    '    if (link.boxReady && await _tellFriend(user, served)) return;\n',
    '    if (await _tellFriend(user, served) || true) return;\n', FIRST_CONTACT, TELL),
  dv('SD09', 'the accept waits for the box',
    `    _chains.run(user, () async {\n${WAITS}    }).ignore();\n`,
    `    await _chains.run(user, () async {\n${WAITS}    });\n`, FIRST_CONTACT, TELL),
  dv('SD10', 'it waits beside his read chain, so what he writes can be passed on first',
    `    _chains.run(user, () async {\n${WAITS}    }).ignore();\n`,
    `    (() async {\n${WAITS}    })().ignore();\n`, FIRST_CONTACT, TELL),
  dv('SD11', 'a sign-out does not end it: the next account tells it',
    'if (!await link.whenBoxReady() || _chains.stale) return;', 'if (!await link.whenBoxReady()) return;', FIRST_CONTACT, TELL),
  dv('SD12', 'it is lost when the box goes before it answered',
    '        if (await _tellFriend(user, served)) return;\n      }\n',
    '        await _tellFriend(user, served);\n        return;\n      }\n', FIRST_CONTACT, TELL),
  dv('SD13', 'a box that refuses it is asked again and again',
    WAITS, `      while (true) {\n        if (!link.boxReady && !await link.whenBoxReady() || _chains.stale) return;\n        if (await _tellFriend(user, served)) return;\n        await Future<void>.delayed(const Duration(milliseconds: 1));\n      }\n`, FIRST_CONTACT, TELL),
  dv('SD14', 'it is told of somebody blocked since',
    'if (record == null || record.state != ContactState.friend) return true;', 'if (record == null) return true;', FIRST_CONTACT, TELL),
  dv('SD15', 'our accept tells it before the friendship is stored',
    '    final made = await _befriendServed(link, peer, opened.offered);\n    if (!made) return FirstContactAccept.failed;\n    await _dropKeptReplays(record);\n    await _news.friendMade(userId, served: peer);\n',
    '    await _news.friendMade(userId, served: peer);\n    final made = await _befriendServed(link, peer, opened.offered);\n    if (!made) return FirstContactAccept.failed;\n    await _dropKeptReplays(record);\n', FIRST_CONTACT, BEGINS),
  dv('SD16', 'the accept of the one we asked: the same',
    '    if (!await link.firstContact.befriend(\n      userId,\n      avatar: theirs?.avatar,\n    )) {\n      return false;\n    }\n    final photo = theirs?.avatar;\n    if (photo != null) _box.profilePhotos?.fetch(photo);\n    link.firstContactFriend(userId);\n    await _news.friendMade(userId);\n',
    '    await _news.friendMade(userId);\n    if (!await link.firstContact.befriend(\n      userId,\n      avatar: theirs?.avatar,\n    )) {\n      return false;\n    }\n    final photo = theirs?.avatar;\n    if (photo != null) _box.profilePhotos?.fetch(photo);\n    link.firstContactFriend(userId);\n', FIRST_CONTACT, BEGINS),
  dv('SD17', 'two requests that cross: the same',
    '    if (!await link.firstContact.befriend(\n      user,\n      avatar: theirs,\n    )) {\n      return false;\n    }\n    if (theirs != null) _box.profilePhotos?.fetch(theirs);\n    await link.acceptFirstContact(\n      user,\n      device,\n      sid: offered.sid,\n      sealPub: offered.sealPub,\n      profile: me,\n      learnedUnder: preKeyIdentityOf(signal) ?? sessionIdentity,\n    );\n    link.firstContactFriend(user);\n    await _news.friendMade(user);\n',
    '    await _news.friendMade(user);\n    if (!await link.firstContact.befriend(\n      user,\n      avatar: theirs,\n    )) {\n      return false;\n    }\n    if (theirs != null) _box.profilePhotos?.fetch(theirs);\n    await link.acceptFirstContact(\n      user,\n      device,\n      sid: offered.sid,\n      sealPub: offered.sealPub,\n      profile: me,\n      learnedUnder: preKeyIdentityOf(signal) ?? sessionIdentity,\n    );\n    link.firstContactFriend(user);\n', FIRST_CONTACT, BEGINS),
  // SD18 and SD19: holes a reviewer found.
  dv('SD18', 'a box that was there at the accept and went before it answered: not told again',
    '    if (link.boxReady && await _tellFriend(user, served)) return;\n',
    '    if (link.boxReady) {\n      await _tellFriend(user, served);\n      return;\n    }\n', FIRST_CONTACT, TELL),
  dv('SD19', 'a wake whose connection fails starts the waits from anew',
    'difference(asked) < kBoxAskAgain) return;\n    _open();', 'difference(asked) < kBoxAskAgain) return;\n    connect();'),
  // SD20: a hole the overseer's own faults found.
  dv('SD20', 'a box that is only being opened counts as there: the word is lost at the start of the app',
    'bool get boxReady => _box.state == BoxState.ready;', 'bool get boxReady => _box.state != BoxState.offline;', FIRST_CONTACT, `${BOX}box_session.dart`),
];

// PR 2.5-2, its tests before its move: what a friendship tells the friend's devices and our own
// (its end, the chat's timer, the word of a new friend) and one lookup of a friend.
const FRIENDSHIP = [`${T}messaging_shell_friendship_test.dart`];
const FRIEND_END = 'frontend/lib/services/messaging/friendship_end.dart';
const SIBLING_READ = SIBLING_READER;
const fe = (id, what, file, find, replace, tests = FRIENDSHIP) => ({ id, pr: '2.5-2', file, what, find, replace, tests });
// The order of an end, from one step to the next: a fault swaps two neighbours.
const FRIENDSHIP_END = ['test/services/messaging/friendship_end_test.dart'];
const swap = (id, what, first, second, tests = FRIENDSHIP_END) => fe(id, what, FRIEND_END, first + second, second + first, tests);
const END_OURS = '    if (!await _news.toAllSiblings(\n      jsonEncode(E2eEnvelope.buildGoodbye(sentTo: user, block: block)),\n      peer: user,\n    )) {\n      throw StateError(\'box end of $user: a sibling was not told\');\n    }\n';
const END_THEIRS = '    if (record!.state == ContactState.friend && outbox != null) {\n      final goodbye = jsonEncode(E2eEnvelope.buildGoodbye());\n      for (final MapEntry(key: device, value: to)\n          in outbox.addressesFor(user).entries) {\n        final sealed = await _seals.friendAt(user, device, to, goodbye);\n        // No message in a goodbye: quiet, no wake (decision 91). A closed\n        // gate drops it: the old queue is dead, the record still ends here.\n        final sent =\n            sealed.frame != null &&\n            await _frames.deliverUnder(\n                  outbox,\n                  to,\n                  sealed.frame!.encode(),\n                  mode: BoxSendMode.quiet,\n                  permit: sealed.permit,\n                ) ==\n                BoxSendOutcome.taken;\n        if (!sent) {\n          friendFlowLog(\'BOX_GOODBYE_NOT_SENT\', user, {\'device\': device});\n        }\n      }\n    }\n';
const END_QUEUES = '    await link.endBoxFriendship(user, block: block);\n';
const END_TOLD = '    _ended(user);\n';
const READ_HISTORY = '    if (chat != null) _rows.purge([chat]);\n';
const READ_STALE = '    if (_chains.stale) return false;\n';
const READ_CHAT = '    // The chat goes, and its history with it, while its row still names the\n    // peer: a list refresh first would drop the row and leave the history\n    // on disk for a later friendship to show again.\n    onEnded?.call(user);\n';
const FRIENDSHIPS = [
  fe('FE01', "only the first device of the friend hears that it ended", FRIEND_END,
    'in outbox.addressesFor(user).entries) {', 'in outbox.addressesFor(user).entries.take(1)) {'),
  fe('FE02', "an account that is deleted says goodbye to each friend's first device only", FRIEND_END,
    'in addresses.entries) {', 'in addresses.entries.take(1)) {'),
  fe('FE03', 'our other devices hear of a removal where it was a block', FRIEND_END,
    '          sentTo: user,\n          block: block,\n          name: name ?? record?.name,\n', '          sentTo: user,\n'),
  fe('FE04', 'our other devices are not told whom', FRIEND_END,
    '          sentTo: user,\n          block: block,\n          name: name ?? record?.name,\n', '          block: block,\n          name: name ?? record?.name,\n'),
  fe('FE05', "a goodbye wakes the friend's closed device", FRIEND_END,
    '                  mode: BoxSendMode.quiet,\n                  permit: sealed.permit,\n', '                  mode: null,\n                  permit: sealed.permit,\n'),
  fe('FE06', "the goodbye of a deleted account wakes the friend's closed device", FRIEND_END,
    '                      mode: BoxSendMode.quiet,\n                      permit: goodbye.permit,\n', '                      mode: null,\n                      permit: goodbye.permit,\n'),
  fe('FE07', 'a goodbye the box does not take stops the end half-way', FRIEND_END,
    "          friendFlowLog('BOX_GOODBYE_NOT_SENT', user, {'device': device});\n        }\n      }\n    }\n    await link",
    "          friendFlowLog('BOX_GOODBYE_NOT_SENT', user, {'device': device});\n          return;\n        }\n      }\n    }\n    await link"),
  fe('FE08', 'an account deleted right after the app was opened tells nobody', FRIEND_END,
    '            exemptJournal: true,\n', ''),
  fe('FE09', 'a block taken on our other device only removes the person here', FRIEND_END,
    '      block: block,\n      began: record,\n      name: name,\n    );\n    if (_chains.stale) return false;\n',
    '      block: false,\n      began: record,\n      name: name,\n    );\n    if (_chains.stale) return false;\n', FIRST_CONTACT),
  fe('FE10', "the block in our other device's copy is not read", SIBLING_READ,
    'block: E2eEnvelope.goodbyeBlocks(plaintext) ?? false', 'block: false', FIRST_CONTACT),
  fe('FE11', "a timer set on our other device is not read", SIBLING_READ,
    '            _friendshipNews.takeTimer(to, plaintext, msg.createdAt),\n', '            true,\n', FIRST_CONTACT),
  fe('FE12', 'a copy wakes our own closed device', TELL,
    '                    mode: BoxSendMode.quiet,\n', ''),
  fe('FE13', 'our devices count as told while our own list is unknown', TELL,
    'if (outbox == null || mine == null) return false;', 'if (outbox == null || mine == null) return true;'),
  fe('FE14', 'only the first of our other devices is told', TELL,
    '    for (final device in devices) {\n', '    for (final device in devices.take(1)) {\n'),
  fe('FE15', "the word of a new friend comes without their signed device list", TELL,
    "                'authorization': _signal.isWired\n                    ? _signal.cachedDeviceList(user)?.authorization\n                    : null,\n",
    "                'authorization': null,\n"),
  fe('FE16', 'the word of a new friend comes without their request queues', TELL,
    "                      'requestSid': origin.addresses\n                          .where((a) => a.peerDeviceId == device)\n                          .firstOrNull\n                          ?.sid,\n",
    "                      'requestSid': null,\n"),
  fe('FE17', "a chat's timer goes to the friend's first device only", TELL,
    'in outbox.addressesFor(peer).entries) {', 'in outbox.addressesFor(peer).entries.take(1)) {'),
  fe('FE18', "a chat's timer wakes the friend's closed device", TELL,
    '                mode: BoxSendMode.quiet,\n                permit: sealed.permit,\n', '                mode: null,\n                permit: sealed.permit,\n'),
  fe('FE19', "our other devices do not hear of a chat's timer", TELL,
    '    await toAllSiblings(\n      jsonEncode(\n        E2eEnvelope.buildTimer(ttl: seconds, sentAt: at, sentTo: peer),\n      ),\n      peer: peer,\n    );\n', ''),
  fe('FE20', "the timer of a friend whose clock runs ahead beats our own later one", TELL,
    'final at = timer.sentAt.isAfter(receivedAt) ? receivedAt : timer.sentAt;', 'final at = timer.sentAt;', FIRST_CONTACT),
  fe('FE21', 'a search answer that names another account counts as the friend', DEVL,
    'if (peer == null || peer.userId != user) {', 'if (peer == null) {', FIRST_CONTACT),
  fe('FE22', "another account's answer is refused only once its addresses are kept", DEVL,
    "    if (peer == null || peer.userId != user) {\n      throw StateError('box peer $user: no search answer');\n    }\n    await link.firstContact.refreshServed(peer);\n    link.takeServedAddresses(user, peer.addresses);\n",
    "    if (peer == null) throw StateError('box peer $user: no search answer');\n    await link.firstContact.refreshServed(peer);\n    link.takeServedAddresses(user, peer.addresses);\n    if (peer.userId != user) {\n      throw StateError('box peer $user: no search answer');\n    }\n", FIRST_CONTACT),
  fe('FE23', 'the keys a lookup of a friend served are not kept: the tap on a new key is always refused', DEVL,
    '    await link.firstContact.refreshServed(peer);\n', '', FIRST_CONTACT),
  fe('FE24', 'a friend who started over makes the lookup fail', DEVL,
    '        // Judged again by the caller under whatever anchor is held.\n', '        rethrow;\n', FIRST_CONTACT),
  fe('FE25', 'a lookup while the app is locked counts as made', DEVL,
    '    if (!_signal.isE2EReady) return false;\n    await _source.getVerifiedDeviceList(user, forceRefresh: true);\n', '    if (!_signal.isE2EReady) return true;\n    await _source.getVerifiedDeviceList(user, forceRefresh: true);\n', FIRST_CONTACT),
  swap('FE26', 'the friend hears that we ended it before our own devices do', END_OURS, END_THEIRS),
  swap('FE27', 'our end: our queues for the friend go before the goodbye', END_THEIRS, END_QUEUES),
  swap('FE28', 'our end: the lists are told before the queues go', END_QUEUES, END_TOLD),
  swap('FE29', 'a goodbye read: the queues go, over the network, before the history', READ_HISTORY, END_QUEUES),
  swap('FE30', 'a goodbye read: the chat goes before anybody asks whose account it is now', READ_STALE, READ_CHAT, FIRST_CONTACT),
  swap('FE31', 'a goodbye read: the lists are told while the chat is still there', READ_CHAT, END_TOLD),
  swap('FE32', 'the lists are told while the held frame is still there', '    _holds.end(user);\n', '    changed.raise();\n'),
  fe('FE33', 'a frame that waits for the person outlives the friendship', FRIEND_END, '    _holds.end(user);\n', '', FRIENDSHIP_END),
  fe('FE34', 'the lists do not hear that a friendship ended', FRIEND_END, '    changed.raise();\n', '', FRIENDSHIP_END),
  fe('FE35', 'the timer an account owed comes back after it signed out', OBX,
    '  Future<void> sendTimer(int peer, int? seconds, DateTime at) => _sendTimer(\n    peer,\n    seconds,\n    at,\n    refused: () {\n      final own = _account.userId;\n      if (own != null) oweTimer(own, peer);\n    },\n  );\n',
    '  Future<void> sendTimer(int peer, int? seconds, DateTime at) {\n    final own = _account.userId;\n    return _sendTimer(\n      peer,\n      seconds,\n      at,\n      refused: () {\n        if (own != null) oweTimer(own, peer);\n      },\n    );\n  }\n', MO),
  // FE36, FE37: rules of FriendshipNews that older tests watch ("an unfriend whose sibling copy cannot go throws before
  // any goodbye…", "a chat timer refused while the gate was closed is sent as it stands when the gate opens…").
  fe('FE36', 'a device of ours whose queue we do not hold counts as told', TELL,
    '      final to = addresses[device];\n      var taken = false;\n', '      final to = addresses[device];\n      if (to == null) continue;\n      var taken = false;\n', FIRST_CONTACT),
  fe('FE37', "a timer the friend's gate refused is not owed", TELL, '      if (sealed.permit == null) refused();\n', '', FIRST_CONTACT),
  // One device that misses the timer must not stop the rest; the closed gate is still noted (FE37).
  fe('FE38', 'a gate closed to one device of the friend stops the rest', TELL,
    '      if (sealed.permit == null) refused();\n', '      if (sealed.permit == null) {\n        refused();\n        break;\n      }\n'),
  // A frame that is read may cost no search: it names the pair and spends one-time pre-keys (E114e).
  fe('FE39', "a frame that is read starts a search, when only a search finds that friend's list", DEVL,
    '(_source.listIsByHandle(user) || isBoxOnly(user))) {\n        return false;\n', '(_source.listIsByHandle(user) || isBoxOnly(user))) {\n        await listByHandle(user);\n', DL_TESTS),
  fe('FE40', "the check of a frame's origin starts a search", DEVL,
    '      return judge(await _source.getVerifiedDeviceList(m.senderId));\n', '      await listByHandle(m.senderId).then<void>((_) {}, onError: (Object _) {});\n      return judge(await _source.getVerifiedDeviceList(m.senderId));\n', DL_TESTS),
  fe('FE41', 'one of our own devices that does not take a copy stops the rest', TELL,
    "          'peer': peer,\n          'device': device,\n        });\n", "          'peer': peer,\n          'device': device,\n        });\n        break;\n"),
];

// PR 2.5-3, its tests before its move: how a friendship begins. Two devices on each side, the photo that
// travels with a request and its accept, what our other devices hear, what a request that cannot be judged now does.
const begin = (id, what, file, find, replace, tests = FIRST_CONTACT) => ({ id, pr: '2.5-3', file, what, find, replace, tests });
const NO_PHOTO = 'profile: (username: me.username, tag: me.tag, avatar: null),\n';
const BEGINNINGS = [
  begin('FS01', 'our other devices do not hear that we asked somebody', WE_ASK,
    'toSiblings(\n      siblings,\n', 'toSiblings(\n      const [],\n'),
  begin('FS02', 'somebody is asked though our other device did not take the word of it', WE_ASK,
    '    if (!relayed) {\n      if (fresh) await _retireUnansweredRequest(link, friends, userId);\n      contactsChanged.raise();\n      return FirstContactSend.failed;\n    }\n', ''),
  begin('FS03', 'a request that our other device did not take stays on the list', WE_ASK,
    '    if (!relayed) {\n      if (fresh) await _retireUnansweredRequest(link, friends, userId);\n', '    if (!relayed) {\n'),
  begin('FS04', 'a request that has no queue for its answer stays on the list', WE_ASK,
    '    if (queue == null) {\n      if (fresh) await _retireUnansweredRequest(link, friends, userId);\n', '    if (queue == null) {\n'),
  begin('FS05', 'only the first device of the person is asked', WE_ASK,
    '    for (final d in targets) {\n', '    for (final d in targets.take(1)) {\n'),
  begin('FS06', 'a request that one of two devices did not take counts as not sent', WE_ASK,
    '    if (delivered == 0) {\n', '    if (delivered < targets.length) {\n'),
  begin('FS07', 'the session for the second device is built as one for the first', WE_ASK,
    '        userId,\n        device.deviceId,\n        device.bundle,\n', '        userId,\n        1,\n        device.bundle,\n'),
  begin('FS08', 'every device gets the request sealed for the first one', WE_ASK,
    '          deviceId: device.deviceId,\n', '          deviceId: 1,\n'),
  begin('FS09', 'a request from our second device names the first as its sender', WE_ASK,
    '        senderDeviceId: _signal.ownDeviceId,\n', '        senderDeviceId: 1,\n'),
  begin('FS10', 'asking somebody whose request waits here is no accept', WE_ASK,
    '    if (record != null && record.isBoxRequest(ContactState.pendingIn)) {\n      // They', '    if (record != null && record.isBoxRequest(ContactState.pendingIn) && false) {\n      // They'),
  begin('FS11', 'the accept it is searches once more', WE_ASK,
    'await _start.accept(userId, served: peer)', 'await _start.accept(userId)'),
  begin('FS12', 'a request carries a photo the box holds no more', WE_ASK,
    '    await _profile.refreshIfStale();\n', ''),
  begin('FS13', 'a request carries no photo', WE_ASK,
    '        sealPub: queue.sealPub,\n        profile: me,\n', '        sealPub: queue.sealPub,\n        ' + NO_PHOTO),
  begin('FS14', 'an accept that cannot open the request now drops it', BEGINS,
    "opened.failed ? FirstContactAccept.failed : unverified('no_frame')", "unverified('no_frame')"),
  begin('FS15', 'an accept that cannot keep the served list now drops the request', BEGINS,
    '      // Storage or readiness: nothing about the request was decided.\n      return FirstContactAccept.failed;\n', "      return unverified('storage');\n"),
  begin('FS16', 'a forged request takes the real one with it', BEGINS,
    '      if (looked == null ||\n          !await link.firstContact.dropClaim(userId, looked)) {\n        await _dropBoxRequest(link, userId);\n      }\n', '      await _dropBoxRequest(link, userId);\n'),
  begin('FS17', 'a key that no request carries replaces the one we hold', BEGINS,
    'replaceStaleAnchor: _keptCarries(record, identity),', 'replaceStaleAnchor: _keptCarries(record, identity) || true,'),
  begin('FS18', 'a request from a device its account removed is opened', BEGINS,
    'if (!list.isLiveDevice(kept.deviceId) ||\n          await', 'if (await'),
  begin('FS19', 'a request from a second device is opened as one from the first', BEGINS,
    '            deviceId: kept.deviceId,\n', '            deviceId: 1,\n'),
  begin('FS20', 'a request can be opened only once: an accept that failed after that never works again', BEGINS,
    '            messageId: kept.localId,\n            deviceId: kept.deviceId,\n', '            deviceId: kept.deviceId,\n'),
  begin('FS21', 'the opened text of an accepted request stays on the device', BEGINS,
    '    if (!made) return FirstContactAccept.failed;\n    await _dropKeptReplays(record);\n', '    if (!made) return FirstContactAccept.failed;\n'),
  begin('FS22', 'the photo that came with a request is not kept', BEGINS,
    '      avatar: theirs,\n      addresses: peer.addresses,\n', '      addresses: peer.addresses,\n'),
  begin('FS23', 'the photo that came with a request is not fetched', BEGINS,
    '    if (_chains.stale) return false;\n    if (theirs != null) _box.profilePhotos?.fetch(theirs);\n', '    if (_chains.stale) return false;\n'),
  begin('FS24', 'a new friend is searched a second time', BEGINS,
    '      addresses: peer.addresses,\n      bundles: peer.servedBundles,\n', '      bundles: peer.servedBundles,\n'),
  begin('FS25', 'the other devices of a new friend can be handed nothing: their keys are not kept', BEGINS,
    '      addresses: peer.addresses,\n      bundles: peer.servedBundles,\n', '      addresses: peer.addresses,\n'),
  begin('FS26', 'an accept carries no photo', BEGINS,
    '        sealPub: queue.sealPub,\n        profile: me,\n', '        sealPub: queue.sealPub,\n        ' + NO_PHOTO),
  begin('FS27', 'the queue of a new friend is kept without the key it came under', BEGINS,
    '        learnedUnder: peer.identityKey,\n', '        learnedUnder: null,\n'),
  begin('FS28', 'the other devices of somebody we accepted get no queue', BEGINS,
    '    link.firstContactFriend(peer.userId);\n', ''),
  begin('FS29', 'who accepts hears that they were accepted', BEGINS,
    '    _afterBoxFriendship(userId, outgoing: false);\n    return FirstContactAccept.accepted;\n', '    _afterBoxFriendship(userId, outgoing: true);\n    return FirstContactAccept.accepted;\n'),
  begin('FS30', 'who accepts cannot write before the next connect', BEGINS,
    '    _lists.refresh();\n', ''),
  begin('FS31', 'our other devices do not hear of a decline', BEGINS,
    '    await _news.toAllSiblings(\n      jsonEncode(E2eEnvelope.buildFriendDeclined(userId)),\n      peer: userId,\n    );\n', ''),
  begin('FS32', 'the photo that came with an accept is not kept', BEGINS,
    '      avatar: theirs?.avatar,\n', ''),
  begin('FS33', 'the photo that came with an accept is not fetched', BEGINS,
    '    if (photo != null) _box.profilePhotos?.fetch(photo);\n', ''),
  begin('FS34', 'the second device of somebody who accepted us gets no queue', BEGINS,
    '    link.firstContactFriend(userId);\n', ''),
  begin('FS35', 'who asked does not hear that they were accepted', BEGINS,
    '    _afterBoxFriendship(userId, outgoing: true);\n', '    _afterBoxFriendship(userId, outgoing: false);\n'),
  begin('FS36', 'a request that came in is not shown', BEGINS,
    '    if (kept) contactsChanged.raise();\n', ''),
  begin('FS37', 'a request that our other device declined is still shown', BEGINS,
    '      if (to != null && await _dropBoxRequest(link, to)) {\n        contactsChanged.raise();\n      }\n', '      if (to != null) await _dropBoxRequest(link, to);\n'),
  begin('FS38', 'somebody our other device asked is not shown', BEGINS,
    '        bundles: peer.servedBundles,\n      )) {\n        contactsChanged.raise();\n      }\n', '        bundles: peer.servedBundles,\n      )) {}\n'),
  begin('FS39', 'somebody our other device asked has no queue here', BEGINS,
    '        addresses: peer.addresses,\n        bundles: peer.servedBundles,\n      )) {\n        contactsChanged', '        addresses: const [],\n        bundles: peer.servedBundles,\n      )) {\n        contactsChanged'),
  begin('FS40', 'somebody our other device asked has no keys here', BEGINS,
    '        addresses: peer.addresses,\n        bundles: peer.servedBundles,\n      )) {\n        contactsChanged', '        addresses: peer.addresses,\n      )) {\n        contactsChanged'),
  begin('FS41', 'the word of our other device is lost when it cannot be kept now', BEGINS,
    '      // Nothing decided: the copy is offered again (self-queue only).\n      return false;\n', '      return true;\n'),
  begin('FS42', 'an accept on our other device looks here as if they had accepted', BEGINS,
    '    _afterBoxFriendship(userId, outgoing: false);\n    return true;\n', '    _afterBoxFriendship(userId, outgoing: true);\n    return true;\n'),
  begin('FS43', 'when both ask at once, the second device of the other gets no queue', BEGINS,
    '    link.firstContactFriend(user);\n', ''),
  begin('FS44', 'when both ask at once, nobody hears that the other accepted', BEGINS,
    '    _afterBoxFriendship(user, outgoing: true);\n', '    _afterBoxFriendship(user, outgoing: false);\n'),
  begin('FS45', 'when both ask at once, the photo is not kept', BEGINS,
    '      user,\n      avatar: theirs,\n', '      user,\n'),
  begin('FS46', 'when both ask at once, the photo is not fetched', BEGINS,
    '    if (theirs != null) _box.profilePhotos?.fetch(theirs);\n    await link', '    await link'),
  begin('FS47', 'when both ask at once, ours is not sent', BEGINS,
    '      profile: me,\n      learnedUnder', '      ' + NO_PHOTO + '      learnedUnder'),
  begin('FS48', 'a request under the name of somebody we asked, but not under their keys, makes a friend', BEGINS,
    "    if (await _keys.friendFrameIdentity(user, signal) !=\n        FriendFrameIdentity.matches) {\n      refused('foreign_identity');\n      return true;\n    }\n", ''),
  begin('FS49', 'a request from a removed device of somebody we asked makes a friend', BEGINS,
    "    if (!await _lists.friendDeviceIsLive(user, device)) {\n      refused('not_live');\n      return true;\n    }\n", ''),
  begin('FS50', 'somebody we removed cannot be asked again while the box holds their queue', WE_ASK,
    'final fresh = record == null || record.state == ContactState.former;', 'final fresh = record == null;'),
  begin('FS51', 'asking again takes any key that is served by then', WE_ASK,
    '        replaceStaleAnchor: fresh,\n', '        replaceStaleAnchor: true,\n'),
  begin('FS52', 'their yes is lost when it cannot be kept now', BEGINS,
    '      avatar: theirs?.avatar,\n    )) {\n      return false;\n    }\n', '      avatar: theirs?.avatar,\n    )) {\n      return true;\n    }\n'),
  // The move: the shell listens to both modules, and the module's own rules without a shell.
  begin('FS53', 'the screen does not hear that a friendship began', MP,
    '        ..changed.listen(notifyListeners);\n\n  /// Our own request', '        ;\n\n  /// Our own request'),
  begin('FS54', 'the friends lists do not hear of a request of ours', MP,
    '    start: _friendshipStart,\n  )..contactsChanged.listen(() => onBoxContactsChanged?.call());', '    start: _friendshipStart,\n  );'),
  begin('FS55', 'the screen hears of a new friend before the friends lists do', BEGINS,
    "    contactsChanged.raise();\n    onMade?.call(userId, outgoing: outgoing);\n    _chats.refreshChats();\n    _lists.refresh();\n    _outbox.kick(userId);\n    changed.raise();\n",
    "    changed.raise();\n    contactsChanged.raise();\n    onMade?.call(userId, outgoing: outgoing);\n    _chats.refreshChats();\n    _lists.refresh();\n    _outbox.kick(userId);\n", BEGIN_TESTS),
  begin('FS56', 'what waited for a new friend is not looked at again', BEGINS,
    '    _outbox.kick(userId);\n', '', BEGIN_TESTS),
  begin('FS57', 'E02 without the shell: a failed request of ours does not wait for the crossing one', WE_ASK,
    '    await _start.crossing(userId);\n', '', BEGIN_TESTS),
  begin('FS58', 'NC8 without the shell: a crossing request is noted one await late', BEGINS,
    '    _crossings[user] = done.future;\n', '    await null;\n    _crossings[user] = done.future;\n', BEGIN_TESTS),
  begin('FS59', 'the friends lists do not hear that our request is out', WE_ASK,
    '    contactsChanged.raise();\n    return FirstContactSend.sent;\n', '    return FirstContactSend.sent;\n', BEGIN_TESTS),
  // Row 66: the word of our own device about somebody who has new keys since the last friendship.
  ...[
    ['NK01', 'our second device never takes it', '            record == null ||\n            record.state == ContactState.former ||\n            (record.isBoxRequest(ContactState.pendingIn) &&\n                _keptCarries(record, identity)),\n', '            false,\n'],
    ['NK02', 'somebody removed a moment ago still counts as a contact', '            record == null ||\n            record.state == ContactState.former ||\n            (record.isBoxRequest', '            record == null ||\n            (record.isBoxRequest'],
    ['NK03', 'it replaces the key of somebody we blocked', '            record == null ||\n            record.state == ContactState.former ||\n            (record.isBoxRequest(ContactState.pendingIn) &&\n                _keptCarries(record, identity)),\n', '            !(record?.isBoxRequest(ContactState.pendingIn) ?? false) ||\n                _keptCarries(record!, identity),\n'],
    ['NK04', 'an invitation that waits here vouches for any key', '            (record.isBoxRequest(ContactState.pendingIn) &&\n                _keptCarries(record, identity)),\n', '            record.isBoxRequest(ContactState.pendingIn),\n'],
    ['NK05', 'an invitation that waits here vouches for none', '            record.state == ContactState.former ||\n            (record.isBoxRequest(ContactState.pendingIn) &&\n                _keptCarries(record, identity)),\n', '            record.state == ContactState.former,\n'],
    ['NK06', 'the sessions under the old key stay, and nothing can be sealed on them', '      await _renewSessions(peer, list);\n', ''],
    ['NK07', 'it replaces the key of somebody we asked under it', '            record.state == ContactState.former ||\n            (record.isBoxRequest', '            record.state != ContactState.blocked ||\n            (record.isBoxRequest'],
    ['NK08', 'a new session that cannot be built now is given up for good', '      await _keys.buildSessionFromServedBundle(user, deviceId, bundle);\n      if (_chains.stale) return;\n', '      try {\n        await _keys.buildSessionFromServedBundle(user, deviceId, bundle);\n      } on Object {\n        return;\n      }\n      if (_chains.stale) return;\n'],
  ].map(([id, what, find, replace]) => ({ ...begin(id, what, BEGINS, find, replace), pr: 'row 66' })),
];

/** `{ id, pr, file, what, find, replace, tests, owed?, survives? }`. M01–M18: the Phase 0 sample. */
// 2.4-4, its tests before its move: what the reader does with a frame that comes in. 185 faults were planted one
// at a time against the nine part files of the reader; these are the ones no older test saw and a person can
// reach, each with the test that sees it now. `what` is what a person would have got with the fault in.
const READER_TESTS = [`${T}messaging_shell_reader_test.dart`];
const rd = (id, file, what, find, replace) => ({ id, pr: '2.4-4', file: file.includes('/') ? file : `${PART}${file}.dart`, what, find, replace, tests: READER_TESTS });
const ARRIVED_TESTS = ['test/services/messaging/arrived_messages_test.dart'];
const FAILED_TESTS = ['test/services/messaging/failed_reads_test.dart'];
const rdm = (id, file, tests, what, find, replace) => ({ id, pr: '2.4-4', file, what, find, replace, tests });
const READER = [
  rd('RD31', INBOUND, 'a friend whose frame could be read again is never asked to re-key a second time: what comes after stays unread until the app connects anew',
    '    _failed.readWorked(msg.senderId);\n', ''),
  rd('RD32', INBOUND, 'a friend\'s device that writes to us is not noted as heard',
    '    _box.friends?.friendHeard(msg.senderId, msg.originDeviceId ?? 1);\n', ''),
  rd('RD39', INBOUND, 'our wait for a friend\'s re-key never ends: a later handoff nobody asked for counts as asked',
    '        link.friendRekeyAnswered(msg.senderId, device);\n        return _takeHandoff(', '        return _takeHandoff('),
  rd('RD41', INBOUND, 'a friend\'s ack is handed on without the identity it was read under: an ack of an old install counts for a new one',
    '          sid,\n          learnedUnder: _frameIdentity(msg.encryptedContent!, sessionIdentity),', '          sid,\n          learnedUnder: null,'),
  rd('RD42', INBOUND, 'a friend\'s ack of our queue that the store cannot take now is finished: it is lost',
    '          FriendWrite.retryLater => false,', '          FriendWrite.retryLater => true,'),
  rd('RD48', INBOUND, 'a friend\'s new photo is read and nothing changes',
    '        return _profile.takeFriend(msg.senderId, plaintext);', '        return true;'),
  rd('RD61', INBOUND, 'a handoff on the request queue offered before the keys are ready is read anyway, fails and is finished',
    '    if (link == null || !_signal.isE2EReady) return false;\n    final user = entry.peerUserId;', '    if (link == null) return false;\n    final user = entry.peerUserId;'),
  rd('RD62', INBOUND, 'a handoff on the request queue from somebody who is blocked, or who only asked, is opened and goes on to the store',
    '    if (peer?.state != ContactState.friend &&\n        !(peer?.isBoxRequest(ContactState.pendingOut) ?? false)) {', '    if (false &&\n        peer?.state != ContactState.friend &&\n        !(peer?.isBoxRequest(ContactState.pendingOut) ?? false)) {'),
  rd('RD78', INBOUND, 'a friend\'s handoff that the store cannot take now is finished: it is lost',
    '      case FriendWrite.retryLater:\n        return false;', '      case FriendWrite.retryLater:\n        return true;'),
  rd('RD91', SIBLING_READER, 'a sent copy shown but not stored is opened a second time instead of only stored',
    '    if (unsaved != null && unsaved.senderId == entry.peerUserId) {', '    if (false && unsaved != null && unsaved.senderId == entry.peerUserId) {'),
  rd('RD111', SIBLING_READER, 'what we did to a message on our other device is dropped when this device has not linked the chat yet',
    '        if (conversationId == null) return chat.finished;\n        return _chatRows.takeAction(', '        if (conversationId == null) return true;\n        return _chatRows.takeAction('),
  rd('RD112', SIBLING_READER, 'a goodbye in our own name through the public request queue ends a friendship',
    '          E2eEnvelope.typeTimer:\n        if (!viaSelf) {', '          E2eEnvelope.typeTimer:\n        if (false) {'),
  rd('RD122', SIBLING_READER, 'a profile frame in our own name through the public request queue changes our photo',
    '      case E2eEnvelope.typeProfile:\n        if (!viaSelf) {', '      case E2eEnvelope.typeProfile:\n        if (false) {'),
  rd('RD123', SIBLING_READER, 'our own new photo from another device is read and nothing changes',
    '        return _profile.takeOwn(plaintext);', '        return true;'),
  rd('RD150', FAILED, 'a friend made over the box is never re-keyed after a read that failed',
    '      unawaited(friendLink.rekeyFriend(msg.senderId, msg.originDeviceId ?? 1));', '      // gone'),
  rd('RD163', ARRIVED, 'a message read while the store cannot say whether it holds it already is finished unread: it is lost',
    '      if (held == null) return false;', '      if (held == null) return true;'),
  rd('RD210', FAILED, 'a failed read from a friend the server does not know names the two to the server',
    '    if (_lists.isBoxOnly(peerId)) {\n      e2eFlowLog(\'SESSION_RESET_SKIPPED\', {', '    if (false) {\n      e2eFlowLog(\'SESSION_RESET_SKIPPED\', {'),
  rd('RD214', FAILED, 'after our own keys were made anew a failed read names a friend the server does not know to the server',
    '      if (!_lists.isBoxOnly(senderId) && _toldOfReset.add(senderId)) {', '      if (_toldOfReset.add(senderId)) {'),
  rd('RD222', SIBLING_READER, 'a message our other device relays from somebody who is blocked here is stored and shown',
    '    if (peer == null || peer.state != ContactState.friend) {', '    if (peer == null) {'),
  rd('RD224', SIBLING_READER, 'a relayed message for a chat this device has not linked yet is dropped',
    '      e2eFlowLog(\'BOX_RELAY_WAITING\', {\'peer\': user});\n      return false;', '      e2eFlowLog(\'BOX_RELAY_WAITING\', {\'peer\': user});\n      return true;'),
  rd('RD225', SIBLING_READER, 'a relayed message for a chat that never comes waits for ever',
    '      if (DateTime.now().toUtc().difference(msg.createdAt) >\n          kBoxRedeliveryWindow) {\n        refused(\'expired\', user);', '      if (false) {\n        refused(\'expired\', user);'),
  rd('RD226', SIBLING_READER, 'a relayed message shown but not stored is shown a second time instead of only stored',
    '    if (unsaved != null && unsaved.senderId == user) {', '    if (false && unsaved != null && unsaved.senderId == user) {'),
  rd('RD227', SIBLING_READER, 'a relayed message offered again after it was stored rings again',
    '    if (await _rows.recordExists(msg.id) == true) return true;\n    if (action) {', '    if (action) {'),
  rd('RD251', PROF, 'a friend\'s new photo is taken and nobody hears of it',
    '      friendPhotoChanged.raise();', '      // gone'),
  rd('RD253', PROF, 'our own new photo from another device does not repaint the screen',
    '      e2eFlowLog(\'BOX_PROFILE_OWN_TAKEN\', {\'rev\': parsed.avatar.rev});\n      ownPhotoChanged.raise();', '      e2eFlowLog(\'BOX_PROFILE_OWN_TAKEN\', {\'rev\': parsed.avatar.rev});'),
  { id: 'RD261', pr: '2.4-4', file: INBOUND, what: 'a friend\'s typing is read as a receipt and a receipt as typing: no dots, and no tick moves', find: '        return parsed.type == E2eEnvelope.typeTyping\n', replace: '        return parsed.type != E2eEnvelope.typeTyping\n', tests: RECEIPTS },
  { id: 'RD262', pr: '2.4-4', file: MP, what: 'the shell does not hear that a friend\'s handoff was stored: the notice above the composer is not read again', find: '    profile: _profile,\n  )..changed.listen(notifyListeners);\n', replace: '    profile: _profile,\n  );\n', tests: [`${T}messaging_provider_box_first_contact_test.dart`] },
  { id: 'RD259', pr: '2.4-4', file: MP, what: 'the shell does not hear that an arrived message was shown', find: '    alerts: _alerts,\n  )..changed.listen(notifyListeners);\n\n  /// What a box frame that could not be decrypted means', replace: '    alerts: _alerts,\n  );\n\n  /// What a box frame that could not be decrypted means', tests: NOTIFY },
  { id: 'RD260', pr: '2.4-4', file: MP, what: 'the re-key request is sent through the socket as it was when the first frame failed, not as it is now: none goes out when that was before the socket was handed over', find: '    emit: (event, data) => _emit?.call(event, data),\n', replace: '    emit: _emit ?? (_, _) {},\n', tests: [`${T}messaging_provider_box_test.dart`] },
  { id: 'RD257', pr: '2.4-4', file: MP, what: 'the shell does not hear that a friend\'s photo moved', find: '        ..friendPhotoChanged.listen(_afterProfileChange)\n', replace: '', tests: READER_TESTS },
  { id: 'RD258', pr: '2.4-4', file: MP, what: 'the shell does not hear that our own photo moved on another device', find: '\n        ..ownPhotoChanged.listen(notifyListeners);', replace: ';', tests: READER_TESTS },
  rd('RD254', 'profile', 'a friend\'s new photo does not reach the friends lists',
    '    onBoxContactsChanged?.call();\n    _conversationsProvider?.refreshChats();', '    _conversationsProvider?.refreshChats();'),
  rd('RD255', 'profile', 'a friend\'s new photo does not reach the chat list',
    '    onBoxContactsChanged?.call();\n    _conversationsProvider?.refreshChats();', '    onBoxContactsChanged?.call();'),
  rd('RD256', 'profile', 'a friend\'s new photo does not repaint the screen',
    '    _conversationsProvider?.refreshChats();\n    notifyListeners();', '    _conversationsProvider?.refreshChats();'),
  // The two modules by themselves. The first six no test saw before the move; the last two of ARRIVED and the two of the reader none after it.
  rdm('RD166', ARRIVED, ARRIVED_TESTS, 'an empty message makes an empty bubble',
    '    if (decrypted.content.isEmpty &&\n        decrypted.mediaUrl == null &&\n        decrypted.messageType == MessageType.text) {\n      return true;\n    }\n', ''),
  rdm('RD175', ARRIVED, ARRIVED_TESTS, 'a message stored at last stays in the unsaved rows',
    '      _timeline.releaseUnsaved(msg.id);\n      _signals.owe(msg);', '      _signals.owe(msg);'),
  rdm('RD181', ARRIVED, ARRIVED_TESTS, 'a chat deleted here does not come back with its next message',
    '    _chats.revealChat(msg.conversationId);\n', ''),
  rdm('RD185', ARRIVED, ARRIVED_TESTS, 'our own sent copy asks for a card on a hidden page',
    '    if (msg.senderId != _account.userId) {\n      _chats.postHiddenArrivalCard(msg.conversationId);\n    }', '    _chats.postHiddenArrivalCard(msg.conversationId);'),
  rdm('RD186', ARRIVED, ARRIVED_TESTS, 'a message that reaches a hidden page asks for no card',
    '    if (msg.senderId != _account.userId) {\n      _chats.postHiddenArrivalCard(msg.conversationId);\n    }', '    // gone'),
  rdm('RD193', ARRIVED, ARRIVED_TESTS, 'our own sent copy counts as unread',
    '    if (msg.senderId != _account.userId) {\n      if (msg.conversationId != activeConversationId) {', '    if (true) {\n      if (msg.conversationId != activeConversationId) {'),
  rdm('RD206', ARRIVED, ARRIVED_TESTS, 'a link preview\'s picture is taken unchecked',
    '      linkPreviewImage: LinkPreviewThumb.validated(parsed.linkPreviewImage),', '      linkPreviewImage: parsed.linkPreviewImage,'),
  rdm('RD209', ARRIVED, ARRIVED_TESTS, 'a text message can carry an attachment address',
    '    if (type == null || type == MessageType.text || type == MessageType.ping) {', '    if (type == null) {'),
  rdm('RD201', FAILED, FAILED_TESTS, 'a bad MAC is not known as one',
    '  bool _isBadMac(Object e) => e.toString().contains(\'Bad Mac\');', '  bool _isBadMac(Object e) => false;'),
  rdm('RD202', FAILED, FAILED_TESTS, 'a missing session is not known as one',
    '  bool _isNoSession(Object e) => e.toString().contains(\'NoSessionException\');', '  bool _isNoSession(Object e) => false;'),
  rdm('RD211', FAILED, FAILED_TESTS, 'every failed read asks the peer to re-key again',
    '    if (!_asked.add(peerId)) {', '    if (false) {'),
  rdm('RD212', FAILED, FAILED_TESTS, 'a re-key request is never sent',
    '    _emit(\'requestSessionRebuild\', {\'recipientId\': peerId});', '    // gone'),
  rdm('RD215', FAILED, FAILED_TESTS, 'after a reset of our keys every failed read asks again',
    '      if (!_lists.isBoxOnly(senderId) && _toldOfReset.add(senderId)) {', '      if (!_lists.isBoxOnly(senderId)) {'),
  rdm('RD216', FAILED, FAILED_TESTS, 'a bad MAC asks nobody to re-key',
    '      _requestRebuild(senderId, trigger: \'badMac\');', '      // gone'),
  rdm('RD217', FAILED, FAILED_TESTS, 'after a reset of our keys nobody is asked to re-key',
    '        _emit(\'requestSessionRebuild\', {\'recipientId\': senderId});', '        // gone'),
  rd('RD128', SIBLING_READER, 'a sent copy carries its device\'s clock even when that is in the future',
    '      createdAt: sentAt == null || sentAt.isAfter(receivedAt)\n          ? receivedAt\n          : sentAt,\n      encryptedContent: msg.encryptedContent,\n      originDeviceId: msg.originDeviceId,', '      createdAt: sentAt ?? receivedAt,\n      encryptedContent: msg.encryptedContent,\n      originDeviceId: msg.originDeviceId,'),
  rd('RD229', SIBLING_READER, 'a relayed message carries its sender\'s clock even when that is in the future',
    '      createdAt: sentAt == null || sentAt.isAfter(receivedAt)\n          ? receivedAt\n          : sentAt,\n      encryptedContent: msg.encryptedContent,\n      originDeviceId: device,', '      createdAt: sentAt ?? receivedAt,\n      encryptedContent: msg.encryptedContent,\n      originDeviceId: device,'),
];

const KEPT_SENDS = 'frontend/lib/services/messaging/kept_sends.dart';
const KEPT_SENDS_TESTS = ['test/services/messaging/kept_sends_test.dart'];
/** What a row and an answer say (#479, the first of the two repairs of the sending). */
const TELL_TRUTH = [
  {
    id: 'TR01', pr: '479-1', file: OBX, what: 'a row that waits flashes red first',
    find: '    // One change: a row that waits was never red.\n    if (_change(',
    replace: '    _markMessageFailed(tempId, \'\');\n    if (_change(', tests: MO,
  },
  {
    id: 'TR02', pr: '479-1', file: OBX, what: 'a try of the pump that failed flashes red',
    find: '          _pumpOwned.contains(tempId) && !_sendNeverGoes.contains(tempId),\n',
    replace: '          false,\n', tests: MO,
  },
  {
    id: 'TR03', pr: '479-1', file: OBX, what: 'a message deleted while its preview loads goes out',
    find: '    if (_userDeletedTempIds.contains(tempId)) return true;\n    final begun',
    replace: '    final begun', tests: MO,
  },
  {
    id: 'TR04', pr: '479-1', file: OBX, what: 'one deleted in another tab goes out',
    find: '    if (there || !couldBeGone) return (marked: marked);\n',
    replace: '    if (0 == 0) return (marked: marked);\n', tests: MO,
  },
  {
    id: 'TR06', pr: '479-1', file: OBX, what: 'a copy whose timer ran out counts as deleted',
    find: '        (endsAt == null || endsAt > DateTime.now().millisecondsSinceEpoch);\n    if (!there',
    replace: '        (0 == 0);\n    if (!there', tests: MO,
  },
  {
    id: 'TR07', pr: '479-1', file: OBX, what: 'the late answer brings a cleared chat its message back',
    find: '      if (_userDeletedTempIds.contains(tempId)) return true;\n',
    replace: '', tests: MO,
  },
  {
    id: 'TR08', pr: '479-1', file: OBX, what: 'one deleted while its record is stored stays stored',
    find: '    await _rows.purgeLocalPlaintext([localId]);\n    return true;\n',
    replace: '    return true;\n', tests: MO,
  },
  {
    id: 'TR09', pr: '479-1', file: OBX, what: 'a try whose answer is lost leaves no mark',
    find: '        return {...e, KeptSends.triedAt: sentAt.millisecondsSinceEpoch};\n',
    replace: '        return null;\n', tests: MO,
  },
  {
    id: 'TR10', pr: '479-1', file: OBX, what: 'a refused try says the friend may have it',
    find: '          _changeKept(tempId, (e) => {...e}..remove(KeptSends.triedAt));\n',
    replace: '', tests: MO,
  },
  {
    id: 'TR11', pr: '479-1', file: OBX, what: 'a Retry takes the mark of the first try away',
    find: '          triedAt: row?.triedAt,\n',
    replace: '          triedAt: null,\n', tests: MO,
  },
  {
    id: 'TR12', pr: '479-1', file: OBX, what: 'a confirmed message takes the time of the tap',
    find: '      final createdAt = wireId != null && triedAt != null\n',
    replace: '      final createdAt = wireId == \'\' && triedAt != null\n', tests: MO,
  },
  {
    id: 'TR13', pr: '479-1', file: OBX, what: 'a confirmation during a try is thrown away',
    find: '    confirmedAgain?.call(\n      held.chat,\n',
    replace: '    if (0 == 0) return;\n    confirmedAgain?.call(\n      held.chat,\n', tests: MO,
  },
  {
    id: 'TR14', pr: '479-1', file: OBX, what: 'of two confirmations during a try the last one counts, not the furthest',
    find: '        status: held != null && held.status.index > status.index\n            ? held.status\n            : status,\n',
    replace: '        status: status,\n', tests: MO,
  },
  {
    id: 'TR15', pr: '479-1', file: OBX, what: 'the other devices are never told of a confirmed message',
    find: '      await _oweOthers(own, friend);\n',
    replace: '', tests: MO,
  },
  {
    id: 'TR16', pr: '479-1', file: OBX, what: 'the line stands still behind a confirmed message',
    find: '        final friend = _chats.peerOf(conversationId, own: own);\n        if (friend != null) kick(friend);\n      }\n      _tryEnded(tempId);\n    }\n  }\n\n  /// Messages of ours',
    replace: '      }\n      _tryEnded(tempId);\n    }\n  }\n\n  /// Messages of ours', tests: MO,
  },
  {
    id: 'TR17', pr: '479-1', file: OBX, what: 'a photo that waits is lost once its chat is left',
    find: '      _timeline.rowWhere((m) => m.tempId == tempId) ?? _rowsHeld[tempId];',
    replace: '      _timeline.rowWhere((m) => m.tempId == tempId);', tests: MO,
  },
  {
    id: 'TR18', pr: '479-1', file: OBX, what: 'a photo only this process holds is missing in its chat opened again',
    find: '        if (row.conversationId == conversationId &&\n            !entries.containsKey(tempId) &&\n',
    replace: '        if (row.conversationId == -7 &&\n            !entries.containsKey(tempId) &&\n', tests: MO,
  },
  {
    id: 'TR19', pr: '479-1', file: OBX, what: 'a waiting reply carries the words of a deleted message to the friend',
    find: '      final quoted = _quotesGone(replyTo) ? replyTo!.withoutWords : replyTo;\n',
    replace: '      final quoted = replyTo;\n', tests: MO,
  },
  {
    id: 'TR20', pr: '479-1', file: OBX, what: 'the kept copy of a reply keeps the words of a deleted message',
    find: '        return _quotesGone(quote) && quote.content.isNotEmpty\n',
    replace: '        return false\n', tests: MO,
  },
  {
    id: 'TR21', pr: '479-1', file: OBX, what: 'a red row stands where it was written once the app was restarted',
    find: '            : time(KeptSends.redAt),\n',
    replace: '            : null,\n', tests: MO,
  },
  {
    id: 'TR22', pr: '479-1', file: OBX, what: 'the line does not go in the order shown after a Retry',
    find: '      queuedAt: place?.millisecondsSinceEpoch,\n',
    replace: '', tests: MO,
  },
  {
    id: 'TR23', pr: '479-1', file: TIMELINE, what: 'a message that arrives stands below ours that wait',
    find: '    if (!row.isOnItsWay) {\n      rows.insert(_endOfSettled(rows), row);\n      return;\n    }',
    replace: '    if (!row.isOnItsWay) {\n      rows.add(row);\n      return;\n    }', tests: TIMELINE_TESTS,
  },
  {
    id: 'TR24', pr: '479-1', file: TIMELINE, what: 'one that turns red jumps up to the time it was written',
    find: '        rows.removeAt(at);\n        _join(rows, now);\n',
    replace: '        rows[at] = now.copyWith(standsAt: now.createdAt);\n        rows.sort(_byPlace);\n', tests: TIMELINE_TESTS,
  },
  {
    id: 'TR25', pr: '479-1', file: TIMELINE, what: 'a chat that was left keeps the unsent row of a sent message',
    find: '        if (at != -1) {\n          cached!.removeAt(at);\n          _join(cached, msg);\n        }\n',
    replace: '', tests: TIMELINE_TESTS,
  },
  {
    id: 'TR26', pr: '479-1', file: TIMELINE, what: 'a change of an unsent row does not reach a chat that was left',
    find: '    var held = false;\n    for (final rows in [_rows, ..._cache.values]) {\n      final at',
    replace: '    var held = false;\n    for (final rows in [_rows]) {\n      final at', tests: TIMELINE_TESTS,
  },
  {
    id: 'TR27', pr: '479-1', file: KEPT_SENDS, what: 'a change of a kept copy brings a deleted one back',
    find: '    final run = _tail.then((_) => _lock(\'fireplace-kept-sends-$own\', write));',
    replace: '    final run = write();', tests: KEPT_SENDS_TESTS,
  },
  {
    id: 'TR28', pr: '479-1', file: OBX, what: 'a refused try takes the mark of an earlier one away',
    find: '      marked = false;\n',
    replace: '', tests: MO,
  },
  {
    id: 'TR29', pr: '479-1', file: OBX, what: 'an unsent row stays beside its stored message',
    find: '    for (final tempId in {...gone, ...heldTempIds.where(went)}) {\n',
    replace: '    for (final tempId in gone) {\n', tests: MO,
  },
  {
    id: 'TR30', pr: '479-1', file: ROWS_FILE, what: 'nobody takes the confirmation that came during a try',
    find: 'wireId, to, by) =>\n        unawaited(\n',
    replace: 'wireId, to, by) =>\n        0 == 0 ? null : unawaited(\n', tests: RECEIPTS,
  },
  {
    id: 'TR31', pr: '479-1', file: OBX, what: 'a message deleted while its answer is awaited says nothing of the friend',
    find: '    _change(tempId, (m) => m.copyWith(triedAt: m.triedAt ?? sentAt));\n',
    replace: '', tests: MO,
  },
  {
    id: 'TR32', pr: '479-1', file: OBX, what: 'a photo that turned red in a closed chat is gone',
    find: '    if (_hasEntry(tempId)) _rowsHeld.remove(tempId);\n',
    replace: '    _rowsHeld.remove(tempId);\n', tests: MO,
  },
  {
    id: 'TR33', pr: '479-1', file: OBX, what: 'one deleted while a confirmation is stored comes back',
    find: '      if (own != _account.userId || await _deletedWhileStored(tempId, localId)) {\n',
    replace: '      if (own != _account.userId) {\n', tests: MO,
  },
  {
    id: 'TR34', pr: '479-1', file: OBX, what: 'a copy that can not be read counts as deleted',
    find: '      there = !works || await mark();\n',
    replace: '      there = await mark();\n', tests: MO,
  },
  {
    id: 'TR35', pr: '479-1', file: OBX, what: 'the device that confirmed gets it again',
    find: '        ..removeAll(by);\n',
    replace: ';\n', tests: MO,
  },
  {
    id: 'TR36', pr: '479-1', file: OBX, what: 'without a route at first the other devices are forgotten',
    find: '      (_confirmed[(own, friend)] ??= []).insertAll(0, due);\n',
    replace: '', tests: MO,
  },
  {
    id: 'TR37', pr: '479-1', file: OBX, what: 'a Retry turned away by a confirmation keeps the clock',
    find: '            _markMessageFailed(tempId, \'Could not send. Try again.\');\n          }\n        }\n',
    replace: '          }\n        }\n', tests: MO,
  },
  {
    id: 'TR38', pr: '479-1', file: OBX, what: 'a confirmed message is the last one of its chat though newer ones are there',
    find: '      if (last == null || !last.createdAt.isAfter(shown.createdAt)) {\n',
    replace: '      if (true) {\n', tests: MO,
  },
  {
    id: 'TR39', pr: '479-1', file: OBX, what: 'a message another tab has sent vanishes here',
    find: '    if (_timeline.removeUnsent(tempId)) changed.raise();\n    _showSent(sent);\n    return null;\n',
    replace: '    if (_timeline.removeUnsent(tempId)) changed.raise();\n    return null;\n', tests: MO,
  },
  {
    id: 'TR40', pr: '479-1', file: ROWS_FILE, what: 'the outbox does not hear that a quoted message is gone',
    find: '    _outbox.quoteGone(conversationId, wire);\n',
    replace: '', tests: [`${T}messaging_provider_box_send_test.dart`],
  },
  {
    id: 'TR42', pr: '479-1', file: OBX, what: 'the words of a quote deleted while the answer is awaited are stored',
    find: '    var row = sent;\n    while (true) {\n',
    replace: '    var row = sent;\n    while (true) {\n      _rows.cacheDecryption(row.id, row);\n      await _records.persist(row, writtenHere: true, sealedFor: sealedFor);\n      if (0 == 0) return row;\n', tests: MO,
  },
  {
    id: 'TR43', pr: '479-1', file: OBX, what: 'a red photo comes back after its chat was purged',
    find: '      if (conversationIds.contains(value.conversationId)) gone.add(key);\n    }\n    for (final m in [\n',
    replace: '    }\n    for (final m in [\n', tests: MO,
  },
  {
    id: 'TR45', pr: '479-1', file: OBX, what: 'a row held in RAM keeps the words of a deleted quote',
    find: '      _rowsHeld[tempId] = _quotedAsLeft(_rowsHeld[tempId]!);\n',
    replace: '', tests: MO,
  },
  {
    id: 'TR46', pr: '479-1', file: OBX, what: 'one failed read counts as a delete',
    find: '      there = !works || await mark();\n',
    replace: '      there = !works;\n', tests: MO,
  },
  {
    id: 'TR47', pr: '479-1', file: OBX, what: 'a message deleted while the storage is asked whether it works goes out',
    find: '    if (_abandoned(tempId)) return null;\n    if (there || !couldBeGone)',
    replace: '    if (there || !couldBeGone)', tests: MO,
  },
  {
    id: 'TR48', pr: '479-1', file: OBX, what: 'a new friendship is told a message of the one before',
    find: '    _confirmed.remove((own, friend));\n    _signalSender.forgetPeer(friend);',
    replace: '    _signalSender.forgetPeer(friend);', tests: MO,
  },
  {
    id: 'TR49', pr: '479-1', file: OBX, what: 'a new key of the friend is told a message written before it',
    find: '      if (confirmedBy != identity) continue;\n',
    replace: '', tests: MO,
  },
  {
    id: 'TR50', pr: '479-1', file: OBX, what: 'a text on its way shows red when its chat is opened again',
    find: '        status: _isRunning(tempId)\n',
    replace: '        status: _boxInFlight.contains(tempId)\n', tests: MO,
  },
  {
    id: 'TR51', pr: '479-1', file: OBX, what: 'a text the storage did not take is gone with its chat left',
    find: '    if (_hasEntry(tempId)) _rowsHeld.remove(tempId);\n',
    replace: '    if (_keptIn.containsKey(tempId)) _rowsHeld.remove(tempId);\n', tests: MO,
  },
  {
    id: 'TR52', pr: '479-1', file: 'frontend/lib/widgets/dialogs/message_delete_dialog.dart', what: '"for me" deletes here what went out while the dialog was open',
    find: '      final went = now.id != asked.id;\n',
    replace: '      final went = false;\n', tests: ['test/widgets/message/waiting_send_row_test.dart'],
  },
  {
    id: 'TR53', pr: '479-1', file: 'frontend/lib/widgets/dialogs/message_delete_dialog.dart', what: '"for me" deletes unsaid what was tried while the dialog was open',
    find: '(now.triedAt == null || asked.triedAt != null)',
    replace: '(0 == 0)', tests: ['test/widgets/message/waiting_send_row_test.dart'],
  },
  {
    id: 'TR54', pr: '479-1', file: OBX, what: 'with a nearly full storage a message vanishes unsent',
    find: '        kept.seen &&\n',
    replace: '        (0 == 0) &&\n', tests: MO,
  },
  // The second, small one: what is deleted stays deleted, and a tick that comes
  // while a message is filed is not lost.
  {
    id: 'WD01', pr: '479-1b', file: 'frontend/lib/services/messaging/chat_rows.dart', what: 'a receipt that comes while the message is filed is painted over',
    find: '    if (_outbox.confirmedWhileRunning(\n',
    replace: '    if (false && _outbox.confirmedWhileRunning(\n', tests: RECEIPTS,
  },
  {
    id: 'WD02', pr: '479-1b', file: OBX, what: 'a confirmation that files the message does not count as running',
    find: '    _emittedSendTempIds.add(tempId);\n    _promoting[tempId] = conversationId;\n',
    replace: '    _emittedSendTempIds.add(tempId);\n', tests: RECEIPTS,
  },
  {
    id: 'WD03', pr: '479-1b', file: OBX, what: 'what came while a confirmation filed the message is not offered again',
    find: '        if (friend != null) kick(friend);\n      }\n      _tryEnded(tempId);\n',
    replace: '        if (friend != null) kick(friend);\n      }\n', tests: RECEIPTS,
  },
  {
    id: 'WD04', pr: '479-1b', file: 'frontend/lib/services/messaging/chat_rows.dart', what: 'a message deleted on our other device stays here unsent',
    find: '    await _outbox.withdrawWire(conversationId, wire);\n',
    replace: '', tests: RECEIPTS,
  },
  {
    id: 'WD05', pr: '479-1b', file: OBX, what: 'a Retry sends what another tab knows to be deleted',
    find: '    if (own != null &&\n        await _deletedForEveryone(',
    replace: '    if (own != null &&\n        own == -1 &&\n        await _deletedForEveryone(', tests: RECEIPTS,
  },
  {
    id: 'WD06', pr: '479-1b', file: OBX, what: 'a receipt files what another tab knows to be deleted',
    find: '      if (await _deletedForEveryone(tempId, (senderId: own, wireId: wireId))) {\n        return;\n      }\n',
    replace: '', tests: RECEIPTS,
  },
  {
    id: 'WD07', pr: '479-1b', file: OBX, what: 'a chat shows an unsent message that was deleted for everyone',
    find: '        _withdraw(tempId, conversationId, wireId: wire);\n      }\n    }\n    return [',
    replace: '      }\n    }\n    return [', tests: RECEIPTS,
  },
  {
    id: 'WD08', pr: '479-1b', file: 'frontend/lib/providers/messaging_provider.dart', what: 'a reply is still written to an unsent message that was deleted',
    find: '        (target.id < 0 && _outbox.isGone(target.tempId)) ||\n',
    replace: '', tests: SEND_TESTS,
  },
  {
    id: 'WD09', pr: '479-1b', file: 'frontend/lib/services/messaging/chat_rows.dart', what: 'the replies keep the words of an unsent message that was deleted',
    find: '    if (gone.wire case final wire?) {\n      firePurge(_clearQuotes(gone.conversationId, wire));\n    }\n',
    replace: '', tests: SEND_TESTS,
  },
  {
    id: 'WD10', pr: '479-1b', file: 'frontend/lib/services/messaging/chat_rows.dart', what: 'the chat list keeps an unsent message that was deleted',
    find: '    if (_chats.lastMessage(gone.conversationId)?.tempId == gone.tempId) {\n      showLastLeft([gone.conversationId]);\n    }\n',
    replace: '', tests: SEND_TESTS,
  },
  {
    id: 'WD11', pr: '479-1b', file: 'frontend/lib/providers/messaging_provider.dart', what: 'a reply names no unsent message',
    find: '          (rt.id < 0 && rt.tempId != null\n',
    replace: '          (rt.id < 0 && rt.tempId == \'\'\n', tests: SEND_TESTS,
  },
  {
    id: 'WD12', pr: '479-1b', file: OBX, what: 'a reconnect gives a message a reply names another wire id',
    find: '    _boxTempIds.add(tempId);\n    return _sendTokenFor(tempId);\n',
    replace: '    return _sendTokenFor(tempId);\n', tests: MO,
  },
  {
    id: 'WD13', pr: '479-1b', file: OBX, what: 'a send saved while its chat is cleared stays on the device',
    find: '        if (_keptIn.containsKey(tempId) || _isRunning(tempId)) tempId,\n',
    replace: '        if (tempId.isEmpty) tempId,\n', tests: KEPT_PURGE,
  },
  {
    id: 'WD15', pr: '479-1b', file: OBX, what: 'what a confirmation files stays in a chat cleared meanwhile',
    find: '    for (final MapEntry(:key, :value) in _promoting.entries) {\n      if (conversationIds.contains(value)) gone.add(key);\n    }\n',
    replace: '', tests: RECEIPTS,
  },
  {
    id: 'WD16', pr: '479-1b', file: OBX, what: 'the replies and the chat list are not told of a delete in another tab',
    find: '      _withdraw(tempId, kept.chat, wireId: wire);\n      return null;\n',
    replace: '      _forgetKept([tempId]);\n      _timeline.removeUnsent(tempId);\n      return null;\n', tests: MO,
  },
  {
    id: 'WD17', pr: '479-1b', file: KEPT_SENDS, what: 'a reply that is being saved keeps the words of a deleted quote',
    find: '    Map<String, dynamic>? Function(Map<String, dynamic> entry) change,\n  ) => _alone(own, () async {\n    for (',
    replace: '    Map<String, dynamic>? Function(Map<String, dynamic> entry) change,\n  ) => ((int _, Future<void> Function() write) => write())(own, () async {\n    for (', tests: KEPT_SENDS_TESTS,
  },
  {
    id: 'WD18', pr: '479-1b', file: 'frontend/lib/models/message_model.dart', what: 'a stored quote names another message after a start',
    find: '      id: id < 0 ? 0 : id,\n',
    replace: '      id: id,\n', tests: ['test/models/reply_to_preview_test.dart'],
  },
  {
    id: 'WD19', pr: '479-1b', file: OBX, what: 'a reconnect forgets the wire id of a kept send that never got a route',
    find: '              !_boxTempIds.contains(tempId) && !_keptIn.containsKey(tempId),\n',
    replace: '              !_boxTempIds.contains(tempId),\n', tests: SEND_TESTS,
  },
  {
    id: 'WD20', pr: '479-1b', file: OBX, what: 'the reply bar keeps a message picked with the clock and deleted once it was sent',
    find: '        _goneQuotes.contains((senderId: own, wireId: wire));\n  }\n\n  @override\n  String wireIdFor',
    replace: '        false;\n  }\n\n  @override\n  String wireIdFor', tests: SEND_TESTS,
  },
  {
    id: 'WD14', pr: '479-1b', file: OBX, what: 'what came while a voice note was tried again is not offered again',
    find: '          if (noted) _runningSends.remove(tempId);\n          _tryEnded(tempId);\n',
    replace: '          if (noted) _runningSends.remove(tempId);\n', tests: MO,
  },
];

const UNSENT_IO = 'frontend/lib/services/messaging/unsent_files_io.dart';
const UNSENT_TESTS = ['test/services/messaging/unsent_files_test.dart'];
const UNSENT_ROWS = ['test/widgets/message/unsent_attachment_test.dart'];
/** An attachment that did not go out outlives the app (#455). */
const us = (id, what, find, replace) => ({ id, pr: '455-3', file: OBX, what, find, replace, tests: MO });
// The send keeps the file (#455). No fault here puts the file's write into the
// queue of the entries (a large video would hold up every text): `_alone` is
// private to `kept_sends.dart`. The test that a text overtakes it stands alone.
const KEEPS_THE_FILE = [
  us('US01', 'the file goes with the upload: after a power cut its entry names it again, and it can never go',
    '    _boxMediaBodies.remove(tempId);\n    return _encryptAndSend(\n',
    '    _boxMediaBodies.remove(tempId);\n    if (named) await _files.drop(owner, tempId);\n    return _encryptAndSend(\n'),
  us('US02', 'a waiting photo the box refuses goes up again at every kick, and no text behind it ever goes',
    "        _sendNeverGoes.add(tempId);\n        _markMessageFailed(tempId, 'Could not send. Try again.');\n        return false;\n      case BoxUnknown(:final reason):\n",
    "        _markMessageFailed(tempId, 'Could not send. Try again.');\n        return false;\n      case BoxUnknown(:final reason):\n"),
  us('US03', 'an entry names a file the device had no room for',
    '    if (row != null &&\n        await _files.put(owner, tempId, held.ciphertext, ends: ends)) {\n',
    '    if (row != null) {\n      await _files.put(owner, tempId, held.ciphertext, ends: ends);\n'),
  us('US04', 'an attachment that lies on the device is held in memory as well',
    '    if (!_hasEntry(tempId)) _boxMediaBodies[tempId] = held.ciphertext;\n', '    _boxMediaBodies[tempId] = held.ciphertext;\n'),
  us('US05', 'the entry is written anew after the upload: it leaves the line, and its timer begins again',
    '      waitingRecord: named ? const {} : null,\n', ''),
  us('US06', 'no own copy of an attachment the device had no room for',
    '      () => media?.keep(owner, id, ciphertext),\n', '      if (named) () => media?.keep(owner, id, ciphertext),\n'),
  us('US07', 'a full phone turns a photo red after every upload',
    '        if (!_abandoned(tempId)) await keep();\n      } on Object catch (e) {\n', '        if (!_abandoned(tempId)) await keep();\n      } on FormatException catch (e) {\n'),
  us('US08', 'deleted between the entry and the row: the own copy stays',
    '      media?.forget(owner, id).ignore();\n', ''),
  us('US09', 'the pump takes quote and timer from the row, which is not there',
    '        boxRowAtSend: boxRowAtSend,\n', ''),
  us('US10', 'the recording stays once its encrypted copy is held',
    '    await _deleteRecording(tempId, recording);\n    return held;\n', '    return held;\n'),
  us('US11', 'an entry the storage did not take counts as one',
    '  bool _hasEntry(String tempId) => _keptIn[tempId]?.seen ?? false;\n', '  bool _hasEntry(String tempId) => _keptIn.containsKey(tempId);\n'),
  us('US12', 'a file that cannot be read just now is a lost one',
    'held?.ciphertext ?? await unsentFile(tempId);\n', 'held?.ciphertext ?? await unsentFile(tempId).onError((_, _) => null);\n'),
  us('US13', 'a message whose file is gone waits for ever, and everybody behind it',
    "        _sendNeverGoes.add(tempId);\n        E2ePersistentDiag.record('UNSENT_FILE_MISSING'", "        E2ePersistentDiag.record('UNSENT_FILE_MISSING'"),
  us('US14', 'a Retry of what has no entry joins a line nobody will find it in',
    '    if (!_hasEntry(row.tempId!)) return null;\n', ''),
  us('US15', 'a text the storage did not take joins the line',
    '          !_pumpOwned.contains(tempId) &&\n          _hasEntry(tempId) &&\n          await _friendQueueBusy(sendOwner', '          !_pumpOwned.contains(tempId) &&\n          await _friendQueueBusy(sendOwner'),
  us('US16', 'an attachment the device had no room for joins the line',
    '          !_pumpOwned.contains(tempId) &&\n          _hasEntry(tempId) &&\n          await _friendQueueBusy(owner', '          !_pumpOwned.contains(tempId) &&\n          await _friendQueueBusy(owner'),
  us('US17', 'what has no entry says it waits, and nothing ever sends it',
    '    if (own == null || !_hasEntry(tempId)) {\n', '    if (own == null) {\n'),
  us('US18', 'a file whose entry was not taken, or whose message was deleted meanwhile, stays',
    '      if (!_hasEntry(tempId)) await _kept.drop(owner, tempId);\n', ''),
  us('US19', 'the file of a deleted or signed-out send is written all the same',
    '    if (_abandoned(tempId)) return held;\n    final url = unsentMediaUrl(tempId);\n', '    final url = unsentMediaUrl(tempId);\n'),
  us('US20', 'the entry never says that the file is on the box: it goes up again at every try',
    "(e) => {...e, 'mediaUrl': url});\n", '(e) => null);\n'),
  us('US21', 'a waiting photo that needs longer than an upload may goes up again at every kick, and no text behind it ever goes',
    '        if (reason != BoxUnknownReason.offline) _sendNeverGoes.add(tempId);\n', ''),
  us('US22', 'a waiting photo is red after a short break of the line',
    '        if (reason != BoxUnknownReason.offline) _sendNeverGoes.add(tempId);\n', '        _sendNeverGoes.add(tempId);\n'),
  us('US23', 'the file of a photo with a timer stays for 60 days',
    'final life = ttl == null ? kUnsentFileLife : Duration(seconds: ttl);\n', 'const life = kUnsentFileLife;\n'),
  { ...us('US24', 'the next start of the app takes every unsent photo',
    'const Duration kUnsentFileLife = Duration(days: 60);', 'const Duration kUnsentFileLife = Duration(seconds: 60);'),
    file: 'frontend/lib/services/messaging/unsent_files.dart' },
  us('US25', 'Retry on a photo whose entry was pushed out makes it vanish unsent',
    '      waitingRecord: named ? const {} : null,\n', '      waitingRecord: const {},\n'),
  us('US26', 'a photo on the box that no entry names does not say that it goes with the app',
    '  bool waitsInMemory(String? tempId) => !(_keptIn[tempId]?.seen ?? false);\n', '  bool waitsInMemory(String? tempId) => _boxMediaBodies.containsKey(tempId);\n'),
];

// #455, step 4: nothing of a deleted attachment stays, and what goes with the
// app says so.
const GOES_WITH_IT = [
  {
    id: 'UE01', pr: '455-4', file: OBX, what: 'deleted after its upload, the storage had taken no entry of it: the own copy stays',
    find: '    _forgetCopy(own, _rowOf(tempId)?.mediaUrl);\n', replace: '', tests: MO,
  },
  {
    id: 'UE02', pr: '455-4', file: OBX, what: 'deleted from elsewhere, its chat not open, or found deleted after a restart: the own copy stays',
    find: "        .then((kept) => _forgetCopy(own, kept[tempId]?['mediaUrl']))\n", replace: '', tests: MO,
  },
  {
    id: 'UE03', pr: '455-4', file: OBX, what: 'its chat cleared, not open: the own copy stays',
    find: "        _forgetCopy(own, entries[tempId]?['mediaUrl']);\n", replace: '', tests: MO,
  },
  {
    id: 'UE04', pr: '455-4', file: OBX, what: 'its chat cleared, no entry of it: the own copy stays',
    find: '        if (m.id < 0) _forgetCopy(own, m.mediaUrl);\n', replace: '', tests: MO,
  },
  {
    id: 'UE05', pr: '455-4', file: OBX, what: 'a cleared chat takes the delete secret of a sent photo before the box was asked to delete it',
    find: '        if (m.id < 0) _forgetCopy(own, m.mediaUrl);\n', replace: '        _forgetCopy(own, m.mediaUrl);\n', tests: MO,
  },
  {
    id: 'UE06', pr: '455-4', file: OBX, what: 'all local messages destroyed: a file without an entry stays',
    find: '    if (all != null) _files.clear(all).ignore();\n', replace: '', tests: MO,
  },
  {
    id: 'UE07', pr: '455-4', file: 'frontend/lib/widgets/message/failed_send_retry.dart', what: 'a red photo that goes with the app does not say so',
    find: '.onlyWhileOpen(message)\n', replace: '.onlyWhileOpen(message) && false\n', tests: ['test/widgets/message/waiting_send_row_test.dart'],
  },
  {
    id: 'UE08', pr: '455-4', file: 'frontend/lib/widgets/message/chat_message_bubble.dart', what: 'the last letter under a photo stands on its frame',
    find: '                          padding: const EdgeInsets.only(right: 8),\n                          child: _failedRetry(', replace: '                          padding: EdgeInsets.zero,\n                          child: _failedRetry(', tests: ['test/widgets/message/waiting_send_row_test.dart'],
  },
  {
    id: 'UE09', pr: '455-4', file: 'frontend/lib/services/messaging/chat_rows.dart', what: 'a receipt makes a sent message, without a file, of a photo that is not on the box as far as its entry knows',
    find: '  ) async => await _rows.boxUnsent(own, conversationId) ?? const {};\n',
    replace: "  ) async => {\n    for (final MapEntry(:key, :value) in (await _rows.boxUnsent(own, conversationId) ?? const {}).entries)\n      key: {...value, ...?value['file'] as Map<String, dynamic>?},\n  };\n",
    tests: ['test/providers/messaging_provider_box_receipts_test.dart'],
  },
  {
    id: 'UE10', pr: '455-4', file: 'frontend/lib/providers/messaging/messaging_provider.send.dart', what: 'a GIF that was never fetched, and a red text, promise to be sent while the app is open',
    find: '      row.mediaUrl != null && _outbox.waitsInMemory(row.tempId);\n', replace: '      _outbox.waitsInMemory(row.tempId);\n', tests: ['test/widgets/message/waiting_send_row_test.dart'],
  },
];
const NOT_LOST = [
  {
    id: 'UF01', pr: '455-1', file: UNSENT_IO, what: 'the sweep takes a file whose end has not come',
    find: '    if (ends != null && ends < now.millisecondsSinceEpoch) await _delete(file);\n',
    replace: '    if (ends != null) await _delete(file);\n', tests: UNSENT_TESTS,
  },
  {
    id: 'UF02', pr: '455-1', file: UNSENT_IO, what: 'the sweep takes a file that is being written',
    find: '      if (_name(file).endsWith(_tmp) &&\n          file.statSync().modified.isBefore(start)) {\n',
    replace: '      if (_name(file).endsWith(_tmp)) {\n', tests: UNSENT_TESTS,
  },
  {
    id: 'UF03', pr: '455-1', file: UNSENT_IO, what: 'a file over the limit is written all the same',
    find: "{'size': size});\n        return false;\n", replace: "{'size': size});\n", tests: UNSENT_TESTS,
  },
  {
    id: 'UF04', pr: '455-1', file: UNSENT_IO, what: 'a write that failed leaves its half behind',
    find: '      if (half != null) await _delete(half);\n', replace: '', tests: UNSENT_TESTS,
  },
  {
    id: 'UF05', pr: '455-1', file: UNSENT_IO, what: "one account's end takes the files of all",
    find: '    () async => (await _folder(own)).delete(recursive: true),\n',
    replace: '    () async => (await _folder(own)).parent.parent.delete(recursive: true),\n', tests: UNSENT_TESTS,
  },
  {
    id: 'UF06', pr: '455-1', file: UNSENT_IO, what: 'a message takes the file of one whose name begins like its own',
    find: "_name(file).startsWith('$tempId.');\n", replace: '_name(file).startsWith(tempId);\n', tests: UNSENT_TESTS,
  },
  {
    id: 'UF07', pr: '455-1', file: UNSENT_IO, what: 'files past their end keep a new one out until the next start',
    find: '      await _takeEnded(folder, DateTime.now());\n', replace: '', tests: UNSENT_TESTS,
  },
  {
    id: 'UF08', pr: '455-1', file: UNSENT_IO, what: 'a file that cannot be read now counts as lost',
    find: '      } on PathNotFoundException {\n        return null;\n', replace: '      } on Object {\n        return null;\n', tests: UNSENT_TESTS,
  },
  {
    id: 'UF09', pr: '455-1', file: UNSENT_IO, what: 'one file that cannot be deleted ends the sweep',
    find: 'Future<void> _delete(File file) => _quietly(file.delete);\n', replace: 'Future<void> _delete(File file) => file.delete();\n', tests: UNSENT_TESTS,
  },
  {
    id: 'UR01', pr: '455-2', file: KEPT_SENDS, what: 'a waiting photo without its file can go out from an older release: its type stays at the top',
    find: "const {'w', 'type', 'content'}.contains(key)", replace: "const {'w', 'content'}.contains(key)", tests: KEPT_SENDS_TESTS,
  },
  {
    id: 'UR02', pr: '455-2', file: KEPT_SENDS, what: 'an older entry in a full storage counts as the new one',
    find: "        return kept != null && kept['mediaUrl'] == entry['mediaUrl'];\n", replace: '        return kept != null;\n', tests: KEPT_SENDS_TESTS,
  },
  {
    id: 'UR03', pr: '455-2', file: 'frontend/lib/widgets/audio/playback_controller.dart', what: "an unsent note plays another one's sound: it is cached under its number",
    find: '    final account = widget.message.id < 0\n        ? null\n        : context', replace: '    final account = widget.message.id == 0\n        ? null\n        : context', tests: ['test/widgets/audio/playback_controller_test.dart'],
  },
  {
    id: 'UR04', pr: '455-2', file: 'frontend/lib/utils/encrypted_media_loader.dart', what: 'the file of an unsent attachment is asked of the network',
    find: '  if (isKeyedMediaUrl(url)) {\n', replace: '  if (isBoxMediaUrl(url)) {\n', tests: UNSENT_ROWS,
  },
  {
    id: 'UR05', pr: '455-2', file: KEPT_SENDS, what: 'an entry goes and its file stays',
    find: '    await _files.drop(own, tempId);\n', replace: '', tests: KEPT_SENDS_TESTS,
  },
  {
    id: 'UR06', pr: '455-2', file: KEPT_SENDS, what: 'a sign-out leaves the files',
    find: '    await _files.clear(own);\n', replace: '', tests: KEPT_SENDS_TESTS,
  },
  {
    id: 'UR07', pr: '455-2', file: 'frontend/lib/widgets/message/media_gallery.dart', what: 'the picture open in full closes when its own upload ends',
    find: 'm.tempId ?? m.mediaUrl!;\n', replace: 'm.mediaUrl!;\n', tests: UNSENT_ROWS,
  },
  {
    id: 'UR08', pr: '455-2', file: 'frontend/lib/widgets/message/box_media_source.dart', what: 'an unsent photo has no source',
    find: '    isKeyedMediaUrl(url)\n', replace: '    isBoxMediaUrl(url)\n', tests: UNSENT_ROWS,
  },
  {
    id: 'UR09', pr: '455-2', file: 'frontend/lib/widgets/message/video_playback_session.dart', what: 'an unsent video says "still sending" for ever',
    find: '|| isKeyedMediaUrl(url))) {\n', replace: '|| isBoxMediaUrl(url))) {\n', tests: UNSENT_ROWS,
  },
  {
    id: 'UR10', pr: '455-2', file: 'frontend/lib/widgets/message/video_message_content.dart', what: 'an unsent video never starts in its row',
    find: '|| isKeyedMediaUrl(url)) &&\n', replace: '|| isBoxMediaUrl(url)) &&\n', tests: UNSENT_ROWS,
  },
  {
    id: 'UR11', pr: '455-2', file: MP, what: 'the shell does not know the address of an unsent file',
    find: '      return _outbox.unsentFile(tempId);\n', replace: '      return null;\n', tests: UNSENT_ROWS,
  },
  {
    id: 'UR12', pr: '455-2', file: 'frontend/lib/widgets/message/image_message_content.dart', what: 'a photo blinks when its upload ends',
    find: '!= ConnectionState.done && !snap.hasData) ||\n', replace: '!= ConnectionState.done) ||\n', tests: UNSENT_ROWS,
  },
  {
    id: 'UR13', pr: '455-2', file: 'frontend/lib/widgets/message/gif_message_content.dart', what: 'a GIF blinks when its upload ends',
    find: '!= ConnectionState.done &&\n              (snap.data?.isError ?? true)) {\n', replace: '!= ConnectionState.done) {\n', tests: UNSENT_ROWS,
  },
  {
    id: 'UR14', pr: '455-2', file: 'frontend/lib/widgets/message/gif_message_content.dart', what: 'a tap on a GIF that did not load seems to do nothing',
    find: '(snap.data?.isError ?? true)', replace: '!snap.hasData', tests: ['test/widgets/message/media_load_retry_test.dart'],
  },
  ...KEEPS_THE_FILE,
  ...GOES_WITH_IT,
];

// #456: the stored messages shown before a server has answered.
const EARLY = 'frontend/lib/providers/connection/connection_provider.lifecycle.dart';
const EARLY_PORT = 'frontend/lib/services/messaging/signal_port.dart';
const EARLY_HISTORY = `${PART}history.dart`;
const EARLY_LIST = `${PART}box_local_rows.dart`;
const CHAT_SCROLL = 'frontend/lib/screens/chat_detail/scroll.dart';
const EARLY_TESTS = [`${T}saved_messages_without_server_test.dart`];
const OPENING = 'frontend/lib/services/encryption_service.dart';
const OPENING_TESTS = ['test/services/encryption_service_open_records_test.dart'];
const WITHOUT_SERVER = [
  {
    id: 'WS01', pr: '456-1', file: EARLY, what: 'the messages are read before the app lock is open',
    find: '    await PasscodeUnlockGate.instance.waitUntilOpen();\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS02', pr: '456-1', file: EARLY, what: 'an install that was another device of the account shows its messages',
    find: '    if (await encryption.stillPreviousDeviceLife(userId)) return;\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS03', pr: '456-1', file: EARLY, what: 'messages opened during a sign-out show after it',
    find: '        _connectGeneration == generation && !messaging.recordsOpen;\n', replace: '        !messaging.recordsOpen;\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS04', pr: '456-1', file: EARLY, what: 'a refused opening counts as open',
    find: '    if (!opened) {\n      messaging.recordsEarly(EarlyRecords.refused);\n', replace: '    if (false) {\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS05', pr: '456-1', file: EARLY, what: 'a delete the app did not finish shows its message again',
    find: '      await encryption.drainPurgeBacklog();\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS06', pr: '456-1', file: EARLY_PORT, what: 'the records stay open under the page that asks for the keys',
    find: '        !encryption.needsDeviceLink &&\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS07', pr: '456-1', file: CP, what: 'a lock that takes the stores away leaves the records open',
    find: '        _messagingProvider?.recordsEarly(EarlyRecords.shut);\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS08', pr: '456-1', file: EARLY_HISTORY, what: 'the chat list keeps no last words without a server',
    find: '    notifyListeners();\n    unawaited(applyStoredBoxLastMessages());\n', replace: '    notifyListeners();\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS09', pr: '456-1', file: EARLY_HISTORY, what: 'a chat opened too early stays empty',
    find: '    unawaited(applyStoredBoxLastMessages());\n    unawaited(rereadOpenChat());\n', replace: '    unawaited(applyStoredBoxLastMessages());\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS10', pr: '456-1', file: MP, what: 'the next account finds the records open',
    find: '    recordsEarly(EarlyRecords.shut);\n    notifyListeners();\n', replace: '    notifyListeners();\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS11', pr: '456-1', file: CP, what: 'a phone whose contacts open late shows no messages without a server',
    find: '              unawaited(_openRecordsEarly(userId, generation));\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS12', pr: '456-1', file: ROWS_FILE, what: 'a message with a timer shows by the phone\'s own clock',
    find: '        if (!_waits(row)) row,\n', replace: '        row,\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS13', pr: '456-1', file: ROWS_FILE, what: 'the chat list shows the words and the count of a chat in part',
    find: '        if (_waits(row)) row.conversationId,\n', replace: '        if (false) row.conversationId,\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS14', pr: '456-1', file: EARLY_LIST, what: 'the pass in part is the only one of the session',
    find: '    final early = _signal.timersWait;\n', replace: '    const early = false;\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS15', pr: '456-1', file: ROWS_FILE, what: 'a message that waits counts as seen with the newer ones shown',
    find: '      if (end != null && !m.createdAt.isBefore(end)) continue;\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS16', pr: '456-1', file: ROWS_FILE, what: 'the pin shows a message that waits',
    find: '    if (target == null || !same || _waits(target)) return;\n', replace: '    if (target == null || !same) return;\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS17', pr: '456-1', file: ROWS_FILE, what: 'a chat whose messages all wait says that it has none',
    find: '    final known =\n        open && _account.userId == reader && live.length == lives.length;\n', replace: '    final known = open && _account.userId == reader;\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS18', pr: '456-1', file: ROWS_FILE, what: 'a chat cleared meanwhile still says that messages wait',
    find: '      _leftOut.remove(chat);\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS19', pr: '456-1', file: MP, what: 'after "delete all" a chat still says that messages wait',
    find: '    _chatRows.reset(RowsReset.historyWiped);\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS20', pr: '456-1', file: CHAT_SCROLL, what: 'a chat that shows a part does not say so',
    find: '    final newestRows = identityRowOffset + (timersWait ? 1 : 0);\n', replace: '    final newestRows = identityRowOffset;\n', tests: ['test/screens/chat_detail_empty_chat_test.dart'],
  },
  {
    id: 'WS21', pr: '456-1', file: EARLY_LIST, what: 'a chat whose messages wait sinks to the end of the list',
    find: '        ..lastMessagesWait(waiting)\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS22', pr: '456-1', file: CONVS, what: 'a chat keeps the place of a message that is gone',
    find: '    _lastSought.removeWhere((_, sought) => sought.waits);\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS23', pr: '456-1', file: EARLY, what: 'nothing says that the records are only being opened',
    find: '    messaging.recordsEarly(EarlyRecords.opening);\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS24', pr: '456-1', file: ROWS_FILE, what: 'a half deleted message shows in its chat while the records are being opened',
    find: '    final rows = _rows.recordsOpening\n        ? const <MessageModel>[]\n        : await _records.rowsOf(conversationId);\n', replace: '    final rows = await _records.rowsOf(conversationId);\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS25', pr: '456-1', file: ROWS_FILE, what: 'a half deleted message stands in the chat list while the records are being opened',
    find: '    if (_rows.recordsOpening) return (rows: const [], waiting: const {});\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS26', pr: '456-1', file: EARLY, what: 'owed deletes that cannot be looked at open the records all the same',
    find: '        \'error\': e.runtimeType.toString(),\n      });\n      return;\n    }\n    if (!wanted()) return;\n    messaging', replace: '        \'error\': e.runtimeType.toString(),\n      });\n    }\n    if (!wanted()) return;\n    messaging', tests: EARLY_TESTS,
  },
  {
    id: 'WS27', pr: '456-1', file: EARLY, what: 'where the records may not be opened a chat reads nothing at all',
    find: '    if (!opened) {\n      messaging.recordsEarly(EarlyRecords.refused);\n', replace: '    if (!opened) {\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS28', pr: '456-1', file: EARLY, what: 'a sign-out while an unfinished delete is finished leaves the records open',
    find: '    if (!wanted()) return;\n    messaging.recordsEarly(EarlyRecords.open);\n', replace: '    messaging.recordsEarly(EarlyRecords.open);\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS29', pr: '456-1', file: EARLY_PORT, what: 'a message with a timer shows under the page that asks for the keys',
    find: '  bool get timersWait => !isE2EReady && early != EarlyRecords.shut;\n', replace: '  bool get timersWait => !isE2EReady && recordsOpen;\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS30', pr: '456-1', file: EARLY_PORT, what: 'the records stay open under the question whether to keep the keys',
    find: '        !encryption.needsDeviceLink &&\n        !encryption.keepKeysPending;\n', replace: '        !encryption.needsDeviceLink;\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS31', pr: '456-1', file: 'frontend/lib/providers/connection/connection_provider.contacts.dart', what: 'contacts that open at the second try bring no messages',
    find: '    unawaited(_openRecordsEarly(uid, _connectGeneration));\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS32', pr: '456-1', file: EARLY_LIST, what: 'the card of the phone goes though unread messages wait',
    find: '      if (!early) convs.unreadIsCounted();\n', replace: '      convs.unreadIsCounted();\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS33', pr: '456-1', file: ROWS_FILE, what: 'a reaction kept from before brings the words of a message that waits into a quote',
    find: '    if (!_waits(updated)) _rows.cacheDecryption(updated.id, updated);\n', replace: '    _rows.cacheDecryption(updated.id, updated);\n', tests: CR_TESTS,
  },
  {
    id: 'WS34', pr: '456-1', file: ROWS_FILE, what: 'a pin kept from before shows a message that waits',
    find: '          shown: _waits(target) ? null : target,\n', replace: '          shown: target,\n', tests: CR_TESTS,
  },
  {
    id: 'WS35', pr: '456-1', file: ROWS_FILE, what: 'our own message that waits keeps the read ones unread',
    find: '(m) => m.senderId != _account.userId && m.expiresAt == null)\n', replace: '(m) => m.expiresAt == null)\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS36', pr: '456-1', file: ROWS_FILE, what: 'a read that found the records shut says that no message waits',
    find: '    } else if (open) {\n      _leftOut.remove(conversationId);\n', replace: '    } else {\n      _leftOut.remove(conversationId);\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS37', pr: '456-1', file: ROWS_FILE, what: 'a chat says that messages wait once all may be shown',
    find: '      _rows.timersWait && _leftOut.containsKey(conversationId);\n', replace: '      _leftOut.containsKey(conversationId);\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS38', pr: '456-1', file: ROWS_FILE, what: 'nobody is told that the messages of a chat wait',
    find: '    if (missing.isNotEmpty || read || waitMoved) changed.raise();\n', replace: '    if (missing.isNotEmpty || read) changed.raise();\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS39', pr: '456-1', file: ROWS_FILE, what: 'a chat cleared without a server says that it loads',
    find: '      if (_rows.recordsOpen) _timeline.noteStoredRead(chat);\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS40', pr: '456-1', file: ROWS_FILE, what: 'after "delete all" without a server the open chat says that it loads',
    find: '    if (kind == RowsReset.historyWiped && _rows.recordsOpen) {\n', replace: '    if (false) {\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS41', pr: '456-1', file: 'frontend/lib/screens/chat_detail_screen.dart', what: 'messages that waited move whoever reads further up, and count as new',
    find: '        _onNewMessages(messages.length, added, opening: joined);\n', replace: '        _onNewMessages(messages.length, added);\n', tests: ['test/screens/chat_detail_empty_chat_test.dart'],
  },
  {
    id: 'WS42', pr: '456-1', file: 'frontend/lib/screens/chat_detail_screen.dart', what: 'a link among the messages that waited moves whoever reads further up',
    find: '        !joined &&\n', replace: '', tests: ['test/screens/chat_detail_empty_chat_test.dart'],
  },
  {
    id: 'WS43', pr: '456-1', file: 'frontend/lib/widgets/empty_chat_note.dart', what: 'the line that says that messages wait moves the chat before it speaks',
    find: '    if (words == null) return const SizedBox.shrink();\n', replace: '    if (words == null) return Padding(padding: widget.padding);\n', tests: ['test/screens/chat_detail_empty_chat_test.dart'],
  },
  {
    id: 'WS44', pr: '456-1', file: 'frontend/lib/providers/connection/connection_provider.contacts.dart', what: 'a second try for the contacts that outlives its sign-in opens the messages of the last account',
    find: '    if (_currentUserId != uid || !store.isOpen) return;\n', replace: '    if (!store.isOpen) return;\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS45', pr: '456-1', file: ROWS_FILE, what: 'a message with a timer that was read days ago keeps the new ones unread',
    find: '(m) => m.senderId != _account.userId && m.expiresAt == null)\n', replace: '(m) => m.senderId != _account.userId)\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS46', pr: '456-1', file: ROWS_FILE, what: 'a message that waited counts as seen before its chat was read whole',
    find: '    final end = _leftOut[conversationId];\n', replace: '    final end = timersWaitIn(conversationId) ? _leftOut[conversationId] : null;\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS47', pr: '456-1', file: EARLY, what: 'a chat opened before the opening was refused stays empty',
    find: '      unawaited(messaging.rereadOpenChat());\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS48', pr: '456-1', file: EARLY, what: 'after a refused opening a message with a timer shows by the phone\'s own clock',
    find: '      messaging.recordsEarly(EarlyRecords.refused);\n', replace: '      messaging.recordsEarly(EarlyRecords.shut);\n', tests: EARLY_TESTS,
  },
  // The encryption layer's own part: who may open, and that a start ends it.
  {
    id: 'WS49', pr: '456-1', file: OPENING, what: 'once an account was started another one may still be opened beside it',
    find: '    if (kIsWeb || _started) return Future.value(false);\n', replace: '    if (kIsWeb) return Future.value(false);\n', tests: OPENING_TESTS,
  },
  {
    id: 'WS50', pr: '456-1', file: OPENING, what: 'a start does not end the opening',
    find: '    _started = true;\n', replace: '', tests: OPENING_TESTS,
  },
  {
    id: 'WS51', pr: '456-1', file: OPENING, what: 'who asks while another account is being opened is told that it is open',
    find: '      return running.userId == userId ? running.done : Future.value(false);\n', replace: '      return running.done;\n', tests: OPENING_TESTS,
  },
  {
    id: 'WS52', pr: '456-1', file: OPENING, what: 'nobody knows that an opening runs',
    find: '    _opening = (userId: userId, done: done);\n', replace: '', tests: OPENING_TESTS,
  },
  {
    id: 'WS53', pr: '456-1', file: OPENING, what: 'an opening that ended counts as running for good',
    find: '    final done = _openRecords(userId).whenComplete(() => _opening = null);\n', replace: '    final done = _openRecords(userId);\n', tests: OPENING_TESTS,
  },
  {
    id: 'WS54', pr: '456-1', file: OPENING, what: 'an account opened before answers on when the next one may not open',
    find: '    // open: another account, or this one with its keys erased since.\n    _userId = null;\n', replace: '    // open: another account, or this one with its keys erased since.\n', tests: OPENING_TESTS,
  },
  {
    id: 'WS55', pr: '456-1', file: OPENING, what: 'a link that was never settled shows the messages',
    find: '      if (await _storage.read(key: _linkUnsettledKey(userId)) != null) {\n        return false;\n      }\n      if (!await _holdsWholeIdentity(userId)) return false;\n', replace: '      if (!await _holdsWholeIdentity(userId)) return false;\n', tests: OPENING_TESTS,
  },
  {
    id: 'WS56', pr: '456-1', file: OPENING, what: 'an install without the keys is opened',
    find: '      if (!await _holdsWholeIdentity(userId)) return false;\n', replace: '', tests: OPENING_TESTS,
  },
  {
    id: 'WS57', pr: '456-1', file: OPENING, what: 'a damaged key counts as a whole one',
    find: '      return _identityRecordPublicKey(record) != null &&\n          (jsonDecode', replace: '      return true ||\n          (jsonDecode', tests: OPENING_TESTS,
  },
  {
    id: 'WS58', pr: '456-1', file: OPENING, what: 'keys in the old two parts keep the messages shut',
    find: '    return await _storage.read(key: \'${p}identity_key_pair\') != null &&\n        int.tryParse(id ?? \'\') != null;\n', replace: '    return false;\n', tests: OPENING_TESTS,
  },
  {
    id: 'WS59', pr: '456-1', file: OPENING, what: 'half of the old two parts counts as the whole',
    find: '    return await _storage.read(key: \'${p}identity_key_pair\') != null &&\n        int.tryParse(id ?? \'\') != null;\n', replace: '    return await _storage.read(key: \'${p}identity_key_pair\') != null;\n', tests: OPENING_TESTS,
  },
  {
    id: 'WS60', pr: '456-1', file: OPENING, what: 'an opening that broke off leaves its account answering',
    find: '      // Half bound is not bound: [initialize] starts from nothing.\n      _userId = null;\n', replace: '      // Half bound is not bound: [initialize] starts from nothing.\n', tests: OPENING_TESTS,
  },
  {
    id: 'WS61', pr: '456-1', file: OPENING, what: 'a start does not wait for the opening that runs',
    find: '      if (_opening case final opening?) await opening.done;\n', replace: '', tests: OPENING_TESTS,
  },
  {
    id: 'WS62', pr: '456-1', file: OPENING, what: 'an account that was only opened may seal and open messages',
    find: '    if (userId == null || !(_started || _initialized)) {\n', replace: '    if (userId == null) {\n', tests: OPENING_TESTS,
  },
  {
    id: 'WS63', pr: '456-1', file: OPENING, what: 'a second start tells every change of keys twice',
    find: '          if (!log.contains(atMs)) log.add(atMs);\n        }\n      }\n      for (final list in', replace: '          log.add(atMs);\n        }\n      }\n      for (final list in', tests: OPENING_TESTS,
  },
  {
    id: 'WS64', pr: '456-1', file: OPENING, what: 'a reconnect of the same account lets it go',
    find: '    if (_userId == null || _userId == userId) return;\n    _forgetAccountRam();\n', replace: '    if (_userId == null) return;\n    _forgetAccountRam();\n', tests: OPENING_TESTS,
  },
  {
    id: 'WS65', pr: '456-1', file: OPENING, what: 'a change of account keeps the lists in memory',
    find: '    if (_userId == null || _userId == userId) return;\n    _forgetAccountRam();\n', replace: '    if (_userId == null || _userId == userId) return;\n', tests: OPENING_TESTS,
  },
  {
    id: 'WS66', pr: '456-1', file: OPENING, what: 'a change of account keeps the mark of a replaced key',
    find: '    _forgetAccountRam();\n    _ownIdentityReplacedAt = null;\n    _userId = null;\n', replace: '    _forgetAccountRam();\n    _userId = null;\n', tests: OPENING_TESTS,
  },
  {
    id: 'WS67', pr: '456-1', file: OPENING, what: 'an account that was let go stays named',
    find: '    _userId = null;\n    _initialized = false;\n  }\n\n  /// Initialize the encryption service', replace: '    _initialized = false;\n  }\n\n  /// Initialize the encryption service', tests: OPENING_TESTS,
  },
  {
    id: 'WS68', pr: '456-1', file: OPENING, what: 'an account that was let go stays started',
    find: '    _userId = null;\n    _initialized = false;\n  }\n\n  /// Initialize the encryption service', replace: '    _userId = null;\n  }\n\n  /// Initialize the encryption service', tests: OPENING_TESTS,
  },
  {
    id: 'WS69', pr: '456-1', file: CP, what: 'a sign-in does not tell the encryption layer who it is',
    find: '    _encryptionProvider?.encryptionService.dropOtherAccount(userId);\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS70', pr: '456-1', file: CP, what: 'a sign-in that is put off tells it late',
    find: '    _encryptionProvider?.encryptionService.dropOtherAccount(userId);\n', replace: '    if (immediate) _encryptionProvider?.encryptionService.dropOtherAccount(userId);\n', tests: EARLY_TESTS,
  },
  {
    id: 'WS71', pr: '456-1', file: EARLY, what: 'an opening that outlived its sign-in names the old account again',
    find: '      encryption.encryptionService.dropOtherAccount(now);\n', replace: '', tests: EARLY_TESTS,
  },
  {
    id: 'WS72', pr: '456-1', file: 'frontend/lib/screens/conversations_screen.dart', what: 'nobody opens the messages without a server',
    find: '      if (!kIsWeb) conn.openRecords = enc.encryptionService.openRecords;\n', replace: '', tests: ['test/screens/conversations_saved_messages_test.dart'],
  },
  {
    id: 'WS73', pr: '456-1', file: 'frontend/lib/screens/settings_screen.dart', what: 'the wipe of a deleted account is not told whose data goes',
    find: '      await enc.clearEncryptionKeys(userId: account);\n', replace: '      await enc.clearEncryptionKeys();\n', tests: ['test/screens/settings_delete_account_test.dart'],
  },
];

const MUTANTS = [
  ...TELL_TRUTH,
  ...NOT_LOST,
  ...WITHOUT_SERVER,
  {
    id: 'M01', pr: 'phase 0', file: OBX,
    what: 'the duplicate-send latch never blocks',
    find: "    if (!_emittedSendTempIds.add(tempId)) {\n      e2eFlowLog('SEND_DUPLICATE_BLOCKED', {",
    replace: "    if (!_emittedSendTempIds.add(tempId) && false) {\n      e2eFlowLog('SEND_DUPLICATE_BLOCKED', {",
    tests: [`${T}messaging_provider_no_route_test.dart`],
  },
  {
    id: 'M02', pr: 'phase 0', file: OBX,
    what: 'a failed send no longer releases the send latch',
    find: '    // Failed = eligible for retry; release the exactly-once send latch.\n    _emittedSendTempIds.remove(tempId);\n',
    replace: '    // Failed = eligible for retry; release the exactly-once send latch.\n',
    tests: [`${T}messaging_provider_box_calm_send_test.dart`],
  },
  {
    id: 'M03', pr: 'phase 0', file: OBX,
    what: 'a box send does not enter the in-flight set',
    find: '    _boxInFlight.add(tempId);\n    try {\n      if (_peersAllPaused(route, recipientId, tempId)) return false;',
    replace: '    try {\n      if (_peersAllPaused(route, recipientId, tempId)) return false;',
    tests: [`${T}messaging_provider_box_send_test.dart`],
  },
  {
    id: 'M04', pr: '2.0-2', file: ARRIVED,
    what: 'storing a read: the first stale-session exit is gone',
    find: '    if (_chains.stale) return false;\n    _rows.cacheDecryption(msg.id, msg);',
    replace: '    _rows.cacheDecryption(msg.id, msg);',
    tests: OUTLIVED_TESTS,
  },
  {
    id: 'Z01', pr: 'row 15', file: SIBLING_READER,
    what: "a relayed message read across an account switch is not refused",
    find: '    if (_chains.stale) return false;\n    void refused(',
    replace: '    void refused(',
    tests: [`${T}messaging_provider_box_relay_test.dart`],
    survives: 'nothing awaits between the decrypt, which answers first since row 27 (RO04, RO06), and this check: 2.4-4 moved the read as it was and put no await there. The check stays as the guard of the rule written above it (no await between it and the queueing)',
  },
  {
    id: 'Z02', pr: 'row 16', file: BEGINS,
    what: "a sibling copy read across an account switch is judged by the new account",
    find: "  Future<bool> takeCopy(String type, String plaintext) async {\n    if (_chains.stale) return false;\n",
    replace: "  Future<bool> takeCopy(String type, String plaintext) async {\n",
    tests: FIRST_CONTACT,
    survives: 'nothing awaits between the decrypt, which answers first since row 27 (RO04, RO06), and this check; PR 2.4-4 puts an await there and must turn this into a kill (its design, §3)',
  },
  // Z03, Z04, Z06 and Z07 were four answers "not finished" of a stale copy:
  // one place gives it for every read since row 27 (_endRead, RO08).
  {
    id: 'Z05', pr: 'row 16', file: BEGINS,
    what: "the contact is written after a switch during the adopt",
    find: "    if (_chains.stale) return false;\n    if (type == E2eEnvelope.typeFriendRequestSent) {",
    replace: "    if (type == E2eEnvelope.typeFriendRequestSent) {",
    tests: FIRST_CONTACT,
  },
  {
    id: 'Z08', pr: 'row 16', file: BEGINS,
    what: "the new account is told of a friendship",
    find: "    if (_chains.stale) return false;\n    _afterBoxFriendship(userId, outgoing: false);",
    replace: "    _afterBoxFriendship(userId, outgoing: false);",
    tests: FIRST_CONTACT,
  },
  {
    id: 'Z09', pr: 'row 16', file: BEGINS,
    what: "a kept request is decrypted under the new account",
    find: "      if (_chains.stale) return (offered: offered, failed: true);\n",
    replace: "",
    tests: FIRST_CONTACT,
  },
  {
    id: 'Z10', pr: 'row 16', file: BEGINS,
    what: "the friend is written after a switch during the photo refresh",
    find: "    await _profile.refreshIfStale();\n    if (_chains.stale) return false;\n",
    replace: "    await _profile.refreshIfStale();\n",
    tests: FIRST_CONTACT,
  },
  {
    id: 'Z11', pr: 'row 16', file: BEGINS,
    what: "a queue is taken after a switch during the friend write",
    find: "    if (_chains.stale) return false;\n    if (theirs != null)",
    replace: "    if (theirs != null)",
    tests: FIRST_CONTACT,
  },
  {
    id: 'Z12', pr: 'row 16', file: BEGINS,
    what: "a further queue is taken after the switch",
    find: "      if (_chains.stale) return false;\n    }\n    link.firstContactFriend(peer.userId);",
    replace: "    }\n    link.firstContactFriend(peer.userId);",
    tests: FIRST_CONTACT,
  },
  {
    id: 'Z13', pr: 'row 16', file: BEGINS,
    what: "a decline copy retires the new account's queue",
    find: "    // The contact below may be another account's by now, its queue in use.\n    if (_chains.stale) return false;\n",
    replace: "",
    tests: FIRST_CONTACT,
  },
  {
    id: 'Z14', pr: 'row 16', file: BEGINS,
    what: "a further replay row is removed under the new account",
    find: "      // Local ids restart per account: the next one could be another's.\n      if (_chains.stale) return;\n",
    replace: "",
    tests: FIRST_CONTACT,
  },
  {
    id: 'Z15', pr: 'row 17', file: FRIEND_END,
    what: "a goodbye read across an account switch ends the new account's friendship",
    find: "  Future<bool> takeGoodbye(int user, {required bool block}) async {\n    if (_chains.stale) return false;\n",
    replace: "  Future<bool> takeGoodbye(int user, {required bool block}) async {\n",
    tests: FRIENDSHIP_END,
  },
  {
    id: 'Z16', pr: 'row 17', file: FRIEND_END,
    what: "a goodbye removes the new account's chat after a switch during the queue delete",
    find: "      began: record,\n      name: name,\n    );\n    if (_chains.stale) return false;\n",
    replace: "      began: record,\n      name: name,\n    );\n",
    tests: FIRST_CONTACT,
  },
  {
    id: 'Z17', pr: 'row 17', file: FRIEND_END,
    what: "a goodbye cut off by a switch leaves its own account's history",
    find: "    if (chat != null) _rows.purge([chat]);\n",
    replace: "",
    tests: FIRST_CONTACT,
  },
  {
    id: 'Z18', pr: 'row 17', file: `${BOX}box_session.dart`,
    what: "a retired contact's session drops another account's request",
    find: "      deleted = await _keys.retireInbound(userId, queue) && deleted;\n      // The one store may be open for another account by now.\n      if (_store.userId != owner) return;\n",
    replace: "      deleted = await _keys.retireInbound(userId, queue) && deleted;\n",
    tests: FIRST_CONTACT,
  },
  {
    id: 'Z19', pr: 'row 17', file: `${BOX}box_session.dart`,
    what: "an ended friendship's session ends another account's",
    find: "      await _keys.retireInbound(userId, queue);\n      // The one store may be open for another account by now.\n      if (_store.userId != owner) return;\n",
    replace: "      await _keys.retireInbound(userId, queue);\n",
    tests: FIRST_CONTACT,
  },
  {
    id: 'Z20', pr: 'row 16', file: `${BOX}box_session_deliver.dart`,
    what: "a taken queue hands our own back under another account",
    find: "    );\n    if (_store.userId != owner) return FriendWrite.retryLater;\n",
    replace: "    );\n",
    tests: FIRST_CONTACT,
  },
  {
    id: 'Z21', pr: 'row 16', file: `${BOX}box_session_deliver.dart`,
    what: "a queue made across a switch goes out with the old account's name",
    find: "      final ensured = await _keys.ensureInbound(userId);\n      if (_store.userId != owner) return FriendWrite.retryLater;\n",
    replace: "      final ensured = await _keys.ensureInbound(userId);\n",
    tests: FIRST_CONTACT,
  },
  {
    id: 'Z22', pr: 'row 16', file: `${BOX}box_session_deliver.dart`,
    what: "a taken queue is acked under another account",
    find: "    if (_store.userId != owner) return FriendWrite.retryLater;\n    if (!friend)",
    replace: "    if (!friend)",
    tests: FIRST_CONTACT,
  },
  {
    id: 'M05', pr: '2.0-2', file: ARRIVED,
    what: 'storing a read: the second stale-session exit is gone',
    find: "    // nowhere, and not finished, so the old account's next offer re-reads it.\n    if (_chains.stale) return false;\n",
    replace: "    // nowhere, and not finished, so the old account's next offer re-reads it.\n",
    tests: RESETS,
  },
  {
    id: 'M06', pr: 'phase 0', file: OBX,
    what: 'a running pump no longer makes a new send join the line',
    find: '    if (_pumping.contains((own, friend))) return true;\n',
    replace: '    return false;\n',
    tests: [`${T}messaging_provider_box_pump_test.dart`],
  },
  {
    id: 'M07', pr: 'phase 0', file: INBOUND,
    what: 'a frame already stored is read again',
    find: '    if (await _rows.recordExists(msg.id) == true) return true;\n',
    replace: '',
    tests: [`${T}messaging_provider_box_test.dart`],
  },
  {
    id: 'M08', pr: '2.0-2', file: OBX,
    what: 'sign-out no longer destroys the kept unsent copies (decision 104)',
    find: '          _kept.clear(signedOut).ignore();\n',
    replace: '',
    tests: [...RESETS, `${T}messaging_provider_box_send_test.dart`],
  },
  {
    id: 'M09', pr: '2.0-5', file: OBX,
    what: 'a same-account reconnect clears the duplicate-send latch of a send that runs',
    find: '        _emittedSendTempIds.removeWhere((tempId) => !_isRunning(tempId));\n',
    replace: '        _emittedSendTempIds.clear();\n',
    tests: MO,
  },
  {
    id: 'M10', pr: 'phase 0', file: OBX,
    what: 'a same-account reconnect drops every send token (a retry gets a new wire id)',
    find: '        _sendTokenByTempId.removeWhere(\n          (tempId, _) =>\n              !_boxTempIds.contains(tempId) && !_keptIn.containsKey(tempId),\n        );',
    replace: '        _sendTokenByTempId.clear();',
    tests: [`${T}messaging_provider_box_send_test.dart`],
  },
  {
    id: 'M11', pr: '2.0-2', file: MP,
    what: 'sign-out does not start a new read epoch',
    find: '    _chains.reset(ReadReset.signOut);\n',
    replace: '',
    tests: RESETS,
  },
  {
    id: 'M12', pr: '2.0-2', file: MP,
    what: 'a fresh connect does not start a new read epoch',
    find: '      _chains.reset(ReadReset.freshConnect);\n',
    replace: '',
    tests: [...RESETS, `${T}messaging_provider_box_test.dart`],
  },
  {
    id: 'M13', pr: '2.0-3', file: `${BOX}box_inbox.dart`,
    what: 'a delivery is queued for reading BEFORE it is acked',
    find: '    await _ack(entry, auth, delivery.id);\n    // A read row (a redelivery) is skipped by `_read`, which reads only what\n    // the journal still lists as pending.\n    _queueRead(entry);',
    replace: '    _queueRead(entry);\n    await _ack(entry, auth, delivery.id);',
    tests: ['test/services/box/box_inbox_ack_order_test.dart'],
  },
  {
    id: 'M14', pr: '2.0-3', file: `${BOX}box_session_queues.dart`,
    what: 'a refused self-queue is not forgotten',
    find: '      _self = null;\n      unawaited(_ensureSelf(gone: rid));\n',
    replace: '      unawaited(_ensureSelf(gone: rid));\n',
    tests: ['test/services/box/box_session_refused_self_queue_test.dart'],
  },
  {
    id: 'M15', pr: '2.0-2', file: CHAINS_FILE,
    what: 'sign-out keeps the per-sender read chains',
    find: '      case ReadReset.signOut:\n        _tails.clear();\n',
    replace: '      case ReadReset.signOut:\n        break;\n',
    tests: RESETS,
  },
  {
    id: 'M16', pr: 'phase 0', file: OBX,
    what: 'a sent message: the proof read is skipped (the kept copy goes unproven)',
    find: '      if (await _rows.recordExists(localId) == true) {\n        // A peer device took it and our copy is stored',
    replace: '      if (true || await _rows.recordExists(localId) == true) {\n        // A peer device took it and our copy is stored',
    tests: [`${T}messaging_provider_box_send_test.dart`],
  },
  {
    id: 'M17', pr: '2.0-2', file: OBX,
    what: 'sign-out does not clear the pump state',
    find:
      '        _pumping.clear();\n        _pumpAgain.clear();\n        _pumpOwned.clear();\n' +
      '        _sendNeverGoes.clear();\n        _userDeletedTempIds.clear();\n' +
      '        _timerOwed.clear();\n        _boxResendDue.clear();\n        _boxSentSeq.clear();\n',
    replace: '',
    tests: RESETS,
  },
  {
    id: 'M18', pr: 'phase 0', file: `${BOX}box_inbox.dart`,
    what: 'a delivery is never acked',
    find: '    await _ack(entry, auth, delivery.id);\n    // A read row (a redelivery) is skipped by `_read`, which reads only what',
    replace: '    // A read row (a redelivery) is skipped by `_read`, which reads only what',
    tests: ['test/services/box/box_inbox_test.dart'],
  },

  // ---- PR 2.0-2: what each reset leaves behind ----
  // PR 2.3-2: the in-flight set is the outbox's; only one of its reset arms could clear it.
  {
    id: 'R01', pr: '2.0-2', file: LR_FILE, what: 'a same-account reconnect clears the in-flight set',
    find: ARM('reconnect'), replace: `${ARM('reconnect')}${LR_P}_boxInFlight.clear();\n`, tests: [...RESETS, ...MO],
  },
  {
    id: 'R02', pr: '2.0-2', file: LR_FILE, what: 'a fresh connect clears the in-flight set',
    find: ARM('freshConnect'), replace: `${ARM('freshConnect')}${LR_P}_boxInFlight.clear();\n`, tests: [...RESETS, ...MO],
  },
  // PR 2.3-2: the survives note went with the reset table's sign-out row (MO).
  {
    id: 'R03', pr: '2.0-2', file: LR_FILE, what: 'sign-out clears the in-flight set',
    find: ARM('signOut'), replace: `${ARM('signOut')}${LR_P}_boxInFlight.clear();\n`, tests: [...RESETS, ...MO],
  },
  { id: 'R04', pr: '2.0-2', file: MP, what: 'a same-account reconnect starts a new read epoch', find: RECONNECT_END, replace: inReconnect('_chains.reset(ReadReset.freshConnect);'), tests: RESETS },
  {
    id: 'R05', pr: '2.0-2', file: TIMELINE, what: 'sign-out keeps the chat cache',
    find: `${ROWS('signOut')}        _cache.clear();\n`, replace: ROWS('signOut'), tests: [...RESETS, ...TIMELINE_TESTS],
  },
  {
    id: 'R06', pr: '2.0-2', file: TIMELINE, what: 'wiping the local history keeps the chat cache',
    find: `${ROWS('historyWiped')}        _cache.clear();\n`, replace: ROWS('historyWiped'), tests: [...RESETS, ...TIMELINE_TESTS],
  },
  {
    id: 'R07', pr: '2.0-2', file: TIMELINE, what: 'a fresh connect clears the chat cache',
    find: ROWS('freshConnect'), replace: `${ROWS('freshConnect')}        _cache.clear();\n`, tests: [...RESETS, ...TIMELINE_TESTS],
  },
  { id: 'R08', pr: '2.0-2', file: MP, what: 'a same-account reconnect empties the open chat', find: RECONNECT_END, replace: inReconnect('_timeline.removeWhere((_) => true);'), tests: RESETS },
  {
    id: 'R09', pr: '2.0-2', file: TIMELINE, what: 'leaving the chat clears the chat cache',
    find: ROWS('chatClosed'), replace: `${ROWS('chatClosed')}        _cache.clear();\n`, tests: [...RESETS, ...TIMELINE_TESTS],
  },
  {
    id: 'R10', pr: '2.0-2', file: MP, what: 'a fresh connect destroys the kept unsent copies',
    find: FRESH,
    replace: `${FRESH}      if (_account.userId case final own?) {\n        _encryptionProvider?.clearBoxUnsent(own).ignore();\n      }\n`,
    tests: RESETS,
  },
  // R11 (sign-out forgets the account BEFORE it destroys the kept unsent
  // copies) retired with PR 2.3-2 commit 3: the module cannot write the
  // account, and KR9 (the shell's sign-out call below `_account.userId =
  // null`) is the same fault.
  {
    id: 'R12', pr: '2.0-2', file: MP, what: 'a same-account reconnect clears the chat cache',
    find: RECONNECT_END, replace: inReconnect('_timeline.dropCache(_timeline.openConversationId);'), tests: RESETS,
  },
  {
    id: 'R13', pr: '2.0-2', file: TIMELINE, what: 'a fresh connect keeps the rows of the open chat',
    find: ROWS('freshConnect'), replace: '      case TimelineReset.freshConnect:\n', tests: [...RESETS, ...TIMELINE_TESTS],
  },
  {
    id: 'R14', pr: '2.0-2', file: TIMELINE, what: 'sign-out keeps the rows of the open chat',
    find: ROWS('signOut'), replace: '      case TimelineReset.signOut:\n', tests: [...RESETS, ...TIMELINE_TESTS],
  },
  // PR 2.0-4: notifications — a call removed on a flow's path, or a notification moved across the cache write next to it.
  {
    id: 'N01', pr: '2.0-4', file: `${PART}send.dart`, what: 'a text send does not notify for its optimistic row',
    find: '    _timeline.addRow(tempMessage);\n    if (_replyingToMessage != null) {\n      _replyingToMessage = null;\n    }\n    notifyListeners();\n',
    replace: '    _timeline.addRow(tempMessage);\n    if (_replyingToMessage != null) {\n      _replyingToMessage = null;\n    }\n',
    tests: NOTIFY,
  },
  {
    id: 'N02', pr: '2.0-4', file: ARRIVED, what: 'a message shown (own send settled, inbound, other chat) does not notify',
    find: '    _signals.messageShown(msg.conversationId);\n    changed.raise();\n',
    replace: '    _signals.messageShown(msg.conversationId);\n',
    tests: NOTIFY,
  },
  {
    id: 'N03', pr: '2.0-4', file: ARRIVED, what: 'a shown message: the cache is written BEFORE the notification instead of after',
    find: '    _signals.messageShown(msg.conversationId);\n    changed.raise();\n',
    replace: '    _signals.messageShown(msg.conversationId);\n    _timeline.refreshCacheIfWarm(msg.conversationId, DateTime.now());\n    changed.raise();\n',
    tests: NOTIFY,
  },
  {
    id: 'N04', pr: '2.0-4', file: OBX, what: 'a send settled: the warm cache is written before the sent row is shown and notified',
    find: '      _showSent(_quotedAsLeft(stored));\n',
    replace: '      _updateCacheIfWarm(sent.conversationId);\n      _showSent(_quotedAsLeft(stored));\n',
    tests: NOTIFY,
  },
  {
    id: 'N05', pr: '2.0-4', file: OBX, what: 'a failed send does not notify',
    find: '    if (held) changed.raise();\n    return held;\n',
    replace: '    return held;\n',
    tests: NOTIFY,
  },
  {
    id: 'N06', pr: '2.0-4', file: `${PART}send.dart`, what: 'a video send does not notify for its optimistic row',
    find: '    notifyListeners();\n\n    try {\n      if (videoBytes.length',
    replace: '\n    try {\n      if (videoBytes.length',
    tests: NOTIFY,
  },
  {
    id: 'N07', pr: '2.0-4', file: OBX, what: 'a media upload done (row gets its box url) does not notify',
    find: UPLOAD_DONE_RAISE,
    replace: UPLOAD_DONE_SILENT,
    tests: NOTIFY,
  },
  {
    id: 'N08', pr: '2.0-4', file: TIMELINE, what: 'a message of a chat that is not open is added to the open chat rows',
    find: '    if (msg.conversationId != viewing) return;\n',
    replace: '',
    tests: NOTIFY,
  },
  {
    id: 'N09', pr: '2.0-4', file: `${PART}actions.dart`, what: 'an edit does not notify for its optimistic row',
    find: '    _conversationsProvider?.editSent(original);\n    notifyListeners();\n\n    _editOverBox(',
    replace: '    _conversationsProvider?.editSent(original);\n\n    _editOverBox(',
    tests: NOTIFY,
  },
  {
    id: 'N10', pr: '2.0-4', file: `${PART}actions.dart`, what: 'an edit notifies BEFORE the cache takes the edited row',
    find: '    _updateCacheIfWarm(activeConversationId);\n    _conversationsProvider?.editSent(original);\n    notifyListeners();\n',
    replace: '    _conversationsProvider?.editSent(original);\n    notifyListeners();\n    _updateCacheIfWarm(activeConversationId);\n',
    tests: NOTIFY,
  },
  {
    id: 'N11', pr: '2.0-4', file: ROWS_FILE, what: 'a held box row changed (receipt, read mark, edit settle) does not notify',
    find: '    reEnrichQuotes();\n    changed.raise();\n    return updated;\n',
    replace: '    reEnrichQuotes();\n    return updated;\n',
    tests: NOTIFY,
  },
  {
    id: 'N12', pr: '2.0-4', file: TIMELINE, what: 'a held box row changed is not patched into the chat cache',
    find: '    _patchCached(updated.conversationId, updated.id, (_) => updated);\n',
    replace: '',
    tests: [...NOTIFY, ...TIMELINE_TESTS],
  },
  {
    id: 'N13', pr: '2.0-4', file: ROWS_FILE, what: 'a receipt received moves no row',
    find: '          : row.copyWith(deliveryStatus: to),\n',
    replace: '          : null,\n',
    tests: NOTIFY,
  },
  {
    id: 'N14', pr: '2.0-4', file: ROWS_FILE, what: 'a message deleted locally does not notify',
    find: '    changed.raise();\n    // Reflect deletion in a warm cache;',
    replace: '    // Reflect deletion in a warm cache;',
    tests: NOTIFY,
  },
  {
    id: 'N15', pr: '2.0-4', file: ROWS_FILE, what: 'a message deleted locally: the cache is updated BEFORE the notification',
    find: '    changed.raise();\n    // Reflect deletion in a warm cache; an emptied chat loses its entry\n    // ([Timeline.cacheChat]).\n    _timeline.refreshCacheIfWarm(conversationId, DateTime.now());\n',
    replace: '    // Reflect deletion in a warm cache; an emptied chat loses its entry\n    // ([Timeline.cacheChat]).\n    _timeline.refreshCacheIfWarm(conversationId, DateTime.now());\n    changed.raise();\n',
    tests: NOTIFY,
  },
  {
    id: 'N16', pr: '2.0-4', file: OBX, what: 'deleting a failed unsent row does not notify',
    find: '      wire: wire == null ? null : (senderId: own, wireId: wire),\n    ));\n    changed.raise();\n',
    replace: '      wire: wire == null ? null : (senderId: own, wireId: wire),\n    ));\n',
    tests: NOTIFY,
  },
  {
    id: 'N17', pr: '2.0-4', file: `${PART}history.dart`, what: 'opening a chat does not notify for its installed rows',
    find: '    _chatRows.reEnrichQuotes();\n    notifyListeners();\n    _updateCache(conversationId);\n  }\n',
    replace: '    _chatRows.reEnrichQuotes();\n    _updateCache(conversationId);\n  }\n',
    tests: NOTIFY,
  },
  {
    id: 'N18', pr: '2.0-4', file: `${PART}history.dart`, what: 'opening a chat: the cache is written BEFORE the notification instead of after',
    find: '    _chatRows.reEnrichQuotes();\n    notifyListeners();\n    _updateCache(conversationId);\n  }\n',
    replace: '    _chatRows.reEnrichQuotes();\n    _updateCache(conversationId);\n    notifyListeners();\n  }\n',
    tests: NOTIFY,
  },
  {
    id: 'N19', pr: '2.0-4', file: ROWS_FILE, what: 'rows stored on disk merged into the opened chat do not notify',
    find: '    if (missing.isNotEmpty || read || waitMoved) changed.raise();\n',
    replace: '',
    tests: NOTIFY,
  },

  // ---- PR 2.0-3: order and concurrency ----
  {
    id: 'O01', pr: '2.0-3', file: OBX, what: 'a kick while the pump runs is dropped (the pump does not look once more)',
    find: '      _pumpAgain.add(key);\n      return;\n',
    replace: '      return;\n',
    tests: ORDER,
  },
  {
    id: 'O02', pr: '2.0-3', file: OBX, what: 'a same-account reconnect keeps the send tokens of the wrong sends (drops the box ones a retry needs)',
    find: '              !_boxTempIds.contains(tempId) && !_keptIn.containsKey(tempId),\n',
    replace: '              _boxTempIds.contains(tempId) || _keptIn.containsKey(tempId),\n',
    tests: ORDER,
  },
  {
    id: 'O03', pr: '2.0-3', file: CHAINS_FILE, what: 'a read does not wait for the earlier reads of its sender',
    find: '    final previous = _tails[sender] ?? Future<void>.value();\n',
    replace: '    final previous = Future<void>.value();\n',
    tests: ORDER,
  },
  {
    id: 'O04', pr: '2.0-3', file: OBX, what: 'a finished pump stays registered (no later kick starts a new one)',
    find: '      _pumping.remove(key);\n      _pumpAgain.remove(key);\n    }\n  }',
    replace: '      _pumpAgain.remove(key);\n    }\n  }',
    tests: ORDER,
  },
  // PR 2.3-2: no longer a survivor; the module test holds a pass at its read and kicks again.
  {
    id: 'O05', pr: '2.0-3', file: OBX, what: 'a kick while the pump runs starts a second pump',
    find: '    if (!_pumping.add(key)) {\n      _pumpAgain.add(key);',
    replace: '    if (!_pumping.add(key) && false) {\n      _pumpAgain.add(key);',
    tests: MO,
  },
  {
    id: 'O06', pr: '2.0-3', file: LR_FILE, what: 'a same-account reconnect forgets which box sends are in flight',
    find: ARM('reconnect'), replace: `${ARM('reconnect')}${LR_P}_boxInFlight.clear();\n`,
    tests: ORDER,
  },
  {
    id: 'O07', pr: '2.0-3', file: CHAINS_FILE, what: 'one read chain for every sender (a stuck sender holds all the others)',
    find: '    final previous = _tails[sender] ?? Future<void>.value();\n',
    replace: '    final previous = _tails.values.lastOrNull ?? Future<void>.value();\n',
    tests: ORDER,
  },

  // ---- PR 2.0-5: code no test ran, and two suspected defects pinned ----
  {
    id: 'U01', pr: '2.0-5', file: OBX, what: 'a send that timed out is never retried by itself',
    find: '      if (_isTimeoutError(e)) _scheduleDelayedRetry(tempId);\n', replace: '', tests: UNRUN,
  },
  {
    id: 'U02', pr: '2.0-5', file: OBX, what: 'a second timeout does not replace the first in the retry slot',
    find: '  void _scheduleDelayedRetry(String tempId) {\n    _delayedRetryTimer?.cancel();\n',
    replace: '  void _scheduleDelayedRetry(String tempId) {\n', tests: UNRUN,
  },
  {
    id: 'U03', pr: '2.0-5', file: OBX, what: 'sign-out does not cancel the 4 s retry',
    find: '        _boxMediaBodies.clear();\n        _cancelDelayedRetryIfAny();\n    }\n',
    replace: '        _boxMediaBodies.clear();\n    }\n', tests: UNRUN,
  },
  {
    id: 'U04', pr: '2.0-5', file: OBX, what: 'a fresh connect does not cancel the 4 s retry',
    find: '        _rowsHeld.clear();\n        _cancelDelayedRetryIfAny();\n      case OutboxReset.reconnect:\n',
    replace: '        _rowsHeld.clear();\n      case OutboxReset.reconnect:\n', tests: UNRUN,
  },
  {
    id: 'U05', pr: '2.0-5', file: OBX, what: 'a same-account reconnect does not cancel the 4 s retry',
    find: '        );\n        _cancelDelayedRetryIfAny();\n      case OutboxReset.disconnect:\n',
    replace: '        );\n      case OutboxReset.disconnect:\n', tests: UNRUN,
  },
  {
    id: 'U06', pr: '2.0-5', file: OBX, what: 'a disconnect does not cancel the 4 s retry',
    find: '      case OutboxReset.disconnect:\n        _cancelDelayedRetryIfAny();\n',
    replace: '      case OutboxReset.disconnect:\n        break;\n', tests: UNRUN,
  },
  {
    id: 'U07', pr: '2.0-5', file: OBX, what: 'a Retry tap leaves the 4 s retry armed',
    find: '  Future<void> _retryFailed(String tempId) async {\n    _cancelDelayedRetry(tempId);\n',
    replace: '  Future<void> _retryFailed(String tempId) async {\n', tests: UNRUN,
  },
  {
    id: 'U08', pr: '2.0-5', file: DEVL, what: 'the device-list lookup of a read is ignored (every device live)',
    find: '      return judge(await _source.getVerifiedDeviceList(m.senderId));\n',
    replace: '      await _source.getVerifiedDeviceList(m.senderId);\n      return OriginVerdict.live;\n', tests: [...UNRUN, ...DL_TESTS],
  },
  {
    id: 'U09', pr: '2.0-5', file: DEVL, what: 'a failed device-list lookup reads every device, not device 1 only',
    find: "      if (originDeviceId == 1) {\n        e2eFlowLog('ACCEPT_GATE_LIST_UNAVAILABLE_DEVICE1'",
    replace: "      if (originDeviceId >= 1) {\n        e2eFlowLog('ACCEPT_GATE_LIST_UNAVAILABLE_DEVICE1'", tests: [...UNRUN, ...DL_TESTS],
  },
  {
    id: 'U10', pr: '2.0-5', file: DEVL, what: 'a failed device-list lookup refuses device 1 too',
    find: "      if (originDeviceId == 1) {\n        e2eFlowLog('ACCEPT_GATE_LIST_UNAVAILABLE_DEVICE1'",
    replace: "      if (originDeviceId == 0) {\n        e2eFlowLog('ACCEPT_GATE_LIST_UNAVAILABLE_DEVICE1'", tests: [...UNRUN, ...DL_TESTS],
  },
  {
    id: 'U11', pr: '2.0-5', file: OBX, what: 'a text is kept as an unsent copy BEFORE its link-preview fetch',
    find: '      Map<String, String?>? linkPreview;\n',
    replace:
      '      if (row != null && waitingRecord == null) {\n' +
      '        await _keepBoxUnsent(tempId, owner: sendOwner, conversationId: row.conversationId, createdAt: row.createdAt,\n' +
      '            content: content, messageType: messageType, ttl: null, replyToId: effectiveReplyToId, replyTo: replyTo);\n' +
      '      }\n      Map<String, String?>? linkPreview;\n',
    tests: DEFECTS,
  },
  // F1 of the 0.2.128 device baseline: a peer's receipt for a send kept red
  // (decision 104) promotes it (`_promoteConfirmedUnsent`).
  {
    id: 'F101', pr: 'F1', file: ROWS_FILE, what: 'a receipt for a send kept red is dropped as before (no promotion)',
    find: '      await _outbox.promoteConfirmed(\n',
    replace: '      if (false) await _outbox.promoteConfirmed(\n', tests: RECEIPTS,
  },
  {
    id: 'F102', pr: 'F1', file: OBX, what: 'a send waiting in line is promoted by a receipt too',
    find: '        (EncryptionService.boxUnsentWaits(match.value) &&\n            match.value[KeptSends.triedAt] is! int)) {\n',
    replace: '        false) {\n', tests: RECEIPTS,
  },
  {
    id: 'F103', pr: 'F1', file: OBX, what: 'a promoted send keeps its kept copy (red again after a restart)',
    find: '      _rowsHeld.remove(tempId);\n      await _kept.drop(own, tempId);\n',
    replace: '      _rowsHeld.remove(tempId);\n', tests: RECEIPTS,
  },
  {
    id: 'F104', pr: 'F1', file: TIMELINE, what: "the chat's warm cache keeps the red row of a promoted send",
    find: '    for (final rows in [_rows, ?_cache[sent.conversationId]]) {\n',
    replace: '    for (final rows in [_rows]) {\n', tests: [...RECEIPTS, ...TIMELINE_TESTS],
  },
  {
    id: 'F105', pr: 'F1', file: OBX, what: 'a send that is running (a Retry) is promoted too',
    find: '      ..._runningSends.keys,\n    }) {\n      if (_sendTokenByTempId',
    replace: '    }.where((_) => false)) {\n      if (_sendTokenByTempId', tests: RECEIPTS,
  },
  // F3 of the release-1 drive: a send made before E2E is ready (an offline
  // cold start) is kept on the device before it fails (decision 104).
  {
    id: 'F301', pr: 'F3', file: OBX, what: 'a send made before E2E is ready fails without its kept copy (gone after a restart)',
    find: '      await keep();\n      _markMessageFailed(\n', replace: '      _markMessageFailed(\n',
    tests: [`${T}messaging_provider_no_route_test.dart`],
  },
  // PR 2.1-0: the signed-in account and the calm holds become holders the shell writes (AccountScope, CalmHolds).
  {
    id: 'P01', pr: '2.1-0', file: MP, what: 'a fresh connect keeps the calm holds',
    find: '      _holds.reset(HoldReset.freshConnect);\n', replace: '', tests: HOLDERS,
  },
  {
    id: 'P02', pr: '2.1-0', file: MP, what: 'clearAll keeps the calm holds (a new device life of the same account keeps them)',
    find: '    _holds.reset(HoldReset.signOut);\n', replace: '', tests: HOLDERS,
  },
  { id: 'P03', pr: '2.1-0', file: MP, what: 'a same-account reconnect clears the calm holds', find: RECONNECT_END, replace: inReconnect('_holds.reset(HoldReset.freshConnect);'), tests: HOLDERS },
  {
    id: 'P04', pr: '2.1-0', file: MP, what: 'signing in does not reach the account the shell reads',
    find: '  void setCurrentUserId(int userId) {\n    _account.userId = userId;\n', replace: '  void setCurrentUserId(int userId) {\n', tests: HOLDERS,
  },
  {
    id: 'P05', pr: '2.1-0', file: OBX, what: 'a send stored after another account signed in still shows its row',
    find: '      if (_account.userId != ownUserId) return true;\n      if (await _deletedWhileStored(tempId, localId)) return true;\n',
    replace: '      if (await _deletedWhileStored(tempId, localId)) return true;\n', tests: [`${T}messaging_provider_box_send_test.dart`],
  },
  {
    id: 'P06', pr: '2.1-0', file: ACCOUNT, what: 'a pump goes on after its account signed out',
    find: '  bool isLive(int own) => !_disposed && userId == own;\n',
    replace: '  bool isLive(int own) => !_disposed;\n', tests: [`${T}messaging_provider_box_pump_test.dart`, ...ACCOUNT_TESTS],
  },
  {
    id: 'P07', pr: '2.1-0', file: FRAMES, what: 'a calm hold no longer closes the friend write gate',
    find: '    if (_holds.containsKey(friend)) {\n', replace: '    if (false) {\n', tests: [...HOLDERS, ...FRAMES_TESTS],
  },
  // PR 2.1-1: the timeline's rules (plan §3 "timeline": a reset scope keeps unsaved or deleted ids, a sign-out
  // resets the open chat, a cache aliases the live list, a replace reuses the list, a first-match write changes two rows).
  {
    id: 'T01', pr: '2.1-1', file: TIMELINE, what: 'a fresh connect keeps the unsaved rows',
    find: '        _storedRead = false;\n        _unsaved.clear();\n      case TimelineReset.signOut:',
    replace: '        _storedRead = false;\n      case TimelineReset.signOut:', tests: TIMELINE_TESTS,
  },
  {
    id: 'T02', pr: '2.1-1', file: TIMELINE, what: 'a fresh connect keeps the ids deleted here',
    find: `${ROWS('freshConnect')}        _deleted.clear();\n`, replace: ROWS('freshConnect'), tests: TIMELINE_TESTS,
  },
  {
    id: 'T03', pr: '2.1-1', file: TIMELINE, what: 'sign-out keeps the unsaved rows',
    find: '        _unsaved.clear();\n      case TimelineReset.chatClosed:',
    replace: '      case TimelineReset.chatClosed:', tests: TIMELINE_TESTS,
  },
  {
    id: 'T04', pr: '2.1-1', file: TIMELINE, what: 'sign-out keeps the ids deleted here',
    find: '        _storedRead = false;\n        _deleted.clear();\n        _unsaved.clear();\n      case TimelineReset.chatClosed:',
    replace: '        _storedRead = false;\n        _unsaved.clear();\n      case TimelineReset.chatClosed:', tests: TIMELINE_TESTS,
  },
  {
    id: 'T05', pr: '2.1-1', file: TIMELINE, what: 'sign-out resets the open chat',
    find: ROWS('signOut'), replace: `${ROWS('signOut')}        _openConversationId = -1;\n`, tests: TIMELINE_TESTS,
  },
  {
    id: 'T06', pr: '2.1-1', file: TIMELINE, what: 'leaving the chat keeps it open',
    find: `${ROWS('chatClosed')}        _openConversationId = -1;\n`, replace: ROWS('chatClosed'), tests: TIMELINE_TESTS,
  },
  {
    id: 'T07', pr: '2.1-1', file: TIMELINE, what: 'a merge reuses the list where it made a new one',
    find: '    _rows = [..._rows, ...missing]..sort(_byPlace);\n',
    replace: '    _rows = (_rows..addAll(missing))..sort(_byPlace);\n', tests: TIMELINE_TESTS,
  },
  {
    id: 'T08', pr: '2.1-1', file: TIMELINE, what: 'a cache snapshot aliases the live rows',
    find: '      _cache[conversationId] = filtered;\n',
    replace: '      _cache[conversationId] = _rows;\n', tests: TIMELINE_TESTS,
  },
  {
    id: 'T09', pr: '2.1-1', file: TIMELINE, what: 'a first-match write changes every row it names',
    find: '    final i = _rows.indexWhere(where);\n    if (i == -1) return false;\n    _rows[i] = update(_rows[i]);\n    return true;\n',
    replace:
      '    var hit = false;\n    for (var i = 0; i < _rows.length; i++) {\n      if (!where(_rows[i])) continue;\n' +
      '      _rows[i] = update(_rows[i]);\n      hit = true;\n    }\n    return hit;\n',
    tests: TIMELINE_TESTS,
  },
  {
    id: 'T10', pr: '2.1-1', file: TIMELINE, what: 'our own sent message keeps the optimistic row of its tempId',
    find: '      _rows.removeWhere((m) => m.tempId == msg.tempId);\n', replace: '', tests: TIMELINE_TESTS,
  },
  {
    id: 'T11', pr: '2.1-1', file: TIMELINE, what: 'opening a chat shows a row deleted here',
    find: '            !_deleted.contains(m.id) &&\n', replace: '', tests: TIMELINE_TESTS,
  },
  {
    id: 'T12', pr: '2.1-1', file: TIMELINE, what: 'expiry keeps a cache it emptied',
    find: '      if (list.isEmpty) _cache.remove(cid);\n', replace: '', tests: TIMELINE_TESTS,
  },
  {
    id: 'T13', pr: '2.1-1', file: TIMELINE, what: 'a promoted send leaves the red row in the open rows',
    find: '    for (final rows in [_rows, ?_cache[sent.conversationId]]) {\n',
    replace: '    for (final rows in [?_cache[sent.conversationId]]) {\n', tests: TIMELINE_TESTS,
  },
  {
    id: 'T14', pr: '2.1-1', file: TIMELINE, what: 'a changed row is not put into the unsaved rows',
    find: '    if (_unsaved.containsKey(updated.id)) {\n      _unsaved[updated.id] = updated;\n    }\n', replace: '', tests: TIMELINE_TESTS,
  },
  {
    id: 'T15', pr: '2.1-1', file: TIMELINE, what: "a chat's patch skips its unsaved rows",
    find: '        _unsaved[id] = update(m);\n', replace: '', tests: TIMELINE_TESTS,
  },
  {
    id: 'T16', pr: '2.1-1', file: TIMELINE, what: 'a held row is looked for in the warm cache before the unsaved rows',
    find: '    for (final rows in [_rows, _unsaved.values, ?_cache[conversationId]]) {\n',
    replace: '    for (final rows in [_rows, ?_cache[conversationId], _unsaved.values]) {\n', tests: TIMELINE_TESTS,
  },
  // Plan §2 rule 3: the shell's resets leave the timeline as its table says (a scope swapped at a call site).
  {
    id: 'T17', pr: '2.1-1', file: MP, what: 'sign-out also forgets the chat last opened (clearAll resets as leaving the chat too)',
    find: CLEAR_ALL, replace: `${CLEAR_ALL}    _timeline.reset(TimelineReset.chatClosed);\n`, tests: SHELL_TIMELINE,
  },
  {
    id: 'T18', pr: '2.1-1', file: MP, what: 'a fresh connect resets the timeline as leaving the chat',
    find: FRESH, replace: FRESH.replace('freshConnect', 'chatClosed'), tests: SHELL_TIMELINE,
  },
  {
    id: 'B01', pr: '2.1-2', file: SLOT, what: 'an attach keeps the links attached before',
    find: '    _links = links;\n', replace: '', tests: SLOT_TESTS,
  },
  {
    id: 'B02', pr: '2.1-2', file: SLOT, what: 'a reset drops the sibling clock',
    find: '    _links = const BoxLinks();\n', replace: '    _links = const BoxLinks();\n    _alive = null;\n', tests: SLOT_TESTS,
  },
  {
    id: 'B03', pr: '2.1-2', file: SLOT, what: 'a reset keeps the links',
    find: '    _links = const BoxLinks();\n', replace: '', tests: SLOT_TESTS,
  },
  {
    id: 'B04', pr: '2.1-2', file: SLOT, what: 'an attach that names no sibling clock keeps the old one',
    find: '    _alive = alive;\n', replace: '    _alive = alive ?? _alive;\n', tests: SLOT_TESTS,
  },
  {
    id: 'B05', pr: '2.1-2', file: MP, what: 'clearAll takes the box away (the slot reset on a full reset)',
    find: CLEAR_ALL, replace: `${CLEAR_ALL}    _boxLinks.reset();\n`, tests: SHELL_SLOT,
  },
  {
    id: 'B06', pr: '2.1-2', file: MP, what: 'a fresh connect takes the box away',
    find: FRESH, replace: `${FRESH}      _boxLinks.reset();\n`, tests: SHELL_SLOT,
  },
  {
    id: 'E01', pr: '2.1-2', file: WE_ASK, what: 'a failed request of ours is retired even when the crossing request made us friends',
    find: '    await _start.crossing(userId);\n    final record = friends.contactOf(userId);\n    if (record == null || !record.isBoxRequest(ContactState.pendingOut)) {\n      return;\n    }\n',
    replace: '    await _start.crossing(userId);\n', tests: FIRST_CONTACT,
  },
  {
    id: 'E02', pr: '2.1-2', file: WE_ASK, what: 'a failed request of ours does not wait for the crossing request being taken',
    find: '    await _start.crossing(userId);\n', replace: '', tests: FIRST_CONTACT,
  },
  {
    id: 'E03', pr: '2.1-2', file: BEGINS, what: 'a declined request retires its queue exactly when it holds none',
    find: '    if (link.firstContact.contactOf(userId)?.queues.isNotEmpty ?? false) {', replace: '    if (link.firstContact.contactOf(userId)?.queues.isEmpty ?? true) {', tests: FIRST_CONTACT,
  },
  {
    id: 'E04', pr: '2.1-2', file: DEVL, what: 'the older-app notice never shows for a friend a live device of whom handed no queue',
    find: '    return !_covers(peer);\n', replace: '    return false;\n', tests: RECEIPTS,
  },
  {
    id: 'E05', pr: '2.1-2', file: `${PART}send.dart`, what: 'typing is also named on the account socket (decision 33)',
    find: '  void sendTypingIndicator(int recipientId, int conversationId) =>\n      _sendBoxTyping(recipientId, conversationId);\n',
    replace: "  void sendTypingIndicator(int recipientId, int conversationId) {\n    _sendBoxTyping(recipientId, conversationId);\n    _emit?.call('typing', {'recipientId': recipientId});\n  }\n",
    tests: RECEIPTS,
  },
  {
    id: 'E06', pr: '2.1-2', file: OBX, what: 'an address change re-sends nothing while the friend has a pinned identity',
    find: '  if (sealedFor == null) return (rows: const [], skipped: 0);', replace: '  if (sealedFor != null) return (rows: const [], skipped: 0);', tests: RESEND,
  },
  {
    id: 'E07', pr: '2.1-2', file: 'frontend/lib/screens/privacy_safety_screen.dart', what: 'the receipts row shows with no box session',
    find: 'boxLinks.friends?.onBox ?? false,', replace: 'boxLinks.friends?.onBox ?? true,', tests: PRIVACY_ROW,
  },
  {
    id: 'E08', pr: '2.1-2', file: DEVL, what: 'the box-ready stamp is written only while this device is NOT on the box',
    find: '    if (_box.friends?.onBox ?? false) {\n      _source.markBoxListsReady(',
    replace: '    if (!(_box.friends?.onBox ?? false)) {\n      _source.markBoxListsReady(', tests: [...LISTS, ...DL_TESTS],
  },
  {
    id: 'E09', pr: '2.1-2', file: DEVL, what: 'the session pre-build fetches no bundle',
    find: '        await _source.ensureSession(user, deviceId: device);\n', replace: '', tests: LISTS,
  },
  // PR 2.1-3: the frame sender's rules (plan §3 "FrameSender": a paused device admitted, the session
  // pre-check dropped, the permit skipped, answers not noted, the pause book kept on sign-out), the
  // account view (owner item 19) and the shell's resets and dispose (plan §2 rule 3).
  {
    id: 'S01', pr: '2.1-3', file: FRAMES, what: 'a route is built before this connect looked the lists up',
    find: '      if (peerLookup == null || ownLookup == null) {\n', replace: '      if (false) {\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S02', pr: '2.1-3', file: FRAMES, what: 'a peer list dropped since the lookup reads as one device',
    find: '      final heldPeer = _signal.cachedDeviceList(peer);\n',
    replace: '      final heldPeer = _signal.cachedDeviceList(peer) ?? const VerifiedDeviceList.notEnrolled();\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S03', pr: '2.1-3', file: FRAMES, what: 'this device counts as a sibling of its own',
    find: '          if (d != _signal.ownDeviceId) d,\n', replace: '          d,\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S04', pr: '2.1-3', file: FRAMES, what: 'a live sibling with no self-queue address does not stop the route',
    find: '    if (siblings.length != siblingIds.length) {\n', replace: '    if (false) {\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S05', pr: '2.1-3', file: FRAMES, what: 'one addressed live device covers the peer',
    find: '    _everyLiveAddressed(live, addresses) ||\n', replace: '    live.any(addresses.containsKey) ||\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S06', pr: '2.1-3', file: FRAMES, what: 'a relayed route does not name the devices it addressed',
    find: '    final addressed = peerOnly || everyTarget.length == live.length\n', replace: '    final addressed = true\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S07', pr: '2.1-3', file: FRAMES, what: 'receipts and typing ask for sibling coverage',
    find: '      if (!peerOnly)\n        for (final d in own.liveDeviceIds)', replace: '      if (true)\n        for (final d in own.liveDeviceIds)', tests: FRAMES_TESTS,
  },
  {
    id: 'S08', pr: '2.1-3', file: 'frontend/lib/services/messaging/chat_directory.dart', what: 'the route takes a chat that is not with the peer',
    find: '      .where((c) => conv_helpers.getOtherUserId(c, own) == peer)', replace: '      .where((c) => conv_helpers.getOtherUserId(c, own) != peer)', tests: FRAMES_TESTS,
  },
  {
    id: 'S09', pr: '2.1-3', file: FRAMES, what: 'a paused device is admitted',
    find: '            : admit(peer, t.peerDeviceId))', replace: '            : true)', tests: FRAMES_TESTS,
  },
  {
    id: 'S10', pr: '2.1-3', file: FRAMES, what: "receipts and typing spend a paused device's probe",
    find: '            ? !_pause.isPaused(peer, t.peerDeviceId)\n', replace: '            ? _pause.admit(peer, t.peerDeviceId)\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S11', pr: '2.1-3', file: FRAMES, what: "with every peer device paused a sibling's probe is spent",
    find: '              ? !_pause.isPaused(ownUserId, s.peerDeviceId)\n', replace: '              ? _pause.admit(ownUserId, s.peerDeviceId)\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S12', pr: '2.1-3', file: FRAMES, what: 'the permit is skipped: a closed gate still seals',
    find: '    final permit = permitFor(peer, to: route.targets);\n',
    replace: '    final FriendPermit? permit = FriendPermit.ungated(peer);\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S13', pr: '2.1-3', file: FRAMES, what: 'the session pre-check is dropped',
    find: '      if (await sessionUsable(userId, to.peerDeviceId)) continue;\n', replace: '      continue;\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S14', pr: '2.1-3', file: PORT, what: 'a session with a rebuild pending counts as usable',
    find: '    !signal.needsSessionRebuild(user, deviceId: device) &&\n', replace: '', tests: [...FRAMES_TESTS, ...DL_TESTS],
  },
  {
    id: 'S15', pr: '2.1-3', file: FRAMES, what: 'the sent copies are sealed before the peer frames',
    find: '      for (final to in route.targets) (peer, to, peerJson),\n      for (final to in route.siblings) (ownUserId, to, copyJson),\n',
    replace: '      for (final to in route.siblings) (ownUserId, to, copyJson),\n      for (final to in route.targets) (peer, to, peerJson),\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S16', pr: '2.1-3', file: FRAMES, what: 'a Signal message over one frame is sent anyway',
    find: '      if (frame.signal.length > BoxFrame.maxSignalBytes) {\n        return (\n          frames: frames,\n          failure: SealFailure.tooLong,',
    replace: '      if (false) {\n        return (\n          frames: frames,\n          failure: SealFailure.tooLong,', tests: FRAMES_TESTS,
  },
  {
    id: 'S17', pr: '2.1-3', file: FRAMES, what: 'the answers are not applied to the pause',
    find: '    noteAnswers(peer, frames, answers, peerFrames: peerFrames);\n', replace: '', tests: FRAMES_TESTS,
  },
  {
    id: 'S18', pr: '2.1-3', file: FRAMES, what: "a sibling's answer is noted under the peer",
    find: '      final user = i < peerFrames ? peer : own;\n', replace: '      final user = peer;\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S19', pr: '2.1-3', file: FRAMES, what: 'a delivery that throws fails every frame of the send',
    find: '        ).catchError((Object _) => BoxSendOutcome.failed),\n', replace: '        ),\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S20', pr: '2.1-3', file: FRAMES, what: "an action's peer frames may wake the device",
    find: '    message && toPeer ? null : BoxSendMode.quiet;', replace: '    toPeer ? null : BoxSendMode.quiet;', tests: FRAMES_TESTS,
  },
  {
    id: 'S21', pr: '2.1-3', file: FRAMES, what: "a sibling's frame goes through the friend gate",
    find: '          permit: i < peerFrames ? permit : null,\n', replace: '          permit: permit,\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S22', pr: '2.1-3', file: FRAMES, what: 'a frame taken does not end a pause',
    find: "        if (_pause.resume(user, device)) {\n          e2eFlowLog('BOX_DEVICE_RESUMED', {",
    replace: "        if (false) {\n          e2eFlowLog('BOX_DEVICE_RESUMED', {", tests: FRAMES_TESTS,
  },
  {
    id: 'S23', pr: '2.1-3', file: FRAMES, what: 'a frame heard from a paused device does not end its pause',
    find: '  bool resume(int user, int device) => _pause.resume(user, device);\n',
    replace: '  bool resume(int user, int device) => false;\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S24', pr: '2.1-3', file: FRAMES, what: 'a sign-out keeps the pause',
    find: '      case SendReset.signOut:\n      case SendReset.dispose:\n',
    replace: '      case SendReset.signOut:\n        break;\n      case SendReset.dispose:\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S25', pr: '2.1-3', file: FRAMES, what: 'a fresh connect forgets the pause',
    find: '      case SendReset.freshConnect:\n        break;\n',
    replace: '      case SendReset.freshConnect:\n        _pause.clear();\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S26', pr: '2.1-3', file: MP, what: 'clearAll resets the frame sender as a fresh connect (a full device stays paused)',
    find: '    _frames.reset(SendReset.signOut);\n', replace: '    _frames.reset(SendReset.freshConnect);\n', tests: SHELL_FRAMES,
  },
  {
    id: 'S27', pr: '2.1-3', file: MP, what: 'a fresh connect resets the frame sender as a sign-out (a full device is tried at once)',
    find: '      _frames.reset(SendReset.freshConnect);\n', replace: '      _frames.reset(SendReset.signOut);\n', tests: SHELL_FRAMES,
  },
  {
    id: 'S28', pr: '2.1-3', file: ACCOUNT, what: 'work for an account stays live after the shell is disposed',
    find: '  bool isLive(int own) => !_disposed && userId == own;\n',
    replace: '  bool isLive(int own) => userId == own;\n', tests: ACCOUNT_TESTS,
  },
  {
    id: 'S29', pr: '2.1-3', file: MP, what: "the shell's dispose does not reach the account",
    find: '    _account.dispose();\n', replace: '', tests: DISPOSE,
  },
  {
    id: 'S30', pr: '2.1-3', file: FRAMES, what: 'this device says it relays while a live sibling does not read relays',
    find: '    return alive.allReadRelays([\n      for (final d in list.liveDeviceIds)\n        if (d != self) d,\n    ]);\n',
    replace: '    return true;\n', tests: FRAMES_TESTS,
  },
  {
    id: 'S31', pr: '2.1-3', file: FRAMES, what: 'this device says it relays before its device id is confirmed',
    find: '    if (!_signal.ownDeviceIdConfirmed) return false;\n', replace: '', tests: FRAMES_TESTS,
  },
  // PR 2.2-1: the signal sender.
  {
    id: 'G01', pr: '2.2-1', file: SIG, what: "a drain's confirmations may leave at once (no 2 s floor)",
    find: '      _boxOwedDelayMin + Duration(milliseconds: random.nextInt(span + 1)),\n',
    replace: '      Duration(milliseconds: random.nextInt(span + 1)),\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'G02', pr: '2.2-1', file: SIG, what: 'the owed timer waits for the LATEST batch, not the earliest',
    find: '(next == null || due.isBefore(next))', replace: '(next == null || due.isAfter(next))', tests: SIGNAL_TESTS,
  },
  {
    id: 'G03', pr: '2.2-1', file: SIG, what: 'a second flush of a peer runs beside the first',
    find: '      if (!_boxOwedFlushing.add(peer)) {\n', replace: '      if (!_boxOwedFlushing.add(peer) && false) {\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'G04', pr: '2.2-1', file: SIG, what: 'a flush asked for during a running one is not run again after it',
    find: '        _boxOwedRerun.add(peer);\n', replace: '', tests: SIGNAL_TESTS,
  },
  {
    id: 'G05', pr: '2.2-1', file: SIG, what: 'a confirmation reported read still goes as rcpt d',
    find: 'if (_boxReadReported.contains(_boxWireKey(peer, wire))) {', replace: 'if (false && _boxReadReported.contains(_boxWireKey(peer, wire))) {', tests: SIGNAL_TESTS,
  },
  {
    id: 'G06', pr: '2.2-1', file: SIG, what: 'an own message does not take the waiting confirmations along',
    find: "      _boxOwedDue.removeWhere((k, _) => k.startsWith('$onlyPeer|'));\n", replace: '', tests: SIGNAL_TESTS,
  },
  {
    id: 'G07', pr: '2.2-1', file: SIG, what: 'typing has no 5 s throttle',
    find: '    if (last != null && now.difference(last) < _boxTypingEvery) return;\n', replace: '', tests: SIGNAL_TESTS,
  },
  {
    id: 'G08', pr: '2.2-1', file: SIG, what: 'typing goes with the switch off',
    find: '  void typing(int peer, int conversationId) {\n    if (!receiptsAndTyping()) return;\n',
    replace: '  void typing(int peer, int conversationId) {\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'G09', pr: '2.2-1', file: SIG, what: 'voice on keeps going after the switch is turned off mid-recording',
    find: '      if (!receiptsAndTyping()) {\n        t.cancel();\n', replace: '      if (false) {\n        t.cancel();\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'G10', pr: '2.2-1', file: SIG, what: "a live frame's answer moves the pause (a full answer to typing pauses the device)",
    find: '      if (mode != BoxSendMode.live) {\n', replace: '      if (true) {\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'G11', pr: '2.2-1', file: SIG, what: "a sibling's sent copy owes a confirmation",
    find: '    if (wire == null || own == null || peer == own) return;\n', replace: '    if (wire == null || own == null) return;\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'G12', pr: '2.2-1', file: SIG, what: 'a sign-out keeps the read-report marks',
    find: '        _cancelBoxOwedTimer();\n        _boxReadReported.clear();\n', replace: '        _cancelBoxOwedTimer();\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'G13', pr: '2.2-1', file: SIG, what: "a reconnect drops the owed batch's moment",
    find: '      case SignalReset.reconnect:\n        _typingStatus.clear();\n',
    replace: '      case SignalReset.reconnect:\n        _cancelBoxOwedTimer();\n        _typingStatus.clear();\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'G14', pr: '2.2-1', file: SIG, what: 'the owed timer is armed after dispose',
    find: '    if (_account.disposed) return;\n    DateTime? next;\n', replace: '    DateTime? next;\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'G15', pr: '2.2-1', file: SIG, what: "forgetting friend 2 also forgets friend 22's waiting entries",
    find: "k.startsWith('$friend|')", replace: "k.startsWith('$friend')", tests: SIGNAL_TESTS,
  },
  {
    id: 'G16', pr: '2.2-1', file: MP, what: 'clearAll resets the signal sender as a reconnect (the typing throttle survives)',
    find: '    _signalSender.reset(SignalReset.signOut);\n', replace: '    _signalSender.reset(SignalReset.reconnect);\n', tests: SHELL_SIGNALS,
  },
  {
    id: 'G17', pr: '2.2-1', file: MP, what: 'a fresh connect resets the signal sender as a reconnect',
    find: '      _signalSender.reset(SignalReset.freshConnect);\n', replace: '      _signalSender.reset(SignalReset.reconnect);\n', tests: SHELL_SIGNALS,
  },
  {
    id: 'G18', pr: '2.2-1', file: MP, what: 'a same-account reconnect resets the signal sender as a fresh connect',
    find: '      _signalSender.reset(SignalReset.reconnect);\n', replace: '      _signalSender.reset(SignalReset.freshConnect);\n', tests: SHELL_SIGNALS,
  },
  {
    id: 'G19', pr: '2.2-1', file: SIG, what: "a sign-out keeps the owed batch's moment",
    find: '        _partnerRecordingVoice.clear();\n        _cancelBoxOwedTimer();\n',
    replace: '        _partnerRecordingVoice.clear();\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'G20', pr: '2.2-1', file: SIG, what: 'a read report no device took stays marked (never sent again)',
    find: '      _boxReadReported.remove(_boxWireKey(peer, wire));\n', replace: '      _boxReadReported.contains(_boxWireKey(peer, wire));\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'I01', pr: '2.2-1', file: SIG, what: "a typing frame taken does not notify",
    find: '    }\n    indicatorsChanged.raise();\n  }\n', replace: '    }\n  }\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'I02', pr: '2.2-1', file: SIG, what: "a disconnect clears the peer's typing (the dots stay until a connect today)",
    find: '        // they always did: only the timers stop.\n', replace: '        // they always did: only the timers stop.\n        _typingStatus.clear();\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'I03', pr: '2.2-1', file: SIG, what: "the peer's message leaves the typing dots on",
    find: '      _typingStatus[conversationId] = false;\n    }\n', replace: '    }\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'I04', pr: '2.2-1', file: SIG, what: "voice off leaves the peer's voice expiry running",
    find: '        _boxVoiceTimers.remove(conversationId)?.cancel();\n        if (typing.on) {\n', replace: '        if (typing.on) {\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'I05', pr: '2.2-1', file: SIG, what: "the peer's message notifies a second time (the shell already does)",
    find: '    _boxVoiceTimers.remove(conversationId)?.cancel();\n  }\n',
    replace: '    _boxVoiceTimers.remove(conversationId)?.cancel();\n    indicatorsChanged.raise();\n  }\n', tests: NOTIFY,
  },
  {
    id: 'I08', pr: '2.2-1', file: SIG, what: "the peer's message raises the indicator notice (seen by the module test)",
    find: '    _boxVoiceTimers.remove(conversationId)?.cancel();\n  }\n',
    replace: '    _boxVoiceTimers.remove(conversationId)?.cancel();\n    indicatorsChanged.raise();\n  }\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'G21', pr: '2.2-1', file: MP, what: "the shell does not listen to the signal sender's notice (the typing dots never redraw)",
    find: '  )..indicatorsChanged.listen(notifyListeners);\n', replace: '  );\n', tests: SHELL_SIGNALS,
  },
  {
    id: 'I06', pr: '2.2-1', file: SIG, what: 'the typing expiry does not notify',
    find: '            _typingTimers.remove(conversationId);\n            indicatorsChanged.raise();\n',
    replace: '            _typingTimers.remove(conversationId);\n', tests: SIGNAL_TESTS,
  },
  {
    id: 'I07', pr: '2.2-1', file: SIG, what: "a reconnect keeps the peer's typing dots",
    find: '      case SignalReset.reconnect:\n        _typingStatus.clear();\n', replace: '      case SignalReset.reconnect:\n', tests: SIGNAL_TESTS,
  },
  // PR 2.2-2: the retry ladder and the action sender.
  {
    id: 'L01', pr: '2.2-2', file: LADDER, what: 'the first retry waits 60 s, not 30 s',
    find: '  Duration(seconds: 30),\n', replace: '  Duration(seconds: 60),\n', tests: LADDER_TESTS,
  },
  {
    id: 'L02', pr: '2.2-2', file: LADDER, what: 'past the last step the wait starts again at 30 s',
    find: '            : _retryDelays.length - 1];', replace: '            : 0];', tests: LADDER_TESTS,
  },
  {
    id: 'L03', pr: '2.2-2', file: LADDER, what: 'owed frames are retried for 31 days',
    find: 'Duration _retryLife = Duration(days: 30);', replace: 'Duration _retryLife = Duration(days: 31);', tests: LADDER_TESTS,
  },
  {
    id: 'L04', pr: '2.2-2', file: LADDER, what: 'owed frames survive another account signing in',
    find: '    if (retry.owner != _account.userId) {\n', replace: '    if (false) {\n', tests: LADDER_TESTS,
  },
  {
    id: 'L05', pr: '2.2-2', file: LADDER, what: 'a retry goes to every peer device, owed or not',
    find: 'if (toFriend || retry.peerDevices.contains(t.peerDeviceId)) t,', replace: 't,', tests: LADDER_TESTS,
  },
  {
    id: 'L06', pr: '2.2-2', file: LADDER, what: 'a device that refuses a retry is owed nothing more',
    find: '(answers[i].takenOrFull ? got : left).add((', replace: 'got.add((', tests: LADDER_TESTS,
  },
  {
    id: 'L07', pr: '2.2-2', file: LADDER, what: 'a retry runs beside one in flight',
    find: '    return retry.running ??= _run(', replace: '    return retry.running = _run(', tests: ACTION_TESTS,
  },
  {
    id: 'L08', pr: '2.2-2', file: LADDER, what: "a sign-out forgets the owed frames but not their timers (a stale timer fires on the next entry)",
    find: '        for (final retry in _retries.values) {\n          retry.timer?.cancel();\n        }\n', replace: '', tests: LADDER_TESTS,
  },
  {
    id: 'L09', pr: '2.2-2', file: LADDER, what: "a message's owed peer frame is retried quietly, as an action",
    find: '      message: retry.message,\n', replace: '      message: false,\n', tests: LADDER_TESTS,
  },
  {
    id: 'L10', pr: '2.2-2', file: LADDER, what: 'a fresh connect forgets the owed frames',
    find: '      case SendReset.freshConnect:\n        break;\n      case SendReset.signOut:\n      case SendReset.dispose:\n        for (final retry',
    replace: '      case SendReset.freshConnect:\n      case SendReset.signOut:\n      case SendReset.dispose:\n        for (final retry', tests: LADDER_TESTS,
  },
  {
    id: 'L11', pr: '2.2-2', file: MP, what: 'the shell resets the ladder as a sign-out on a fresh connect',
    find: '      _owed.reset(SendReset.freshConnect);\n', replace: '      _owed.reset(SendReset.signOut);\n', tests: SHELL_OWED,
  },
  {
    id: 'R-OW', pr: '2.2-2', file: MP, what: 'clearAll does not reset the ladder (owed frames outlive a sign-out)',
    find: '    _owed.reset(SendReset.signOut);\n', replace: '', tests: SHELL_OWED,
  },
  {
    id: 'A02', pr: '2.2-2', file: ACT, what: 'the first sibling that refused is owed as a peer device',
    find: '(i < route.targets.length ? owedPeers : owedSiblings)', replace: '(i <= route.targets.length ? owedPeers : owedSiblings)', tests: ACTION_TESTS,
  },
  {
    id: 'A03', pr: '2.2-2', file: ACT, what: "a sibling's copy does not name the peer",
    find: '    final copyJson = build(to: peer);\n', replace: '    final copyJson = build();\n', tests: ACTION_TESTS,
  },
  {
    id: 'A04', pr: '2.2-2', file: ACT, what: "every peer device paused: the siblings' copies are sealed and sent anyway",
    find: "    if (route.targets.isEmpty) {\n      failed('peers_full');\n      return ActionDelivery.failed;\n    }\n", replace: '', tests: ACTION_TESTS,
  },
  {
    id: 'A05', pr: '2.2-2', file: ACT, what: 'a failure reported after dispose throws',
    find: '    if (!_failures.isClosed) _failures.add(failure);\n', replace: '    _failures.add(failure);\n', tests: ACTION_TESTS,
  },
  {
    id: 'A07', pr: '2.2-2', file: CHATS, what: "a chat's peer is read as the own account",
    find: 'c == null ? null : conv_helpers.getOtherUserId(c, own);', replace: 'c == null ? null : own;', tests: ACTION_TESTS,
  },
  {
    id: 'A09', pr: '2.2-2', file: MP, what: 'clearAll resets the action sender as a dispose (the chat screen hears no more failures)',
    find: '    _owed.reset(SendReset.signOut);\n', replace: '    _owed.reset(SendReset.signOut);\n    _actions.dispose();\n', tests: SHELL_OWED,
  },
  // F5 (#365): a frame that went out without an answer may be stored; a box
  // action stands on it, and every other reader treats it as not taken.
  {
    id: 'F501', pr: 'F5', file: SESSION, what: 'a frame whose answer never came reads as refused',
    find: '    BoxUnknown() => BoxSendOutcome.unknown,\n', replace: '    BoxUnknown() => BoxSendOutcome.failed,\n', tests: SESSION_TESTS,
  },
  {
    id: 'F502', pr: 'F5', file: SESSION, what: 'a send with no connection (nothing emitted) reads as unanswered',
    find: '    BoxUnknown(reason: BoxUnknownReason.offline) ||\n', replace: '', tests: SESSION_TESTS,
  },
  {
    id: 'F503', pr: 'F5', file: LADDER, what: 'an action no device answered is undone (F5 back)',
    find: '      if (answers.contains(BoxSendOutcome.taken) ||\n          answers.contains(BoxSendOutcome.unknown)) {\n', replace: '      if (answers.contains(BoxSendOutcome.taken)) {\n', tests: ACTION_TESTS,
  },
  {
    id: 'F504', pr: 'F5', file: LADDER, what: 'the same, seen through the shell: an edit reverted and reported',
    find: '      if (answers.contains(BoxSendOutcome.taken) ||\n          answers.contains(BoxSendOutcome.unknown)) {\n', replace: '      if (answers.contains(BoxSendOutcome.taken)) {\n', tests: SHELL_UNANSWERED,
  },
  {
    id: 'F505', pr: 'F5', file: LADDER, what: 'an action stands only when EVERY frame went unanswered',
    find: '      if (answers.contains(BoxSendOutcome.taken) ||\n          answers.contains(BoxSendOutcome.unknown)) {\n', replace: '      if (answers.contains(BoxSendOutcome.taken) ||\n          answers.every((a) => a == BoxSendOutcome.unknown)) {\n', tests: ACTION_TESTS,
  },
  {
    id: 'F506', pr: 'F5', file: ACT, what: 'a device whose answer never came is not owed the action',
    find: '      if (answers[i].takenOrFull) continue;\n      // `FrameSender.seal`', replace: '      if (answers[i] != BoxSendOutcome.failed) continue;\n      // `FrameSender.seal`', tests: ACTION_TESTS,
  },
  {
    id: 'F507', pr: 'F5', file: LADDER, what: 'a retry whose answer never came stops owing that device',
    find: '(answers[i].takenOrFull ? got : left).add((', replace: '(answers[i] == BoxSendOutcome.failed ? left : got).add((', tests: LADDER_TESTS,
  },
  // #368 (decision 170): a pin, an edit and a reaction wait on the device for the line.
  ...[
    ['KA01', LADDER, 'an action is not kept on the device before its first frame', '    _retries[action.key] = retry;\n    await _write(retry);\n', '    _retries[action.key] = retry;\n', ACTION_TESTS],
    ['KA02', LADDER, 'what an earlier start left is not read at a box ready', '    loadKept().then((_) {\n', '    Future<void>.value().then((_) {\n', ACTION_TESTS],
    ['KA03', ACT, 'two pins of two messages wait side by side', '    final key = pin\n        ? _pinKey(conversationId)\n        : _actionKey', '    final key = pin && false\n        ? _pinKey(conversationId)\n        : _actionKey', ACTION_TESTS],
    ['KA04', LADDER, 'an action that went stays on the device', '      _kept?.drop(retry.owner, action).ignore();\n', '', ACTION_TESTS],
    ['KA05', ACT, 'nobody is told that it waits', '        if (!action.replaced) {\n', '        if (false) {\n', ACTION_TESTS],
    ['KA06', LADDER, 'a refusal undoes an action though an earlier one waits', ' && !action.stood) {', ') {', ACTION_TESTS],
    ['KA07', LADDER, 'before the friend has it, it goes only to the devices known at the tap', '    final toFriend = action != null && !action.reached;\n', '    final toFriend = action != null && !action.out;\n', ACTION_TESTS],
    ['KA08', LADDER, 'the device is not asked before a kept action goes again', '      if (!fresh && !await _asOnDevice(key, retry)) return;\n', '', ACTION_TESTS],
    ['KA09', ACT, 'taken back in silence though a frame may have left', '        waiting.out ||\n', '', ACTION_TESTS],
    ['KA10', ACT, 'taken back in silence though a second device of ours is to hear of it', '        (_box.outbox?.siblingAddresses().isNotEmpty ?? true) ||\n', '', ACTION_TESTS],
    ['KA11', ACT, 'a reaction taken off names only the emoji shown here', '? {...may.whereType<String>(), if (may.every((e) => e == null)) emoji}', '? {emoji}', ACTION_TESTS],
    ['KA12', KEPT, 'an entry looks like a waiting message to the reader of the drawer', "    'c': conversationId,\n", "    'c': conversationId,\n    'w': key,\n    'type': 'text',\n    'content': '',\n    'q': 1,\n", ACTION_TESTS],
    ['KA13', KEPT, 'an action outlives its message', '      final int seconds => Duration(seconds: seconds),\n', '      final int _ => _life,\n', ACTION_TESTS],
    ['KA14', ACT, 'an edit of a deleted message still goes', '    for (final type in [E2eEnvelope.typeEdit, E2eEnvelope.typeReact]) {\n', '    for (final type in [E2eEnvelope.typeReact]) {\n', ACTION_TESTS],
    ['KA15', ACT, 'the pin of a message deleted here does not go: the friend keeps the one before it', '    for (final type in [E2eEnvelope.typeEdit, E2eEnvelope.typeReact]) {\n', '    _owed.drop(_pinKey(conversationId));\n    for (final type in [E2eEnvelope.typeEdit, E2eEnvelope.typeReact]) {\n', ACTION_TESTS],
    ['KA16', ACT, 'an action on its way lies on the device again after its chat was cleared', '    if (target == null) return _owed.dropChat(conversationId);\n', '    if (target == null) return;\n', SHELL_KEPT],
    ['KA17', MP, 'the row of an action whose app ended early never shows it', '    onRead: _showKept,\n', '', SHELL_KEPT],
    ['KA18', `${PART}box_actions.dart`, 'an older reaction comes back over the newer one', '        if (sent) return tapped(row) ?? row;\n', '        if (sent) return row.copyWith(reactions: reactorSet(row.reactions, own, after));\n', SHELL_KEPT],
    ['KA19', `${PART}box_actions.dart`, 'an edit taken back leaves the mark of an edit', '            clearEditedAt: editedAt == null,\n', '', SHELL_KEPT],
    ['KA20', KEPT, 'a look and the drop it decides let a newer write between them', '    final turn = _last.then((_) => run());\n', '    final turn = run();\n', ACTION_TESTS],
    ['KA21', KEPT, 'a write that stood in the queue lands after a sign-out swept', '      if (!still()) return;\n', '', ACTION_TESTS],
    ['KA22', LADDER, 'the second envelope of an older action goes after a newer one', '      if (n > 0 && gone()) return;\n', '', ACTION_TESTS],
    ['KA23', MP, 'the shell keeps nothing on the device', '    kept: KeptActions(\n      rows: _signal,\n      open: () => _encryptionProvider!.encryptionService.contentKv,\n    ),\n', '', SHELL_KEPT],
    ['KA24', MP, 'a message deleted here leaves what waits on it', '    onDeleted: (chat, wire) => _actions.forget(chat, wire).ignore(),\n', '', SHELL_KEPT],
    ['KA25', LADDER, 'without a connection it is sealed and handed over all the same', '    if (!_onBox) return;\n', '', ACTION_TESTS],
    ['KA26', KEPT, 'after a restart a device that has it gets it again', '        ..reached = reached\n', '', ACTION_TESTS],
    ['KA27', `${PART}box_actions.dart`, 'a refused reaction takes the newer one off the row', '        return row.reactionTimes[own] != at.millisecondsSinceEpoch\n', '        return false\n', SHELL_KEPT],
    ['KA28', ROWS_FILE, 'a chat cleared leaves what is on its way', '      _onDeleted?.call(chat, null);\n', '', SHELL_KEPT],
    ['KA29', FS_KEPT, 'an action for a friend whose key waits for a yes waits too, instead of being undone', '    if (_holds.containsKey(peer)) return SealFailure.calmHeld.name;\n', '', ACTION_TESTS],
    ['KA31', LADDER, 'what was dropped while the lists were looked up is sealed and sent', '    if (gone()) return;\n    final toFriend', '    final toFriend', ACTION_TESTS],
    ['KA32', FS_KEPT, 'a look at the way spends the probe of a full device', '    final admit = look ? _pause.wouldAdmit : _pause.admit;\n', '    final admit = _pause.admit;\n', ACTION_TESTS],
    ['KA33', ROWS_FILE, 'an older reaction that comes late wins', '  if (last != null && time < last) return null;\n', '', ['test/services/messaging/chat_rows_test.dart']],
    ['KA34', 'frontend/lib/services/messaging/stored_records.dart', 'a restart forgets when a reaction was made', "        'reactedAt': {\n", "        'reactedAtt': {\n", SHELL_KEPT],
    ['KA35', ACT, 'the action is kept only once the lists are there', '    await _owed.oweKept(action);\n    final never = await _frames.neverGoes(peer, outbox, addresses);\n', '    final never = await _frames.neverGoes(peer, outbox, addresses);\n    await _owed.oweKept(action);\n', ACTION_TESTS],
    ['KA36', `${PART}box_actions.dart`, 'a reaction shown already does not reach its record', '        if (sent) return tapped(row) ?? row;\n', '        if (sent) return tapped(row);\n', T_BOX_ACTIONS],
    ['KA37', ROWS_FILE, 'a newer "off" leaves the reaction of the other device of that person', '  final off = before == emoji || (last != null && time > last);\n', '  final off = before == emoji;\n', ['test/services/messaging/chat_rows_test.dart']],
    ['KA38', ROWS_FILE, 'a tap that changes nothing leaves no time: an older one that comes late wins', '  if (after == before && time == last) return null;\n', '  if (after == before) return null;\n', ['test/services/messaging/chat_rows_test.dart']],
    ['KA39', `${PART}box_actions.dart`, 'an edit taken back while the lists were looked up comes back on the own row', '    if (delivery == ActionDelivery.gone) {\n      _conversationsProvider?.editSettled(original, tryAgain: false);\n      return;\n    }\n', '', SHELL_KEPT],
    ['KA40', ROWS_FILE, 'our own other device may set a time that lies ahead (decision 13)', '    final at = sentAt == null || sentAt.isAfter(receivedAt)\n', '    final at = sentAt == null || (sentAt.isAfter(receivedAt) && actor != _account.userId)\n', ['test/services/messaging/chat_rows_test.dart']],
    ['KA41', `${PART}box_actions.dart`, 'our next tap may be older than the one the message has', '    final at = now.millisecondsSinceEpoch > last\n', '    final at = now.millisecondsSinceEpoch > 0\n', SHELL_KEPT],
    ['KA42', KEPT, 'two of a kind refused one after the other: the first one comes back', '    final older? when older.refused || !older.out => older.undone,\n', '', SHELL_KEPT],
    ['KA43', ACT, 'the copy of an action that waited does not name the peer', '      copyJsons: [for (final e in emojis) build(e, to: peer)],\n', '      copyJsons: [for (final e in emojis) build(e)],\n', T_BOX_ACTIONS],
    ['KA44', KEPT, 'a tap whose time lies ahead throws other waiting actions away', '        final held = (await _read(own))[action.name];\n        action.onDevice', '        for (final e in (await _read(own)).values) {\n          if (e.isOver(action.at)) await _rows.dropBoxUnsent(own, e.name);\n        }\n        final held = (await _read(own))[action.name];\n        action.onDevice', ACTION_TESTS],
    ['KA45', `${PART}box_actions.dart`, 'a pin whose chat was cleared keeps the banner', '      if (convs.getConversationById(conversationId)?.pinnedMessageId ==\n          messageId) {\n', '      if (false) {\n', SHELL_KEPT],
    ['KA46', KEPT, 'the drawer is read before the records are open: the own row never shows the action', '  bool get recordsOpen => _rows.recordsOpen;\n', '  bool get recordsOpen => true;\n', SHELL_KEPT],
    ['KA47', LADDER, 'a drawer that was not read yet counts as read', '    if (_kept?.recordsOpen == false) return Future.value();\n', '    if (_kept?.recordsOpen == false) {\n      _loaded = (own, Future.value());\n      return Future.value();\n    }\n', ACTION_TESTS],
    ['KA48', `${PART}send.dart`, 'the lists are there at the second look: what waits is not told', '    _owed.kick();\n', '', SHELL_KEPT],
    ['KA49', LADDER, 'a kick during a running try is forgotten', '        retry.again = true;\n', '', ACTION_TESTS],
    ['KA50', LADDER, 'each list looked up asks a device again that refused', '      if (!line && !retry.early) continue;\n', '', ACTION_TESTS],
    ['KA51', `${PART}box_actions.dart`, 'a waiting pin ends with the timer of its message', '      on: true,\n    );\n    if (delivery', '      on: true,\n      endsAt: target.expiresAt,\n    );\n    if (delivery', SHELL_KEPT],
    ['KA52', ACT, 'the notice on a message with a timer promises that it goes', '                : BoxActionFailure.waitsWhileThere,\n', '                : BoxActionFailure.waits,\n', ACTION_TESTS],
    ['KA53', LADDER, 'the count of failed tries stays after the box is back', '      retry.attempts = 0;\n', '', LADDER_TESTS],
    ['KA54', LADDER, 'refused right after an unanswered try: undone though the friend may have it', '        if (left) retry.refused = false;\n', '', ACTION_TESTS],
    ['KA55', LADDER, 'a message frame owed while the kept actions are read goes again at once', '        if (value.action == null || here.contains(key)) continue;\n', '        if (here.contains(key)) continue;\n', SHELL_KEPT],
    ['KA56', SR_FILE, 'a read does not hear of a write that ran when it began', '    final written = {..._writing};\n', '    final written = <(int?, int), MessageModel>{};\n', SR],
    ['KA57', SR_FILE, 'a read does not hear of what is written until it ends', '      written[key] = decrypted;\n', '      if (written.containsKey(key)) written[key] = decrypted;\n', SR],
    ['KA58', SR_FILE, 'what is written stays for ever: a later change starts from it', '      if (identical(_writing[key], decrypted)) _writing.remove(key);\n', '', SR],
    ['KA59', SR_FILE, "a row is another account's of the same id", '    final own = _account.userId;\n    final written', '    final own = _writing.keys.firstOrNull?.$1;\n    final written', SR],
    ['KA60', ROWS_FILE, 'the chat is read while its row changes: the old row stands, and is written back', '      for (final row in rows.map(latest))\n', '      for (final row in rows)\n', SHELL_KEPT],
    ['KA61', ROWS_FILE, 'a row looked up while it changes is the old one', '      return latest(row);\n', '      return row;\n', CR_TESTS],
    ['KA62', ROWS_FILE, 'a reply that changes while its quote is cleared is written back as it was', '            (stored == null ? null : latest(stored));\n', '            stored;\n', CR_TESTS],
    ['KA63', ROWS_FILE, 'the chat list takes a line that changed while it was read', '      final row = latest(stored);\n', '      final row = stored;\n', [...CR_TESTS, ...SHELL_KEPT]],
    ['KA30', LADDER, 'our other devices get no copy of an action that waited', '    final toOurs = action != null && action.siblings == null;\n', '    final toOurs = action != null && action.siblings == null && action.peer < 0;\n', T_BOX_ACTIONS],
  ].map(([id, file, what, find, replace, tests]) => ({ id, pr: '#368', file, what, find, replace, tests })),
  {
    id: 'F508', pr: 'F5', file: OBX, what: 'a message frame whose answer never came is not owed',
    find: '        if (answers[i].takenOrFull) continue;\n', replace: '        if (answers[i] != BoxSendOutcome.failed) continue;\n', tests: SEND_TESTS,
  },
  {
    id: 'F509', pr: 'F5', file: ALIVE, what: "a sibling's alive whose answer never came counts as sent",
    find: '          if (outcome.takenOrFull) await alive.aliveSent(device);\n', replace: "          if (outcome.name != 'failed') await alive.aliveSent(device);\n", tests: ALIVE_TESTS,
  },
  {
    id: 'F510', pr: 'F5', file: CU_FILE, what: 'a catch-up answer whose pointer went unanswered is not answered again',
    find: '      if (!outcome.takenOrFull) state.forgetAnswer(device);\n', replace: '      if (outcome == BoxSendOutcome.failed) state.forgetAnswer(device);\n', tests: SYNC_TESTS,
  },
  {
    id: 'F511', pr: 'F5', file: CU_FILE, what: 'a catch-up request whose answer never came counts as asked',
    find: '        case BoxSendOutcome.taken:\n          e2eFlowLog(\'BOX_SYNC_ASKED\'', replace: '        case BoxSendOutcome.unknown:\n        case BoxSendOutcome.taken:\n          e2eFlowLog(\'BOX_SYNC_ASKED\'', tests: SYNC_TESTS,
  },
  {
    id: 'F512', pr: 'F5', file: FRAMES, what: 'an answer that never came ends a pause',
    find: '    switch (answer) {\n      case BoxSendOutcome.taken:\n', replace: '    switch (answer) {\n      case BoxSendOutcome.unknown:\n      case BoxSendOutcome.taken:\n', tests: FRAMES_TESTS,
  },
  // F5 follow-up (E19n, program §10 row 9 and E19m's delete residual).
  {
    id: 'F521', pr: 'F5b', file: `${BOX}box_session_connection.dart`, what: 'the session does not say the box turned ready again',
    find: '          onEachReady?.call();\n', replace: '', tests: SESSION_TESTS,
  },
  {
    id: 'F522', pr: 'F5b', file: CP, what: 'a box ready is not wired to the re-send',
    find: '              messaging.resendOwedFrames();\n', replace: '', tests: CP_BOX_TESTS,
  },
  {
    id: 'F523', pr: 'F5b', file: MP, what: 'the re-send at box ready sends nothing',
    find: '  void resendOwedFrames() => _owed.retryNow();\n', replace: '  void resendOwedFrames() {}\n', tests: ACTIONS_TESTS,
  },
  {
    id: 'F525', pr: 'F5b', file: `${PART}box_actions.dart`, what: 'a delete only our own devices took deletes its box file',
    find: DELETE_FILE, replace: '    final removal = delivery.stands\n', tests: SEND_TESTS,
  },
  {
    id: 'F526', pr: 'F5b', file: `${PART}box_actions.dart`, what: 'a delete a device took keeps its box file',
    find: DELETE_FILE, replace: '    final removal = delivery == ActionDelivery.unconfirmed\n', tests: SEND_TESTS,
  },
  {
    id: 'F527', pr: 'F5b', file: ACT, what: 'a frame only our sibling took reads as the peer took it',
    find: PEER_TOOK, replace: '        answers.contains(BoxSendOutcome.taken)\n', tests: ACTION_TESTS,
  },
  {
    id: 'F528', pr: 'F5b', file: ACT, what: 'the same, seen through a delete: its box file deleted though no friend device took it',
    find: PEER_TOOK, replace: '        answers.contains(BoxSendOutcome.taken)\n', tests: SEND_TESTS,
  },
  // The delete-only undo (E19o, program §2.1 item 30).
  {
    id: 'F531', pr: 'F5c', file: ACT, what: 'a delete no device answered stands again (E19o undone)',
    find: '        : answers.contains(BoxSendOutcome.taken)\n', replace: '        : answers.any((a) => a == BoxSendOutcome.taken || a == BoxSendOutcome.unknown)\n', tests: ACTION_TESTS,
  },
  {
    id: 'F532', pr: 'F5c', file: ACT, what: 'the same, seen through the shell: the delete done, not reported, re-sent',
    find: '        : answers.contains(BoxSendOutcome.taken)\n', replace: '        : answers.any((a) => a == BoxSendOutcome.taken || a == BoxSendOutcome.unknown)\n', tests: SHELL_UNANSWERED,
  },
  {
    id: 'F533', pr: 'F5c', file: ACT, what: 'a delete only our sibling took is undone too',
    find: '        : answers.contains(BoxSendOutcome.taken)\n', replace: '        : false\n', tests: ACTION_TESTS,
  },
  {
    id: 'F534', pr: 'F5c', file: ACT, what: 'a failed delete still owes its frames to the devices that did not answer',
    find: '    if (delivery == ActionDelivery.failed) return delivery;\n', replace: '    if (delivery == ActionDelivery.failed && type != E2eEnvelope.typeDelete) {\n      return delivery;\n    }\n', tests: ACTION_TESTS,
  },
  // PR 2.2-3: the profile sync (release-2 design §4).
  {
    id: 'Q01', pr: '2.2-3', file: PROF, what: 'a device that took the photo frame is sent it again on the next pass',
    find: '    if (_sent.contains(key)) return true;\n', replace: '', tests: PROFILE_TESTS,
  },
  {
    id: 'Q02', pr: '2.2-3', file: PROF, what: 'a photo frame the box refused is marked sent (never owed again)',
    find: '      if (outcome != BoxSendOutcome.taken) return false;\n      _sent.add(key);\n',
    replace: '      _sent.add(key);\n      if (outcome != BoxSendOutcome.taken) return false;\n', tests: PROFILE_TESTS,
  },
  {
    id: 'Q03', pr: '2.2-3', file: PROF, what: 'a paused device is sealed a photo frame',
    find: "      if (_frames.isPaused(user, device)) {\n        skipped('paused');\n        return false;\n      }\n", replace: '', tests: PROFILE_TESTS,
  },
  {
    id: 'Q04', pr: '2.2-3', file: PROF, what: "a photo frame's answer is not noted (a full queue pauses nothing)",
    find: '      _frames.noteAnswer(user, device, outcome);\n', replace: '', tests: PROFILE_TESTS,
  },
  {
    id: 'Q05', pr: '2.2-3', file: PROF, what: 'the 14-day give-up reversed: an old reference is sent, a new one let go',
    find: 'DateTime.now().difference(made) > _owedFor', replace: 'DateTime.now().difference(made) < _owedFor', tests: PROFILE_TESTS,
  },
  {
    id: 'Q06', pr: '2.2-3', file: PROF, what: 'a change landing during an announce asks for no second pass',
    find: '      _announceAgain = true;\n      return;\n', replace: '      return;\n', tests: PROFILE_TESTS,
  },
  {
    id: 'Q07', pr: '2.2-3', file: PROF, what: 'a sync asked during a sync asks for no second pass',
    find: '      _syncAgain = true;\n      return;\n', replace: '      return;\n', tests: PROFILE_TESTS,
  },
  {
    id: 'Q08', pr: '2.2-3', file: PROF, what: 'the missing files are looked for on every pass',
    find: '      _filesChecked = true;\n', replace: '', tests: PROFILE_TESTS,
  },
  {
    id: 'Q09', pr: '2.2-3', file: PROF, what: 'the reset keeps which devices took the photo frame',
    find: '        _sent.clear();\n', replace: '', tests: PROFILE_TESTS,
  },
  {
    id: 'Q10', pr: '2.2-3', file: PROF, what: 'this device itself is counted as a sibling to tell (the debt never clears)',
    find: '        if (device == mine.self) continue;\n', replace: '', tests: PROFILE_TESTS,
  },
  {
    id: 'Q11', pr: '2.2-3', file: PROF, what: 'a photo frame is stored loud, not quiet',
    find: '        mode: BoxSendMode.quiet,\n', replace: '        mode: null,\n', tests: PROFILE_TESTS,
  },
  {
    id: 'Q12', pr: '2.2-3', file: PROF, what: "a sibling's photo frame is sealed as a friend's (under a permit), a friend's as a sibling's",
    find: '          ? (frame: await _sealOwn(device, json), permit: null)\n          : await _sealFriend(user, device, to, json);\n',
    replace: '          ? await _sealFriend(user, device, to, json)\n          : (frame: await _sealOwn(device, json), permit: null);\n', tests: PROFILE_TESTS,
  },
  {
    id: 'Q13', pr: '2.2-3', file: PROF, what: 'a photo set announces only when it failed',
    find: '    final outcome = await photos.setOwn(jpeg);\n    if (outcome == ProfilePhotoOutcome.done)',
    replace: '    final outcome = await photos.setOwn(jpeg);\n    if (outcome != ProfilePhotoOutcome.done)', tests: PROFILE_TESTS,
  },
  {
    id: 'Q14', pr: '2.2-3', file: PROF, what: "a refresh before a request fails its caller when the refresh throws",
    find: `    try {\n${PROF_REFRESH}    } on Object {\n      // The old reference rides.\n    }\n`,
    replace: PROF_REFRESH, tests: PROFILE_TESTS,
  },
  {
    id: 'Q15', pr: '2.2-3', file: PROF, what: 'the reset keeps the missing files looked for',
    find: '        _filesChecked = false;\n', replace: '', tests: PROFILE_TESTS,
  },
  {
    id: 'Q16', pr: '2.2-3', file: PROF, what: 'a photo made again before a request is not announced',
    find: PROF_REFRESH, replace: '      await photos.refreshIfDue();\n', tests: PROFILE_TESTS,
  },
  {
    id: 'Q17', pr: '2.2-3', file: PROF, what: 'a removal of the photo is announced to nobody',
    find: '    final outcome = await photos.clearOwn();\n    if (outcome == ProfilePhotoOutcome.done) unawaited(_announce());\n',
    replace: '    final outcome = await photos.clearOwn();\n', tests: PROFILE_TESTS,
  },
  {
    id: 'Q18', pr: '2.2-3', file: PROF, what: 'a sync runs while E2E is not ready (the weekly upload included)',
    find: PROF_GUARD, replace: PROF_GUARD.replace('!_signal.isE2EReady || ', ''), tests: PROFILE_TESTS,
  },
  {
    id: 'Q19', pr: '2.2-3', file: PROF, what: 'a sync runs after the shell is gone',
    find: PROF_GUARD, replace: PROF_GUARD.replace(' || _account.disposed', ''), tests: PROFILE_TESTS,
  },
  {
    id: 'R-Q1', pr: '2.2-3', file: MP, what: 'a fresh connect does not reset the profile sync',
    find: '      _profile.reset(ProfileReset.freshConnect);\n', replace: '', tests: SHELL_PROFILE,
  },
  {
    id: 'R-Q2', pr: '2.2-3', file: MP, what: 'clearAll does not reset the profile sync',
    find: '    _profile.reset(ProfileReset.signOut);\n', replace: '', tests: SHELL_PROFILE,
  },
  { id: 'R-Q3', pr: '2.2-3', file: MP, what: 'a same-account reconnect resets the profile sync', find: RECONNECT_END, replace: inReconnect('_profile.reset(ProfileReset.freshConnect);'), tests: SHELL_PROFILE },
  {
    id: 'Q20', pr: '2.2-3', file: PROF, what: "Q10 through the shell's own ownLiveDevices: this device itself counted as a sibling to tell",
    find: '        if (device == mine.self) continue;\n', replace: '', tests: SHELL_PROFILE,
  },
  {
    id: 'Q21', pr: '2.2-3', file: PROF, what: "Q12 through the shell's own seals: a sibling's frame sealed as a friend's, a friend's as a sibling's",
    find: '          ? (frame: await _sealOwn(device, json), permit: null)\n          : await _sealFriend(user, device, to, json);\n',
    replace: '          ? await _sealFriend(user, device, to, json)\n          : (frame: await _sealOwn(device, json), permit: null);\n', tests: SHELL_PROFILE,
  },
  {
    id: 'R-Q4', pr: '2.2-3', file: MP, what: 'the profile sync gets a frame sender of its own (a pause the messages set is not seen)',
    find: '          box: _boxLinks,\n          frames: _frames,\n          sealOwn: _seals.own,\n',
    replace: '          box: _boxLinks,\n          frames: FrameSender(\n            account: _account,\n            signal: _signal,\n            chats: _chats,\n            holds: _calmHolds,\n            box: _boxLinks,\n            lists: _lists,\n          ),\n          sealOwn: _seals.own,\n',
    tests: SHELL_PROFILE,
  },
  // The reset-call-site PR (program §2.1 item 32): the four calls the shell
  // makes from onDisconnect and dispose, each DELETED (a swap would still
  // call it). X01 has two cells; X05 and X06 take one each.
  {
    id: 'X01', pr: 'reset-tests', file: MP, what: 'a disconnect does not stop the signal sender (its typing and voice timers run on)',
    find: '    _signalSender.reset(SignalReset.disconnect);\n', replace: '', tests: SHELL_RESET_CALLS,
  },
  {
    id: 'X02', pr: 'reset-tests', file: MP, what: 'a dispose does not stop the signal sender (its owed-confirmation timer stays pending)',
    find: '    _signalSender.reset(SignalReset.dispose);\n', replace: '', tests: SHELL_RESET_CALLS,
  },
  {
    id: 'X03', pr: 'reset-tests', file: MP, what: 'a dispose does not clear the retry ladder (its retry timers stay pending)',
    find: '    _owed.reset(SendReset.dispose);\n', replace: '', tests: SHELL_RESET_CALLS,
  },
  {
    id: 'X04', pr: 'reset-tests', file: MP, what: 'a dispose does not reset the action sender (the failure stream stays open)',
    find: '    _actions.dispose();\n', replace: '', tests: SHELL_RESET_CALLS,
  },
  {
    id: 'X05', pr: 'reset-tests', file: SIG, what: "a disconnect stops only the voice timers (the peer's typing expiry runs on)",
    find: DISCONNECT_TIMERS, replace: '        _cancelBoxVoiceTimers();\n', tests: SHELL_RESET_CALLS,
  },
  {
    id: 'X06', pr: 'reset-tests', file: SIG, what: "a disconnect stops only the typing timers (the peer's voice expiry runs on)",
    find: DISCONNECT_TIMERS, replace: DISCONNECT_TIMERS.replace('        _cancelBoxVoiceTimers();\n', ''), tests: SHELL_RESET_CALLS,
  },
  // PR 2.3-1: the record writer and reader. No fault named them before
  // (release-3 design §2); C01-C06 are the design's, C07-C10 the PR's.
  {
    id: 'C01', pr: '2.3-1', file: SR_FILE, what: 'a message sent from here does not name this device as its writer',
    find: '      if (writtenHere && _signal.isWired)\n        PlaintextRecordCodec.writtenHereKey: _signal.ownDeviceId,\n',
    replace: '', tests: SR,
  },
  {
    id: 'C02', pr: '2.3-1', file: SR_FILE, what: 'a message sent from here does not keep the identity it was sealed for',
    find: '      if (writtenHere && sealedFor != null)\n        PlaintextRecordCodec.sealedForKey: sealedFor,\n',
    replace: '', tests: SR,
  },
  {
    id: 'C03', pr: '2.3-1', file: SR_FILE, what: "a peer's delivered message is stored with a tick",
    find: '          (decrypted.senderId == _account.userId &&\n              decrypted.deliveryStatus == MessageDeliveryStatus.delivered))\n',
    replace: '          decrypted.deliveryStatus == MessageDeliveryStatus.delivered)\n', tests: SR,
  },
  {
    id: 'C04', pr: '2.3-1', file: SR_FILE, what: 'a record holding nothing that can be shown is read back as a row',
    find: '    return _hasUsableDecryptedContent(row) ? row : null;\n', replace: '    return row;\n', tests: SR,
  },
  {
    id: 'C05', pr: '2.3-1', file: SR_FILE, what: 'a row holding a label is stored',
    find: '    if (decrypted.content == kDecryptionFailedLabel ||\n        decrypted.content == kEncryptionNotInitializedLabel) {\n      return;\n    }\n',
    replace: '', tests: SR,
  },
  {
    id: 'C06', pr: '2.3-1', file: SR_FILE, what: 'a message without a wire id is keyed under an empty one',
    find: '      wireId == null ? null : (senderId: senderId, wireId: wireId);\n',
    replace: "      (senderId: senderId, wireId: wireId ?? '');\n", tests: SR,
  },
  {
    id: 'C07', pr: '2.3-1', file: SR_FILE, what: "a sibling's sent copy names this device as its writer",
    find: '      if (writtenHere && _signal.isWired)\n',
    replace: '      if (_signal.isWired)\n', tests: SR,
  },
  {
    id: 'C08', pr: '2.3-1', file: SR_FILE, what: 'a started countdown is not stored (a restart shows it unstarted)',
    find: '      if (ttl != null && expiresAt != null)\n        _boxCountdownFromKey:\n            expiresAt.toUtc().millisecondsSinceEpoch - ttl * 1000,\n',
    replace: '', tests: SR,
  },
  {
    id: 'C09', pr: '2.3-1', file: SR_FILE, what: 'a received disappearing message not shown yet gets no 1-day destruction stamp',
    find: '    if (msg.expiresAt != null || msg.disappearAfterSeconds == null) {\n      return msg.expiresAt;\n    }\n',
    replace: '    return msg.expiresAt;\n', tests: SR,
  },
  {
    id: 'C10', pr: '2.3-1', file: SR_FILE, what: "a stored message loses its quote",
    find: "      if (decrypted.replyTo != null) 'replyTo': decrypted.replyTo!.toJson(),\n",
    replace: '', tests: SR,
  },
  // The second two-axis review of 2.3-1: proof gaps on merged code, closed
  // by tests only (no app code changed).
  {
    id: 'C11', pr: '2.3-1b', file: SR_FILE, what: 'a message sent from here names the ACCOUNT as its writer, not this device',
    find: '        PlaintextRecordCodec.writtenHereKey: _signal.ownDeviceId,\n',
    replace: '        PlaintextRecordCodec.writtenHereKey: _account.userId,\n', tests: SR,
  },
  {
    id: 'C12', pr: '2.3-1b', file: SR_FILE, what: "a stored message loses its link preview's address",
    find: "      if (decrypted.linkPreviewUrl != null)\n        'linkPreviewUrl': decrypted.linkPreviewUrl!,\n",
    replace: '', tests: SR,
  },
  {
    id: 'C13', pr: '2.3-1b', file: SR_FILE, what: 'the thumbnail is stored on web and dropped off web (the platform check inverted)',
    find: '    final thumb = kIsWeb\n        ? null\n        : LinkPreviewThumb.validated(decrypted.linkPreviewImage);\n',
    replace: '    final thumb = kIsWeb\n        ? LinkPreviewThumb.validated(decrypted.linkPreviewImage)\n        : null;\n', tests: SR,
  },
  {
    id: 'C14', pr: '2.3-1b', file: SR_FILE, what: 'a stored 30-day timer is dropped on read (upper bound exclusive)',
    find: '            storedTtl <= kDisappearingMaxSeconds\n',
    replace: '            storedTtl < kDisappearingMaxSeconds\n', tests: SR,
  },
  {
    id: 'C15', pr: '2.3-1b', file: SR_FILE, what: 'a stored 5-second timer is dropped on read (lower bound exclusive)',
    find: '            storedTtl >= kDisappearingMinSeconds &&\n',
    replace: '            storedTtl > kDisappearingMinSeconds &&\n', tests: SR,
  },

  // ---- PR 2.3-2: the outbox (release-3 design §3, pr-2.3-2/brief.md) ----
  ...RESET_CELLS,
  {
    id: 'LR32', pr: '2.3-2', file: LR_FILE, what: 'a disconnect clears the in-flight set',
    find: ARM('disconnect'), replace: `${ARM('disconnect')}${LR_P}_boxInFlight.clear();\n`, tests: MO,
  },
  {
    id: 'LR33', pr: '2.3-2', file: LR_FILE, what: 'sign-out starts the send numbers again',
    find: ARM('signOut'), replace: `${ARM('signOut')}${LR_P}_boxSendSeq = 0;\n`, tests: MO,
  },
  {
    id: 'K02', pr: '2.3-2', file: OBX, what: 'the 4 s retry notifies only when its row is still shown',
    find: '      if (tid != null) _retrySendInPlace(tid);\n      changed.raise();\n',
    replace: '      if (tid != null) _retrySendInPlace(tid);\n      if (_timeline.rowWhere((m) => m.tempId == tid) != null) {\n        changed.raise();\n      }\n',
    tests: MO,
  },
  // PR 2.3-2 commit 2b (the two-axis review of commits 1-2): the design's K
  // ids that repeat an older id's fault, proven on the module test alone;
  // the K-to-id map is in pr-2.3-2/brief.md §5.
  {
    id: 'K01', pr: '2.3-2', file: OBX, what: 'a second timeout leaves the first in the retry slot (it fires at its own 4 s)',
    find: '  void _scheduleDelayedRetry(String tempId) {\n    _delayedRetryTimer?.cancel();\n',
    replace: '  void _scheduleDelayedRetry(String tempId) {\n', tests: MO,
  },
  {
    id: 'K03', pr: '2.3-2', file: OBX, what: 'a second send of one row while the first runs is sealed too',
    find: "    if (!_emittedSendTempIds.add(tempId)) {\n      e2eFlowLog('SEND_DUPLICATE_BLOCKED', {",
    replace: "    if (!_emittedSendTempIds.add(tempId) && false) {\n      e2eFlowLog('SEND_DUPLICATE_BLOCKED', {",
    tests: MO,
  },
  {
    id: 'K05', pr: '2.3-2', file: LR_FILE, what: 'a same-account reconnect clears the in-flight set',
    find: ARM('reconnect'), replace: `${ARM('reconnect')}${LR_P}_boxInFlight.clear();\n`, tests: MO,
  },
  {
    id: 'K08', pr: '2.3-2', file: OBX, what: 'an unproven sent record drops its kept copy',
    find: '      if (await _rows.recordExists(localId) == true) {\n        // A peer device took it and our copy is stored',
    replace: '      if (true || await _rows.recordExists(localId) == true) {\n        // A peer device took it and our copy is stored',
    tests: MO,
  },
  {
    id: 'K14', pr: '2.3-2', file: LR_FILE, what: 'a same-account reconnect drops every wire id (a Retry of a box send gets a new one)',
    find: LR_KEEP_BOXED, replace: `${LR_P}_sendTokenByTempId.clear();\n`, tests: MO,
  },
  {
    id: 'K15', pr: '2.3-2', file: OBX, what: 'a kick during a pass is dropped (the pump does not look once more)',
    find: '      _pumpAgain.add(key);\n      return;\n', replace: '      return;\n', tests: MO,
  },
  {
    id: 'K17', pr: '2.3-2', file: OBX, what: 'an upload done (the row gets its box url) does not notify',
    find: UPLOAD_DONE_RAISE, replace: UPLOAD_DONE_SILENT, tests: MO,
  },
  {
    id: 'K18', pr: '2.3-2', file: OBX, what: 'a receipt promotes a send waiting in line',
    find: '        (EncryptionService.boxUnsentWaits(match.value) &&\n            match.value[KeptSends.triedAt] is! int)) {\n',
    replace: '        false) {\n', tests: MO,
  },
  {
    id: 'K21', pr: '2.3-2', file: OBX, what: "our own message shown leaves the friend's typing dots",
    find: '    _signalSender.messageShown(sent.conversationId);\n', replace: '', tests: SO,
  },
  {
    id: 'K27', pr: '2.3-2', file: OBX, what: 'a message shown in the chat does not notify (the own sent row appears silently)',
    find: '    _signalSender.messageShown(sent.conversationId);\n    changed.raise();\n',
    replace: '    _signalSender.messageShown(sent.conversationId);\n', tests: NOTIFY,
  },
  {
    id: 'K28', pr: '2.3-2', file: OBX, what: "a sent row rewrites its chat's warm cache while another chat is on screen (from that chat's rows: the cache goes)",
    find: '    if (sent.conversationId == viewing) {\n      _updateCacheIfWarm(sent.conversationId);\n',
    replace: '    if (true) {\n      _updateCacheIfWarm(sent.conversationId);\n',
    tests: MO,
  },
  {
    id: 'K29', pr: '2.3-2', file: OBX, what: "a sent row in the chat on screen leaves that chat's warm cache without it",
    find: '    if (sent.conversationId == viewing) {\n      _updateCacheIfWarm(sent.conversationId);\n    }\n',
    replace: '    if (sent.conversationId == viewing) {}\n', tests: MO,
  },
  {
    id: 'K10', pr: '2.3-2', file: OBX, what: 'the pump claims a row the person withdrew after it read its record',
    find: '  bool _claimWaiter(String tempId) {\n    if (_userDeletedTempIds.contains(tempId) ||\n',
    replace: '  bool _claimWaiter(String tempId) {\n    if (\n', tests: MO,
  },
  {
    id: 'K11', pr: '2.3-2', file: OBX, what: 'withdrawing an unsent row does not mark it deleted (a pump that read it seals it)',
    find: '    for (final tempId in tempIds) {\n      _userDeletedTempIds.add(tempId);\n',
    replace: '    for (final tempId in tempIds) {\n', tests: MO,
  },
  {
    id: 'K12', pr: '2.3-2', file: OBX, what: 'a failed send notifies only when its row is shown',
    find: '    if (!told) changed.raise();\n',
    replace: '',
    tests: MO,
  },
  {
    id: 'K13', pr: '2.3-2', file: OBX, what: 'the waiting flip of a row not shown notifies',
    find: '    if (held) changed.raise();\n    return held;\n',
    replace: '    changed.raise();\n    return held;\n',
    tests: MO,
  },
  {
    id: 'K16', pr: '2.3-2', file: OBX, what: 'an attachment the device has no room for is not held for its retry (a Retry cannot upload it)',
    find: '    if (!_hasEntry(tempId)) _boxMediaBodies[tempId] = held.ciphertext;\n', replace: '', tests: MO,
  },
  {
    id: 'K19', pr: '2.3-2', file: OBX, what: 'an ended friendship keeps its re-send mark',
    find: '    if (own == null) return;\n    _boxResendDue.remove(friend);\n', replace: '    if (own == null) return;\n', tests: MO,
  },
  {
    id: 'K20', pr: '2.3-2', file: OBX, what: 'an owed chat timer is never paid off (sent at every pass)',
    find: '    if (!_timerOwed.remove((own, friend))) return;\n',
    replace: '    if (!_timerOwed.contains((own, friend))) return;\n', tests: MO,
  },
  {
    id: 'K23', pr: '2.3-2', file: OBX, what: 'a chat opened while its send runs shows the send failed',
    find: '        status: _isRunning(tempId)\n            ? MessageDeliveryStatus.sending\n            : MessageDeliveryStatus.failed,\n',
    replace: '        status: MessageDeliveryStatus.failed,\n', tests: MO,
  },
  {
    id: 'K24', pr: '2.3-2', file: OBX, what: "a chat opened drops a running send's kept copy",
    find: '        !_boxInFlight.contains(tempId) &&\n        sentWires.contains(',
    replace: '        sentWires.contains(', tests: MO,
  },
  {
    id: 'K26', pr: '2.3-2', file: TIMELINE, what: 'every row shown before its local id gets the same id',
    find: '  int nextRowId() => -++_rowIds;\n', replace: '  int nextRowId() => -(_rowIds + 1);\n', tests: SO,
  },
  {
    // Post-merge review of 2.3-2 (program §2.1 item 41): K26 kills a counter
    // that never moves, not a second counter. Here the rows brought back from
    // their kept copies number themselves apart from the send sites, which
    // start again at -1 in a fresh provider (release-3 design §3, K26's line).
    id: 'K30', pr: '2.3-2', file: OBX, what: 'rows brought back from kept copies count apart from the send sites',
    find: '        id: _timeline.nextRowId(),\n        status: _isRunning(tempId)\n',
    replace: '        id: -_keptIn.length,\n        status: _isRunning(tempId)\n',
    tests: SEND_TESTS,
  },
  {
    id: 'D02', pr: '2.3-2', file: OBX, what: 'a blocked duplicate send leaves no SEND_DUPLICATE_BLOCKED in the diagnostics',
    find: "      e2eFlowLog('SEND_DUPLICATE_BLOCKED', {\n", replace: "      e2eFlowLog('SEND_DUPLICATE', {\n", tests: MO,
  },
  {
    id: 'D09', pr: '2.3-2', file: OBX, what: 'a sent row is shown before its record is stored',
    find: '      final stored = await _storeSent(sent, sealedFor: sealedFor);\n',
    replace: '      _showSent(sent);\n      final stored = await _storeSent(sent, sealedFor: sealedFor);\n',
    tests: MO,
  },
  // The shell's calls into the outbox, one per reset site (delete and swap).
  { id: 'KR1', pr: '2.3-2', file: MP, what: 'a fresh connect does not reset the outbox', find: '      _outbox.reset(OutboxReset.freshConnect);\n', replace: '', tests: UNRUN },
  {
    id: 'KR2', pr: '2.3-2', file: MP, what: 'a fresh connect resets the outbox as a sign-out',
    find: '      _outbox.reset(OutboxReset.freshConnect);\n', replace: '      _outbox.reset(OutboxReset.signOut);\n', tests: RESETS,
  },
  {
    id: 'KR12', pr: '2.3-2', file: MP, what: 'a fresh connect resets the outbox as a reconnect',
    find: '      _outbox.reset(OutboxReset.freshConnect);\n', replace: '      _outbox.reset(OutboxReset.reconnect);\n', tests: SO,
  },
  {
    id: 'KR3', pr: '2.3-2', file: MP, what: 'a same-account reconnect does not reset the outbox',
    find: RECONNECT_END, replace: RECONNECT_END.replace('      _outbox.reset(OutboxReset.reconnect);\n', ''), tests: [...UNRUN, ...SEND_TESTS],
  },
  {
    id: 'KR4', pr: '2.3-2', file: MP, what: 'a same-account reconnect resets the outbox as a fresh connect',
    find: RECONNECT_END, replace: RECONNECT_END.replace('OutboxReset.reconnect', 'OutboxReset.freshConnect'), tests: SEND_TESTS,
  },
  {
    id: 'KR13', pr: '2.3-2', file: MP, what: 'a same-account reconnect resets the outbox as a disconnect',
    find: RECONNECT_END, replace: RECONNECT_END.replace('OutboxReset.reconnect', 'OutboxReset.disconnect'), tests: SEND_TESTS,
  },
  {
    id: 'KR5', pr: '2.3-2', file: MP, what: 'a disconnect does not reset the outbox',
    find: '  void onDisconnect() {\n    _outbox.reset(OutboxReset.disconnect);\n', replace: '  void onDisconnect() {\n', tests: UNRUN,
  },
  {
    id: 'KR6', pr: '2.3-2', file: MP, what: 'a disconnect resets the outbox as a reconnect',
    find: '  void onDisconnect() {\n    _outbox.reset(OutboxReset.disconnect);\n',
    replace: '  void onDisconnect() {\n    _outbox.reset(OutboxReset.reconnect);\n', tests: SO,
  },
  {
    id: 'KR7', pr: '2.3-2', file: MP, what: 'sign-out does not reset the outbox',
    find: '    _outbox.reset(OutboxReset.signOut);\n    _owed.reset(SendReset.signOut);\n',
    replace: '    _owed.reset(SendReset.signOut);\n', tests: [...UNRUN, ...RESETS],
  },
  {
    id: 'KR8', pr: '2.3-2', file: MP, what: 'sign-out resets the outbox as a fresh connect',
    find: '    _outbox.reset(OutboxReset.signOut);\n    _owed.reset(SendReset.signOut);\n',
    replace: '    _outbox.reset(OutboxReset.freshConnect);\n    _owed.reset(SendReset.signOut);\n', tests: RESETS,
  },
  {
    id: 'KR9', pr: '2.3-2', file: MP, what: 'sign-out resets the outbox after the account is forgotten (its kept copies stay)',
    find: '    _outbox.reset(OutboxReset.signOut);\n    _owed.reset(SendReset.signOut);\n    _frames.reset(SendReset.signOut);\n    _catchUp.reset();\n    _account.userId = null;\n',
    replace: '    _owed.reset(SendReset.signOut);\n    _frames.reset(SendReset.signOut);\n    _catchUp.reset();\n    _account.userId = null;\n    _outbox.reset(OutboxReset.signOut);\n',
    tests: RESETS,
  },
  {
    id: 'KR10', pr: '2.3-2', file: MP, what: 'dispose does not reset the outbox (its 4 s retry outlives the shell)',
    find: '    onDisconnect();\n    _signalSender.reset(SignalReset.dispose);\n', replace: '    _signalSender.reset(SignalReset.dispose);\n', tests: SO,
  },
  {
    id: 'KR11', pr: '2.3-2', file: MP, what: "the shell does not listen to the outbox's notice",
    find: '    files: UnsentFiles.device(),\n  )..changed.listen(notifyListeners);\n',
    replace: '    files: UnsentFiles.device(),\n  );\n', tests: NOTIFY,
  },
  {
    id: 'F541', pr: '#379', file: RR, what: 'the reset enrol is sent when the rebind connect returns (socket.io flushes it at transport connect), before socketReady',
    find: '        _owedResetEnrolment = (\n          userId: userId,\n          deviceId: deviceId,\n          version: version,\n        );\n',
    replace: '        _owedResetEnrolment = (\n          userId: userId,\n          deviceId: deviceId,\n          version: version,\n        );\n        _sendOwedResetEnrolment();\n',
    tests: RR_TESTS,
  },
  {
    id: 'F542', pr: '#379', file: RR, what: 'the owed reset enrol is not spent when sent, so a second ready sends it again',
    find: '    _owedResetEnrolment = null;\n    if (owed.userId != _currentUserId) return;\n',
    replace: '    if (owed.userId != _currentUserId) return;\n', tests: RR_TESTS,
  },
  {
    id: 'F543', pr: '#379', file: RR, what: 'a lost socket is treated as a refusal: the pending DAK an accepted enrol may own is cleared',
    find: "        if (error != 'timeout' && error != 'socket_lost') {\n",
    replace: "        if (error != 'timeout') {\n", tests: RR_TESTS,
  },
  // The kept copies of a purged chat (#380): they go with clear chat, unfriend,
  // block and goodbye.
  {
    id: 'Y01', pr: '380', file: ROWS_FILE, what: 'the chat purge leaves the chat\'s kept sends',
    find: '    firePurge(_outbox.dropKeptOfChats(targets));\n', replace: '',
    tests: KEPT_PURGE,
  },
  {
    id: 'Y02', pr: '380', file: OBX, what: 'the drop of one chat\'s kept sends takes every chat\'s',
    find: '      final entries = await _kept.of(own, conversationId);\n      if (own != _account.userId) continue;\n',
    replace: '      await _kept.clear(own);\n      final entries = await _kept.of(own, conversationId);\n      if (own != _account.userId) continue;\n',
    tests: [...KEPT_PURGE, ...MO],
  },
  {
    id: 'Y03', pr: '380', file: OBX, what: 'a purged chat\'s kept send is not marked deleted: a pump that read it first still sends it',
    find: '      _userDeletedTempIds.add(tempId);\n      _cancelDelayedRetry(tempId);\n      _sendNeverGoes',
    replace: '      _cancelDelayedRetry(tempId);\n      _sendNeverGoes',
    tests: [...KEPT_PURGE, ...MO],
  },
  {
    id: 'Y05', pr: '380', file: OBX, what: 'a send whose chat was purged while it ran still writes its kept copy',
    find: '        owner != _account.userId ||\n        _userDeletedTempIds.contains(tempId)) {\n',
    replace: '        owner != _account.userId) {\n',
    tests: KEPT_PURGE,
  },
  {
    id: 'Y06', pr: '380', file: OBX, what: "the drop does not look in a purged chat's warm cache",
    // The rows held in RAM cover it since #479: both looks go.
    find: '    for (final MapEntry(:key, :value) in _rowsHeld.entries) {\n      if (conversationIds.contains(value.conversationId)) gone.add(key);\n    }\n    for (final m in [\n      ..._timeline.rows,\n      for (final c in conversationIds) ..._timeline.cached(c),\n',
    replace: '    for (final m in [\n      ..._timeline.rows,\n',
    tests: [...KEPT_PURGE, ...MO],
  },
  {
    id: 'Y07', pr: '380', file: OBX, what: 'the drop does not consult the sends running now',
    // As Y06: the rows held in RAM cover it.
    find: '    for (final MapEntry(:key, :value) in _runningSends.entries) {\n      if (conversationIds.contains(value.chat)) gone.add(key);\n    }\n    for (final MapEntry(:key, :value) in _promoting.entries) {\n      if (conversationIds.contains(value)) gone.add(key);\n    }\n    for (final MapEntry(:key, :value) in _rowsHeld.entries) {\n      if (conversationIds.contains(value.conversationId)) gone.add(key);\n    }\n',
    replace: '    for (final MapEntry(:key, :value) in _promoting.entries) {\n      if (conversationIds.contains(value)) gone.add(key);\n    }\n',
    tests: KEPT_PURGE,
  },
  {
    id: 'Y08', pr: '380', file: OBX, what: "the shell's attachment send is not noted when its row is added",
    find: '  void sendStarted(String tempId, int conversationId) =>\n      _noteRunningSend(tempId, conversationId);\n',
    replace: '  void sendStarted(String tempId, int conversationId) {}\n',
    tests: KEPT_PURGE,
  },
  {
    id: 'Y09', pr: '380', file: OBX, what: 'a fresh connect forgets the sends running now',
    find: '        _sendNeverGoes.clear();\n        _sendTokenByTempId.clear();\n',
    replace: '        _runningSends.clear();\n        _sendNeverGoes.clear();\n        _sendTokenByTempId.clear();\n',
    tests: MO,
  },
  {
    id: 'Y04', pr: '380', file: OBX, what: 'a purged chat\'s attachment stays in the outbox\'s memory',
    find: '      _boxMediaBodies.remove(tempId);\n      _confirmedMeanwhile.remove(tempId);\n',
    replace: '      _confirmedMeanwhile.remove(tempId);\n',
    tests: MO,
  },
  // PR 2.4-0: the read chains.
  {
    id: 'NC1', pr: '2.4-0', file: `${BOX}box_inbox.dart`, what: 'the inbox starts a read while the one before it runs',
    find: '    _reads = _reads\n        .then((_) async {', replace: '    _reads = Future<void>.value()\n        .then((_) async {', tests: INBOX_TESTS,
  },
  {
    id: 'NC2', pr: '2.4-0', file: SIBLING_READER, what: "a relayed message does not wait for the friend's running read",
    find: '    return _chains.run(\n      user,\n      () => _readRelayed(', replace: '    return Future<bool>.sync(\n      () => _readRelayed(', tests: CHAINS,
  },
  {
    id: 'NC3', pr: '2.4-0', file: BEGINS, what: "a kept request is opened beside that account's running read",
    find: 'await _chains.run(\n          userId,\n          () => _keys.decrypt(', replace: 'await Future<String>.sync(\n          () => _keys.decrypt(', tests: CHAINS,
  },
  {
    id: 'NC4', pr: '2.4-0', file: INBOUND, what: "our own devices' deliveries are read side by side",
    find: '      return _chains.run(own, () => _consumeSibling(entry, signal));\n',
    replace: '      return _consumeSibling(entry, signal);\n', tests: CHAINS,
  },
  {
    id: 'NC5', pr: '2.4-0', file: INBOUND, what: "a friend's read also waits for our own devices' (the reversed nesting)",
    find: '      () => _consumeFriend(\n        msg,\n        entry.receivedAt,\n        controlOnly: conversationId == null,\n        peer: peer,\n      ),\n',
    replace: '      () => _chains.run(\n        own!,\n        () => _consumeFriend(\n          msg,\n          entry.receivedAt,\n          controlOnly: conversationId == null,\n          peer: peer,\n        ),\n      ),\n', tests: ORDER,
  },
  {
    id: 'NC6', pr: '2.4-0', file: SIBLING_READER, what: "a relayed message is queued behind our own devices' reads, its own among them (it never ends)",
    find: '    return _chains.run(\n      user,\n      () => _readRelayed(', replace: '    return _chains.run(\n      msg.senderId,\n      () => _readRelayed(', tests: CHAINS,
  },
  {
    id: 'NC7', pr: '2.4-0', file: BEGINS, what: "a kept request is queued behind our own devices' reads, the copy opening it among them (it never ends)",
    find: 'await _chains.run(\n          userId,\n          () => _keys.decrypt(', replace: 'await _chains.run(\n          _account.userId!,\n          () => _keys.decrypt(', tests: CHAINS,
  },
  {
    id: 'NC8', pr: '2.4-0', file: BEGINS, what: 'a crossing request is noted one await late (a send of ours failing meanwhile retires its queue)',
    find: '    final done = Completer<void>();\n    _crossings[user] = done.future;\n',
    replace: '    final done = Completer<void>();\n    await null;\n    _crossings[user] = done.future;\n', tests: FIRST_CONTACT,
  },
  {
    id: 'NC9', pr: '2.4-0', file: INBOUND, what: "a friend's read waits for a read of our own devices still running",
    find: '      () => _consumeFriend(\n        msg,\n        entry.receivedAt,\n        controlOnly: conversationId == null,\n        peer: peer,\n      ),\n',
    replace: '      () async {\n        await _chains.run(own!, () async {});\n        return _consumeFriend(\n          msg,\n          entry.receivedAt,\n          controlOnly: conversationId == null,\n          peer: peer,\n        );\n      },\n', tests: CHAINS,
  },
  // PR 2.4-0: a fresh connect. The app runs `clearAll` right before it, so in
  // the app each of these lines clears what is already clear.
  cell('RC01', 'a fresh connect keeps the failed device-list lookup and its retry', '', '      _lists.reset(ListReset.freshConnect);', '      _chatRows.reset(RowsReset.freshConnect);\n'),
  { id: 'RC02', pr: '2.4-0', file: MP, what: 'a fresh connect keeps which old views of our list were answered', find: '      _lists.reset(ListReset.freshConnect);\n', replace: '      _lists.reset(ListReset.reconnect);\n', tests: READ_RESETS },
  cell('RC03', 'a fresh connect keeps the seen marks written', '', '      _chatRows.reset(RowsReset.freshConnect);', '      _failed'),
  // One call resets both sets since the reader's first move (2.4-4): RC04 and RC12 are the two places that call
  // it, RC05 and RC13 the two sets it clears.
  cell('RC04', 'a fresh connect keeps who was told of the lost identity, and who was asked to re-key', '', '      _failed.reset();', '      // Fresh'),
  { id: 'RC05', pr: '2.4-0', file: FAILED, what: 'who was asked to re-key is kept across a fresh connect and a sign-out', find: '    _asked.clear();\n', replace: '', tests: READ_RESETS },
  cell('RC06', 'a fresh connect keeps the pings played', 'redelivery stays silent.)\n', '      _alerts.reset(AlertReset.freshConnect);', '      // Local ids'),
  cell('RC07', 'a fresh connect keeps the marks of held frames', '', '      _holds.reset(HoldReset.freshConnect);', '      _profile'),
  // PR 2.4-0: a sign-out.
  { id: 'RC11', pr: '2.4-0', file: ALERTS_FILE, what: 'a sign-out keeps the ping animation', find: '      case AlertReset.signOut:\n        _pingShowing = false;\n', replace: '      case AlertReset.signOut:\n        break;\n', tests: READ_RESETS },
  cell('RC12', 'a sign-out keeps who was told of the lost identity, and who was asked to re-key', '', '    _failed.reset();', '    _alerts.reset(AlertReset.signOut);\n'),
  { id: 'RC13', pr: '2.4-0', file: FAILED, what: 'who was told of the lost identity is kept across a fresh connect and a sign-out', find: '    _toldOfReset.clear();\n', replace: '', tests: READ_RESETS },
  cell('RC14', 'a sign-out keeps the pings played', '', '    _alerts.reset(AlertReset.signOut);', '    _chains'),
  cell('RC15', 'a sign-out keeps the marks of held frames', '', '    _holds.reset(HoldReset.signOut);', '    _profile'),
  cell('RC16', 'a sign-out keeps the failed device-list lookup and its retry', '', '    _lists.reset(ListReset.signOut);', '    _chatRows.reset(RowsReset.signOut);\n'),
  { id: 'RC17', pr: '2.4-0', file: MP, what: 'a sign-out keeps which old views of our list were answered', find: '    _lists.reset(ListReset.signOut);\n', replace: '    _lists.reset(ListReset.reconnect);\n', tests: READ_RESETS },
  cell('RC18', 'a sign-out keeps the seen marks written', '', '    _chatRows.reset(RowsReset.signOut);', '    // Before'),
  cell('RC19', 'a sign-out keeps which siblings were answered, and its heartbeat', '', '    _catchUp.reset();', '    _account.userId = null;\n', [...SYNC_TESTS, ...CU_SHELL]),
  // PR 2.4-0: a same-account reconnect, and a dispose.
  { id: 'RC21', pr: '2.4-0', file: MP, what: 'a reconnect keeps the failed device-list lookup and its retry', find: RECONNECT_END, replace: RECONNECT_END.replace('      _lists.reset(ListReset.reconnect);\n', ''), tests: LISTS },
  // One call forgets both since the reader's first move (2.4-4): RC23, the same reconnect for the other set, went into RC22.
  { id: 'RC22', pr: '2.4-0', file: MP, what: 'a reconnect forgets who was asked to re-key and who was told of the lost identity', find: RECONNECT_END, replace: inReconnect('_failed.reset();'), tests: READ_RESETS },
  { id: 'RC24', pr: '2.4-0', file: MP, what: 'a reconnect forgets which old views of our list were answered', find: RECONNECT_END, replace: RECONNECT_END.replace('ListReset.reconnect', 'ListReset.freshConnect'), tests: READ_RESETS },
  { id: 'RC25', pr: '2.4-0', file: MP, what: "a reconnect forgets that a held frame was a friend's new install", find: RECONNECT_END, replace: inReconnect('_holds.reset(HoldReset.signOut);'), tests: READ_RESETS },
  { id: 'RC26', pr: '2.4-0', file: MP, what: 'a reconnect forgets which siblings were answered', find: RECONNECT_END, replace: inReconnect('_catchUp.reset();'), tests: [...SYNC_TESTS, ...CU_SHELL] },
  {
    id: 'RC27', pr: '2.4-0', file: MP, what: 'a reconnect forgets the pings played', find: RECONNECT_END, replace: inReconnect('_alerts.reset(AlertReset.freshConnect);'), tests: READ_RESETS,
    survives: 'a ping offered again within the session is already stored, or held unsaved and only stored again: neither path shows it, so neither asks the set',
  },
  { id: 'RC28', pr: '2.4-0', file: MP, what: "a reconnect forgets that a friend's read still runs", find: RECONNECT_END, replace: inReconnect('_chains.reset(ReadReset.signOut);'), tests: CHAINS },
  { id: 'RC29', pr: '2.4-0', file: MP, what: 'a reconnect ends the ping animation', find: RECONNECT_END, replace: inReconnect('_alerts.clearPing();'), tests: READ_RESETS },
  cell('RC31', 'a dispose keeps the failed device-list lookup and its retry', '', '    _lists.reset(ListReset.dispose);', '    _owed.reset(SendReset.dispose);\n'),
  ...DEVICE_MODULES,
  ...REMOVE_BLOCK, ...CHAT_ROWS,
  ...WRITTEN_BACK,
  ...READS,
  ...OUTLIVED,
  ...SEND_OUTLIVED,
  ...LAST_LINE, ...REMOVED, ...UNREAD,
  ...COPY_ASKED,
  ...BOX_OWED,
  ...STARTED_OVER,
  ...CATCH_UP,
  ...STAMP,
  ...SECOND_DEVICE,
  ...FRIENDSHIPS,
  ...BEGINNINGS,
  ...READER,
];

function git(...args) {
  return spawnSync('git', ['-C', root, ...args], { encoding: 'utf8' });
}

/**
 * The file a mutant edits, the text it replaces in that file's own line
 * endings, and how often it stands there: once, or it cannot be applied. A
 * file that is gone holds nothing.
 */
function locate(mutant) {
  const file = path.join(root, mutant.file);
  const original = existsSync(file) ? readFileSync(file, 'utf8') : '';
  const newline = original.includes('\r\n') ? '\r\n' : '\n';
  const find = mutant.find.replaceAll('\n', newline);
  return { file, original, newline, find, matches: original.split(find).length - 1 };
}

/** Runs one mutant; `{ status, detail }`. */
function run(mutant) {
  if (git('status', '--porcelain', '--', mutant.file).stdout.trim() !== '') {
    return { status: 'REFUSED', detail: `${mutant.file} has uncommitted changes` };
  }
  const { file, original, newline, find, matches } = locate(mutant);
  if (matches !== 1) return { status: 'NOT APPLIED', detail: `${matches} matches of the text to replace` };
  const line = original.slice(0, original.indexOf(find)).split('\n').length;
  const started = Date.now();
  let result;
  try {
    writeFileSync(file, original.replace(find, () => mutant.replace.replaceAll('\n', newline)));
    result = spawnSync('flutter', ['test', '--reporter', 'expanded', ...mutant.tests], {
      cwd: frontend,
      encoding: 'utf8',
      // Windows: `flutter` is a .bat, which Node >= 20 refuses to spawn without a shell.
      shell: process.platform === 'win32',
      maxBuffer: 256 * 1024 * 1024,
    });
  } finally {
    writeFileSync(file, original);
  }
  if (result.error) return { status: 'TOOL ERROR', detail: result.error.message };
  const text = `${result.stdout}\n${result.stderr}`;
  const seconds = Math.round((Date.now() - started) / 1000);
  const where = `${mutant.file.replace('frontend/lib/', '')}:${line}, ${seconds}s`;
  if (/Compilation failed|Failed to load "/.test(text)) return { status: 'COMPILE ERROR', detail: where };
  const failed = [...new Set([...text.matchAll(/^\d+:\d+ \+\d+(?: ~\d+)? -\d+: (.+?) \[E\]\s*$/gm)].map((m) => m[1]))];
  if (result.status === 0) return { status: 'SURVIVED', detail: where };
  if (failed.length === 0) return { status: 'TOOL ERROR', detail: `exit ${result.status}, no failed test parsed (${where})` };
  return { status: 'KILLED', detail: `${failed.length} test(s) red (${where}); first: ${failed[0].slice(0, 110)}` };
}

/** A call that would run another set than the one meant ends here, before a file is touched. */
function refuse(why) {
  console.error(`${why}; usage: the head of this file`);
  process.exit(2);
}

const args = process.argv.slice(2);
const flags = args.filter((a) => a.startsWith('--') && !['--pr', '--list', '--check'].includes(a));
if (flags.length > 0) refuse(`unknown option: ${flags.join(', ')}`);
const twice = MUTANTS.map((m) => m.id).filter((id, i, all) => all.indexOf(id) !== i);
if (twice.length > 0) refuse(`two mutants share an id: ${twice.join(', ')}`);
if (args.filter((a) => a === '--pr').length > 1) refuse('one --pr at a time');
const pr = args.includes('--pr') ? args[args.indexOf('--pr') + 1] : null;
const ids = args.filter((a, i) => !a.startsWith('--') && args[i - 1] !== '--pr');
const unknown = ids.filter((id) => !MUTANTS.some((m) => m.id === id));
if (unknown.length > 0) refuse(`unknown mutant id: ${unknown.join(', ')}`);
if (pr !== null && ids.length > 0) refuse('name ids or a --pr, not both');
const chosen = MUTANTS.filter((m) => (ids.length === 0 || ids.includes(m.id)) && (pr === null || m.pr === pr));
if (chosen.length === 0) refuse(`no mutant of PR ${pr}`);

if (args.includes('--check')) {
  const off = chosen.map((m) => ({ m, n: locate(m).matches })).filter(({ n }) => n !== 1);
  for (const { m, n } of off) console.log(`${m.id}  ${n} matches in ${m.file}  ${m.what}`);
  console.log(off.length === 0 ? `OK: each of ${chosen.length} faults applies once` : `\n${off.length} of ${chosen.length} faults do not apply`);
  process.exit(off.length === 0 ? 0 : 1);
}

if (args.includes('--list')) {
  for (const m of chosen) {
    const note = m.tests.length === 0 ? `OWED by PR ${m.owed}` : m.survives ? `survives: ${m.survives}` : m.tests.join(', ');
    console.log(`${m.id}  [${m.pr}]  ${m.what}\n      ${m.file}\n      ${note}`);
  }
  process.exit(0);
}

let bad = 0;
for (const m of chosen) {
  if (m.tests.length === 0) {
    console.log(`${m.id}  OWED (PR ${m.owed})  ${m.what}`);
    continue;
  }
  const { status, detail } = run(m);
  const expected = m.survives ? 'SURVIVED' : 'KILLED';
  if (status !== expected) bad++;
  const mark = status === expected ? '' : `   <-- expected ${expected}`;
  console.log(`${m.id}  ${status}  ${m.what}\n      ${detail}${mark}`);
  if (m.survives && status === 'SURVIVED') console.log(`      known: ${m.survives}`);
}
console.log(bad === 0 ? '\nOK: every mutant run ended as recorded' : `\n${bad} mutant(s) did not end as recorded`);
process.exit(bad === 0 ? 0 : 1);
