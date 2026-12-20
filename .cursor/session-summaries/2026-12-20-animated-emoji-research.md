# Animated emoji and own emotes researched; the July ban stands until the owner answers three decisions

**Date:** 2026-12-20 · **Version:** unchanged (web 0.2.130) · **Tiers deployed:** none

## What was done
- New `docs/research/2026-12-animated-emoji.md` (626 lines): consolidated verdict §1–§9 + two full primary-source reports as appendices A (Telegram, Signal, WhatsApp, Matrix) and B (asset sets, Flutter renderers, authoring, distribution). Indexed in `docs/research/README.md` § Product research.
- Verdict recorded there: animated standard emoji are feasible client-only (Noto Animated Emoji, CC BY 4.0, 881 icons; `lottie` 3.7.0; no wire change, no locked path); an own "Umbra pack" is an art problem plus an encoding decision; user-made packs need server storage + a wire field (messaging lock).
- **The ban is NOT lifted.** The owner discarded animated emoji on 2026-07-02 (`2026-07-02-session-jumbo-emoji.md`: copyright + CDN metadata leak); it still reads "no animated emoji, ever" in `frontend/CLAUDE.md:76`, `frontend/docs/client-reference.md:23`, `docs/design/flutter-ui-playbook.md:60`. The research shows both reasons are solvable; only the owner can lift it.
- Follow-up (owner: "old Android emoji even on the iOS PWA"): research doc §10 sizes the static emoji options. Flutter web always draws Noto (never Apple), and 3.44.6 fetches a 2024-08 build (2.047) from Google; full Noto 2026 = 2.00 MB woff2, Twemoji (2021 set) = 0.49 MB; any `fonts:` entry blocks startup, `FontLoader` is the lazy path.
- **New owner rule, "no hotfixes: fix the cause, properly"**: root `CLAUDE.md` §1, `.omp/RULES.md` (injected), `.omp/WATCHDOG.md` Blockers. `AGENTS.md` left alone (its 3 000-byte target; it points at §1).
- No code changed. Out-of-repo changes: none (throwaway probe apps under `%TEMP%/emoji-probe*`, deleted; a `pip --target` copy of fontTools; nothing installed globally).

## Key files
- New: `docs/research/2026-12-animated-emoji.md`.
- Edited: `docs/research/README.md` (index row).
- Read only (load-bearing): `frontend/lib/utils/e2e_envelope.dart:264,786-792` (a reaction is any string ≤ 64 UTF-8 bytes), `frontend/lib/widgets/message/message_context_menu_overlay.dart:44` (quick reactions), `frontend/lib/utils/jumbo_emoji.dart`, `docs/plans/2026-12-15-messaging-refactor-program.md` §5 (lock), Flutter SDK `engine/src/flutter/lib/web_ui/lib/src/engine/font_fallback_data.dart:9-55` and `configuration.dart:360-362`.

## Verification
- CI: Secret scan (gitleaks) + CodeQL success on `e331fc3c`; `ci.yml` does not run on docs-only pushes.
- Asset sizes in appendix B were measured by the research agent with `curl` against `fonts.gstatic.com` (8 emoji + a 30-icon sample); licences quoted from each project's own page or LICENSE.
- Local toolchain: Flutter 3.44.6, Dart 3.12.2 (read from the SDK). Docs-only: no device drive owed.
- Blind quiz: 12/12 from repo files (fresh Opus helper, read-only). It found one real conflict, confirmed in source and now recorded in the research doc §4: the composer approval gate.
- Startup bytes measured on prod 0.2.130 (Playwright + CDP, cache off): 15.97 MB / 17 requests; font files sized with `curl` + fontTools (woff2 re-encode).
- Emoji → Google chunk mapping measured on a throwaway Flutter 3.44.6 release app, 22 cold-cache cases (research doc §11 has the recipe): ZWJ sequences pull chunk 8, never chunk 1; chunk 1 = flags plus plain 🌈 ☠️ 🏁; a warm second load sends nothing to Google.
- NOT verified: `lottie` 3.7.0 resolving against our pins (`flutter pub get` never run); the B2 Unicode-tag encoding (§5); scroll cost of several Lottie views at once; `lottie` colour override on 3.7.0; a `.woff2` in `fonts:` (no build); Twemoji COLRv0 on our CanvasKit; a `fontFallbackBaseUrl` mirror.

