/**
 * Push SW for Fireplace — scope `/web-push-scope/`.
 * Companion: frontend/lib/services/web_push_bridge_web.dart
 *            frontend/lib/services/push_sw_channel_web.dart
 *            frontend/lib/utils/pending_deep_link_web.dart
 *            frontend/lib/services/box/box_push_nids_web.dart (writes `box-nids`)
 *
 * APP_BADGE_MAX must match kAppBadgeMaxDisplayCount in frontend/lib/utils/app_badge_math.dart
 * DEEPLINK_*, BOX_NIDS_KEY and WAKE_SESSION_KEY must match pending_deep_link_web.dart /
 *   box_push_nids_web.dart / wake_session_web.dart (which writes `wake-session`)
 *
 * This SW is the single writer for the app icon badge and the notification tray.
 * The page never touches them directly — it posts messages here (see the
 * 'message' handler), because iOS WebKit requires these to run in SW context
 * to survive WebView suspension and to avoid racing the push handler.
 */
// Bumped whenever this file's behaviour changes. The page asks for it
// ('sw-version' below) and logs it, so a device still running an older copy
// is visible in the diag log. iOS never re-checks this worker on its own: its
// scope controls no page, so no navigation triggers an update check, and
// WebKit does not soft-update after a push the way Chrome does — the page
// calls `registration.update()` instead (web_push_bridge_web.dart).
const SW_VERSION = 8;

// A new copy takes over as soon as it is installed. This worker controls no
// page (scope `/web-push-scope/`), so there is no page state to hand over.
self.addEventListener('install', function () {
  self.skipWaiting();
});

const APP_BADGE_MAX = 19;

const DEEPLINK_DB = 'fireplace-push';
const DEEPLINK_STORE = 'kv';
const DEEPLINK_KEY = 'pending-deep-link';

// ---------- Badge helpers ----------

function setBadgeFromSW(n) {
  try {
    const nav = self.navigator;
    if (!nav || typeof nav.setAppBadge !== 'function') return Promise.resolve();
    if (n <= 0) {
      // iOS Safari requires integer overload (not no-arg) for clearAppBadge
      const result = typeof nav.clearAppBadge === 'function'
        ? nav.clearAppBadge()
        : nav.setAppBadge(0);
      return result && typeof result.then === 'function'
        ? result.catch(function () {})
        : Promise.resolve();
    }
    const clamped = n > APP_BADGE_MAX ? APP_BADGE_MAX : n;
    const result = nav.setAppBadge(clamped);
    return result && typeof result.then === 'function'
      ? result.catch(function () {})
      : Promise.resolve();
  } catch (_) {
    return Promise.resolve();
  }
}

// ---------- Notification helpers ----------

// Close every shown notification carrying exactly this tag. iOS WebKit never
// replaces same-tag notifications (WebKit bug 258922), so the push handler
// emulates tag replacement with close-then-show; on engines with working tag
// replacement this is a harmless no-op pass.
// Queries BOTH the spec'd filtered form and an unfiltered scan and closes the
// union — belt-and-suspenders against engines where one form is unreliable.
// Closing the same notification twice is a harmless no-op. Hard limit (iOS):
// neither form can return notifications shown by a PREVIOUS SW instance, so
// cards from older bursts stay until the user swipes them.
function closeNotificationsForTag(tag) {
  function getSafe(filter) {
    try {
      var p = filter
        ? self.registration.getNotifications(filter)
        : self.registration.getNotifications();
      return p.catch(function () { return []; });
    } catch (_) {
      return Promise.resolve([]);
    }
  }
  return Promise.all([getSafe({ tag: tag }), getSafe(null)])
    .then(function (results) {
      for (var r = 0; r < results.length; r++) {
        var list = results[r] || [];
        for (var i = 0; i < list.length; i++) {
          if (list[i].tag === tag) {
            try { list[i].close(); } catch (_) {}
          }
        }
      }
    })
    .catch(function () {});
}

// Close any shown notification whose conversationId is NOT in unreadConvIds.
function sweepStaleNotifications(unreadConvIds) {
  var idSet = new Set(unreadConvIds.map(Number));
  return self.registration.getNotifications().then(function (notifications) {
    for (var i = 0; i < notifications.length; i++) {
      var n = notifications[i];
      var tag = n.tag || '';
      if (tag.indexOf('conversation-') !== 0) continue;
      var convId = Number(tag.slice('conversation-'.length));
      if (!isNaN(convId) && !idSet.has(convId)) {
        try { n.close(); } catch (_) {}
      }
    }
  }).catch(function () {});
}

