# CLAUDE.md — Fireplace Frontend (Flutter)

Root rules, production safety, shared wire contracts, version policy, and env overview live in `../CLAUDE.md`. This file is for Flutter/PWA/client-specific facts only. Rationale, history and evidence behind the one-line rules below live in `frontend/docs/dev-workflow.md` (§1) and `frontend/docs/client-reference.md` (§2, §4, §6, §9); each rule names its heading there.

## 1. Commands

```powershell
cd frontend
flutter pub get
flutter analyze --no-fatal-infos          # very_good_analysis 10.3.0 base; errors/warnings fatal
node ..\scripts\dart-lint-ratchet.mjs     # CI gate: INFO count must not rise above scripts/dart-lint-baseline.json
node ..\scripts\messaging-metrics.mjs --check     # CI gate: MessagingProvider fields all listed; S, W, M, P equal the baseline (--update after a meant change)
node ..\scripts\verify-messaging-direction.mjs    # CI gate: modules never reach MessagingProvider; services/box never imports providers/
flutter test
flutter run -d chrome
```

Lint conventions are recorded in `frontend/analysis_options.yaml` (relative imports, no `public_member_api_docs`, no 80-col rule; `strict-casts`/`strict-inference` off until the `dynamic` crypto params are typed). Pay lint debt only in files you touch; `--update` lowers the floor.

- Test scope: iterate on ONE file or ONE directory, then run the full suite before a commit or PR — never a long explicit file list (compile cost is per argument). Cost curve: `dev-workflow.md#test-run-cost-curve`; examples: `dev-workflow.md#targeted-test-examples`.
- Do NOT build a "run only the affected tests" runner on top of `scripts/impact.mjs` — measured strictly worse (`dev-workflow.md#test-run-cost-curve`).
- `test_e2e/` wire harness (needs a live backend; CI job `e2e-wire` turns the run red, but red is not a gate — check the run yourself): `docker-compose up` at repo root, then `cd frontend; flutter test test_e2e`. Fresh accounts every run BY DESIGN (reuse ⇒ phantom bad-MAC); `docker compose restart backend` resets the in-memory register throttle. `dev-workflow.md#e2e-wire-harness`.
- `integration_test/` on-device acceptance (emulator/phone, CANNOT run in CI): `flutter test integration_test -d <deviceId>`. Re-run `native_content_store_device_test.dart` (destructive, LAST on purpose) after touching `lib/services/encryption/`, `auth_token_store.dart` or the audio seal path; `identity_recovery_durability_device_test.dart` after touching the persisted session-rebuild intent, the identity-warning set or the device-list rollback pin. `dev-workflow.md#on-device-acceptance`.
- Patrol runs only `patrolTest(...)` files; keep the four non-Patrol `*_device_test.dart` files on `flutter test integration_test -d`. Web leg is owner-owed, not a pending retry. `dev-workflow.md#patrol`.
- Local devices: emulator `--dart-define=BASE_URL=http://10.0.2.2:3000`; phone on WiFi `.\run_web_for_phone.ps1`; low-space Android `.\run_android_on_x.ps1` (needs `X:`). `dev-workflow.md#local-devices`.
- Android RELEASE APK: CI builds it unsigned from a `v<version>` tag, `..\sign-ci-apk.ps1` (repo root) signs it on the PC; `..\build-android.ps1` is the fallback (runbook `docs/runbooks/android-release.md`); `allowBackup=false` + `res/xml/data_extraction_rules.xml` — never relax. Signing/16KB/versionCode gates: `dev-workflow.md#android-release-apk`.
- Gradle cache corruption: `flutter clean` alone is not enough — `dev-workflow.md#gradle-cache-corruption`.
- Production web deploy: `git pull ; .\deploy-web.ps1` from the repo root on the PC, not the VM; never run `flutter build web` on the 2 GB VM. `dev-workflow.md#production-web-deploy`.

## 2. App architecture

