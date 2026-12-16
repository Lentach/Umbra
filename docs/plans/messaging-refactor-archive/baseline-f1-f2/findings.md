# Baseline F1 and F2: research findings (2026-12-16)

Raw research behind PR #355 (squash `999be57d`). It is kept here so the evidence, the rejected options and the dead ends outlive the session that produced them. The fix, its rules and its proofs are committed elsewhere, and those copies win over this one:
- the code and its tests;
- the mutant ledger `scripts/messaging-mutants.mjs` (F101–F105);
- `docs/contracts/wire.md` (decision-104 and rcpt-receive bullets);
- `frontend/docs/composer-media.md` (web voice container);
- `docs/architecture/messaging-baseline-0.2.128.md`, "The fixes".

**Trust:** lead, re-checked in code and on devices in the same session. Line numbers are those of master `93c525a8` and drift. Source transcript: omp session `01a27cbd-8b4c-7118-854e-039af5b38a25`, on the owner's PC only (`read session://<id>`; it also holds device PINs, so never paste it into a tracked file).

## F1: a red "Ponów" web text was delivered anyway

### What the baseline saw
On web, a text typed about 25 s into an outage turned red ("Ponów") at the 15 s answer timeout. Yet B received it when the network came back. Tapping Ponów re-sent it, and both receivers logged `BOX_DUPLICATE` and dropped the repeat.

### Evidence: CDP websocket capture
Method: headless Chromium, a CDP session with `Network.enable`, then `page.setOfflineMode(true)`. Type and Enter at 1.7 s, back online at 27.7 s, and log `webSocketCreated` / `Closed` / `FrameError`.

```text
 1.0 | OFFLINE
 1.7 | typed+enter
25.0 | created  | ws://127.0.0.1:3100/socket.io/?EIO=4&transport=websocket
25.1 | frameErr | Error in connection establishment: net::ERR_INTERNET_DISCONNECTED
… (new sockets every ~0.5-1 s, each failing the same way)
27.7 | ONLINE
27.7 | closed   |            ← the OLD sockets close only now
27.7 | closed   |
28.3 | created  | ws://127.0.0.1:3100/socket.io/?EIO=4&transport=websocket
```

- The old engine.io socket was never closed during the outage. Chrome closed it only at 27.7 s, when the network returned, so a frame written into it while offline was still flushed.
- The box namespace shares that engine.io connection: the URL has no `/box`. To see box frames you must filter on payloads that contain `/box`. The capture above was filtered on the URL, so it shows no frames at all; it proves the socket lifetime, not the frame itself.
- The frame's arrival is proved on the receiving side: B got the text and later dropped the Ponów repeat as `BOX_DUPLICATE`.
- Reproduce it on demand with `docker pause fireplace-staging-backend-1` during a web send: red at 15 s, `docker unpause`, and B receives it. This is also how the fix was driven twice.

### Why the sender cannot know
The 15 s wait expires without an answer, but the frame may sit in a socket the browser still holds. Whether it went out is unknowable on the sender. Only the receiver can confirm it.

### Options weighed
| Option | Verdict |
|---|---|
| Lengthen or shorten the 15 s answer timeout | Rejected: moves the window, does not close it. |
| Auto-resend kept sends on reconnect (same wire id; receivers dedupe) | Rejected: decision 104 forbids automatic resend, and it changes outbox behaviour while the refactor lock holds. |
| **Receiver-confirmed promotion**: a peer `rcpt` naming the wire id of a kept send proves delivery | **Chosen.** Client-only, no wire change. Delivery receipts flow even with read receipts off. |

