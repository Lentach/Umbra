# Web ships its own Noto Color Emoji; lone jumbo emoji and reactions animate (Noto Animated Emoji)

**Date:** 2026-12-20 · **Version:** unchanged (0.2.131; bump at release) · **Tiers deployed:** none

## What was done
- Owner: "okay do simplest plan" (research `docs/research/2026-12-animated-emoji.md`) — the July animated-emoji ban is lifted. Branch `feat/emoji-noto-animated`, PR #373 (NOT merged), two commits: `992896be` (font), `74b1929b` (animation).
- `frontend/tool/emoji_font/build.py` + `check.py` (new CI step in "Flutter analyze"): pinned Noto Color Emoji 2.057 → `assets/emoji/NotoColorEmoji.woff2` (1,996,568 B, `platforms: [web]`) with dedicated empty FE0E/FE0F glyphs; its OFL text ships with it.
- `lib/utils/emoji_font.dart` `EmojiFont`: registers the font under `kEmojiFontFamily`; `main()` starts it after the diag init; `AuthGate` keeps the signed-in app unbuilt until it is in (bounded 20 s → `EMOJI_FONT_LOAD_FAILED`). `RpgTheme` styles + `bodyFont` list the emoji family as fallback.
- `build_animated.py`: 119 Noto Animated Emoji (CC BY 4.0), sha-pinned in `animated.lock.json`, one asset `assets/emoji/animated.zip` (1,098,009 B). `lottie` 3.7.0, `archive` direct.
- `widgets/emoji/emoji_animations.dart` (pack, FE0F-free keys) + `animated_emoji.dart` (glyph idle, one play rest→rest at 30 fps, reduce motion = glyph). Wired: lone jumbo (`text_message_content.dart`, fresh < 15 s + tap), `ReactionChipsRow` (stateful; arrive/rise; bubble keeps it mounted empty), context-menu six (on open). Settings credit line (`settingsEmojiCredit`).
- Docs: frontend/CLAUDE.md §6/§9, client-reference `#emoji-font` + `#animated-emoji`, playbook, METADATA.md, traps (ban answered), CLAUDE.md §3 → 4898.
- Two-axis review (skill `code-review`, two Opus reviewers) → fixes in the review commit:
  - every Inter style now comes from one `RpgTheme._inter` that adds the emoji fallback (app-bar title, hint/label, buttons, `screenHeaderTitle` had none); a test walks all six themes;
  - the jumbo play belongs to its key (temp id first), carried across the optimistic → stored re-key by progress, never restarted (`AnimatedEmoji._keyedPlays`);
  - credit reads "Noto Color Emoji (OFL 1.1) · Animated Noto Emoji by Google (CC BY 4.0)" (research §7);
  - unused hooks deleted (`AnimatedEmoji.animations`, `EmojiAnimations` bundle); load failures use `recordDeduped`.
- Out-of-repo: dev stack `docker compose -p fireplace-emoji` (containers stopped, volumes `fireplace-emoji_pgdata`/`_media_storage` kept: accounts emojia/emojib/emojic) and AVD `umbra_emoji` (F:\Android\avd, kept, debug APK installed) were created for the drives; the temp venv `%TEMP%\emoji-venv` holds fonttools.

## Key files
- New: `frontend/lib/utils/emoji_font.dart`, `frontend/lib/widgets/emoji/{animated_emoji,emoji_animations}.dart`, `frontend/tool/emoji_font/*`, `frontend/assets/emoji/*`, `frontend/test/main/auth_gate_emoji_font_test.dart`, `frontend/test/widgets/emoji/animated_emoji_test.dart`.
- Edited: `frontend/lib/main.dart`, `theme/rpg_theme.dart`, `utils/jumbo_emoji.dart`, `widgets/message/{text_message_content,reaction_chips_row,chat_message_bubble,message_context_menu_overlay}.dart`, `screens/settings_screen.dart`, l10n ARBs, `pubspec.yaml`, `.github/workflows/ci.yml`, `test/utils/emoji_font_test.dart`.
- Plan + drive record (gitignored): `.planning/emoji-noto/task_plan.md`, shots in `.planning/emoji-noto/drive/`.