// ---------- Pending deep-link (IndexedDB) ----------
// On a killed iOS PWA, notificationclick's clients.openWindow(url) opens the
// app at its manifest start_url and DROPS the URL (incl. ?notify_conv=), so
// the conversation id is persisted here and the page drains it on launch /
// resume. IndexedDB is the only storage shared between this SW and the page.

function openDeepLinkDb() {
  return new Promise(function (resolve, reject) {
    var req = indexedDB.open(DEEPLINK_DB, 1);
    req.onupgradeneeded = function () {
      try { req.result.createObjectStore(DEEPLINK_STORE); } catch (_) {}
    };
    req.onsuccess = function () { resolve(req.result); };
    req.onerror = function () { reject(req.error); };
  });
}

function storePendingDeepLink(conversationId) {
  return openDeepLinkDb().then(function (db) {
    return new Promise(function (resolve) {
      try {
        var tx = db.transaction(DEEPLINK_STORE, 'readwrite');
        tx.objectStore(DEEPLINK_STORE).put(
          { conversationId: conversationId, at: Date.now() },
          DEEPLINK_KEY
        );
        tx.oncomplete = function () { db.close(); resolve(); };
        tx.onabort = function () { db.close(); resolve(); };
        tx.onerror = function () { db.close(); resolve(); };
      } catch (_) { db.close(); resolve(); }
    });
  }).catch(function () {});
}

// ---------- Box wake-up state (IndexedDB, shared with the page) ----------
// The page writes `box-nids` = { <nid>: <chat id> } (decision 77/78: chat
// numbers only, never a name). The SW writes `box-wake` = { base, waiting }:
// `waiting[nid]` is the count the last wake-up for that queue carried, and
// `base` the last total the page (or the server) said was unread. The badge
// of a closed app is base + the waiting counts; a total from the page is
// authoritative and clears `waiting` (it has pulled those blobs by then).
const BOX_NIDS_KEY = 'box-nids';
const BOX_WAKE_KEY = 'box-wake';
// The card for a wake-up whose nid the page never told us: it names no chat.
const GENERIC_CARD_TAG = 'new-message';

function kvRead(key) {
  return openDeepLinkDb()
    .then(function (db) {
      return new Promise(function (resolve) {
        try {
          var req = db.transaction(DEEPLINK_STORE, 'readonly')
            .objectStore(DEEPLINK_STORE)
            .get(key);
          req.onsuccess = function () { db.close(); resolve(req.result); };
          req.onerror = function () { db.close(); resolve(undefined); };
        } catch (_) { db.close(); resolve(undefined); }
      });
    })
    .catch(function () { return undefined; });
}

function kvWrite(key, value) {
  return openDeepLinkDb()
    .then(function (db) {
      return new Promise(function (resolve) {
        try {
          var tx = db.transaction(DEEPLINK_STORE, 'readwrite');
          tx.objectStore(DEEPLINK_STORE).put(value, key);
          tx.oncomplete = function () { db.close(); resolve(); };
          tx.onabort = function () { db.close(); resolve(); };
          tx.onerror = function () { db.close(); resolve(); };
        } catch (_) { db.close(); resolve(); }
      });
    })
    .catch(function () {});
}

function asRecord(v) {
  return v && typeof v === 'object' && !Array.isArray(v) ? v : {};
}

// The `box-wake` object as stored, with anything unreadable made empty.
function normalizeWake(raw) {
  var w = asRecord(raw);
  return {
    base: typeof w.base === 'number' && w.base > 0 ? w.base : 0,
    waiting: asRecord(w.waiting),
  };
}

function waitingTotal(waiting) {
  var total = 0;
  Object.keys(waiting).forEach(function (nid) {
    if (typeof waiting[nid] === 'number') total += waiting[nid];
  });
  return total;
}

// [web-only: retire with §7] Every writer of `box-wake` goes through
// `kvUpdate` (one transaction, a pure `change`): two pushes, or a push and a
// page total, that overlap would otherwise each write back what they read
// before the other landed.

// The base a wake-up adds to, from an old-path push's server total.
function setWakeBase(total) {
  return kvUpdate(BOX_WAKE_KEY, function (cur) {
    var wake = normalizeWake(cur);
    wake.base = total > 0 ? total : 0;
    return wake;
  });
}

// A total the page computed: the badge, the base, and — when nothing is
// unread — the generic wake-up card, which names no chat any sweep could
// match (decision 77's unknown-nid fallback).
function applyPageTotal(total) {
  return Promise.all([
    setBadgeFromSW(total),
    kvUpdate(BOX_WAKE_KEY, function () {
      return { base: total > 0 ? total : 0, waiting: {} };
    }),
    total <= 0
      ? closeNotificationsForTag(GENERIC_CARD_TAG)
      : Promise.resolve(),
  ]);
}

