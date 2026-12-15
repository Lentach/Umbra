# Box connection split: plan (owner OK 2026-12-14, ON HOLD 2026-12-15)

**Status:** on hold, not started. The owner chose "fix the policy wording now, plan the code change" on 2026-12-14 (session audit). The wording landed in `docs/legal/privacy-policy.{en,pl}.md` §2 and §3 ("The limit: a live connection"). Decision D2 (one `/box` socket per device) stays in force until a phase ships; amend it in `docs/plans/metadata-privacy-decisions.md` when one lands.

**2026-12-15 code read: the phase 1 below was written without reading the client and is wrong in five places** (corrections in "Facts the first draft got wrong"). Recommendation given to the owner: do not build phase 1. As written it regresses live delivery; a long-lived variant gains little against the one observer it targets (a live operator, who also sees the IPs that link the two connections). The owner asked to brainstorm it before any decision.

## The gap

One `/box` socket per device (`frontend/lib/services/box/box_client.dart` `_socket`). Every queue the device owns is subscribed on it (`queue_keys.dart` `ensureRequest` / `ensureSelf` / `ensureInbound`), and so is the request queue, which the account publishes (`devices.requestSid`, `box_session_queues.dart` `setRequestQueue`). Every `send` leaves on the same socket. So whoever can watch the running server (process memory, or one added log line) can:

1. name the account behind every queue of a device (the request queue names it, and the socket ties the others to it);
2. see which account writes to which, per message, by following a `send` to the socket that subscribes its target. No timing analysis is needed.

None of this reaches the database, backups or today's logs: a database or backup thief learns none of it (`docs/METADATA.md` "One box connection per device").

## What a split can and cannot buy (single server)

All connections of one device come from the same IP, at overlapping times, to the same server. A live operator who correlates IP and timing can still link connections. A split turns "certain, per message, from one socket id" into "a correlation the operator has to build". It does NOT give SimpleX-grade unlinkability. That needs a second hop run by someone else (SimpleX private message routing: the sender talks to a proxy relay, which forwards to the destination relay, so neither sees both the sender's IP and the destination queue).

## Phases

1. **Request queue alone.** Subscribe the request queue on its own socket, so the account-tied queue never shares a socket id with the friend and self queues. The first draft said "short-lived, opened only to drain (on connect, on its push wake-up, on a slow timer)"; that design is a regression (below). The only workable shape is a LONG-LIVED second socket: a second `BoxClient` (own `_set`, `state`, `holdSubscribes`, `checkAlive`, reconnect loop) with acks routed to the socket that received the frame, and `BoxSession._ensure` / `setRequestQueue` gated on the request socket's own `ready`. Cost: one extra `subscribe` per reconnect against the per-IP 60/15 min budget, and about a dozen tests that pin one socket (`box_roundtrip_test.dart` four engine ids, `connection_provider_box_test`, `connection_provider_lifecycle_test`, `box_client_test`, `box_session_test`, `box_notifiers_test`).
2. **Sends apart from subscriptions.** Send from a separate connection that subscribes nothing, either per send (simplest, more TLS handshakes) or a pooled send socket rotated every N minutes. The subscribing socket then carries no `send`, so following a send to its sender's socket identifies only an anonymous send socket.
3. **Optional: per-friend subscribe sockets.** Spread inbound queues over several sockets so one socket does not tie all of a device's friend queues together. The shared push token (`box_notifiers`, one device token for all queues) already links them per device, so this phase is only worth it together with per-queue push tokens, which FCM does not offer. Recommend NOT doing it.
4. **Out of scope here:** a second relay for private routing, Tor/proxy support. Write them up separately if the owner wants SimpleX-level unlinkability.

## Facts the first draft got wrong (code read 2026-12-15)

1. **The request queue has no push wake-up.** Decision 2: no notifier on the request queue (`box_notifiers.dart` class doc, `queue_keys.dart` `ensureRequest`, wire.md). So a short-lived request socket would turn friend requests, friend `queue_handoff`s and sibling address swaps (all land in `BoxInbox._intakeRequest`) from live into "next connect or timer".
2. **A wake-up does not name a queue on Android.** Only Web Push carries the `nid`; an FCM wake is a bare `{type:'new_message'}`.
3. **The Android wake-up cannot drain.** The FCM background isolate shows a card and runs the revoked-token probe; it opens no box socket and holds no queue keys.
4. **There is no drain verb.** Stored frames come only from `subscribe` (the backlog pump, at most 16 unacked per socket); the socket must stay open to ack them, and `ack`/`subscribe`/`deleteQueue` are signed over the emitting socket id. E64h `claimAck(socketId, id)` frees the window slot only on the socket that received the frame.
5. **There is no per-IP socket cap.** `BoxGateway` has no `handleConnection`; the only per-IP controls are the per-event throttles (subscribe 60, send 1500, ack 3000, createQueue 120 per 15 min, keyed by `proxiedClientIp`, IPv6 as /64). The "send must not overtake the subscribe socket" ordering concern has no server mechanism behind it; the real coupling is the socket-signed frames above.

## Constraints to respect

- Invariant I1: the box imports nothing account-side. Socket splitting is client-only.
- Battery and data on Android: a second long-lived socket is a second reconnect loop on resume. Measure on the Xiaomi release-gate phone.
- Throttles (`BoxThrottlerGuard`, `proxiedClientIp`) key on IP, so every socket's reconnect spends the same per-IP subscribe budget (traps: many tabs already hit it). Raise the box budgets only with a measured need.

## Done means

- Phase 1 and 2 behind one flag, driven web plus Android (two accounts, invite and accept while both are open, sibling swap, text, media, offline catch-up, push wake-up).
- `docs/METADATA.md` "One box connection per device" rewritten to the new residual (IP and timing correlation only). Privacy policy §3 "The limit" updated in both languages. Decision D2 amended.