## Verification
- CI: green on `74b1929b` (PR #373, run 50572560270): every `ci.yml` job success, incl. the new "Verify the web emoji font" step and the test-count check; CodeQL + gitleaks success; "Build unsigned release APK" success (run 50572560388). Review fixes `7dedd35c`: every `ci.yml` job success (run 50579154960), incl. the test-count check at 4898.
- `flutter analyze --no-fatal-infos`: 0 errors/warnings; Dart lint ratchet 2458 → 2457 (floor not lowered). `check.py`: OK (1510 code points; 119 animations).
- Full `flutter test` local: 4883 passed, 14 skipped (13 = no native webcrypto) → CLAUDE.md 4896 / 1; verifier says "not drift". Review round: 4885 passed, 14 skipped → CLAUDE.md 4898 / 1, verifier "not drift"; lint ratchet 2457. Two earlier full runs each failed ONE `audio_reseal_test.dart` case (a different one each time; untouched code; passes alone and in the third full run) — local flake, not chased.
- Mutants: C1 AuthGate gate clause dropped → red; cmap line 1F525 removed → red; `.timeout(timeout)` dropped from `EmojiFont` → the stalled-load test times out at 30 s (red). C2 6/6 killed (playOnceKey, reduce motion, count fell, freshness, FE0F key, conditional chip row).
- Drive, release web, own dev stack :3000, accounts emojia/emojib (headless Chromium, resource-timing log):
  - zero `notocoloremoji` requests on auth, chat list, chat, composer, picker (all tabs), context menu, reactions, cold reload; external = Roboto + Noto Sans Symbols only;
  - ☀️ colour (jumbo + inline); one `animated.zip` request per page; jumbo 🔥 animates on arrival; the six animate on open; chip animates on add; `prefers-reduced-motion` keeps a fresh 😂 pixel-identical; tap replays; credit line shown.
- Drive, Android (fresh AVD `umbra_emoji`, debug APK, emojic): APK has `animated.zip`, no woff2; lone ❤️ beats; bar animates; 🔥 chip animates.
- Review round, red first: the re-key test failed on the old code ("not cut by the re-key"); mutants killed: wire-first key, resume from 0, dispose forgets progress, done not recorded, one raw `GoogleFonts.inter` hint style. Web drive on the rebuilt app: the sender's own lone 🔥 animates for ~0.8 s through the stored-row re-key, then the glyph (`c6-a-own-strip.png`); network unchanged (Roboto + Noto Sans Symbols only, one pack request); new credit line shown.
- NOT verified: iOS, iPhone PWA, a real Android phone, low-end performance. No chat title can hold an emoji today (`register.dto.ts:12`: ASCII letters, digits, `_`), so the theme fix is proven by the test, not by a drive.

## Notes for next session
- Next action: when CI is green on #373, report to the owner and wait for the merge OK; at merge, LATEST.md may conflict with master (resolve by keeping both entries, five max). Release = bump PATCH then `deploy-web.ps1`; the APK needs no change beyond the pack.
- Owner-owed: (1) composer draws ☀/❤ monochrome (Inter has U+2600/U+2764; fixing touches the composer, which needs his OK); (2) chip animation is subtle at 12 px — bigger overflow play?; (3) Roboto/Noto Sans Symbols still from Google (layer 3).
- Review findings left open, each a decision: a lone emoji received > 15 s after it was SENT (it waited in the box, or the sender's clock lags) never plays — "fresh" is the sender's `createdAt`; a font that fails or exceeds 20 s lets the engine fetch Google's emoji again (fail-open by design, recorded once in the diag log); the pack is 119 animations without the phone measurement research §9.2 asked for before widening; no `RenderCache.raster` (research §7) — one-shot plays, documented in client-reference.
- Pre-existing bug found, not fixed: the long-press replica of a jumbo emoji overflows ~13 px (overlay pins it to the live emote height; replica adds 16/10/16/8 padding) — `message_context_menu_overlay.dart` ~497 / `message_context_menu_bubble_highlight.dart`.
- Drive recipe: `.planning/emoji-noto/task_plan.md` (resource-timing buffer in `evaluateOnNewDocument`, `browser` tab.run takes args, fresh AVD via avdmanager). Stack/AVD cleanup state is recorded there.
- Traps: appended to `docs/agents/traps.md` (Composer, Android, Agent tooling).