// The page read chat [convId] without a total to hand: forget its waiting
// counts only.
function dropWaitingForChat(convId) {
  return kvRead(BOX_NIDS_KEY)
    .then(function (raw) {
      var nids = asRecord(raw);
      return kvUpdate(BOX_WAKE_KEY, function (cur) {
        var wake = normalizeWake(cur);
        var changed = false;
        Object.keys(wake.waiting).forEach(function (nid) {
          if (nids[nid] === convId) {
            delete wake.waiting[nid];
            changed = true;
          }
        });
        return changed ? wake : undefined;
      });
    })
    .catch(function () {});
}

function isAnyPageVisible() {
  return clients
    .matchAll({ type: 'window', includeUncontrolled: true })
    .then(function (all) {
      for (var i = 0; i < all.length; i++) {
        if (all[i].visibilityState === 'visible') return true;
      }
      return false;
    })
    .catch(function () { return false; });
}

// ---------- Push handler ----------

// Which conversation each focused client is viewing (set via the page's
// 'active-conversation' message, keyed by client id — multi-tab safe). Used to
// suppress a push banner for a chat the user is already looking at. In-memory
// only: after an SW restart it is empty until the page re-posts on next focus.
var focusedConvByClient = {};

// Resolves true when a focused, visible client is viewing [convId]; also prunes
// entries for clients that have gone away. Fails open (false) on any error so a
// client-query failure never blocks delivery.
function shouldSuppressForFocusedConversation(convId) {
  if (convId == null) return Promise.resolve(false);
  return clients
    .matchAll({ type: 'window', includeUncontrolled: true })
    .then(function (all) {
      var present = {};
      for (var i = 0; i < all.length; i++) present[all[i].id] = true;
      Object.keys(focusedConvByClient).forEach(function (id) {
        if (!present[id]) delete focusedConvByClient[id];
      });
      for (var j = 0; j < all.length; j++) {
        var c = all[j];
        if (
          c.focused &&
          c.visibilityState === 'visible' &&
          focusedConvByClient[c.id] === convId
        ) {
          return true;
        }
      }
      return false;
    })
    .catch(function () {
      return false;
    });
}

// True when this subscription is on Apple's push service, where a push that
// posts no notification counts toward Safari's revoke-after-3-silent budget.
// Fails toward true: posting a card that closes at once is harmless.
function isApplePushEndpoint() {
  return self.registration.pushManager
    .getSubscription()
    .then(function (sub) {
      var endpoint = sub && sub.endpoint ? sub.endpoint : '';
      return endpoint.indexOf('https://web.push.apple.com/') === 0;
    })
    .catch(function () { return true; });
}

// Posts a silent card under [tag] and closes it at once: the push kept its
// `userVisibleOnly` promise, and nothing stays in the tray.
function postAndClose(title, body, tag, data) {
  return self.registration
    .showNotification(title, {
      body: body,
      icon: '/icons/notification-icon-512.png',
      badge: '/icons/notification-badge-96.png',
      tag: tag,
      data: data,
      silent: true,
    })
    .then(function () { return closeNotificationsForTag(tag); });
}

// Box push registration (metadata-privacy E9): a `notifier_challenge` code
// proves this subscription reaches the page that holds the queue key. It is
// handed to every open page — the one registering answers it — AND kept in
// IndexedDB (`notifier-code`, with the endpoint it was pushed to, when, and
// how many pages this worker saw): on some iPhones the message never reaches
// the open page, which then asked again at every launch, a card each time.
// The page takes the kept code (and deletes it) while it waits and at its
// next pass; the box accepts a code for 10 min only. On an Apple
// endpoint the worker then posts a silent card and closes it at once
// (decision 164, amending 137): a push that posts nothing counts toward
// Safari's revoke-after-3, the count never resets, and a restore or a new
// subscription challenges again, so iPhones lost their notifications for
// good. Elsewhere it still posts nothing (137: the "Setting up
// notifications" flash showed on every launch); Chrome may post its own
// generic card when no page of ours is visible. The card never carries the
// code.
var NOTIFIER_SETUP_TAG = 'notifier-setup';
const NOTIFIER_CODE_KEY = 'notifier-code';
function keepNotifierCode(code, seen) {
  return self.registration.pushManager
    .getSubscription()
    .then(function (sub) {
      return kvWrite(NOTIFIER_CODE_KEY, {
        code: code,
        at: Date.now(),
        endpoint: sub && sub.endpoint ? sub.endpoint : '',
        clients: seen.clients,
        visible: seen.visible,
      });
    })
    .catch(function () {});
}
function handleNotifierChallenge(code) {
  var seen = { clients: 0, visible: 0 };
  return clients
    .matchAll({ type: 'window', includeUncontrolled: true })
    .then(function (all) {
      if (typeof code !== 'string') return;
      seen.clients = all.length;
      for (var i = 0; i < all.length; i++) {
        if (all[i].visibilityState === 'visible') seen.visible++;
        all[i].postMessage({ type: 'box-notifier-challenge', code: code });
      }
    })
    .catch(function () {})
    .then(function () {
      // Side by side: the card never waits for the write (a push that posts
      // nothing costs a Safari strike).
      return Promise.all([
        typeof code === 'string' ? keepNotifierCode(code, seen) : undefined,
        isApplePushEndpoint()
          .then(function (apple) {
            return apple
              ? postAndClose('Umbra', 'Notifications are on', NOTIFIER_SETUP_TAG, {
                  type: 'notifier_setup',
                })
              : undefined;
          })
          .catch(function () {}),
      ]);
    })
    .catch(function () {});
}