### Code-path facts the fix rests on
- `_takeBoxReceipt` (`box_receipts.dart`) found no held target for such a wire id and dropped the receipt. The promotion hooks into that `target == null` branch.
- The kept copy (`boxUnsent(own, conversationId)`, keyed by tempId) carries the wire id. The in-RAM `_sendTokenByTempId` map is empty after a restart, so the store is the source of truth.
- The promoted record has NO `sealedFor`, so the "unconfirmed re-send" never picks it. It already stands at the delivered/read tick, which that re-send does not scan.
- `_mergeLocalBoxRows` drops a kept copy whose wire id is already recorded, so a crash between the store and the drop cannot bring the red row back.
- Never promote a send still WAITING in line (`boxUnsentWaits`): it never went out, so a peer cannot hold it. If it were promoted, the pump would later try to send something dropped from the store.
- A Ponów retry is in `_boxInFlight` only inside `_sendOverBox`. Before that (link preview, `_keepBoxUnsent`, `_friendQueueBusy`, `_boxRoute`) only `_emittedSendTempIds` holds it, and the pump uses `_pumpOwned`. The guard must check all three AND claim the row synchronously (review #2).
- The chat's warm cache (`_conversationCache`) must be replaced too. Otherwise a resume (`loadCachedMessages` then `getMessages`) shows the red row next to the delivered one, and a Ponów on it stores a second record under one wire id, after which `wireHolder` returns null (review #1).

## F2: a web voice note showed 0:00/0:00 on Android

### Evidence
- `record_web` patches the length only for WebM/Opus (`fixWebmDuration` in `_onStop`). The MP4 blob that Chrome writes for `AudioEncoder.aacLc` is passed on as recorded.
- Box dump of a real 3 s Chrome recording (a fragmented MP4, one fragment every 200 ms):
  ```text
  ftyp, moov{ mvhd v1 timescale=1000 duration=0;
              trak{ tkhd duration=234; mdia{ mdhd timescale=48000 duration=234 } };
              mvex{ trex } }   (no mehd)
  then 14 × (moof{ mfhd, traf{ tfhd 0x20020, tfdt v1, trun (per-sample durations 1022-1027) } }, mdat)
  ```
  The header claims only the first fragment.
- ExoPlayer trusts `tkhd`. The sound itself played: logcat `AudioTrack stop() called with 351232 frames delivered` is 7.3 s at 48 kHz. Only the shown length and position stayed at 0:00.
- The patch on that recording wrote 2,923 ms into mvhd/tkhd (mdhd 140,273 samples = 2.92 s) for a 3.0 s recording, and changed 7 bytes.

### Design choices
- One pure function `withFragmentedMp4Duration`, called at both ends:
  - at the web send, which fixes receivers on old APKs including the published 0.2.120;
  - before native playback, which fixes notes already sent.
- Writes in place only (mvhd/tkhd/mdhd); no size or offset moves. A field that is already longer is kept. Exactly one track. Anything unreadable comes back as the same instance.
- No `mehd` box is added: inserting it would shift every offset.

### Traps found on the way
- dart2js has no `ByteData.getUint64`/`setUint64` (`UnsupportedError`). The VM tests passed; the release web drive threw. Use 32-bit halves.
- dart2js turns a JS `RangeError` from an out-of-bounds `DataView` read into a Dart `ArgumentError`, so `on RangeError` misses it on web. The code uses bounds checks plus `on Object`.
- A `trun` with no per-sample fields has stride 0, so `at + count * stride` passes for any count. A hostile `0xFFFFFFFF` count looped about 4 × 10⁹ times on the UI isolate. The fix adds `count × default` instead of looping.
- Keep `end * movieScale` below 2⁵³ (exact on dart2js): `_maxLength = 1 << 32`, `_maxTimescale = 1 << 20`.

## Dead ends
- `flutter test --platform chrome` on the fMP4 tests hung for 600 s with no output; it was abandoned, and the release web drive is the web proof.
- A real Chrome recording as a `test/fixtures` binary was dropped: a synthetic Chrome-shaped builder (v1 and v0, tfhd 0x20020/0x20028) gives known lengths and no binary in a public repo.
- `git apply --unidiff-zero` placed test hunks by old line number into the wrong group; the edit tool was used instead.
- `commit.draft()` left out lines that `dart format` rewrote. The commits were folded with `git commit --fixup` and an autosquash rebase.

## Review
The full code review (Opus reviewer, read-only) is `review.md` next to this file. Every must-fix and should-fix item was fixed before the re-drive. Its "checked and fine" list records what was verified and needs no re-checking: forged receipts, concurrent receipts, dedup after a restart, and the box offsets.