- Entry: `lib/main.dart` initializes portrait lock, native Firebase/FCM background handler, pending push deep-link drain, then `FireplaceApp`.
- Providers: exactly 8 top-level `ChangeNotifierProvider`s: `AuthProvider`, `SettingsProvider`, `EncryptionProvider`, `FriendsProvider`, `ConversationsProvider`, `MessagingProvider`, `ConnectionProvider`, `PasscodeProvider` (8th added 2026-09-03 with the Passcode Lock; §10).
- Runtime wiring happens in `ConversationsScreen.initState`: provider references are connected, auth session is refreshed, then `ConnectionProvider.connect(userId, token, AppConfig.baseUrl)`.
- `ConnectionProvider` owns socket lifecycle and event routing. It waits for `socketReady` before its authenticated work (E2E init, own key status, plaintext sweep, device lists); the account socket carries no friend, chat or message list since Phase 4 step 5 (decision 86), and the client never emits an old-path event (`wire.md` "Step 5: the old path is gone").
- `ContactStore` (`lib/services/contacts/`): the client-owned contact list and the ONLY source of friends, blocked users, requests and the chat list (`FriendsProvider`/`ConversationsProvider` read it; a pre-box friend's chat id is its legacy conversation id, which names no server row). Opened by `ConnectionProvider.connect()` BEFORE the socket. Rules: `frontend/docs/e2e-invariants.md`.
- `MessagingProvider` is one `ChangeNotifier` split into part-files under `lib/providers/messaging/`: `history` (local records), `profile`, `events`, `send`, `decrypt`, `actions`, the `box*` files (box dispatch, friend read, sibling read, store, local rows, actions, receipts, relay, sync, alive) and `first_contact` (sender, plus `first_contact_relay`, `_receive`, `_accept`, `_end`, `_friend`). Core fields and `dispose` stay in `messaging_provider.dart`; extensions may use private fields. The send code (pump, send, resend, media send, withdraw and restore of unsent rows) is not a part file: it is `BoxMessageOutbox` in `lib/services/messaging/message_outbox.dart` (PR 2.3-2), reached through `_outbox`; `send.dart` keeps only the entry points.
- The device lists of the box and the frames whose seal may build a session are modules beside it, `DeviceLists` (`_lists`) and `DeviceSeals` (`_seals`, PR 2.4-1): a frame never times a lookup of a list that is held, a sender never builds a session. First contact still asks `EncryptionProvider` itself until step 2.5.
- `ChatRows` (`_chatRows`, PR 2.4-2) is the one owner of what is done to the messages a chat holds: finding one by its wire name, received actions and their park, pins, deletes and quotes, joining the stored rows to the chat on screen, countdowns, the read report and the seen mark. Storing and showing a message that ARRIVES stays in `box_store` until 2.4-4, the five wrappers that SEND an action in `box_actions` until 2.5. `markRead` and `mergeStored` run the shown-chat steps in two different orders, on purpose (program §10 row 23).
- Primary services: `SocketService` (Socket.IO auth + `enableForceNew()`), `ApiService` (REST), `EncryptionService` (Signal), `PushService`, `WebPushBridge`, `PushSwChannel`, `IncomingMessageSoundService`, `VoiceAudioCoordinator`.
- Navigation: `AuthGate` → restoring spinner while saved auth is being checked, then `AuthScreen` or `MainShell` (`IndexedStack`: Conversations/Contacts/Settings). **`MaterialApp.builder` wraps every route in `PortraitLockShell(child: PasscodeGate(child: …))`** — the passcode barrier must sit above the Navigator (§10). Desktop width >=600 uses sidebar/detail. Mobile chat entry uses `utils/instant_opaque_route.dart`: ENTRY opaque + zero-duration, POP a 180ms fade (reduce-motion skips it); `test/utils/instant_opaque_route_test.dart` guards both. `client-reference.md#navigation-and-chat-entry-route`.

## 3. Dart defines and versioning

- `BASE_URL`: `AppConfig.baseUrl`; dart-define wins, else `http://<browser-host>:3000`.
- `GIPHY_API_KEY`: dart-define only — no embedded fallback; an empty key disables GIF search rather than shipping a committed key. GIF search is also opt-in per device (`SettingsProvider.gifSearch`, plan C2): `GifPickerSheet.show` asks before the picker opens, and every Giphy request starts in the picker (search, previews, `sendGif`'s download of the picked GIF) — never call `sendGif` with a Giphy URL from anywhere else.
- `WEB_PUSH_VAPID_PUBLIC_KEY`: used by `PushService`; production build must pass the real public key. There is NO fallback — an empty define makes web-push subscribe fail loudly. The Docker web build (`frontend/Dockerfile`) does not pass it, so Docker-built web bundles have no web push at all.
- `GIT_COMMIT`, `BUILD_TIME`: used by `AppVersionInfo`; local scripts load them via `scripts/version_dart_defines.ps1`.
- App semver comes from `pubspec.yaml` through `package_info_plus`; it is not a dart-define.
- Settings footer label is ARB-localized, but value is `AppVersionInfo.displayLine`: `version · gitCommit · buildTime` with build time omitted when empty. For deploy freshness trust the commit, not just `version`.

## 4. PWA, push, and cache traps

- Web push SW: `web/web-push-sw.js`, registered at scope `/web-push-scope/` by `WebPushBridge`. Do not confuse it with Flutter's generated app service worker.
- `WebPushBridge.listenForNotificationClicks` must call `navigator.serviceWorker.startMessages()` after adding the message listener; WebKit queues messages forever without it.
- App → push-SW messages go through `PushSwChannel` using `getRegistration('/web-push-scope/')` and `reg.active.postMessage`. Do not use `serviceWorker.ready` / `.controller`; that targets Flutter's app SW.
- Push SW owns notification tray and app badge. It close-before-shows stable `conversation-<id>` tags because iOS WebKit does not replace same-tag notifications reliably.
- Web Push and silence: on an Apple endpoint (`web.push.apple.com`) EVERY push must post a notification inside `waitUntil` — Safari REVOKES the subscription after 3 silent ones; elsewhere a push may stay silent only while a visible page of ours is present. `web-push-sw.js` routes this through `isApplePushEndpoint()` (fails toward Apple) and `postAndClose()`: a `new_message` suppressed for the focused chat (decision 39) posts a silent card and closes it at once on Apple; it stays silent elsewhere. The box `notifier_challenge` follows the same rule since 0.2.123 (decision 164, amending 137): a silent card closed at once on Apple, nothing elsewhere. Since 0.2.124 (decision 165) the SW also keeps the challenge code in IndexedDB `fireplace-push/kv/notifier-code` (the page takes it through `PushBoxSource.keptCode`; its `postMessage` never reached the page on the owner iPhone) and `BoxNotifiers` keeps a no-code miss in `boxntf_v1` with a growing rest. Never add a data-only branch (`docs/contracts/wire.md`, box bullet "Client push registration (E9)").
- Box push (0.2.58, decisions 76-79, `docs/plans/metadata-privacy-decisions.md` E76a–E83): the PAGE posts a `local-card` message when a box message arrives while `isClientVisible` is false (`ConversationsProvider.postHiddenArrivalCard`); a Web Push box wake-up `{type:'new_message', n, c}` is mapped to its chat through IndexedDB `fireplace-push`/`kv` `box-nids` (`BoxPushNids`, nid → chat id, no names) and cards as "Umbra" under `conversation-<id>`; `box-wake` keeps the closed-app badge. The NATIVE app's equivalent of the page card is `BoxHiddenNotifier` (decision R81, ER81b): Android only, the same id 0 / tag `fireplace-message` card a bare FCM wake-up shows. Bump `SW_VERSION` with any change to `web-push-sw.js`.
- iOS killed/suspended PWA deep links: `clients.openWindow('/?notify_conv=...')` can lose the URL. SW persists `{conversationId, at}` in IndexedDB `fireplace-push/kv/pending-deep-link`; `main.dart` drains it before `runApp`.
- Android native push is data-only FCM → `flutter_local_notifications`; small icon is `@drawable/ic_stat_umbra` in notifications. Main plugin initialization still uses launcher icon; do not claim every native init path uses the drawable icon.
- Notification small/badge icon must be monochrome white-on-transparent. Full-color opaque PNGs become white squares.
- `deploy-web.ps1` validates generated `frontend/build/web/version.json`. If code does not change after deploy, run a clean build and hard-bust PWA cache by fully closing/reopening. Never uninstall/clear site data on a real user account.
- Cold-start boot loader `#fp-boot` (`web/index.html`, logic in `web/fp_boot.js`): keep the logic in the EXTERNAL same-origin file (inline needs a new CSP sha256) and one z-index BELOW `#fp-curtain`. It masks the cold ~15 s download, it does not shorten it. `client-reference.md#cold-start-boot-loader`.

## 5. E2E and local storage invariants

**Moved to `frontend/docs/e2e-invariants.md` (2026-09-10) — read it BEFORE touching `frontend/lib/services/encryption/**`, `encryption_service.dart`, `services/device_list/**`, `services/device_link/**`, `recovery_phrase.dart`, `content_key_canary.dart`, `e2e_lock_revoker.dart`, `providers/encryption_provider.dart`, the device-link gate / recovery-key screens, `secure_storage`/`localStorage`/IndexedDB access, anything that reads or writes Signal key material, or the reset/restore/link ceremonies**

## 6. Messaging and UI contracts

- Optimistic send: temp message (`id` = a monotonic NEGATIVE counter, `SENDING`, `tempId` = `temp_<millis>_<n>_<userId>` from `_newTempId()`, `<n>` a per-process counter so two sends in one millisecond never share it) → encrypt → box (`_sendOverBox`). A send with no box route (text or media) fails visibly instead: red row, kept on the device, 'Ponów' (decision 104, `BOX_RETRY_NO_ROUTE`); nothing is emitted to the server and nothing uploaded to it.
- Auto-scroll on new messages: decision is the pure `utils/chat_auto_scroll.dart` (`shouldAutoScrollOnNewMessages`) — OWN sends always scroll to newest (text/emote-panel/media alike); peer messages scroll only near-bottom, else unread badge. Do not rely on the keyboard-open `didChangeMetrics` scroll for send behavior — the emoji panel opens without the keyboard.
- Text edit: `messageEditEligible` gates own TEXT sent/delivered/read rows that have a local id and a wire id, within 15 minutes. `beginEditMessage` shows `EditPreviewBar`; `editMessage` applies the edit optimistically and sends it over the box by wire id (`_editOverBox`, never to the server); a failure reverts the optimistic content.
- Message model `copyWith` must include every field. Missing fields silently drop data.
- Reactions: quick row calls `MessagingActions.addReaction/removeReaction`; the chevron expands `FireplaceEmojiPicker` in place (never covers bubble/keyboard). Read `MediaQuery` inside the `OverlayEntry` builder, never the pre-overlay context. Test emoji selection through the suggested row keys only. `client-reference.md#reactions-context-menu`.
- Emoji glyphs MUST render with an emoji family as the PRIMARY `TextStyle.fontFamily` (`withEmojiFont` in `utils/jumbo_emoji.dart`), NOT Inter — a `fontFamilyFallback` alone does not fix the white-outline ❤️. Web draws them with the Noto Color Emoji the app SHIPS (`utils/emoji_font.dart`, built and pinned by `tool/emoji_font/`); every emoji the app offers must be in its cmap (`check.py` in CI + `test/utils/emoji_font_test.dart`). `client-reference.md#emoji-font`.
- Animated emoji (owner lifted the July ban 2026-12-20): ONLY via `AnimatedEmoji` (`widgets/emoji/`) — one-shot, reduce-motion = static, the glyph is the idle state; the lone jumbo plays when fresh + on tap, reaction chips on arrive/rise, the context menu's six on open. Assets come ONLY from the one shipped pack `assets/emoji/animated.zip` (Noto Animated Emoji, CC BY 4.0, credited in Settings) — never a fetch per emoji. `client-reference.md#animated-emoji`.
- Jumbo emoji: metadata stacks UNDER the emote in a side-aligned `Column` (never an inline `Wrap`) with `MessageMetadataRow.onChatSurface: true` + the received-side meta color (the sent color is white, invisible on a light chat background). `client-reference.md#jumbo-emoji`.
- Text-bubble metadata is a real `MessageMetadataRow` sibling (`Wrap` on the single-line path; `Column` WITHOUT an `Align` wrapper on multi-line/reply). Do not reintroduce timestamp-width subtraction, fake placeholder spans, `WidgetSpan` in message text, or `Stack`/`Positioned` timestamp overlays. `client-reference.md#text-bubble-metadata`.
- Pinned banner shows when `pinnedMessageId` + preview exist, even if the message is not loaded locally; tap scrolls to it among the rows the chat holds (there is no history fetch or pagination any more) and shows `snackbarPinnedMessageUnavailable` when it is not held.
- Reply preview uses type labels for encrypted media; never leak plaintext to backend snapshots.
- Provider cannot navigate directly. Use pending-consume patterns (`consumePendingOpen`, notification request/consume, friend request sent/accepted flags).
- Unread counts are this device's own (`ConversationsProvider._unreadCounts` / `_boxUnread`); no server count exists. `client-reference.md#unread-merge`.
- On reconnect for the same user, preserve conversations/friends and active conversation; the lists are read from the `ContactStore` (`hydrateFromStore`, `onContactsChanged`). `socketReady` and resume re-post the open chat to the push SW; the server is told neither the visible state nor WHICH chat is open (`pushClientState` is gone).
- **A chat screen shows and sends into ITS OWN chat** (`widget.conversationId`), whatever `activeConversationId` is: it lists only its rows (`_ownRows`, also for the new-message badge and the pinned jump), a pushed screen that is the top route takes the active slot back after the frame (`_scheduleTakeBackActiveChat`; never the embedded pane, which follows the active id), and the composer refuses to send on a mismatch (`composer-media.md`). Code that sets the active chat at desktop width must first leave a pushed chat route (`main_shell.dart`: notification tap, friend-accepted "open chat").
- **Both honeycombs speak one caption language: hex + 11px `w600` name underneath.** `client-reference.md#honeycomb-captions`.
- **Caption heights come from `measureCaptionHeight` (`utils/caption_metrics.dart`) — never a hand-rolled `TextPainter`.** `client-reference.md#caption-heights`.
- **`ChatHoneycombPicker` re-checks reduce-motion on EVERY `didChangeDependencies`, and latches only the `forward()`** — never hoist the `_entranceStarted` guard above the check. `client-reference.md#honeycomb-picker-reduce-motion`.
- **A pending outbound invitation says so in a word, not a glyph** (`invitationStatusPending`); `ContactNetworkView` stays l10n-free — strings are injected by `ContactsScreen`. `client-reference.md#pending-invitation-label`.
- **Honeycomb wire routing (`ContactHexLayout.routePath`):** vertical travel only inside a gap corridor, sideways only between rows; rim fan per CORRIDOR, never per contact; gap ties break OUTWARD. **Horizontal rails were rejected by the owner (2026-07-29); do not reintroduce them.** `client-reference.md#honeycomb-wire-routing`.
- **The Chats `+` badge must have a door:** the picker leads with `friendRequests` senders and routes them to `InvitationsScreen`; it NEVER accepts inline. `client-reference.md#chats-plus-badge`.
- **Profile photos are end to end, one per account, and every avatar widget takes the REFERENCE** (decision 138): `UserModel.avatar` (`ProfilePhotoRef`) decides ALONE — decrypted bytes from `ProfilePhotoCache.shared`, else initials; `HexAvatar`/`AvatarCircle`/`LocalNodeCore` take no URL, and nothing in the client loads a profile picture from the network. Pass `avatar:` at every one of those sites. The own photo changes only through `MessagingProvider.setOwnProfilePhoto`/`removeOwnProfilePhoto`; no `/users/profile-picture` or `/users/profile-photos/*` call exists. Rules and wire: `frontend/docs/e2e-invariants.md` ("A profile photo is ONE end-to-end file"), `docs/contracts/wire.md` "Profile photo".

## 7. Composer, media, and platform gotchas

**Moved to `frontend/docs/composer-media.md` (2026-09-10) — read it BEFORE touching `chat_input_bar*`, `composer*`, `chat_action_tiles*`, `web_file_input.dart`, attachment/picker code, `**/media*`, `**/video*`, `**/voice*`, `**/image*`, the iOS viewport pin, or anything keyboard-adjacent in the chat screen. **The 2026-08-19 composer rule lives here: nothing ships in the composer without a green repro AND the owner's explicit OK.****

## 8. Tests and localization

- Widget tests needing l10n must wrap `MaterialApp` with `AppLocalizations.localizationsDelegates` and `supportedLocales`.
- `SettingsScreen` tests need `RpgTheme.themeDataLight` because it expects `FireplaceColors` ThemeExtension.
- `use_build_context_synchronously`: capture providers with `context.read<>()` before first `await`.
- Fire-and-forget futures use `.ignore()`, not empty `catchError` hacks.
- Use `showTopSnackBar()` and ARB keys; `ScaffoldMessenger` covers chat input and hardcoded English is a regression.
- The 13 real-crypto round-trip tests (`media_crypto_service`, `passcode_kdf`, `sealed_audio_codec`, `native_content_store`) need the native webcrypto library: `cd frontend && dart run webcrypto:setup` (cmake + a C compiler; the dev PC has no MSVC, so they SKIP here). CI builds it for the services leg and sets `REQUIRE_NATIVE_WEBCRYPTO=1`, where `test/support/native_webcrypto.dart` makes a missing library FAIL instead of skip. Counts in root `CLAUDE.md` are the CI numbers (library present); a local run without it shows 13 more skipped.

## 9. UI design quality (anti-slop)

Full doctrine: `docs/design/flutter-ui-playbook.md` — read it before building or changing any UI. Load-bearing rules:

- **Look at it.** Every UI change closes the loop `launch once → edit → hot reload → runtime errors → screenshot → compare to docs/design/liquid-glass/after/*.png → iterate`, across every theme touched (`light`/`teal`/`dark`/`blue`/`cosmic`). Widget tests are not visual verification. **The Dart MCP is the middle of that loop** (probation: delete the `.omp/mcp.json` entry if unused 30 sessions after 2026-09-10). Run the render server as a BACKGROUND job — NEVER wait-to-finish on `flutter run`; a design-review subagent stays READ-ONLY on already-captured screenshots. Setup, readiness, probation check: `client-reference.md#ui-verification-loop-and-dart-mcp`.
- **Never invent values.** Use `RpgTheme` / `FireplaceColors.of(context)` / `GlassTheme.of(context)` tokens and `docs/design/liquid-glass/SPEC.md` metrics; no hardcoded `Color(0x...)` or font families in screens/widgets (spacing literals are fine).
- **Fonts are bundled, never fetched (plan C3).** Only Inter 400–800 and Archivo 900 ship (`assets/google_fonts/`, named `Family-Variant.ttf`) — plus, on web only, the emoji font (`assets/emoji/`, §6) — every Inter style comes from `RpgTheme._inter`, which adds the emoji fallback, and `main()` turns google_fonts' runtime fetching off: a new weight or family needs its file there AND an entry in `test/flutter_test_config.dart`, or it silently renders in the platform font.
- **Motion is capped and reduce-motion-aware.** Entrances 180–280 ms, `easeOut(Cubic)`, subtle distance; play entrances ONCE (not per provider rebuild); always honor `MediaQuery.disableAnimationsOf(context)`. Prefer Flutter built-ins (`AnimatedContainer`/`AnimatedSwitcher`/`Hero`); the only added UI deps are `skeletonizer` and `lottie` (animated emoji only). Reference impl: `conversation_list_skeleton.dart` (`client-reference.md#motion-reference-implementation`).
- **Motion BANNED zones** (§7 device-proven): composer/keyboard-adjacent blocks, the zero-duration `instant_opaque_route` chat entry, and message/emoji content — the one exception is `AnimatedEmoji` (§6). Animate lists, cards, buttons, loading, hero avatars instead.
- The user-level `flutter-frontend-design` skill is the Flutter-specific companion to the playbook (history: `client-reference.md#design-skills-history`).

## 10. Passcode Lock (app-level gate + web key wrapping; RELEASED — merged to master `d446a9d` 2026-09-06, live as 0.2.22)

**Moved to `frontend/docs/passcode-lock.md` (2026-09-10) — read it BEFORE touching `**/passcode*` (store, kdf, gate, provider, screens, curtain), `utils/privacy_curtain*`, `#fp-curtain` in `web/index.html`, `e2e_lock_revoker.dart`, KEK/wrapping code (`encryption/content_key_wrap.dart`, `fpwk1:` envelopes), the auto-lock timer, or the erase panel