// Shows the "new message" card for [payload] — unless the user is looking at
// that chat (or, with [badgeOnly], at the app at all: decision 80) — then
// sweeps stale cards and writes the badge. On an Apple endpoint a withheld
// card is still posted and closed at once (decision 39).
function showMessagePush(payload, badgeOnly) {
  var convId = payload.conversationId != null ? Number(payload.conversationId) : null;
  // Per-conversation unread — card text only.
  var unreadCount = typeof payload.unreadCount === 'number'
    ? payload.unreadCount
    : (typeof payload.messageCount === 'number' ? payload.messageCount : 1);
  // Badge MUST come from the live cumulative total. When the backend failed to
  // compute it at flush time the field is absent — then we leave the badge
  // untouched rather than writing a per-burst guess (the old fallback caused
  // visible resets to 1).
  var hasUnreadTotal = typeof payload.unreadTotal === 'number';
  // null = field absent (backend error at flush time) — skip sweep rather than
  // wrongly closing other conversations' notifications.
  var unreadConvIds = Array.isArray(payload.unreadConversationIds)
    ? payload.unreadConversationIds
    : null;

  // WhatsApp/Signal model: title = sender display name (metadata-only,
  // approved), body = per-conversation unread count → "Bob: 15 new messages".
  var senderName = typeof payload.senderName === 'string' && payload.senderName
    ? payload.senderName
    : null;
  var title = senderName || 'Umbra';
  var body = unreadCount > 1
    ? unreadCount + ' new messages'
    : 'New message';

  var tag = convId != null ? 'conversation-' + convId : GENERIC_CARD_TAG;
  var notificationOptions = {
    body: body,
    // Large icon (notification body): the ember hex Umbra mark.
    icon: '/icons/notification-icon-512.png',
    // Small/status-bar icon: MUST be monochrome white-on-transparent — Android
    // renders only its alpha channel. A full-colour image here is the classic
    // "white square" bug.
    badge: '/icons/notification-badge-96.png',
    tag: tag,
    data: payload,
    // Re-alert on tag replacement (Chrome/Android); ignored by Safari, where
    // close-then-show below produces a fresh alerting notification anyway.
    renotify: true,
  };

  return (badgeOnly
    ? Promise.resolve(true)
    : shouldSuppressForFocusedConversation(convId)
  ).then(function (suppress) {
    var chain = closeNotificationsForTag(tag);
    // Suppress ONLY the banner when the user is already viewing this chat;
    // the sweep + badge writes below must still run so other conversations'
    // tray cards and the app badge stay correct. On an Apple endpoint a
    // suppressed push still posts a silent card and closes it at once
    // (decision 39): Safari revokes the subscription after 3 silent pushes.
    if (!suppress) {
      chain = chain.then(function () {
        return self.registration.showNotification(title, notificationOptions);
      });
    } else {
      // A failed flash must not skip the sweep and badge writes below.
      chain = chain
        .then(isApplePushEndpoint)
        .then(function (apple) {
          return apple ? postAndClose(title, body, tag, payload) : undefined;
        })
        .catch(function () {});
    }
    return chain
      .then(function () {
        return unreadConvIds != null
          ? sweepStaleNotifications(unreadConvIds)
          : Promise.resolve();
      })
      .then(function () {
        return hasUnreadTotal
          ? setBadgeFromSW(payload.unreadTotal)
          : Promise.resolve();
      });
  });
}

