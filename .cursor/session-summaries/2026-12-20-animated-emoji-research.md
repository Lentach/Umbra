# Animated emoji and own emotes researched; the July ban stands until the owner answers three decisions

**Date:** 2026-12-20 · **Version:** unchanged (web 0.2.130) · **Tiers deployed:** none

## What was done
- New `docs/research/2026-12-animated-emoji.md` (626 lines): consolidated verdict §1–§9 + two full primary-source reports as appendices A (Telegram, Signal, WhatsApp, Matrix) and B (asset sets, Flutter renderers, authoring, distribution). Indexed in `docs/research/README.md` § Product research.
- Verdict recorded there: animated standard emoji are feasible client-only (Noto Animated Emoji, CC BY 4.0, 881 icons; `lottie` 3.7.0; no wire change, no locked path); an own "Umbra pack" is an art problem plus an encoding decision; user-made packs need server storage + a wire field (messaging lock).
- **The ban is NOT lifted.** The owner discarded animated emoji on 2026-07-02 (`2026-07-02-session-jumbo-emoji.md`: copyright + CDN metadata leak); it still reads "no animated emoji, ever" in `frontend/CLAUDE.md:76`, `frontend/docs/client-reference.md:23`, `docs/design/flutter-ui-playbook.md:60`. The research shows both reasons are solvable; only the owner can lift it.
- No code changed. Out-of-repo changes: none.

## Key files
- New: `docs/research/2026-12-animated-emoji.md`.
- Edited: `docs/research/README.md` (index row).
- Read only (load-bearing): `frontend/lib/utils/e2e_envelope.dart:264,786-792` (a reaction is any string ≤ 64 UTF-8 bytes), `frontend/lib/widgets/message/message_context_menu_overlay.dart:44` (quick reactions), `frontend/lib/utils/jumbo_emoji.dart`, `docs/plans/2026-12-15-messaging-refactor-program.md` §5 (lock), Flutter SDK `engine/src/flutter/lib/web_ui/lib/src/engine/font_fallback_data.dart:9-55` and `configuration.dart:360-362`.

## Verification
- CI: Secret scan (gitleaks) + CodeQL success on `e331fc3c`; `ci.yml` does not run on docs-only pushes.
- Asset sizes in appendix B were measured by the research agent with `curl` against `fonts.gstatic.com` (8 emoji + a 30-icon sample); licences quoted from each project's own page or LICENSE.
- Local toolchain: Flutter 3.44.6, Dart 3.12.2 (read from the SDK). Docs-only: no device drive owed.
- Blind quiz: 12/12 from repo files (fresh Opus helper, read-only). It found one real conflict, confirmed in source and now recorded in the research doc §4: the composer approval gate.
- NOT verified: `lottie` 3.7.0 resolving against our pins (`flutter pub get` never run); the B2 Unicode-tag encoding (§5); scroll cost of several Lottie views at once; `lottie` colour override on 3.7.0.

## Notes for next session
- Next action: none for an agent until the owner answers `docs/research/2026-12-animated-emoji.md` §9. This is a side track; it does not change the messaging refactor's next action.
- Owner-owed: (1) lift the 2026-07-02 ban for bundled CC BY assets with no per-emoji fetch? (2) first slice = option A only (jumbo single emoji + the six quick reactions), measured on a phone? (3) own emotes: art style (Lottie / pixel / code-drawn), who draws, B1 plaintext shortcode now or B3 envelope field after the lock?
- If the ban is lifted: edit the three ban lines in the same commit as the feature; `lottie` must stay < 3.8 (3.8.x needs Flutter ≥ 3.47); add the CC BY attribution to Settings → About.
- The picker is a composer surface. Pre-existing doc conflict, not resolved here: `.omp/RULES.md:4` and `.omp/WATCHDOG.md:9` demand a green repro AND the owner's explicit OK; `frontend/docs/composer-media.md:3` says the owner lifted the OK gate on 2026-09-19. Ask the owner which stands before touching the picker.
- Before choosing B2 (fallback emoji + invisible TAG characters): test that Noto on CanvasKit and Android draws only the base emoji, that `characters` keeps one grapheme, and that `jumbo_emoji.dart`'s regex accepts it.
- Separate fix worth an issue: web static emoji load 12 Noto subset fonts from `fonts.gstatic.com`; the engine's `fontFallbackBaseUrl` allows self-hosting them.
- Transcript: `read session://01a290c7-4127-76e6-8c20-548c6129253a` (this PC only).
- Traps (also in `docs/agents/traps.md`): per-emoji asset files leak to our own server; `commit.draft().only()` skips a `write`-created file until `take()`; owner-owed ban review.
