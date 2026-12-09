# Honey theme: warm black + honey-gold, honeycomb chat background, own-bubble accent fix in every theme

**Date:** 2026-12-09 · **Version:** 0.2.125 → 0.2.126 · **Tiers deployed:** web

## What was done
- `rpg_theme.dart`: new `'honey'` theme (`_honeySpec`, `themeDataHoney`, `*Honey` constants; own bubble = solid `accentHoney` with `inkHoney` text). Honey branches in `messageBubbleMetaColor`, `messageBubbleDeliveryTickColors`, `ephemeralAccent`. Contrast: ink on honey 9.1:1, meta 5.4:1, read tick 6.4:1.
- `glass_theme.dart`: `GlassTheme.honey`; fill alpha 0x99 keeps on-glass text ≥5:1 over a honey bubble (0x80 measured 3.9:1).
- Wiring: `settings_provider.dart` (theme set, `themeData`/`darkTheme`), `appearance_screen.dart` + `settings_screen.dart` (card, labels), ARB keys `appearanceThemeHoney`, `themeOptionHoney`, `appearanceBackgroundThemeDefaultHoneySubtitle`, `appearanceBackgroundHoneycomb` (PL "Miód").
- Background: `ChatBackgroundLayer.honeycomb` + `_HoneycombPainter` (`chat_background_pattern.dart`, static, reuses `hexPath`). `resolveChatBackground` now takes `themePreference`: theme default = starfield (cosmic), honeycomb (honey), plain (rest). Owner picked honeycomb.
- Own-bubble accent fix, ALL themes (owner OK): "Read more" (`text_message_content.dart`) and the reply quote bar/label/text (`chat_message_bubble.dart`, `voice_message_content.dart`, new `ReplyQuoteCard.mutedColor`) use the bubble foreground/meta instead of `colorScheme.primary`. Accent-on-own-bubble was 1.0 (honey), 1.46 (teal), 1.6 (blue), 3.1 (dark, cosmic), 4.3:1 (light).
- Boot: `web/index.html` theme-flash + curtain maps and `web/fp_boot.js` loader carry `honey`; CSP sha256 pair in `infra/nginx/security-headers.conf` regenerated.
- Composer: in Honey the emoji-picker toggle shows `BeeIcon` (new `widgets/input/bee_icon.dart`, painted, size/colour from `IconTheme`; drawn by a Fable 5.2 subagent after a first Sonnet bee was mush at 24 px) instead of the smiley; picker-open keeps the keyboard glyph, other themes keep the smiley (`chat_input_bar.dart`).
- `tool/preview/glass_preview.dart`: `theme=honey`, `bg=plain|glyphs`, newest own rows seeded with a reply, reactions and a long body.
- Out-of-repo: omp GLOBAL config (`~/.omp/agent/config.yml`) written twice: `task.agentModelOverrides.task` = Fable 5.2 + `task.prewalk` = false, then rewritten to the previous values (`@default`, prewalk on) at the owner's request; end state equals the original. Preview servers and headless Chrome stopped; `frontend/build/honey_preview*` is gitignored build output.

## Key files
- Edited: `frontend/lib/widgets/input/chat_input_bar.dart`, `frontend/lib/theme/{rpg_theme,glass_theme}.dart`, `providers/settings_provider.dart`, `models/chat_background_preference.dart`, `widgets/{chat_background_pattern,appearance_preview}.dart`, `screens/{appearance,settings}_screen.dart`, `widgets/message/{chat_message_bubble,message_context_menu_bubble_highlight,voice_message_content,text_message_content,reply_quote_card}.dart`, ARBs, `web/index.html`, `web/fp_boot.js`, `infra/nginx/security-headers.conf`.
- New: `frontend/lib/widgets/input/bee_icon.dart`, `test/theme/honey_theme_test.dart`, `test/support/wcag_contrast.dart` (helpers moved out of `cosmic_theme_test.dart`), `test/widgets/message/text_message_content_read_more_test.dart`.

## Verification
- CI: all 13 check runs `success` on `5995e381` (4 Flutter test legs, test-count verify, analyze, backend, e2e-wire, isolated probes, Web Lock probe, gitleaks, CodeQL x2).
- `flutter analyze --no-fatal-infos`: 0 errors/warnings. Dart lint ratchet (`scripts/dart-lint-ratchet.mjs`): 2463 → 2460, floor lowered.
- `node scripts/verify-csp-inline-hashes.mjs`: OK.
- Full `flutter test`: 4622 passed, 14 skipped (= CI 4635 + 1; 13 webcrypto skip locally). After the bee: `test/widgets/input` 145 passed.
- Deploy: `deploy-web.ps1` published 0.2.126 / `63041ed6`, `post-deploy-smoke.mjs` SMOKE PASSED (bundle commit, headers, boot). VM `security-headers.conf` re-installed (backup `~/nginx-security-headers.bak.<epoch>`), `nginx -t` ok; live CSP sha256 pair = `verify-csp-inline-hashes.mjs --print`.
- Owner opened 0.2.126 on his phone (installed PWA, Honey): "works, looks amazing". Which surfaces he opened is not recorded; treat only the theme as a whole as device-confirmed.
- Drives (preview harness, release build `--no-web-resources-cdn`, no backend): headless WebKit + real Chrome 158 headless. Honey chat on honeycomb and plain, chat list, appearance picker, boot splash with Honey saved (`#0B0907` page, honey loader), reply quote + Read more + reactions on own bubbles; the bee in the Honey composer next to the smiley in Graphite. Emoji in chips render only in real Chrome.
- NOT verified: Android native app, voice/image bubbles in Honey, other five themes after the accent change (unit-pinned only).

## Notes for next session
- Next action: none for Honey (owner confirmed on his phone).
- NOT verified on a device: voice/image own bubbles in Honey, reply quote and Read more on a phone, the five older themes' new own-bubble quote/toggle colours, Android native app.
- Recipe: preview = `flutter build web --release --no-wasm-dry-run --no-web-resources-cdn -t tool/preview/glass_preview.dart -o build/honey_preview`, serve with `npx http-server`, `?theme=honey&screen=chat[&bg=plain]`.
- Traps (also in traps.md):
  - Headless WebKit has no TLS: CDN CanvasKit never loads and emoji fonts render blank — build with `--no-web-resources-cdn`, check emoji in real Chrome.
  - `glass_preview.dart` seed minutes wrap at i=18: the newest rows are i=13..17, not 43..47.
  - `perl -pi` on Windows doubles CR in CRLF files; normalize bytes in Python instead.