// A box wake-up (decision 77) carries, inside its encrypted payload, the
// queue's nid `n` and the count `c` of non-quiet blobs waiting. The page's
// `box-nids` table names the chat, so this is the same per-chat card the old
// path posts — titled "Umbra", never a name (decision 78). A nid the page did
// not tell us still gets a card (a push that posts none counts toward Safari's
// revoke budget), just a generic one that names no chat.
function handleBoxWakeUp(payload) {
  var nid = payload.n;
  var count = typeof payload.c === 'number' && payload.c >= 1
    ? Math.floor(payload.c)
    : 1;
  return Promise.all([kvRead(BOX_NIDS_KEY), isAnyPageVisible()])
    .then(function (r) {
      var nids = asRecord(r[0]);
      var convId = typeof nids[nid] === 'number' ? nids[nid] : null;
      var message = null;
      return kvUpdate(BOX_WAKE_KEY, function (cur) {
        var wake = normalizeWake(cur);
        wake.waiting[nid] = count;
        var chatCount = count;
        if (convId != null) {
          chatCount = 0;
          Object.keys(wake.waiting).forEach(function (other) {
            if (nids[other] === convId && typeof wake.waiting[other] === 'number') {
              chatCount += wake.waiting[other];
            }
          });
        }
        message = {
          type: 'new_message',
          unreadCount: chatCount,
          unreadTotal: wake.base + waitingTotal(wake.waiting),
        };
        if (convId != null) message.conversationId = convId;
        return wake;
      }).then(function () {
        if (message == null) throw new Error('box-wake not updated');
        return { message: message, onScreen: r[1] };
      });
    })
    .catch(function () {
      return { message: { type: 'new_message', unreadCount: count }, onScreen: false };
    })
    .then(function (state) {
      return showMessagePush(state.message, state.onScreen);
    });
}

// ---------- A revoked, closed device ends its own wake-ups (decision 130) ----------
// The box ties no queue to a device or an account (decisions 81, 115), so a
// friend whose list still names a device that was revoked while closed keeps
// waking it. After a box wake-up this worker asks `POST /auth/refresh`, with
// the refresh token and API origin the page leaves in `wake-session`
// ({refresh, api}; `wake_session_web.dart`), whether the device was revoked;
// on the explicit answer `401 {message: 'Device revoked'}` ONLY it
// unsubscribes, the push service then answers 410 and the box drops the
// notifier on its next send. A 200, any other 401 (a logout, a password
// change), a 429, a 5xx, a timeout, a network error or an unreadable answer
// does nothing. It acts only when no window of ours exists (an open page owns
// its session) and is paced by `liveAt` / `attemptAt` in the same record: a
// "not revoked" answer stands for WAKE_LIVE_MS, any attempt blocks the next
// for WAKE_RETRY_MS. The page replaces the record at every login, which
// starts the pacing afresh; this worker deletes its copy once it acted.
const WAKE_SESSION_KEY = 'wake-session';
const WAKE_LIVE_MS = 24 * 60 * 60 * 1000;
const WAKE_RETRY_MS = 15 * 60 * 1000;
const WAKE_PROBE_TIMEOUT_MS = 8000;
var wakeCheckRunning = false;

// One read-modify-write in ONE transaction: `change(current)` returns the new
// value, null to delete the key, undefined to leave it. The page replaces the
// record at every login; a read here and a write after the network call would
// bring a dead session back.
function kvUpdate(key, change) {
  return openDeepLinkDb()
    .then(function (db) {
      return new Promise(function (resolve) {
        try {
          var tx = db.transaction(DEEPLINK_STORE, 'readwrite');
          var store = tx.objectStore(DEEPLINK_STORE);
          var req = store.get(key);
          req.onsuccess = function () {
            var next = change(req.result);
            if (next === null) store.delete(key);
            else if (next !== undefined) store.put(next, key);
          };
          tx.oncomplete = function () { db.close(); resolve(); };
          tx.onabort = function () { db.close(); resolve(); };
          tx.onerror = function () { db.close(); resolve(); };
        } catch (_) { db.close(); resolve(); }
      });
    })
    .catch(function () {});
}

// Merges [fields] into the record while it still holds [refresh]; resolves
// whether it did (false: the page replaced or removed the session meanwhile).
function stampWakeSession(refresh, fields) {
  var applied = false;
  return kvUpdate(WAKE_SESSION_KEY, function (cur) {
    if (!cur || cur.refresh !== refresh) return undefined;
    applied = true;
    return Object.assign({}, cur, fields);
  }).then(function () { return applied; });
}

function forgetWakeSession(refresh) {
  return kvUpdate(WAKE_SESSION_KEY, function (cur) {
    return cur && cur.refresh === refresh ? null : undefined;
  });
}