## Notes for next session
- Next action: none for an agent until the owner answers `docs/research/2026-12-animated-emoji.md` §9. This is a side track; it does not change the messaging refactor's next action.
- Owner-owed: (1) lift the 2026-07-02 ban for bundled CC BY assets with no per-emoji fetch? (2) first slice = option A only (jumbo single emoji + the six quick reactions), measured on a phone? (3) own emotes: art style (Lottie / pixel / code-drawn), who draws, B1 plaintext shortcode now or B3 envelope field after the lock?
- If the ban is lifted: edit the three ban lines in the same commit as the feature; `lottie` must stay < 3.8 (3.8.x needs Flutter ≥ 3.47); add the CC BY attribution to Settings → About.
- The picker is a composer surface. Pre-existing doc conflict, not resolved here: `.omp/RULES.md:4` and `.omp/WATCHDOG.md:9` demand a green repro AND the owner's explicit OK; `frontend/docs/composer-media.md:3` says the owner lifted the OK gate on 2026-09-19. Ask the owner which stands before touching the picker.
- Before choosing B2 (fallback emoji + invisible TAG characters): test that Noto on CanvasKit and Android draws only the base emoji, that `characters` keeps one grapheme, and that `jumbo_emoji.dart`'s regex accepts it.
- Separate fixes worth issues: (a) gzip/brotli for `main.dart.js` + `canvaskit.wasm` on prod (~9.9 MB per first load); (b) web static emoji load 12 Noto subset fonts from `fonts.gstatic.com`; `fontFallbackBaseUrl` can self-host them, but it re-bases all 724 fallback fonts and the chunk map is compiled for the 2024 split (research doc §10 caveats).
- Owner-owed (new): which static emoji style (Noto 2026 / Twemoji / Fluent / own) before any animation work; a side-by-side render in our bubbles was offered, not built.
- `docs/METADATA.md:46` and `docs/agents/traps.md:116` say Roboto loads from Google "on every page load"; measured: cold cache only. Not edited (public privacy text: owner's wording call).
- Fix design (research doc §12, probe-tested): owned emoji font with full cmap coverage + coverage check + own-origin fallback mirror + smoke assertion; a mirror alone is not the fix. Owner owes the style pick before layer 1.
- Layer 1 ordering (measured): emoji UI must wait for the font future; text rendered before the font registers fetches Google chunks (first-frame and 300 ms renders did; the gated render did not). Layer 1 alone does not keep Google out.
- Style side-by-side rendered in the real bubble replica, light + dark (research doc §13; grids at `.planning/emoji-style/`, this PC only): both Fluent builds lack country flags and the family sequence. A current Twemoji 17 was BUILT here (nanoemoji, 593 s): 0.62 MiB woff2, 3,944/3,944 Emoji 17.0 sequences, rendered clean; Noto 2.057 1.90 MiB, 3,944/3,944; the 2021 Mozilla Twemoji (0.47 MiB) misses 320. Owner owes the pick.
- Correction: Microsoft's animated Fluent set IS free (`microsoft/fluentui-emoji-animated`, MIT, since 2024-10; 746 emoji, APNG 256 px at 1.2–1.8 MB each). Research doc §2/§6 fixed; appendix B §1.2 is outdated on this point. Unlicensed GitHub rips (Telegram, scraped Fluent) stay off-limits.
- Transcript: `read session://01a290c7-4127-76e6-8c20-548c6129253a` (this PC only).
- Traps (also in `docs/agents/traps.md`): per-emoji asset files leak to our own server; `commit.draft().only()` skips a `write`-created file until `take()`; owner-owed ban review.
