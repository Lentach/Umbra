# Box connection split: plan (owner OK 2026-12-14, not started)

**Status:** planned. The owner chose "fix the policy wording now, plan the code change" on 2026-12-14 (session audit). The wording landed in `docs/legal/privacy-policy.{en,pl}.md` §2 and §3 ("The limit: a live connection"). Decision D2 (one `/box` socket per device) stays in force until this plan ships; amend it in `docs/plans/metadata-privacy-decisions.md` when a phase lands.

## The gap

One `/box` socket per device (`frontend/lib/services/box/box_client.dart` `_socket`). Every queue the device owns is subscribed on it (`queue_keys.dart` `ensureRequest` / `ensureSelf` / `ensureInbound`), and so is the request queue, which the account publishes (`devices.requestSid`, `box_session_queues.dart` `setRequestQueue`). Every `send` leaves on the same socket. So whoever can watch the running server (process memory, or one added log line) can:

1. name the account behind every queue of a device (the request queue names it, and the socket ties the others to it);
2. see which account writes to which, per message, by following a `send` to the socket that subscribes its target. No timing analysis is needed.

None of this reaches the database, backups or today's logs: a database or backup thief learns none of it (`docs/METADATA.md` "One box connection per device").

## What a split can and cannot buy (single server)

All connections of one device come from the same IP, at overlapping times, to the same server. A live operator who correlates IP and timing can still link connections. A split turns "certain, per message, from one socket id" into "a correlation the operator has to build". It does NOT give SimpleX-grade unlinkability. That needs a second hop run by someone else (SimpleX private message routing: the sender talks to a proxy relay, which forwards to the destination relay, so neither sees both the sender's IP and the destination queue).

## Phases

1. **Request queue alone.** Subscribe the request queue on its own short-lived socket. Open it only to drain the queue (on connect, on its push wake-up, and on a slow timer), then close it. The account-tied queue then never shares a socket id with the friend and self queues. Cost: one extra connection per drain; push wake-ups already name the notifier (`nid`), so the client knows which queue to drain.
2. **Sends apart from subscriptions.** Send from a separate connection that subscribes nothing, either per send (simplest, more TLS handshakes) or a pooled send socket rotated every N minutes. The subscribing socket then carries no `send`, so following a send to its sender's socket identifies only an anonymous send socket.
3. **Optional: per-friend subscribe sockets.** Spread inbound queues over several sockets so one socket does not tie all of a device's friend queues together. The shared push token (`box_notifiers`, one device token for all queues) already links them per device, so this phase is only worth it together with per-queue push tokens, which FCM does not offer. Recommend NOT doing it.
4. **Out of scope here:** a second relay for private routing, Tor/proxy support. Write them up separately if the owner wants SimpleX-level unlinkability.

## Constraints to respect

- Invariant I1: the box imports nothing account-side. Socket splitting is client-only plus, at most, a server cap on concurrent `/box` sockets per IP (today's per-socket rid cap, item 9, stays).
- Battery and data on Android: a background drain opening extra sockets must stay inside the FCM wake-up budget. Measure on the Xiaomi release-gate phone.
- Ordering and acks: a `send` on another socket must not overtake the subscribe socket's view of its own frames (sibling sent copies). Check `box_session` send/ack bookkeeping before phase 2.
- Throttles (`WsThrottlerGuard`, `proxiedClientIp`) key on IP, so more sockets mean more handshakes against the same per-IP budget. Raise the box budgets only with a measured need.

## Done means

- Phase 1 and 2 behind one flag, driven web plus Android (two accounts, invite, text, media, offline catch-up, push wake-up).
- `docs/METADATA.md` "One box connection per device" rewritten to the new residual (IP and timing correlation only). Privacy policy §3 "The limit" updated in both languages. Decision D2 amended.