// 'revoked' only for the explicit `401 Device revoked`. A 200 and any other
// readable 401 are 'live' (not revoked, whatever became of the session);
// everything else is 'unknown': no verdict, nothing changes.
function wakeSessionStanding(session) {
  var controller = typeof AbortController === 'function'
    ? new AbortController()
    : null;
  var timer = controller
    ? setTimeout(function () { controller.abort(); }, WAKE_PROBE_TIMEOUT_MS)
    : null;
  return fetch(session.api + '/auth/refresh', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ refresh_token: session.refresh }),
    credentials: 'omit',
    cache: 'no-store',
    signal: controller ? controller.signal : undefined,
  })
    .then(function (res) {
      // 201 from a real server (a POST), 200 elsewhere: any 2xx is a refresh.
      if (res.ok) return 'live';
      if (res.status !== 401) return 'unknown';
      return res.json().then(function (body) {
        if (!body || typeof body !== 'object') return 'unknown';
        return body.message === 'Device revoked' ? 'revoked' : 'live';
      });
    })
    .catch(function () { return 'unknown'; })
    .then(function (standing) {
      clearTimeout(timer);
      return standing;
    });
}

function dropPushSubscription() {
  return self.registration.pushManager.getSubscription().then(function (sub) {
    return sub ? sub.unsubscribe() : true;
  });
}

function isFreshStamp(at, now, span) {
  return typeof at === 'number' && at <= now && now - at < span;
}

function checkWakeSession(record) {
  var s = asRecord(record);
  if (
    typeof s.refresh !== 'string' || s.refresh === '' ||
    typeof s.api !== 'string' || !/^https?:\/\//.test(s.api)
  ) {
    return undefined;
  }
  var now = Date.now();
  if (
    isFreshStamp(s.liveAt, now, WAKE_LIVE_MS) ||
    isFreshStamp(s.attemptAt, now, WAKE_RETRY_MS)
  ) {
    return undefined;
  }
  var refresh = s.refresh;
  // Stamped BEFORE the ask: a check cut short still paces the next one.
  return stampWakeSession(refresh, { attemptAt: now }).then(function (ok) {
    if (!ok) return undefined;
    return wakeSessionStanding(s).then(function (standing) {
      if (standing === 'revoked') {
        // Still this session? A login that replaced it while the ask was out
        // makes the verdict one about a dead session: nothing is dropped.
        return stampWakeSession(refresh, { revokedAt: Date.now() }).then(
          function (still) {
            if (!still) return undefined;
            return dropPushSubscription().then(function () {
              return forgetWakeSession(refresh);
            });
          }
        );
      }
      if (standing === 'live') {
        return stampWakeSession(refresh, { liveAt: Date.now() });
      }
      return undefined;
    });
  });
}

// Never rejects: a wake-up is not failed by this. One check at a time.
function endWakeUpsIfRevoked() {
  if (wakeCheckRunning) return Promise.resolve();
  wakeCheckRunning = true;
  return clients
    .matchAll({ type: 'window', includeUncontrolled: true })
    .then(function (pages) {
      if (pages.length > 0) return undefined;
      return kvRead(WAKE_SESSION_KEY).then(checkWakeSession);
    })
    .catch(function () {})
    .then(function () { wakeCheckRunning = false; });
}

// A push card (a box wake-up or the old path's) already stands for this chat
// with at least [n] messages: a hidden page that was frozen and thaws re-reads
// the blob it never acked, and would alert a second time for the same message.
function pushCardCovers(tag, n) {
  return self.registration
    .getNotifications({ tag: tag })
    .then(function (cards) {
      for (var i = 0; i < cards.length; i++) {
        var d = cards[i].data;
        if (!d || d.type !== 'new_message') continue;
        if ((typeof d.unreadCount === 'number' ? d.unreadCount : 1) >= n) {
          return true;
        }
      }
      return false;
    })
    .catch(function () { return false; });
}

// The page posted a card for a box message it holds while it is hidden
// (decision 76). The SW stays the single tray writer: the page asks, this
// shows. Tagged like the old path's card, so a read, a sweep or the wake-up
// push for the same chat replaces or clears it.
function showLocalCard(convId, count) {
  if (isNaN(convId)) return Promise.resolve();
  var n = typeof count === 'number' && count > 1 ? Math.floor(count) : 1;
  var tag = 'conversation-' + convId;
  return shouldSuppressForFocusedConversation(convId)
    .then(function (suppress) {
      if (suppress) return undefined;
      return pushCardCovers(tag, n).then(function (covered) {
        if (covered) return undefined;
        return closeNotificationsForTag(tag).then(function () {
          return self.registration.showNotification('Umbra', {
            body: n > 1 ? n + ' new messages' : 'New message',
            icon: '/icons/notification-icon-512.png',
            badge: '/icons/notification-badge-96.png',
            tag: tag,
            data: { conversationId: convId },
            renotify: true,
          });
        });
      });
    })
    .catch(function () {});
}

