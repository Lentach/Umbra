# Emoji "laggy the first time": diagnosis on the Xiaomi, no emoji code change

**Date:** 2026-12-20

## What was done

The owner reported that emoji animations are sometimes laggy the first time, and asked for the cause, not a hotfix. I measured on the Xiaomi `f849cc68` (Mi 11 Lite 5G). Impeller falls back from Vulkan to OpenGLES there.

Builds used: profile and release builds of `38294122`, re-signed so `install -r` replaced the app in place. Profile builds were read through the VM service timeline plus CPU samples. Release builds were read through SurfaceFlinger frame gaps. Backends: the local stack (also behind a 25 ms latency proxy) and prod with two throwaway accounts, now deleted (prod DB count 0).

### Findings

1. **The visible mid-play stalls on prod are E2E crypto on the UI isolate, not the emoji code.**
   - Profile build on prod: a 66 ms frame gap about 1.1 s into a 💃 play. The CPU samples attribute it to `SignalSender.send → FrameSender.deliverOne → BoxSession.deliverFriend → _sealAndSend → QueueSeal.seal`: 50 ms of pure-Dart X25519 (`x25519` 0.1.2) for an outgoing receipt.
   - `onReadsIdle` sends receipts after a random delay, so they land mid-animation at random. That matches "sometimes".
   - The release-on-prod run earlier today showed gaps of 83-199 ms. [INFERENCE] They are the same class; release builds cannot be attributed.
   - Every incoming message also runs its crypto on the UI isolate before its row appears:

     | Step | Cost (profile build) |
     |---|---|
     | `QueueSeal.open` | 23-58 ms |
     | `Ed25519BoxSigner.sign` | 10-16 ms |
     | libsignal decrypt | up to ~73 ms |

2. **First-use parse: real, but it is start latency, not stutter.**
   - `LottieComposition.parseJsonBytes` of 💃 costs 22-37 ms on the UI thread (profile; the CPU sampler inflates it). It runs in the post-frame callback of the arrival frame, before anything moves, while the glyph is still shown.
   - Release build, local stack, first 💃 after a restart, gap between arrival and start (5 runs each):

     | Build | Gaps (ms) |
     |---|---|
     | Old | 33, 33, 17, 33, 17 |
     | Parse moved to `compute()` | 17, 33, 33, 33, 17 |

     The `compute()` build also had one start delayed to 99 ms (isolate spawn + zip decode + parse), and its first and warm arrivals were alike.
   - No gain, so the change was dropped. It is not committed: user-visible improvement 0, and a later start.

3. **Per-frame cost of heavy animations (every play, not only the first).** Profile figures:
   - 💃 paints for 12-16 ms on the UI thread at 30 fps.
   - Raster is 11-12 ms per vsync at the median and 15-16 ms at p90, with 16 `saveLayer` per frame.
   - The chat screen alone rasters at about 9.5 ms per frame: 6 `saveLayer` and about 19 GLES render passes from the glass blurs.
   - The first raster frame of every play costs about 30 ms (offscreen texture allocation).
   - Release result: warm 💃 plays drop at most single frames (33 ms gaps).

### The proper fix, for the owner

- **Move the box/Signal crypto off the UI isolate**: a crypto worker isolate, or native X25519/Ed25519. That code is locked (`services/box/**`, `services/messaging/**`; program §5). The owner and the refactor program decide where it goes. It helps everything that animates or scrolls, not just emoji.
- **Optional for heavy Lottie on GLES phones**:
  - pre-rendered frames (larger pack);
  - frame pacing at the animation's 30 fps (halves raster work);
  - lighter glass on the chat screen.

  Each one is a trade-off for the owner.

## Key files

- `frontend/lib/widgets/emoji/emoji_animations.dart`, `animated_emoji.dart`: unchanged; the measured change was reverted.
- `frontend/lib/services/box/queue_seal.dart`, `box_session_deliver.dart`, `services/messaging/signal_sender.dart`, `providers/messaging/messaging_provider.box_receipts.dart`: where the stall comes from (locked).
- Raw captures (gitignored, this PC only): `.planning/emoji-noto/jank-captures.tar.gz` — VM timelines + CPU samples of the cited runs (P2/P3 prod, L1/L2 latency proxy, c1/c3, R1 taps, x1 text).

## Verification

- Device: Xiaomi `f849cc68`, profile and release APKs against the local stack and prod, about 60 captured plays.
- Regression test plus mutation check, written for the dropped change: both mutants were killed, then the test was reverted with the change.
- Cleanup:
  - the prod throwaway accounts `jkwwbgjov` and `jkpcpwshr` were deleted in the app (prod DB `count(*)` = 0);
  - the Xiaomi is back on the published 0.2.132 (`versionCode` 20132), at the login screen, stay-awake 0, no reverse or forward of mine;
  - the re-signed test APKs were deleted;
  - the local stack is stopped.
- No code change, so no frontend suite was run.

## Notes for next session

- Crypto off the UI isolate: issue #376. Owner decision (2026-12-20): fix it AFTER the messaging refactor program, as its own behavioural PR, never inside a structural PR. The refactor lead (2.3-2 session) was told: a 30-70 ms stall in its drives is this pre-existing issue, not a regression.
- Owner-owed: whether to change how heavy animations are rendered.
- The local stack shows no mid-play receipt stalls (no network latency), so reproduce on prod or on staging with latency.
- Another session (`Desktop\d-safety-android-card`, not in `agent://peers`) ran an Android Studio Run or `installDebug` that installed and launched d-safety on every connected phone during this work. Check `mResumedActivity` before each adb tap.