self.addEventListener('push', function (event) {
  var payload = {};
  try { payload = event.data ? event.data.json() : {}; } catch (_) {}

  if (payload.type === 'notifier_challenge') {
    event.waitUntil(handleNotifierChallenge(payload.code));
    return;
  }

  // Box wake-up with a queue id (decision 77): one card per chat.
  if (payload.type === 'new_message' && typeof payload.n === 'string') {
    // The card first; then, with no page of ours open, whether this device
    // was revoked (decision 130). `finally` keeps the card's own outcome.
    event.waitUntil(handleBoxWakeUp(payload).finally(endWakeUpsIfRevoked));
    return;
  }

  // Phase 0a takeover alarm: content-free security notice — the account's
  // key bundle was replaced by another sign-in. No conversation, no unread
  // math, no sweep/badge writes; the app shows the durable banner itself on
  // next open. Wording is the consented-recovery framing: this fires on every
  // legitimate reinstall/new-browser sign-in too, so it must not say "hacked".
  if (payload.type === 'identity_changed') {
    event.waitUntil(
      closeNotificationsForTag('identity-changed').then(function () {
        return self.registration.showNotification('Fireplace', {
          body: 'New encryption keys on your account — usually a new device or browser sign-in. Open the app to review.',
          icon: '/icons/notification-icon-512.png',
          badge: '/icons/notification-badge-96.png',
          tag: 'identity-changed',
          data: payload,
          renotify: true,
        });
      })
    );
    return;
  }

  // Phase 0b reset ceremony: content-free notice that a countdown toward new
  // account keys has started. Push is the ONLY channel that reaches a closed
  // app, and the delay exists precisely so this can arrive in time — so it is
  // required interaction and does not auto-dismiss.
  if (payload.type === 'identity_reset_pending') {
    event.waitUntil(
      closeNotificationsForTag('identity-reset').then(function () {
        return self.registration.showNotification('Fireplace', {
          body: 'Someone asked to reset your account encryption keys. If this was not you, open the app and cancel it.',
          icon: '/icons/notification-icon-512.png',
          badge: '/icons/notification-badge-96.png',
          tag: 'identity-reset',
          data: payload,
          renotify: true,
          requireInteraction: true,
        });
      })
    );
    return;
  }

  // The ceremony was cancelled: replace the standing warning rather than
  // leaving a stale "act now" notification on the lock screen.
  if (payload.type === 'identity_reset_cancelled') {
    event.waitUntil(
      closeNotificationsForTag('identity-reset').then(function () {
        return self.registration.showNotification('Fireplace', {
          body: 'The encryption key reset was cancelled.',
          icon: '/icons/notification-icon-512.png',
          badge: '/icons/notification-badge-96.png',
          tag: 'identity-reset',
          data: payload,
        });
      })
    );
    return;
  }

  // The account's recovery phrase was set or replaced (spec §12 amendment
  // (xlii)). A recovery phrase is what shortens the reset delay, so arming one
  // is a security-relevant act in its own right and must not happen silently:
  // a thief holding a stolen session would otherwise pre-arm a phrase with the
  // owner none the wiser. Its OWN tag, never the 'identity-reset' one — this
  // must not replace, or be replaced by, a live countdown warning.
  if (payload.type === 'recovery_key_enrolled') {
    event.waitUntil(
      self.registration.showNotification('Fireplace', {
        body: 'A recovery phrase was set for your account. If this was not you, change your password now.',
        icon: '/icons/notification-icon-512.png',
        badge: '/icons/notification-badge-96.png',
        tag: 'recovery-key-enrolled',
        data: payload,
        requireInteraction: true,
      })
    );
    return;
  }

  // Old path: the server names the chat and its counts. Its badge total is
  // also the base the box wake-up counts are added to. The badge itself is
  // written as the server total, so box counts still waiting (an account
  // mid-migration, some chats on each path) drop out of it until the next
  // box wake-up or the page's own total puts them back.
  event.waitUntil(
    showMessagePush(payload, false).then(function () {
      return typeof payload.unreadTotal === 'number'
        ? setWakeBase(payload.unreadTotal)
        : undefined;
    })
  );
});

// ---------- Notification click — deep link ----------

self.addEventListener('notificationclick', function (event) {
  var data = (event.notification.data) || {};
  var convId = data.conversationId != null ? Number(data.conversationId) : null;
  // iOS has been observed dropping notification.data — recover the id from the
  // tag, which survives reliably.
  if (convId == null || isNaN(convId)) {
    var tag = event.notification.tag || '';
    if (tag.indexOf('conversation-') === 0) {
      var parsed = Number(tag.slice('conversation-'.length));
      if (!isNaN(parsed)) convId = parsed;
    }
  }
  event.notification.close();

  event.waitUntil(
    (convId != null
      ? closeNotificationsForTag('conversation-' + convId) // clear the whole group
          .then(function () { return storePendingDeepLink(convId); })
      : Promise.resolve())
      .then(function () {
        return clients.matchAll({ type: 'window', includeUncontrolled: true });
      })
      .then(function (all) {
        var best = null;
        for (var i = 0; i < all.length; i++) {
          if (all[i].focused) { best = all[i]; break; }
        }
        if (!best) {
          for (var i = 0; i < all.length; i++) {
            if (all[i].visibilityState === 'visible') { best = all[i]; break; }
          }
        }
        if (!best && all.length > 0) { best = all[0]; }

        var url = convId != null ? '/?notify_conv=' + convId : '/';

        if (best) {
          // The pending deep-link stays stored as a fallback: if this client is
          // a suspended/stale iOS WebView the message is lost, and the page
          // drains IndexedDB on resume instead. The page deletes the record
          // when either path handles it.
          best.postMessage({ type: 'push-notification-click', conversationId: convId });
          // Android field bug: focus() on a frozen/discarded WebAPK client can
          // reject, and the previously swallowed rejection made notification
          // taps do visibly nothing until the user swipe-closed the app
          // (users 48/90, Aug 2026). Fall back to opening a fresh window; the
          // inner catch keeps a blocked popup from rejecting waitUntil.
          return best.focus().catch(function () {
            return clients.openWindow(url).catch(function () {});
          });
        }
        // Cold start / killed PWA — URL param works on Android/desktop; iOS
        // ignores it (start_url) and relies on the IndexedDB record above.
        return clients.openWindow(url);
      })
  );
});

// ---------- Message handler — tray + badge ops requested by the app ----------

self.addEventListener('message', function (event) {
  var data = event.data;
  if (!data) return;
  var work = null;

  if (data.type === 'clear-badge') {
    work = applyPageTotal(0);
  } else if (data.type === 'set-badge') {
    work = applyPageTotal(typeof data.count === 'number' ? data.count : 0);
  } else if (data.type === 'close-conv') {
    var convId = Number(data.conversationId);
    work = isNaN(convId)
      ? Promise.resolve()
      : closeNotificationsForTag('conversation-' + convId);
    if (typeof data.unreadTotal === 'number') {
      var totalAfterClose = data.unreadTotal;
      work = work.then(function () { return applyPageTotal(totalAfterClose); });
    } else if (!isNaN(convId)) {
      work = work.then(function () { return dropWaitingForChat(convId); });
    }
  } else if (data.type === 'sweep') {
    var ids = Array.isArray(data.unreadConversationIds)
      ? data.unreadConversationIds
      : [];
    work = sweepStaleNotifications(ids);
    if (typeof data.unreadTotal === 'number') {
      var totalAfterSweep = data.unreadTotal;
      work = work.then(function () { return applyPageTotal(totalAfterSweep); });
    }
  } else if (data.type === 'local-card') {
    work = showLocalCard(Number(data.conversationId), data.count);
  } else if (data.type === 'active-conversation') {
    // Record which conversation this client is viewing (or clear it). Keyed by
    // client id so multiple tabs don't clobber each other; pruned on push.
    if (event.source && event.source.id) {
      var acId = data.conversationId != null ? Number(data.conversationId) : null;
      if (acId == null || isNaN(acId)) {
        delete focusedConvByClient[event.source.id];
      } else {
        focusedConvByClient[event.source.id] = acId;
      }
    }
  } else if (data.type === 'sw-version') {
    if (event.ports && event.ports[0]) {
      event.ports[0].postMessage({ version: SW_VERSION });
    }
  }

  if (work && event.waitUntil) {
    try { event.waitUntil(work); } catch (_) {}
  }
});

// ---------- Subscription change ----------

self.addEventListener('pushsubscriptionchange', function (event) {
  event.waitUntil(
    clients.matchAll({ type: 'window', includeUncontrolled: true }).then(function (clientList) {
      for (var i = 0; i < clientList.length; i++) {
        clientList[i].postMessage({ type: 'push-subscription-change' });
      }
    })
  );
});
