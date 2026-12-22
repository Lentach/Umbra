# Animated emoji and our own emotes — research (2026-12-20)

**Question (owner, 2026-12-20):** can Umbra get Telegram-style animated emoji, and should we make our own emotes?
Primary sources only; every external claim carries its URL here or in the appendices (A: Telegram and E2E peers, B: assets, renderers, authoring). Repo facts cite `path:line` as of master on 2026-12-20. `[UNVERIFIED]` = not confirmed by a source or a run.

## 1. Verdict

1. **Animated standard emoji: yes, and it is cheap.** Client-only rendering, the message stays plain Unicode: no wire change, no file in the messaging lock. Asset: Google **Noto Animated Emoji** (CC BY 4.0, 881 animated emoji; all six quick reactions present). Renderer: `lottie` **3.7.0** (3.8.x needs Flutter ≥ 3.47; we pin 3.44.6). Shipped inside the app, never fetched per emoji.
2. **Our own emotes ("Umbra pack"): feasible; the art is the cost, not the code.** The real decision is how a custom emote travels inside an E2E message (§5): a plaintext convention works today, a proper envelope field waits for the lock to end.
3. **User-made packs (Telegram custom emoji / Signal stickers): not now.** They need encrypted blob storage plus a wire field — server work inside the locked messaging area. Signal's pack-key model is the template when the time comes; Matrix's (plaintext packs on the server) is the one to avoid.

## 2. The July ban, and why both of its reasons are now solvable

- On 2026-07-02 the owner discarded animated emoji: "copyright + E2E metadata leak; a CDN fetch per emoji would reveal message content to the network" (`.cursor/session-summaries/2026-07-02-session-jumbo-emoji.md`). It is recorded as "no animated emoji, ever" in `frontend/CLAUDE.md:76`, `frontend/docs/client-reference.md:23` and `docs/design/flutter-ui-playbook.md:60`.
- **Copyright** — that holds for Telegram and Apple (appendix A §3, B §1.5, §1.6). It does not hold for Noto Animated Emoji (CC BY 4.0, attribution only, no share-alike, B §1.1) nor for Microsoft's official animated Fluent set (MIT, §6 correction).
- **Metadata leak** — that holds for hot-linking `fonts.gstatic.com` (where Noto's assets live) or any CDN. Bundling removes the third party. One more step is needed: lazy **per-emoji files from our own origin would tell our server which emoji a user rendered**, and the server is inside the E2E threat model. So on web the animations ship as **one pack blob** fetched whole; on Android they are APK assets (§7).
- **The third, unstated cost** — the playbook bans motion on the messaging hot paths for performance (`docs/design/flutter-ui-playbook.md:54-62`). Mitigation: play once on arrival and on tap (Telegram's own rule), 30 fps, raster render cache, static `rest` frame under reduce-motion.
- If the owner lifts the ban, the three doc lines above change in the same commit as the feature.

## 3. Side finding: static emoji already leak coarsely on web

The web engine draws emoji with Noto Color Emoji split into **12 subset fonts**, fetched from `https://fonts.gstatic.com/s/` the first time a glyph from a subset is missing (Flutter SDK 3.44.6: `engine/src/flutter/lib/web_ui/lib/src/engine/font_fallback_data.dart:9-55`, default base URL `configuration.dart:360-362`; repo trap `docs/agents/traps.md:116`). Google learns a subset, not the exact emoji, and the HTTP cache hides repeats. The engine exposes `fontFallbackBaseUrl` (`configuration.dart:361`), so self-hosting the fallback fonts closes this independently of any animation work.

## 4. Repo state today

| Surface | Where | Fact |
|---|---|---|
| Picker | `frontend/lib/widgets/emoji/fireplace_emoji_picker.dart:9-20` | `emoji_picker_flutter ^4.5.4`, suggested row of 10 |
| Quick reactions | `frontend/lib/widgets/message/message_context_menu_overlay.dart:44` | 👍 ❤️ 😂 😮 😢 🔥 |
| Jumbo emoji | `frontend/lib/utils/jumbo_emoji.dart` | emoji-only messages drawn outside the bubble, static, Telegram size tiers |
| Reaction wire | `frontend/lib/utils/e2e_envelope.dart:264,786-792` | `react` box envelope; `emoji` is ANY non-empty string ≤ 64 UTF-8 bytes |
| Reaction chip | `frontend/lib/widgets/message/reaction_chips_row.dart` | the string drawn as text with the emoji font |
| Lock | `docs/plans/2026-12-15-messaging-refactor-program.md` §5 | providers/messaging, services/box, services/messaging, connection, `backend/src/box`; the render layer above is outside it |
| Composer | `.omp/RULES.md:4`, `.omp/WATCHDOG.md:9` vs `frontend/docs/composer-media.md:3` | a picker change is a composer change: a green repro always; the owner's explicit OK per `.omp/RULES.md`, lifted on 2026-09-19 per `composer-media.md`. Settled 2026-12-22: lifted, `.omp/` follows |
| Web caching | `frontend/web/web-push-sw.js` | no `fetch` handler, so assets rely on the HTTP cache only (B §4) |
| Toolchain | local SDK | Flutter 3.44.6, Dart 3.12.2 (`lottie` 3.7.0 needs Dart ≥ 3.11; `pub get` not run) |

## 5. Options

| | What users get | Wire change | Locked paths | Third-party fetch | Cost driver |
|---|---|---|---|---|---|
| **A. Animated standard emoji** | lone emoji and reactions animate once; picker stays static | none | none | none (bundled) | new `lottie` dep, perf on device |
| **B. Umbra emote pack** | our own emotes in picker, messages, reactions | none (B1/B2) or yes (B3) | none (B1/B2) | none (bundled) | artwork |
| **C. Tap interactions** | tapping a big emoji plays a full-screen effect both sides see | yes: new ephemeral E2E event (Telegram rides typing, A §1) | yes | none | protocol + lock |
| **D. User-made packs** | anyone creates and shares packs | yes + server storage | yes | our media volume only (Signal model) | biggest |

**How an own emote travels (B):**
1. **B1 — plaintext shortcode** `:ub_ember:`. No wire change; the reaction field already accepts it (≤ 64 B). Old clients (non-updated APKs: Play cannot force updates, `docs/agents/traps.md:526`) and anything that shows raw text (chat-list preview, notification body) show the literal until mapped.
2. **B2 — Telegram's "wrap one fallback emoji" idea inside plaintext**: a normal emoji followed by invisible Unicode TAG characters naming the emote, so old clients show the plain emoji. `[UNVERIFIED]`: that Noto/CanvasKit/Android render the base emoji cleanly and that `characters` keeps it one grapheme; the jumbo regex would also need to accept it. Needs a test before it is chosen.
3. **B3 — an entity field** `{offset, length, emoteId}` wrapping one fallback emoji (Telegram's `messageEntityCustomEmoji`, A §2). Cleanest; a wire change, so after the lock.

## 6. Ready-made sets (detail: appendix B §1)

| Set | License | Animated? | Usable |
|---|---|---|---|
| Noto Animated Emoji (Google) | CC BY 4.0 | yes, 881 (Lottie, 512 px WebP/GIF/AVIF) | **yes**, credit in About |
| Fluent Emoji (Microsoft) | MIT (static repo and `microsoft/fluentui-emoji-animated`) | yes, 746 emoji (2,241 files with skin tones), APNG 256 px | **yes**, but heavy: 1.2–1.8 MB per APNG (measured: 👍 ❤️ 😂 🔥), so a re-encode is mandatory; the static set has no country flags (§13) |
| Twemoji (jdecked fork) | CC BY 4.0 graphics | no | static only |
| OpenMoji | CC BY-SA 4.0 | no | share-alike would bind our derivatives |
| Telegram, Apple | no grant / SLA forbids | — | **no** |

**Correction (2026-12-20, after the appendices were written):** appendix B §1.2 and §5 call the animated Fluent set unlicensed, citing a 2023 maintainer comment (issue #51). That is outdated: Microsoft published `github.com/microsoft/fluentui-emoji-animated` (organization `microsoft`, created 2024-10-07, `LICENSE` = MIT, "Animated PNGs, size 256x256px … Not all emoji are animated"). Third-party scrapes (`Tarikul-Islam-Anik/Animated-Fluent-Emojis`, `…/Telegram-Animated-Emojis`, licence NOASSERTION) stay off-limits: a repo without a licence grants nothing.

Measured Noto Lottie: 8–68 KB raw, 2–12 KB gzipped per emoji; 512 px WebP 0.16–0.62 MB (unusable). A curated 50–100 subset as gzipped JSON ≈ 0.7–1.5 MB.

## 7. Renderer and distribution (detail: appendix B §2, §4)

- **`lottie` 3.7.0**: pure Dart, works on CanvasKit and Android, no runtime fetch. Use `RenderCache.raster`, `FrameRate(30)` (Noto is 60 fps), play once, render the `rest` marker under `MediaQuery.disableAnimationsOf`. Open web issues to drive against: #174 (BlendMode.clear), #134 (clipping), #390 (memory).
- **Rejected**: Rive (2.86 MB WASM from jsDelivr by default, paid editor seat), `dotlottie_flutter` (jsDelivr hard-coded, one platform view per animation), `thorvg` (no web), `fastlottie` (3 weeks old), raster WebP (2–6× the bytes, 1 MiB per decoded 512² frame).
- **Distribution**: Android — APK assets. Web — one pack file (zip of `.json.gz`) fetched whole on first use or at idle, so the server sees "has animated emoji", never which one. No hot-linking `fonts.gstatic.com`. Attribution line in Settings → About: "Animated Noto Emoji by Google, CC BY 4.0" + license link + "modified" if we trim frames.
- **Not measured**: the cost of several Lottie animations visible at once in a scrolling chat. No primary benchmark exists; it has to be driven on a phone.

## 8. Making our own emotes (detail: appendix B §3)

| Path | Tooling | Size per emote | Fit |
|---|---|---|---|
| Lottie | Glaxnimate (free, GPL tool), After Effects + Bodymovin, LottieFiles Creator ($9.99/user/mo billed annually) | Telegram cap ≤ 64 KB, typical < 30 KB, ≤ 3 s, 512² canvas | same renderer as A; vector, crisp at every size; needs a motion designer |
| Pixel-art animated WebP | any pixel editor + `img2webp`; PixelLab is available in this environment | ~8–20 KB at 32 px (measured proxy) | no new dep; crisp only at integer scales; stylised look |
| Code-drawn glyphs | `CustomPainter` path data, as `frontend/lib/widgets/console_glyphs.dart` already does | ~0 | theme-tintable, no dep; hand work per emote |

Lottie colors can be overridden at runtime (dynamic properties), which would let an Umbra pack follow the five themes `[UNVERIFIED against 3.7.0]`.

## 9. Owner decisions

1. Lift the 2026-07-02 ban for bundled, CC BY-licensed assets with no per-emoji fetch?
2. First slice: A only (jumbo single emoji + the six quick reactions), measured on a phone before widening?
3. Own emotes: which art direction and who draws them; B1 now or wait for B3?

## 10. Static emoji style and startup cost (added 2026-12-20, after the owner saw "old Android emoji" on an iPhone PWA)

**Why iOS shows Android-style emoji.** Flutter web draws every glyph itself through CanvasKit and cannot reach the system's Apple Color Emoji; it downloads Noto Color Emoji from `fontFallbackBaseUrl` instead (default `https://fonts.gstatic.com/s/`, Flutter SDK `engine/src/flutter/lib/web_ui/lib/src/engine/configuration.dart:360-362`). The `'Apple Color Emoji'` entry in `frontend/lib/utils/jumbo_emoji.dart:88` only matters on native iOS. **Measured** (fontTools on the downloaded files): the chunks Flutter 3.44.6 requests are Noto **2.047, built 2024-08-27** (COLRv1); Google Fonts serves **2.055, built 2026-09-09**; GitHub's full font is **2.057, 2026-09-11**. Same Noto art family: the gap is newer emoji and fixes, not a different look.

**Startup baseline (measured, Playwright + CDP `encodedDataLength`, cache off, prod 0.2.130 login screen):** 15.97 MB over 17 requests. `main.dart.js` 8.57 MB and `canvaskit.wasm` 5.76 MB arrive **uncompressed** (`curl` shows no `Content-Encoding` for `Accept-Encoding: gzip, br`); `gzip -9` makes them 2.21 MB + 2.19 MB. Fonts today: ~1.25 MB (Inter ×3, Archivo, MaterialIcons, CupertinoIcons, plus Roboto 64 KB and Noto Sans Symbols 69 KB from `fonts.gstatic.com`).

**Every `pubspec.yaml` `fonts:` entry downloads before the app starts.** Engine init awaits `loadAssetFonts` over the whole `FontManifest.json` (`initialization.dart:159,224`; `canvaskit/fonts.dart:100-112`). The prod network log confirms it: `CupertinoIcons.ttf` (0 uses in `frontend/lib`) is fetched at +2.65 s next to `canvaskit.wasm`. A font loaded through the asset bundle at run time (`FontLoader`), the way `google_fonts` loads Inter (not in the manifest, fetched at +3.1 s), is the lazy path, and it works for ANY style.

| Option | Look | Added before first paint | Cost at the first emoji | Who learns something | Licence |
|---|---|---|---|---|---|
| Today | Noto 2.047 (2024) | 0 | one chunk from Google: 5.7–709 KB (chunk 0 = 709 KB); all 12 = 2.01 MB | Google: which of 12 chunks | OFL 1.1 |
| Self-host the engine chunks (`fontFallbackBaseUrl`) | Noto 2.047 | 0, and Roboto's 64 KB moves off Google too (`canvaskit/fonts.dart:17-18` builds its URL from the same base) | same chunks, from us | our server: which chunk | OFL 1.1 |
| Noto 2.057 full font in `fonts:` | Noto 2026 | +2.00 MB as woff2, +5.04 MB as TTF (prod does not compress) | 0 | nobody | OFL 1.1 |
| Noto 2.057 via `FontLoader` on the first emoji | Noto 2026 | 0 | 2.00 MB once | our server: "has seen an emoji" | OFL 1.1 |
| Twemoji, Mozilla COLR build 0.7.0 | Twemoji 14 (2021 set) | +0.49 MB woff2 / +1.47 MB TTF in `fonts:`, or 0 via `FontLoader` | 0 / 0.49 MB once | nobody / our server, coarse | CC BY 4.0 art, Apache-2.0 code |
| Twemoji current (jdecked v17) or Fluent flat | X/Discord or Microsoft look | no font ships; we would build one from the SVGs (`nanoemoji`) | not measured | as above | CC BY 4.0 / MIT |
| Noto 3D (new in `googlefonts/noto-emoji`) | 3D | fonts are 35.6–229 MB (LFS pointer sizes) | not viable as a font | — | OFL 1.1 `[inference: same LICENSE file]` |

Caveats, all `[UNVERIFIED]` until built: `fontFallbackBaseUrl` re-bases all 724 engine fallback fonts (`font_fallback_data.dart`), so a mirror must carry every file a user may need or that script shows tofu; the engine's code-point→chunk map is compiled for the v32 split, so serving 2.055+ art means re-subsetting it into those 12 sets, and emoji newer than the map still will not render; a `.woff2` listed in `fonts:` should decode (Roboto's woff2 goes through the same `_downloadFont` → `MakeFreeTypeFaceFromData` path) but was not built; Twemoji's COLRv0 was not rendered on our CanvasKit.

**Cheapest real win is not emoji:** turning on gzip/brotli for `main.dart.js` and `canvaskit.wasm` saves ~9.9 MB per first load, five times what any emoji font costs.

## 11. What a web emoji fetch tells Google (measured 2026-12-20)

**Recipe.** A throwaway Flutter 3.44.6 app (`flutter create --platforms web --empty`, `flutter build web --release --no-web-resources-cdn`) that shows the `?t=` query text (steps split by `|`, one every 4 s) in the app's emoji `TextStyle` (`fontFamily: 'Noto Color Emoji'` + the `jumbo_emoji.dart` fallbacks), served on `127.0.0.1`; each case in a fresh Playwright Chromium context (cold cache), logging `notocoloremoji/v32/*.<N>.woff2` requests. Chunk contents read with fontTools. The engine picks fonts per code point by greedy set cover, ties to the lowest font index (`font_fallbacks.dart:177-296`).

| Chunk | Contents (cmap) | Size | Pulled by (measured) |
|---|---|---|---|
| 0 | regional indicators = country flags | 709 KB | 🇵🇱 |
| 1 | 19 code points: 🏳 🏴 🚩 🏁 🎌 ☠ 🌈 ⚧, ZWJ, tag characters | 15 KB | 🏳️‍🌈 🏳️‍⚧️ 🏴‍☠️ — and equally plain 🌈 ☠️ 🏳️ 🏁 |
| 2 | symbols, ❤ | 62 KB | ❤️ |
| 8 | people, professions, families (ZWJ) | 348 KB | 👨‍👩‍👧 👩‍⚕️ 🧑🏽‍💻 🏃🏻‍♀️ 👩‍❤️‍👨 (cold, and after 😀 / ❤️ / ☀️) |
| 9 | smileys, hands, hearts | 131 KB | 😀 👍🏽 |
| 3–7, 10, 11 | objects, activities, travel, food, weather, ZWJ parts, the 7 newest emoji | 5.7–205 KB | not driven |

- **No ZWJ sequence tested pulled chunk 1**: shared ZWJ does not create a false flag signal in these cases. A chunk-1 fetch still does NOT mean pride or trans: a plain rainbow or skull pulls it too.
- **The fetch leaves ≤ 0.3 s after the emoji renders**, so a first-of-its-group emoji in a received message gives Google a timestamp tied to that message's display.
- **A second load in the same profile sent nothing to Google**: Roboto and Noto Sans Symbols came from disk cache (`Cache-Control: public, max-age=31536000`). "On every page load" in `docs/METADATA.md:46` and `docs/agents/traps.md:116` holds for a cold cache only.
- Quirks seen in the log, rendering not screenshotted: ⚧️ alone pulls Noto Sans Symbols; ☀️ pulls a Noto Sans SC (Chinese) chunk.

## 12. The proper fix, tested against the engine (2026-12-20)

Probe: a throwaway Flutter 3.44.6 release app loading an emoji font from a plain asset through `FontLoader` (not `fonts:`), cold Playwright Chromium per case, counting `fonts.gstatic.com` requests and screenshotting.

**Two engine facts decide the design:**
1. **One missing code point re-falls-back the whole text run.** `ensureFontsSupportText` checks the style's `fontFamily` + `fontFamilyFallback`, but when ANY code point is missing it hands EVERY checked code point to the fallback search (`font_fallbacks.dart:121-123`, `addMissingCodePoints(codePoints)`), which downloads chunks for emoji our font already draws. Measured: Twemoji alone → 0 Google requests for `Hi 😀 🏳️‍🌈 👨‍👩‍👧 ☀️ ⚧️ 🇵🇱 ❤️`; add 🫩 (not in that font) → chunks 0, 1, 8, 9, 11 + Noto Sans SC fetched.
2. **Noto's own full font lacks U+FE0F** (VS16, measured with fontTools), so with it ❤️ still fetched chunk 2 and ☀️ fetched Noto Sans SC plus the engine warning "Could not find a set of Noto fonts". Twemoji has FE0F: ❤️ and ☀️ fetched nothing.
- Today's app (control, no emoji family): ☀️ is drawn from Noto Sans SC as a **black monochrome sun** (screenshot); the app's `'Noto Color Emoji'` primary family matches no registered font on web, so the app is in the same state `[inference; not driven in the app]`.

**Not the fix:** pointing `fontFallbackBaseUrl` at our origin alone. It removes Google but keeps the 2024 font, the black sun, the per-group signal (now to our server) and a mirror that must be regenerated at every Flutter upgrade.

**The fix, as layers, each one PR that leaves master better:**
1. **One owned emoji font** (style = owner decision), produced by a script from a pinned upstream source: fill gaps such as FE0F/FE0E with an empty glyph, export woff2, commit the script AND the artifact. Loaded through `FontLoader` from app start (not `fonts:`, so the first paint does not wait for it), named in ONE place (`jumbo_emoji.dart` + the theme's `fontFamilyFallback` + the picker's emoji style); the `'Noto Color Emoji'` / Apple / Segoe names are deleted. Same font on Android for one look on both ends (APK +0.5–2 MB): owner decision.
   - **Ordering rule: no emoji-bearing UI (chat list, chats, picker, previews) builds before the font future resolves.** Text shaped before the font registers goes through the engine fallback and fetches Google chunks even though our font arrives moments later. Measured with Twemoji on a sample it fully covers: gated (`after`) → 0 Google requests, on localhost and at 4 Mbit/s; rendered in the first frame (`early`) → chunks 0, 1, 8, 9 + Noto Sans SC, even though the font finished 0.3 s later; rendered after 300 ms at 4 Mbit/s → the same, the font landing 5 s after the text. The login screen carries no emoji, so the font loads while the user signs in; a signed-in start waits for the HTTP-cached font.
   - Layer 1 alone does NOT keep Google out: a screen that renders an emoji before the gate (a new screen, a notification path) leaks until layer 3 and 4 land.
2. **A coverage check that fails on drift:** every code point of every fully-qualified sequence in Unicode's `emoji-test.txt` for the font's Unicode version, and every emoji the picker offers, must be in the font's cmap. A font bump or picker bump that breaks coverage turns CI red instead of silently fetching from Google.
3. **`fontFallbackBaseUrl` → our origin** with a mirror generated from the pinned SDK's `font_fallback_data.dart`, so residual fallback (non-Latin scripts, Roboto) never reaches Google; then drop `fonts.gstatic.com` from the CSP.
4. **A privacy assertion in the post-deploy smoke**: render an emoji-heavy screen, fail on any request to a third-party font host.
5. Only then animated emoji, from the same art family, through the same single emoji renderer.

## 13. Style comparison in our bubbles (rendered 2026-12-20)

**Recipe.** A throwaway `tool/preview/emoji_style_preview.dart` in a detached worktree renders the REAL provider-free bubble replica (`MessageContextMenuBubbleHighlight`) and `ReactionChipsRow` under `RpgTheme` light and dark, with the candidate font registered through `FontLoader` under the family the app already asks for (`kEmojiFontFamily`). Release web build, `fontFallbackBaseUrl` pointed at a local mirror holding only Roboto + Noto Sans Symbols, so any glyph the candidate lacks shows as a gap instead of Google's Noto; Playwright screenshots at 2×. The harness and the grid stay under `.planning/emoji-style/` (gitignored).

| Style (source) | woff2, COLR only (MiB; §10 used MB) | Sample coverage | Look |
|---|---|---|---|
| Noto 2.057 (`googlefonts/noto-emoji`, OFL) | 1.90 MB | complete, 0 fallback requests | Google/Android; families as grey silhouettes |
| Twemoji 14 (Mozilla build 0.7.0, CC BY 4.0) | 0.47 MB | complete for this sample, 0 fallback requests; misses all newer emoji | flat X/Discord; compact; set frozen at 2021 (no 🫩 🩷 🪿) |
| **Twemoji 17, built here** (`jdecked/twemoji` v17.0.3 SVGs → `nanoemoji` 0.16.0, COLRv1) | **0.62 MB** | complete, incl. 🫩 🩷 🪿 🙂‍↕️ 🫨; 0 fallback requests | same art, current set; families drawn as a blue silhouette tile |
| Fluent Color (`tetunori/fluent-emoji-webfont` 0.8.5, MIT) | 2.83 MB | **🇵🇱 = two empty boxes (no country flags); 👨‍👩‍👧 = three separate people** | Windows 11 gradient |
| Fluent Flat (same repo) | 0.51 MB | same gaps as Fluent Color | Windows 11 flat |

- Fluent has no regional-indicator flags at all, so every country flag breaks; a Fluent pick means borrowing flags from another set.
- **Font-prep trap found here:** aliasing U+FE0F to the ZWJ glyph (a first attempt) made GSUB read VS16 as ZWJ, and Fluent turned `❤️🔥` into ❤️‍🔥 (heart on fire). The gap glyph must be its own empty, zero-advance glyph.
- Sizes are what each style would cost once, through `FontLoader`, under §12's ordering rule.

**Coverage of Emoji 17.0 (all 3,944 fully-qualified sequences of `https://www.unicode.org/Public/17.0.0/emoji/emoji-test.txt`), shaped with HarfBuzz (`uharfbuzz` 0.57; covered = no `.notdef` and exactly one advancing glyph):** Noto 2.057 3,944/3,944; Twemoji 17 build 3,944/3,944; Twemoji 14 (Mozilla) 3,624/3,944 (misses: 31 from Emoji 15.0, 118 from 15.1, 8 from 16.0, 163 from 17.0). HarfBuzz hides a missing U+FE0F, CanvasKit does not (§12), so this counts art, not the FE0F gap: the `nanoemoji` build maps FE0F, ZWJ and space itself; Noto's full font still needs the FE0F glyph added.

**Twemoji 17 build recipe** (what layer 1's script would pin): `pip install nanoemoji` (0.16.0 on Python 3.14, Windows; `ninja` must be on `PATH`), a `config.toml` with `color_format = "glyf_colr_1"`, one `[axis.wght]` and one master whose `srcs` glob is `assets/svg/*.svg` of the pinned tag (4,009 SVGs, file names are the code points); 593 s on the dev PC; 1,463,720 B TTF → 646,208 B woff2. The build output and the coverage script are under `.planning/emoji-style/` on the dev PC (gitignored).

---

## Appendix A — Telegram and E2E peers (full report)


Research date 2026-12-20. Primary sources only unless marked. `[INFERENCE]` = my conclusion from cited facts, not a quoted claim.

---

### 1. Telegram animated emoji (plain Unicode → animation)

**Mechanism**
- On startup clients call `messages.getStickerSet` with `inputStickerSetAnimatedEmoji`. The returned set holds "a set of animated stickers, one for each of the supported emojis". https://core.telegram.org/api/animated-emojis
- "Clients should substitute messages containing only one instance of one of the allowed emojis with the respective animated sticker." Rendering is purely client-side; the message itself stays plain text. https://core.telegram.org/api/animated-emojis
- A message holding exactly one custom emoji is likewise shown scaled up, with no bubble, "like with normal stickers". https://core.telegram.org/api/animated-emojis
- The set is fetched with `hash` (0 at first, then the `stickerSet.hash` already held), and the server returns `messages.stickerSetNotModified` when nothing changed. https://core.telegram.org/api/stickers
- The assets are TGS (`application/x-tgsticker`, gzipped bodymovin JSON, "playable using the rlottie library"). https://core.telegram.org/api/stickers

**Playback rule**
- "Animated emojis should loop only once when first sent or received, or when clicked." https://core.telegram.org/api/animated-emojis
- Some animated emojis play a sound when clicked. A server config map `emojies_sounds` maps each emoji to a file id, access_hash and file_reference, which the client downloads from Telegram. https://core.telegram.org/api/animated-emojis
- Dice emoji (🎲, 🎯, 🏀) follow a separate server-driven protocol. https://core.telegram.org/api/animated-emojis → https://core.telegram.org/api/dice

**Emoji interactions (tap → full-screen effect that the peer also sees)**
- There is a second set, `inputStickerSetAnimatedEmojiAnimations`, with "one or more" effect animations per supported emoji. If ❤ has effects, the same effects apply to 🧡💛💚💙💜🖤🤍🤎. https://core.telegram.org/api/animated-emojis
- This works only in **private chats with users**: "clients on both sides … should overlay one of the appropriate reaction animations … when any of the two users clicks". https://core.telegram.org/api/animated-emojis
- On each tap the client picks an effect at random and buffers the tap. "After 1 second has elapsed with no more taps" it sends `messages.setTyping` with `sendMessageEmojiInteraction{emoticon, msg_id, interaction}`. https://core.telegram.org/api/animated-emojis
- `interaction` is JSON: `{"v":1,"a":[{"t":<float seconds since previous tap, first 0.0>,"i":<1-based effect index>}]}`. https://core.telegram.org/api/animated-emojis
- The receiver sends `sendMessageEmojiInteractionSeen{emoticon}` "1 second after the receiving user has seen the last reaction animation". https://core.telegram.org/api/animated-emojis
- Transport: the interaction rides the **typing-indicator** channel (`messages.setTyping` → `updateUserTyping`), so it is ephemeral and never stored as a message. https://core.telegram.org/api/animated-emojis

---

### 2. Telegram custom emoji

**Reference inside text**
- `messageEntityCustomEmoji#c8cf05f8 offset:int length:int document_id:long`. Offset and length are in UTF-16 code units. https://core.telegram.org/constructor/messageEntityCustomEmoji
- The entity "must wrap exactly one regular emoji (the one contained in `documentAttributeCustomEmoji.alt`) … otherwise the server will ignore it". https://core.telegram.org/api/custom-emoji
- **Fallback = the wrapped Unicode emoji.** A client that cannot render the custom emoji still has a normal emoji in the text [INFERENCE from the wrap rule above; Telegram gives no explicit "fallback" sentence].
- The client resolves `document_id` through `messages.getCustomEmojiDocuments`. The document carries `documentAttributeCustomEmoji{free, text_color, alt, stickerset}`; `free` means usable by non-Premium users. https://core.telegram.org/api/custom-emoji
- `text_color`: recolour the TGS to the text colour in messages, the accent colour as an emoji status, or white on chat photos. https://core.telegram.org/api/custom-emoji
- The number of custom emoji per message is capped by server config `message_animated_emoji_max` (no number published on that page). https://core.telegram.org/api/custom-emoji
- The entity also exists in the **secret-chat (E2E) schema** from layer 144 (`===144===` on the constructor page). The E2E payload still carries a server-side `document_id` that the client must fetch from Telegram. https://core.telegram.org/constructor/messageEntityCustomEmoji
- Secret chats also have `decryptedMessageMediaExternalDocument{id, access_hash, …}`, described as "Non-e2e documented forwarded from non-secret chat". https://core.telegram.org/constructor/decryptedMessageMediaExternalDocument

**Sets, sizes, formats**
- Custom emoji live in sticker sets (the `stickerSet.emojis` flag) and are created with `stickers.createStickerSet` using the `emojis` flag (plus `text_color` for adaptive sets). https://core.telegram.org/api/stickers
- Size rules:
  - Static emoji are WebP; "the resolution must be equal to 100x100 pixels". https://core.telegram.org/api/stickers
  - Video emoji are VP9/WebM at exactly 100x100. https://core.telegram.org/api/stickers
  - Creator docs: "For emoji, the video must be exactly **100x100 pixels**", "images must be exactly **100x100 pixels**". https://core.telegram.org/stickers
  - Animated (TGS) emoji share the TGS spec of a 512x512 canvas: "The canvas size must be 512x512 pixels". https://core.telegram.org/api/stickers. No separate TGS emoji canvas is published [UNVERIFIED that emoji TGS uses anything else].
- Adaptive emoji are created with the `/adaptive` command and take the accent or text colour. https://core.telegram.org/stickers
- Custom emoji shipped in "version 8.9 released in August 2022". https://core.telegram.org/stickers

**Premium gating**
- "Everyone can create new custom emoji, however, adding and using custom sets is currently an exclusive feature of Telegram Premium users." https://core.telegram.org/stickers
- Exceptions:
  - The `free` flag on individual emoji. https://core.telegram.org/api/custom-emoji
  - A supergroup's `custom_emoji_sticker_set_name`: "Custom emoji from this set can be used by all users and bots in the group." https://core.telegram.org/bots/api

**Bot API**
- `createNewStickerSet(user_id, name, title, stickers, sticker_type, needs_repainting)`. https://core.telegram.org/bots/api
  - `sticker_type`: "pass 'regular', 'mask', or 'custom_emoji'. By default, a regular sticker set is created."
  - `name` is 1-64 chars and "must end in `_by_<bot_username>`".
  - `title` is 1-64 chars.
  - `stickers` holds "1-50 initial stickers".
  - `needs_repainting` is "for custom emoji sticker sets only".
- `InputSticker.format`: "'static' for a .WEBP or .PNG image, 'animated' for a .TGS animation, 'video' for a .WEBM video". `emoji_list` holds "1-20 emoji". `keywords` holds "0-20 … total length of up to 64 characters". https://core.telegram.org/bots/api
- Bot-side `MessageEntity.custom_emoji_id`: "For 'custom_emoji' only … Use getCustomEmojiStickers to get full information about the sticker." https://core.telegram.org/bots/api

---

### 3. Telegram sticker formats (exact limits)

**TGS (animated, Lottie)**, from https://core.telegram.org/stickers unless noted:
- Format: "a gzipped bodymovin JSON file, playable using the rlottie library", MIME `application/x-tgsticker`. https://core.telegram.org/api/stickers
- Export tool: Bodymovin-TG, an After Effects plugin. https://github.com/TelegramMessenger/bodymovin-extension (license MIT, from the GitHub API `license.spdx_id`, measured).
- "The canvas size must be **512х512 pixels**."
- "Objects must not leave the canvas."
- "Animation length must not exceed **3 seconds**."
- "All animations must be looped."
- "Final file size must not exceed **64 KB** after rendering in Bodymovin."
- "All animations must run at **60 Frames Per Second**."
- Typical size: "less than 30 KB".
- **Forbidden After Effects features:** "Auto-bezier keys, Expressions, Masks, Layer Effects, Images, Solids, Texts, 3D Layers, Merge Paths, Star Shapes, Gradient Strokes, Repeaters, Time Stretching, Time Remapping, Auto-Oriented Layers".

**Video stickers (WebM/VP9)**, from https://core.telegram.org/stickers and https://core.telegram.org/api/stickers:
- Stickers: "one side must be exactly **512 pixels** … the other side can be 512 pixels **or less**". Emoji: "exactly **100x100 pixels**".
- "Video duration must not exceed **3 seconds**."
- "Frame rate can be up to **30 FPS**."
- "Video size should not exceed **256 KB**."
- "**VP9 codec**", "**no audio stream**", "should be looped". Transparency is supported.
- Requires Telegram 8.5+. MIME `video/webm`.
- Encoding guide: https://core.telegram.org/stickers/webm-vp9-encoding

**Static**
- Upload as PNG or WEBP. One side must be exactly 512 px for stickers; emoji must be 100x100. https://core.telegram.org/stickers
- Delivered as `image/webp` with transparency. https://core.telegram.org/api/stickers
- No byte limit for static is published on these pages [UNVERIFIED].

**Premium sticker effects**
- An extra Lottie effect is attached as `videoSize type=f` and fetched with `thumb_size=f`. It plays "the first time the sticker scrolls into view". https://core.telegram.org/api/stickers

**License / reuse of Telegram's own animated-emoji assets**
- I found no license that grants third parties reuse of Telegram's animated-emoji, emoji-interaction or reaction TGS assets. They are delivered only as server documents through the API (`messages.getStickerSet`), not in a licensed repo. https://core.telegram.org/api/animated-emojis
- Telegram's Content Licensing ToS grants only access needed "to launch and operate a legitimate third-party Telegram Client", "licensed on a retractable, limited, non-exclusive, non-transferable and non-sublicensable basis solely to the extent strictly required to operate the relevant service". https://telegram.org/tos/content-licensing
- The API ToS forbids use of the Telegram logo/brand. https://core.telegram.org/api/terms
- Client source licenses cover code, not server-delivered assets (all measured via the GitHub API):
  - DrKLO/Telegram (Android): GPL-2.0.
  - telegramdesktop/tdesktop: GPL-3.0.
  - TelegramMessenger/Telegram-iOS: no detected license (`null`) and no LICENSE file at the root.
  - TelegramMessenger/rlottie: NOASSERTION.
- **Verdict: assume Telegram's emoji animations are NOT reusable.** Reuse is limited to operating a Telegram client, and is non-sublicensable. Shipping them inside Umbra is a copyright risk [INFERENCE from the ToS above].

---

### 4. Telegram reactions

- Reaction types: `reactionEmoji{emoticon}`, `reactionCustomEmoji{document_id}`, `reactionPaid`. They are sent with `messages.sendReaction(big?, add_to_recent?, peer, msg_id, reaction:Vector<Reaction>)`. https://core.telegram.org/api/reactions
- Limits come from server config (`reactions_user_max_default`, `reactions_user_max_premium`, `reactions_uniq_max`, `reactions_in_chat_max`); no numbers are on the page. https://core.telegram.org/api/reactions
- Apps "should short-poll reactions for visible messages … once every 15-30 seconds". https://core.telegram.org/api/reactions
- `messages.getAvailableReactions` returns `availableReaction` entries. Fields (https://core.telegram.org/constructor/availableReaction):
  - `inactive`: if not set, the reaction can be added to new messages.
  - `premium`: "can only be used by Telegram Premium users".
  - `static_icon`: static icon.
  - `appear_animation`: "when the user opens the reaction dropdown".
  - `select_animation`: "when the user hovers over the reaction".
  - `activate_animation`: "when the reaction is chosen and activated".
  - `effect_animation`: "background effect … under the `activate_animation`".
  - `around_animation` + `center_icon` (optional): "when you press an existing reaction".
- **Custom-emoji reactions:** `appear_animation` and `select_animation` are "equal to the custom emoji itself". `effect_animation` must equal that of the associated normal emoji, or else be a random sticker from `inputStickerSetEmojiGenericAnimations`. https://core.telegram.org/api/reactions
- Chats and channels can restrict reactions with `chatReactionsNone`, `chatReactionsAll{allow_custom}` or `chatReactionsSome`. https://core.telegram.org/api/reactions
- With `show_previews=false`, reaction pushes become `REACT_HIDDEN`, with no reaction info. https://core.telegram.org/api/reactions

---

### 5. E2E peers

#### 5a. Signal stickers
- **Model:**
  - "Every sticker pack consists of a random ID and a symmetric 'pack key' that encrypts the pack name, author name, and sticker media. This pack key is never stored on the Signal service." https://signal.org/blog/make-privacy-stick/
  - Pack keys travel inside Signal Protocol messages. Stickers "are transmitted as standard encrypted attachments (with padding)" and packs are "never associated with the creator's Signal account". https://signal.org/blog/make-privacy-stick/
- **Sizes:** pack id = 16 bytes and pack key = 32 bytes (`STICKERPACK_ID_BYTE_LEN = 16`, `STICKERPACK_KEY_BYTE_LEN = 32`). https://github.com/signalapp/Signal-Desktop/blob/main/ts/types/Stickers.preload.ts
- **Key derivation:** HKDF over the pack key with a 32-zero-byte salt and info `"Sticker Pack"`, producing 64 bytes (two 32-byte parts). https://github.com/signalapp/Signal-Desktop/blob/main/ts/Crypto.node.ts
- **Where assets live:** Signal's CDN at `/stickers/<packId>/manifest.proto` and `/stickers/<packId>/full/<stickerId>`, both ciphertext. https://github.com/signalapp/Signal-Desktop/blob/main/ts/textsecure/WebAPI.preload.ts
- **Wire:** `DataMessage.Sticker{packId, packKey, stickerId, data: AttachmentPointer, emoji}`. https://github.com/signalapp/Signal-Desktop/blob/main/protos/SignalService.proto
- **Degradation:** the sticker image travels as a normal encrypted attachment (`data`), so a receiver without the pack can still show it. The pack key lets them install the whole pack [INFERENCE from the proto fields + blog]. The support page confirms you can favourite a sticker "even if you don't have that sticker's pack installed". https://support.signal.org/hc/en-us/articles/360031836512-Stickers
- **Sharing:** link format `https://signal.art/addstickers/#pack_id=…&pack_key=…` (examples on the support page). The key sits in the URL **fragment**, which browsers do not send to the server [INFERENCE: HTTP fragment semantics]. https://support.signal.org/hc/en-us/articles/360031836512-Stickers
- **Formats/limits** (https://support.signal.org/hc/en-us/articles/360031836512-Stickers):
  - Static: PNG or WebP.
  - "Animated stickers must be a separate APNG file. Please do not upload GIFs."
  - "size limit of 300kb".
  - "maximum animation length of 3 seconds".
  - "resize to 512 x 512 px".
  - "Maximum 200 stickers per pack".
  - Recommended "30 or 60 FPS".
  - Older devices show the first frame of APNG.
  - Uploaded PNGs are "automatically converted to the WebP format". https://signal.org/blog/make-privacy-stick/
- **Metadata exposure:**
  - The CDN sees only an opaque pack id and sticker index fetched from the client IP. Desktop routes these requests through its optional proxy and redacts the pack id from logs (`proxyUrl`, `redactUrl`). https://github.com/signalapp/Signal-Desktop/blob/main/ts/textsecure/WebAPI.preload.ts
  - A CDN operator who also holds the pack key (for public packs with a published link) can correlate which public pack a device downloaded [INFERENCE].
  - "Anyone that receives a sticker from this pack or anyone you share the link with can view the sticker pack including its Title and Author." https://support.signal.org/hc/en-us/articles/360031836512-Stickers
- Signal has no custom inline emoji and no animated Unicode emoji equivalent in the sources reviewed [UNVERIFIED: absence, not documented].

#### 5b. WhatsApp animated stickers
- Format limits for third-party packs (https://github.com/WhatsApp/stickers/blob/main/Android/README.md):
  - Packs are "either static or animated stickers, never a mix of both".
  - "a minimum of 3 stickers and a maximum of 30".
  - "exactly 512 x 512 pixels", WebP.
  - "Each static sticker must be less than or equal to 100KB and each animated sticker must be less than or equal to 500KB".
  - "frames with minimum duration of 8ms. Animation duration should be less than or equal to 10 seconds total".
  - "WhatsApp ends the animation on the first frame after looping".
  - Tray icon: "static and 96 x 96 pixels", "Max file size of 50KB".
  - Up to three emoji per sticker.
  - Optional sticker sound: "256KB or smaller", "10 seconds or shorter".
  - Sample repo licensed BSD. https://github.com/WhatsApp/stickers/blob/main/LICENSE
- **Where assets live:** third-party packs are shipped inside a separate Android or iOS app and handed to WhatsApp through a `ContentProvider` plus intent. https://github.com/WhatsApp/stickers/blob/main/Android/README.md
- **Transport:**
  - WhatsApp attachments are AES-256-CBC + HMAC-SHA256 with ephemeral keys, uploaded to a blob store; the key, MAC key, SHA256 and blob pointer travel in an E2E message. https://www.whatsapp.com/security/WhatsApp-Security-Whitepaper.pdf
  - The whitepaper does not name stickers explicitly in that section; that stickers use this path is [UNVERIFIED].
  - "Most recently used GIFs, stickers, emojis" are synced as encrypted App State across a user's devices. https://www.whatsapp.com/security/WhatsApp-Security-Whitepaper.pdf
- **Degradation:** if the sticker is a self-contained encrypted WebP attachment, the receiver needs no pack [INFERENCE, as above].
- **Metadata:** the blob store sees the encrypted-blob fetch pattern only [INFERENCE from the whitepaper]. How WhatsApp's first-party sticker store is fetched is [UNVERIFIED].

#### 5c. Matrix custom emoji / image packs (MSC2545)
- **Status:** PR #2545 "MSC2545: Image Packs (Emoticons & Stickers)" is merged (`merged_at 2026-05-04`, label `merged`). https://github.com/matrix-org/matrix-spec-proposals/pull/2545
- `m.room.image_pack` and `data-mx-emoticon` appear in the live Client-Server spec (measured: string count on https://spec.matrix.org/latest/client-server-api/; latest spec release v1.20, 2026-12-17 per https://github.com/matrix-org/matrix-spec/releases).
- **Model** (https://github.com/matrix-org/matrix-spec-proposals/blob/main/proposals/2545-emotes.md):
  - Packs are `m.room.image_pack` state events: a map from shortcode to `{url: mxc://…, body?, info?, usage?}`.
  - A user subscribes to packs with `m.image_pack.rooms` account data.
  - The unstable names were `im.ponies.room_emotes` and `im.ponies.emote_rooms`.
- **Inline emote wire** (same MSC):
  - `<img data-mx-emoticon src="mxc://…" alt="…" title=":shortcode:" height="32">` inside `formatted_body`.
  - `src` "MUST be a … MXC URI … Clients MUST NOT attempt to render images accessible through other URI schemes, as this may lead to unintended network requests."
  - `height` is required "for backwards-compatibility with clients that do not support custom emotes".
  - Fallback is the plain `body` / `alt` text.
- **Sizes:** emoticons "SHOULD be at least 128x128", stickers "SHOULD be at least 512x512". No format limits ("equivalent to … `m.image`", which defines none). Animation allowed. https://github.com/matrix-org/matrix-spec-proposals/blob/main/proposals/2545-emotes.md
- **Encryption: NOT encrypted** (https://github.com/matrix-org/matrix-spec-proposals/blob/main/proposals/2545-emotes.md):
  - "image packs, and the images contained within them, are not encrypted … cannot be hidden from the homeserver".
  - "a homeserver could deduce from traffic patterns that an encrypted event contains a certain emote by correlating the time an event was sent with … access requests to a particular piece of media".
  - E2E packs await encrypted state events (MSC3414).
  - "clients SHOULD warn users that images in image packs sent in E2EE rooms are not encrypted".
- **Degradation:** a client without MSC2545 shows an inline `<img>` at height 32 or the `body` text. A client without HTML shows `body`. https://github.com/matrix-org/matrix-spec-proposals/blob/main/proposals/2545-emotes.md

#### Metadata exposure summary

| System | Asset store | Encrypted at rest | Who learns which emote/sticker you view | Missing-pack fallback |
|---|---|---|---|---|
| Telegram cloud | Telegram DCs (`document_id`) | No (cloud) | Telegram, always | Plain Unicode emoji |
| Telegram secret chat | Telegram DCs (layer 144 `document_id`, ExternalDocument) | No | Telegram, through the fetch | Plain Unicode emoji |
| Signal | Signal CDN | Yes (pack key) | CDN sees only an opaque pack id fetch | Image travels as an attachment |
| WhatsApp | Blob store | Yes (per attachment) [UNVERIFIED for stickers] | Blob store sees an opaque fetch | Self-contained attachment [INFERENCE] |
| Matrix MSC2545 | Homeserver media | **No** | Homeserver, by correlation | `alt`/`body` text |

Sources: the rows above.

---

### 6. Fit verdict for an E2E, privacy-first Flutter app

- **Copy client-side only, no wire change: the single-emoji → animation swap.** Telegram's own rule is purely presentational ("substitute messages containing only one instance"; loop once on send, receive or tap). The message stays plain Unicode, so old clients degrade to the normal emoji for free. https://core.telegram.org/api/animated-emojis
  - This requires **bundling** the animation assets in the app (Lottie/WebP in the PWA build), never fetching them per emoji. Telegram's assets are off-limits: their ToS grants only a "non-sublicensable" licence to run a Telegram client. https://telegram.org/tos/content-licensing
  - Source a permissively licensed set instead (out of this file's scope).
- **Telegram's emoji/reaction asset-fetch model is a metadata leak by design.** Every animation is a server `Document` fetched on demand (`getStickerSet`, `getCustomEmojiDocuments`, `getAvailableReactions`, `emojies_sounds`), so the server learns which emoji you render. https://core.telegram.org/api/animated-emojis, https://core.telegram.org/api/custom-emoji
  - Even Telegram secret chats leak, because layer-144 custom emoji carry a server `document_id`. https://core.telegram.org/constructor/messageEntityCustomEmoji
  - Do not copy that fetch model.
- **Tap-interaction effects (both sides see them) need a wire change.** Telegram sends them as an ephemeral typing-style event with JSON `{v,a:[{t,i}]}` plus a `Seen` ack. https://core.telegram.org/api/animated-emojis
  - In Umbra this would be a new E2E-encrypted ephemeral box event.
  - Local-only playback for the tapper needs no wire change.
- **Custom emoji inside text need a wire change.** Copy Telegram's *encoding idea*: an entity `{offset, length, emoteId}` that wraps exactly one Unicode fallback emoji, so old clients degrade to plain text. https://core.telegram.org/api/custom-emoji
  - The `emoteId` must resolve to an asset the receiver gets through E2E: bundled in the app, or Signal-style.
- **Best model for user-made packs is Signal's.** Use a random pack id plus a 32-byte pack key, with HKDF(info "Sticker Pack"). Store ciphertext on our own media volume. Send the key and a padded encrypted attachment of the image inside the E2E message, so a receiver without the pack still renders it. https://signal.org/blog/make-privacy-stick/, https://github.com/signalapp/Signal-Desktop/blob/main/ts/Crypto.node.ts
  - This needs server storage and a wire field. The server only ever sees opaque ids.
- **Do NOT copy Matrix MSC2545.** Its packs are plaintext on the homeserver, and the MSC itself admits traffic correlation reveals which emote an encrypted message contains. https://github.com/matrix-org/matrix-spec-proposals/blob/main/proposals/2545-emotes.md
- **Format budget to borrow:**
  - TGS/Lottie: 512x512 canvas, ≤3 s, 60 fps, ≤64 KB, no images, text or expressions. This is the cheapest high-quality option. https://core.telegram.org/stickers
  - Inline custom emoji use 100x100 raster or WebM. https://core.telegram.org/api/stickers
  - Animated packs elsewhere: Signal APNG ≤300 KB, ≤3 s; WhatsApp WebP ≤500 KB, ≤10 s. Both have far higher payload cost. https://support.signal.org/hc/en-us/articles/360031836512-Stickers, https://github.com/WhatsApp/stickers/blob/main/Android/README.md
  - Lottie rendering in Flutter web/CanvasKit is a separate question, not covered here [UNVERIFIED].
- **Reactions with per-reaction animations** (appear/select/activate/effect/around) are purely client-presentation. Today's reaction wire, if it carries the Unicode emoji, needs no change; only bundled assets are needed. https://core.telegram.org/constructor/availableReaction
  - Custom-emoji reactions would need an `emoteId` in the reaction payload. That is a wire change, and per CLAUDE.md the messaging code is feature-locked during the refactor program.
- **Premium gating, server-config limits and short-polling reactions** (every 15-30 s) are Telegram cloud-business mechanics and irrelevant here. Polling would add needless traffic metadata. https://core.telegram.org/api/reactions

## Appendix B — Assets, Flutter renderers, authoring, distribution (full report)


Researched 2026-12-20. Scope: Flutter 3.44.6 client (`frontend/pubspec.yaml` pins `flutter: 3.44.6`), web PWA on CanvasKit plus Android.
Every size marked **measured** comes from a `curl` download made today (`-w '%{size_download}'`) or from a local re-encode whose method is stated next to it. Scratch files live in `%TEMP%/emo`.

---

### 1. Ready-made animated emoji sets

#### 1.1 Google Noto Animated Emoji — the only legally usable open animated set found

- **Owner:** Google Fonts. Hub at https://googlefonts.github.io/noto-emoji-animation/. The hub describes itself as "the official repository of all things related to animating Noto Emoji". `github.com/googlefonts/noto-emoji-animation` returns HTTP 404, so the site is the source of record.
- **License:** the site FAQ says "Animated Noto Emoji is licensed under CC BY 4.0. See the full license for all details." It links https://creativecommons.org/licenses/by/4.0/legalcode. I extracted this text from the site's `bundle.js`, because the FAQ page is client-rendered.
  - CC BY 4.0 requires attribution (credit, a license link, and an indication of changes). It has **no** share-alike clause. See §3(a) of the legalcode: https://creativecommons.org/licenses/by/4.0/legalcode
- **Formats:** the FAQ says ".json and 512x512 .avif, .webp, and .gif are available" (https://googlefonts.github.io/noto-emoji-animation/, `bundle.js`).
  - Loop behaviour: "While each animation seamlessly loops, the static 'start' frame is marked in the json file as keyframe 'rest'". **Measured:** every sampled `lottie.json` has `markers:[{cm:"rest"}]`.
- **Bulk download:** none. The FAQ says "Currently, there is no way to download the whole set". Same source.
- **Data/API JSON:** https://googlefonts.github.io/noto-emoji-animation/data/api.json (158,152 B, measured). Top-level keys: `asset_url_pattern` (empty), `families`, `host` (empty), `icons`.
  - **881 icons (measured, `jq '.icons|length'`).** By category: Smileys and emotions 502, Animals and nature 118, Food and drink 67, Activities and events 58, Objects 51, Symbols 42, Travel and places 31, People 8, Flags 4.
  - Each entry looks like `{"name":"emoji_u1f600","codepoint":"1f600","categories":[…],"tags":[":smile:"]}`. Multi-codepoint emoji join with `_`, e.g. `1f642_200d_2195_fe0f`. 343 of the 881 contain `_` (measured).
- **Asset URL pattern** (hard-coded in `bundle.js`): `https://fonts.gstatic.com/s/e/notoemoji/latest/<codepoint>/{lottie.json|512.webp|512.gif|512.avif}`.
  - These are **Google CDN URLs**. Fetching them at view time would tell Google which emoji a user is looking at, and the user's IP.
  - Response headers (measured, `curl -I`): `Access-Control-Allow-Origin: *`, `Cache-Control: public, max-age=172800, stale-while-revalidate=604800`, `Last-Modified: Wed, 16 Sep 2026 00:01:55 GMT` on `1f44d/lottie.json`. That `Last-Modified` is the only "last update" signal; the site publishes no changelog `[UNVERIFIED beyond this header]`.

**Measured asset sizes, in bytes, from fonts.gstatic.com/s/e/notoemoji/latest/…**

| Emoji | lottie.json | json gzip -9 | 512.webp | 512.gif | 512.avif | Lottie fr / frames / canvas |
|---|---:|---:|---:|---:|---:|---|
| 👍 1f44d | 40,892 | 11,750 | 159,212 | 194,821 | 33,120 | 60 fps / 72 / 1024² |
| ❤️ 2764_fe0f | 8,439 | 1,859 | 294,160 | 248,803 | 45,951 | 60 / 110 / 800² |
| 😂 1f602 | 59,124 | 5,111 | 623,904 | 1,176,505 | 72,818 | 60 / 118 / 1024² |
| 😮 1f62e | 18,749 | 2,206 | 517,402 | 2,628,926 | 49,058 | 60 / 152 / 1024² |
| 😢 1f622 | 47,018 | 9,014 | 451,328 | 1,928,849 | 48,574 | 60 / 110 / 1024² |
| 🔥 1f525 | 29,358 | 7,105 | 189,752 | 475,239 | 41,994 | 60 / 65 / 1024² |
| 😀 1f600 | 37,328 | — | 369,214 | 836,130 | 58,756 | — |
| 🥳 1f973 | 67,877 | — | 534,632 | 957,983 | 128,191 | — |

Lottie `v` is `5.8.1` on all six (measured, `jq '{v,fr,ip,op,w,h}'`). Some files embed `assets` (1–2 entries).

**Full-set estimate (measured sample).** I took every 30th codepoint from `api.json` (n = 30, all HTTP 200):

- mean `lottie.json` = **90,089 B**, mean gzip -9 = **14,841 B**, mean `512.webp` = **350,093 B**.
- × 881 icons gives:
  - **all Lottie JSON ≈ 79 MB raw / ≈ 13 MB gzipped on the wire**;
  - **all 512 px WebP ≈ 308 MB**.
- These are extrapolations, not totals: no bulk archive exists to measure.

The WebP frame rate is lower than the Lottie's: `1f44d` 512.webp has 24 frames, while its Lottie has 72 frames at 60 fps (measured with Pillow `ImageSequence`).

#### 1.2 Microsoft Fluent Emoji — static only; the animated ones are NOT licensed

- **Owner and license:** Microsoft, https://github.com/microsoft/fluentui-emoji. `LICENSE` is the **MIT License**, "Copyright (c) Microsoft Corporation" (https://raw.githubusercontent.com/microsoft/fluentui-emoji/main/LICENSE).
  - Obligation: keep the copyright and permission notice "in all copies or substantial portions" (standard MIT text).
- **Formats:** each emoji folder has `3D`, `Color`, `Flat` and `High Contrast` styles, plus skin-tone subfolders (`Default`, `Light`, `Medium-Light`, `Medium`, `Medium-Dark`, `Dark`). Measured via the GitHub contents API on `assets/Thumbs up`. Flat/Color/High Contrast are SVG and 3D is PNG `[UNVERIFIED per file; folder names only]`.
- **Count:** 1,595 `assets/*/metadata.json` folders (measured via `git/trees/main?recursive=1`).
- **Last update:** last commit 2026-08-24, "Pin GitHub Actions to full-length commit SHAs (#193)" — CI only, no artwork (GitHub API).
- **Animated: NOT released, NOT licensed.**
  - A Microsoft maintainer (spencer-nelson, MEMBER) wrote on 2023-01-21: "there is no current explicit open licensing for any of the Fluent Emoji outside of this repository … it's something we are discussing/exploring but haven't yet been able to conclude said discussion." (https://github.com/microsoft/fluentui-emoji/issues/51)
  - Requests #12 (2022) and #133 (2024) remain open with no release (https://github.com/microsoft/fluentui-emoji/issues/12, https://github.com/microsoft/fluentui-emoji/issues/133).
  - Third-party "animated Fluent" scrapes (e.g. the vercel site cited in #133) carry no Microsoft license. **Do not use them.**

#### 1.3 Twemoji — maintained fork, static only

- **Owner:** the community fork `jdecked/twemoji` (https://github.com/jdecked/twemoji). Latest release **v17.0.3, 2026-06-01** (GitHub API).
- **License (README):** "Code licensed under the MIT License"; "Graphics licensed under CC-BY 4.0" (`LICENSE-GRAPHICS` is "Attribution 4.0 International").
  - Attribution: the project "will accept a mention in a project README or an 'About' section … In mobile applications, a common place would be in the Settings/About section" (https://raw.githubusercontent.com/jdecked/twemoji/main/README.md).
- **Formats:** static PNG (default size option `72x72`) and SVG. The README's parse options list `ext: ".png"` and `size: "72x72"`.
  - The README also says "base: string, // default jsDelivr", so the JS library defaults to a **third-party CDN**.
  - No animated assets in the repo `[checked README only]`.

#### 1.4 OpenMoji — static only, share-alike

- **Owner:** HfG Schwäbisch Gmünd (https://github.com/hfg-gmuend/openmoji). Latest release **17.0.0, 2026-04-23**; last push 2026-12-14 (GitHub API).
- **License (README):** "OpenMoji graphics are licensed under the Creative Commons Share Alike License 4.0 (CC BY-SA 4.0)"; code is LGPL-3.0.
  - Suggested credit line: "All emojis designed by OpenMoji – the open-source emoji and icon project. License: CC BY-SA 4.0" (https://raw.githubusercontent.com/hfg-gmuend/openmoji/master/README.md).
- **Formats:** `black/` and `color/` folders of `.png` and `.svg` (README "Anatomy"). Static only.
- **Share-alike consequence:** CC BY-SA 4.0 §3(b) requires any *Adapted Material* you share to be licensed under the same or a BY-SA-compatible license (https://creativecommons.org/licenses/by-sa/4.0/legalcode).
  - Animating an OpenMoji glyph is plausibly an adaptation, so our animated derivative would have to ship as CC BY-SA, and anyone could reuse it.
  - Using unmodified glyphs as separate files in the app does not relicense our code `[UNVERIFIED legal reading — the legalcode does not address app bundling explicitly; get counsel if it matters]`.

#### 1.5 Telegram animated emoji — not reusable

- **What they are:** "On startup, clients should fetch the animated emoji stickerset by calling the messages.getStickerSet method, providing inputStickerSetAnimatedEmoji" (https://core.telegram.org/api/animated-emojis).
  - They are served from Telegram's servers through MTProto; they are not published as a downloadable set.
- **License:** no license grant for the artwork exists on core.telegram.org/api/animated-emojis, core.telegram.org/api/terms or telegram.org/tos (searched for licence/copyright/intellectual).
  - The API terms do say "Both the Telegram brand and its logo are registered trademarks" (https://core.telegram.org/api/terms).
  - No grant means default copyright, i.e. **no reuse** `[inference from absence of a grant]`.
- **What is reusable is the *format spec*.** It is a good benchmark for our own emotes (§3):
  - Lottie-based `.TGS`: "canvas size must be 512х512 pixels", "Animation length must not exceed 3 seconds", "Final file size must not exceed 64 KB after rendering in Bodymovin", "All animations must run at 60 Frames Per Second"; plus "detailed animations that are less than 30 KB" (https://core.telegram.org/stickers).
  - Video emoji: "exactly 100x100 pixels", WEBM VP9, "up to 30 FPS", "Video size should not exceed 256 KB" (same page).

#### 1.6 Apple emoji — not reusable

- The macOS license covers "content, fonts and any data accompanying this License" (§1A).
- It permits fonts only "to display and print content while running the Apple Software" (§2E).
- It forbids running the software "on any non-Apple-branded computer" and says "you may not rent, lease, lend, sell, redistribute or sublicense the Apple Software" (§2J) (https://www.apple.com/legal/sla/docs/macOSTahoe.pdf).
- §2R limits Genmoji/Memoji "System Characters" to personal, non-commercial use and forbids "redistribution … in a profit, non-profit, public sharing or commercial context" (same PDF).
- **Verdict:** Apple Color Emoji artwork cannot ship in Umbra.

---

### 2. Flutter rendering options

#### 2.1 `lottie` (pure-Dart port)

- **Package:** https://pub.dev/packages/lottie, repo https://github.com/xvrh/lottie-flutter. License tag: MIT (pub.dev score API). Platform tags: android, ios, windows, linux, macos, web.
- **Version trap (measured, pub.dev API `versions`):** latest is **3.8.2 (2026-11-02), which requires `flutter: >=3.47.0`**, so it will not resolve on our pinned 3.44.6.
  - **3.7.0 (2026-10-27, `flutter >=3.41.0`, `sdk ^3.11.0`) is the newest usable version.**
  - Whether Flutter 3.44.6 ships a Dart SDK ≥ 3.11 `[UNVERIFIED; very likely]`.
  - There is an open bug in 3.8.2: "Drawing a subpixel position keyframe throws 'Bad state: No element'" (https://github.com/xvrh/lottie-flutter/issues/471).
- **Web:**
  - README: "It works on Android, iOS, macOS, linux, windows and web" and "Run the app with `flutter run -d chrome --web-renderer canvaskit`" (https://raw.githubusercontent.com/xvrh/lottie-flutter/master/README.md).
  - It draws through Flutter's `Canvas`, so CanvasKit needs no extra JS/WASM and makes no CDN fetch `[inference from pure-Dart deps: archive, http, path, vector_math]`.
  - Open web issues: BlendMode.clear unimplemented (#174), clipping on mobile browsers (#134), "not working in web since 3.1.2" (#353) (https://github.com/xvrh/lottie-flutter/issues?q=web).
- **Feature set:** "supports the same feature set as Lottie Android" (README → https://airbnb.io/lottie/#/supported-features).
- **Frame rate:** "By default, the animation is played at the frame rate exported by AfterEffect". Options are `frameRate: FrameRate.max`, `FrameRate.composition` or `FrameRate(10)` (README).
  - Noto files are 60 fps (measured), so for emoji pass `FrameRate(30)` or lower.
- **Render cache:** "Version v3.0 introduced the renderCache parameter … frames … rendered lazily in an offscreen cache … at the cost of an increased memory usage" (README).
  - `RenderCache.raster` holds "fully rasterized" frames, "should only be used for very short and very small animations", and has `maxMemory: 50000000`.
  - `RenderCache.drawingCommands` stores `Picture`s and "will spare the CPU work for each frame. The GPU work will be the same" (https://raw.githubusercontent.com/xvrh/lottie-flutter/master/lib/src/render_cache.dart).
  - Use `raster` for emoji: short and small, exactly its stated case.
- **Loops and once-only:** pass `repeat: false`, or drive it with your own `AnimationController` (`controller:`) `[API from README examples; not re-read line-by-line]`.
  - Telegram's UX rule is a useful model: "Animated emojis should loop only once when first sent or received, or when clicked" (https://core.telegram.org/api/animated-emojis).
- **Formats:** `.tgs` via `decoder: LottieComposition.decodeGZip`; `.lottie` via `LottieComposition.decodeZip` with a `filePicker` (README).
  - So we can ship **gzipped JSON** and decode it client-side.
- **Known perf/memory issues:** "memory increases after the Lottie animation playback ends" (#390, open). "Precaching Lottie assets" (#175, open). (https://github.com/xvrh/lottie-flutter/issues/390, /issues/175)
- **N animations in a scrolling list:** each visible `Lottie` ticks its own controller and re-paints vector paths every frame unless a render cache is set.
  - I have no primary benchmark for N-per-viewport cost `[UNVERIFIED]`. Mitigations: raster cache, ≤ 30 fps, play-once, pause off-screen.

#### 2.2 `rive` / `rive_native`

- **Package:** https://pub.dev/packages/rive **0.14.11** (2026-08-03), depends on `rive_native` **0.1.11** (2026-08-03). License tag MIT on both; platform tags include web (pub.dev API).
  - The README calls them "Open-source runtimes, no royalties or runtime fees" (https://github.com/rive-app/rive-flutter).
- **Web needs WASM, and by default that WASM comes from a third-party CDN.** `rive_native/lib/src/rive_native_web.dart` (0.1.11):
  - `_wasmHost()` returns `'https://cdn.jsdelivr.net/npm/@rive-app/flutter-native-wasm@$wasmVersion/'` with `wasmVersion = '44.0.0'`, unless `--dart-define=RIVE_NATIVE_WASM_HOST=…` is set.
  - It then injects a `<script>` for `wasm/rive_native.js`.
  - **Privacy flag:** self-hosting via `RIVE_NATIVE_WASM_HOST` is mandatory if we pick Rive.
- **Bundle impact (measured from jsDelivr, @44.0.0):**
  - `wasm/rive_native.wasm` 2,856,401 B (gzip -9: 1,033,336 B); `wasm/rive_native.js` 226,241 B (gzip 47,096 B).
  - A `wasm_compatibility/` fallback adds another 2,734,405 + 231,539 B.
  - The `rive_native` pub archive unpacks to 32 MB (measured, `du -sh`), mostly native libraries.
- **Renderer:** the README lets you choose `Factory.rive` or `Factory.flutter`. Its platform table marks Web ✅ for both.
  - The `rive_native` changelog records web WebGL-context exhaustion fixes ("fixes context-limit exhaustion and permanently blank widgets"), so many concurrent views on web is a known stress point.
- **Android:** a native FFI library ships in the APK `[size not measured]`.

#### 2.3 dotLottie loaders

- `dotlottie_loader` 0.0.6 (2026-04-10, https://pub.dev/packages/dotlottie_loader): a thin unzip wrapper whose deps are `archive` and `flutter`. It is redundant, because `lottie` already decodes `.lottie` via `decodeZip` (README).
- `dotlottie_flutter` 0.3.0 (2026-11-17, LottieFiles, https://pub.dev/packages/dotlottie_flutter): its **web impl hard-codes `import { DotLottie } from 'https://cdn.jsdelivr.net/npm/@lottiefiles/dotlottie-web@0.83.0/+esm'`** and renders each animation into an `HtmlElementView` canvas (platform view) (`lib/dotlottie_flutter_web_impl.dart`).
  - That is a third-party CDN fetch plus one platform view per emoji. **Disqualified** for a chat list.

#### 2.4 rlottie / ThorVG / native rasterizers

- **rlottie:** pub.dev search "rlottie" returns no rlottie-backed package (results: lottie, splash_master_lottie, dotlottie_flutter, dotlottie_loader, fastlottie, flame_lottie, lottie_native, …) (https://pub.dev/api/search?q=rlottie).
  - `lottie_tgs` 2.7.1 (2023-10-22) is a fork of the Dart `lottie` port, not rlottie, and is stale.
- **`thorvg`** 1.1.1 (2026-11-27, MIT, https://pub.dev/packages/thorvg): FFI; plugin platforms **android, ios only**, so **no web**.
- **`fastlottie`** 2.1.0 (Apache-2.0, https://pub.dev/packages/fastlottie): first published **2026-11-26**, 4 versions so far (pub.dev API).
  - README: an off-UI-thread rasterizer using "Persistent background isolates … and Web Workers rasterize frames"; "Zero PlatformView tax"; "automatic reduced-motion support"; "Telegram sticker (.tgs)".
  - On web it loads a bundled `fastlottie_worker.js` and `fastlottie_simd.wasm`, i.e. same-origin, not a CDN (README "Web Support").
  - Technically the closest fit for "many stickers in a feed", but it is **three weeks old with a single source repo** (https://github.com/definev/fastvector). Treat it as an experiment, not a dependency `[maturity judgment]`.

#### 2.5 Animated WebP/GIF/AVIF via Flutter `Image`

- **Framework:** "The following image formats are supported: JPEG, PNG, GIF, Animated GIF, WebP, Animated WebP, BMP, and WBMP" and "Multiframe images, such as animated GIFs, are paused when TickerMode is" disabled (https://api.flutter.dev/flutter/widgets/Image-class.html).
- **Web, CanvasKit, at the 3.44.6 tag:**
  - The engine uses the browser `ImageDecoder` only when `_isBrowserImageDecoderStable => ui_web.browser.browserEngine == ui_web.BrowserEngine.blink` (https://github.com/flutter/flutter/blob/3.44.6/engine/src/flutter/lib/web_ui/lib/src/engine/safe_browser_api.dart).
  - Otherwise it falls back to CanvasKit's WASM codecs, where `CkAnimatedImage` wraps "CanvasKit's native SkAnimatedImage" (https://github.com/flutter/flutter/blob/master/engine/src/flutter/lib/web_ui/lib/src/engine/canvaskit/animated_image.dart).
  - So animated WebP/GIF decode on Chrome (browser decoder) and on Safari/Firefox (WASM decoder).
  - Caveat from the same file: "CanvasKit's WASM animated image decoder does not support native resizing during decode". `cacheWidth` therefore does not save decode memory on Safari/Firefox.
  - The browser `ImageDecoder` path mentions "animated track for animated GIF, WebP, and AVIF images" (`image_decoder.dart`). Animated **AVIF on non-Blink** browsers is `[UNVERIFIED]`.
- **Android:** platform codecs (Skia/Impeller) per the `Image` docs above.
- **Cost:** a decoded frame at 512² RGBA is 1 MiB (arithmetic: 512×512×4). Ship emoji-sized raster files (64–160 px), never 512 px.
  - **Measured re-encodes** of Noto WebP (Pillow 13, `quality=80, method=6`, all source frames):

| Source | Frames | 64 px | 128 px | 160 px |
|---|---:|---:|---:|---:|
| 👍 | 24 | 44,958 B | 89,500 B | 111,056 B |
| 😂 | 59 | 139,100 B | 279,532 B | 347,858 B |
| 🔥 | 33 | 56,610 B | 110,272 B | 136,876 B |

  Raster is **2–6× larger than gzipped Lottie** at emoji sizes (compare §1.1).

#### 2.6 Reduced motion

- `MediaQuery.disableAnimations`: "Whether the platform is requesting that animations be disabled or reduced". "This corresponds to Android's 'Remove animations' accessibility setting. On iOS, reduced motion is exposed separately via dart:ui.AccessibilityFeatures.reduceMotion and does not set this flag" (https://api.flutter.dev/flutter/widgets/MediaQueryData/disableAnimations.html).
- **Web at the 3.44.6 tag:** the engine listens to `(prefers-reduced-motion: reduce)` and sets **both** `reduceMotion` and `disableAnimations` (https://github.com/flutter/flutter/blob/3.44.6/engine/src/flutter/lib/web_ui/lib/src/engine/platform_dispatcher.dart, `_updateReducedMotion`).
- **Implementation rule:** check `MediaQuery.disableAnimationsOf(context) || MediaQuery.of(context).accessibleNavigation`, and on iOS also `reduceMotion` `[iOS not a target today]`. When set, render the `rest` marker frame (Noto) or frame 0, statically.
- `lottie` has no built-in reduced-motion handling `[README has none]`, so we wire it ourselves. `fastlottie` claims automatic support (README).

#### 2.7 Summary matrix

| Option | Web (CanvasKit) | Android | Third-party fetch at runtime | Notes |
|---|---|---|---|---|
| `lottie` 3.7.0 | ✅ pure Dart | ✅ | none (with asset/memory loading) | best fit; pin <3.8 for Flutter 3.44 |
| `rive` 0.14.11 | ✅ via 2.86 MB WASM | ✅ FFI | **jsDelivr by default** | needs `RIVE_NATIVE_WASM_HOST`; editor plan needed (§3) |
| `dotlottie_flutter` | platform views | ✅ | **jsDelivr hard-coded** | disqualified |
| `thorvg` | ❌ | ✅ | none | no web |
| `fastlottie` 2.1.0 | ✅ workers + WASM (bundled) | ✅ | none | too new |
| `Image` animated WebP | ✅ | ✅ | none | heavy bytes and memory; trivial code |

---

### 3. Authoring our own animated emotes

#### 3.1 Lottie

- **Spec:** the Lottie Animation Community publishes a formal spec at https://lottie.github.io/lottie-spec/latest/ (Community Specification License 1.0).
  - Its status note: "The Lottie specification is still a work in progress, this document contains a subset of features that have been approved". So treat "spec-compliant" as a subset; validate on our actual renderer.
- **After Effects + Bodymovin:** Bodymovin is part of `airbnb/lottie-web` (MIT, https://github.com/airbnb/lottie-web). It installs as an AE CEP extension or from https://aescripts.com/bodymovin/.
  - AE is a paid Adobe subscription; the price was not retrievable (JS-rendered page) `[UNVERIFIED]`.
  - Telegram's `.TGS` uses a fork, "Bodymovin-TG" (https://core.telegram.org/stickers).
- **LottieFiles Lottie Creator:** "full-featured, web-based animation tool" (https://lottiefiles.com/lottie-creator).
  - Paid plans: Individual "$9.99 … Per user / month, Billed annually" (shown discounted from $19.99); Team "$24.99 Per user / month" (https://lottiefiles.com/pricing, fetched 2026-12-20). The free-tier limits were not extracted `[UNVERIFIED]`.
  - It is a SaaS editor, so source files live on their servers. That is acceptable for authoring and irrelevant at runtime.
- **Glaxnimate (FOSS):** GPLv3-or-later (https://invent.kde.org/graphics/glaxnimate/-/raw/master/README.md). Exports "Lottie animations, Animated GIF and WebP and Animated SVG" (https://glaxnimate.org/).
  - Last tagged release 0.5.4 (2023-09-09), though repo activity continues to 2026-12-13 (KDE GitLab API). GPL applies to the tool, not to our exported files `[standard reading]`.
- **Size per emote:** Telegram's 64 KB cap and "<30 KB" typical (https://core.telegram.org/stickers). Noto's measured range is **8–68 KB raw, 2–12 KB gzipped** (§1.1).
- **Crispness at 20–160 px:** vector, so sharp at any size. Stroke detail designed at 512 px can turn to mush at 20 px; this is a design-review issue, not a format one `[judgment]`.
- **Difficulty:** moderate to high. It needs a motion designer who knows AE, and we must stay inside the features the Dart `lottie` port supports (Airbnb's supported-features table, linked above). Expressions are not supported there `[UNVERIFIED for the Dart port specifically]`.

#### 3.2 Rive

- **Runtime:** MIT, no royalties (§2.2).
- **Editor pricing:** "Free exports play a Rive splash screen. Upgrade to remove it."
  - Free $0 ("Export .riv files with a splash screen", "3 collaborative files").
  - **Cadet $9/seat/mo** (max 3 seats, "Export .riv files without the splash screen").
  - Voyager $32/seat/mo; Enterprise $120/seat/mo for "$10M+ annual revenue" (https://rive.app/pricing).
  - So shipping emotes needs a paid seat.
- **Size and crispness:** vector, so sharp at any size. Per-emote `.riv` size was not measured `[UNVERIFIED]`.
- **Difficulty:** a strong editor, but it brings the 2.86 MB WASM runtime and the CDN default. That is overkill for emoji.

#### 3.3 Pixel-art sprite animations

- **Pipeline:** draw frames in a pixel editor. Then either:
  - export an animated WebP with Google's `img2webp`, "a command-line tool that creates animated WebP files from a sequence of PNG, JPEG, TIFF, or WebP images", with `-lossless` and `-loop int` ("0 means 'loop indefinitely'") (https://developers.google.com/speed/webp/docs/img2webp); or
  - export a horizontal PNG strip and step a `CustomPainter` / `Image` `sourceRect` per frame ourselves.
- **Tooling:** Aseprite is commercial under the Igara Studio EULA (https://raw.githubusercontent.com/aseprite/aseprite/main/EULA.txt); price `[UNVERIFIED]`. `img2webp` is free (libwebp).
  - The PixelLab MCP is available in this environment; its outputs fall under its own ToS (https://pixellab.ai/termsofservice) `[license of outputs not checked]`.
- **Size (measured proxy):** I downscaled Noto frames to 32×32 with nearest-neighbour, 12 frames:
  - lossless animated WebP = **7.6 KB / 17.2 KB / 10.7 KB** (👍/😂/🔥);
  - PNG strip (optimize) = **11.3 / 19.8 / 12.6 KB**.
  - Real hand-drawn pixel art with flat palettes should come out smaller `[inference]`.
- **Crispness:** perfect only at integer multiples of the native size. 32 px art at 20 px or 48 px blurs or shimmers unless we snap the display size and use `FilterQuality.none` `[standard Flutter behaviour; not re-verified]`.
- **Difficulty:** lowest. Any artist can do it and there is no runtime dependency. The aesthetic is stylized, not "Telegram-smooth".

---

### 4. Distribution and privacy

- **Third-party CDN at view time: NO.**
  - Noto assets live on `fonts.gstatic.com` (§1.1).
  - Rive WASM defaults to `cdn.jsdelivr.net` (§2.2).
  - `dotlottie_flutter` web imports from jsDelivr (§2.3).
  - The Twemoji JS defaults to jsDelivr (§1.3).
  - Each request leaks IP, timing and *which emoji was rendered*. In an E2E chat that is a side channel on message content.
  - The repo already rejects this class of fetch (self-hosted CanvasKit, `GoogleFonts.config.allowRuntimeFetching = false`, `deploy-web.ps1:126`, `frontend/lib/main.dart:57`).
- **Bundling as Flutter assets:**
  - "During a build, Flutter places assets into a special archive called the asset bundle that apps read from at runtime" (https://docs.flutter.dev/ui/assets/assets-and-images, "Asset bundling").
  - On web the build emits them as individual files: observed `frontend/build/web/assets/{AssetManifest.bin.json, fonts, packages, shaders, assets…}` in the local build dir.
  - So they are fetched from **our own origin** when first used, not inlined into `main.dart.js` `[fetch-on-use: inference from the build layout]`.
  - First-load cost is therefore ~0 until an emoji is shown; each emoji then costs one same-origin GET.
  - Our server learns which emoji a user views only if it logs asset paths, and it learns nothing more than with bundled static files `[inference]`.
- **Self-hosting on our origin (non-asset path):** same privacy as bundling. It allows adding emoji without an app release, but costs a server-side manifest. Our nginx access logs would record per-emoji GETs; disable logging for that path `[recommendation]`.
- **Caching:**
  - Flutter "no longer generates or registers a caching service worker; refer to Service worker deprecation" (https://docs.flutter.dev/platform-integration/web/initialization).
  - Our only SW, `frontend/web/web-push-sw.js`, registers `install` and `push` listeners and no `fetch` handler (repo grep). So emoji assets rely on the **HTTP cache** only and do not work offline unless we add a fetch handler or precache.
- **Android:** assets ship inside the APK. The full Noto Lottie set is ≈ 79 MB raw / ≈ 13 MB gzipped (§1.1 estimate).
  - APK zip compression applies to assets unless excluded `[UNVERIFIED for Flutter's asset packaging]`.
  - A curated 50–100-emoji subset of gzipped JSON ≈ 0.7–1.5 MB (arithmetic from the 14.8 KB gzip mean).
- **Size budget recommendation:** curate the subset. Store as `.json.gz` (or `.tgs`, which is the same thing) and decode with `LottieComposition.decodeGZip`.
  - Serving pre-gzipped files without `Content-Encoding` keeps the bytes compressed in the HTTP cache too `[inference]`.

---

### 5. Fit verdict for an E2E, privacy-first Flutter app

- **Set:** use **Noto Animated Emoji (CC BY 4.0)**, curated to the reaction/quick-reply subset (~50–100 of the 881). It is the only first-party animated set with a real open license.
  - Fluent's animated emoji are explicitly unlicensed (issue #51). Telegram and Apple art is off-limits. Twemoji and OpenMoji are static.
- **Renderer:** **`lottie` pinned to 3.7.0.** 3.8.x needs Flutter ≥ 3.47 and will not resolve on 3.44.6. It is pure Dart, works on CanvasKit and Android, and makes zero runtime third-party fetches.
  - Use `RenderCache.raster`, `FrameRate(30)` and play-once-on-arrival/tap. Fall back to a static frame (`rest` marker) when `disableAnimations` is set.
- **Do not** use Rive for emoji: a 2.86 MB WASM, jsDelivr by default, and a paid editor seat to drop the splash. **Do not** use `dotlottie_flutter`: jsDelivr is hard-coded and it needs one platform view per animation.
- **Do not** use 512 px WebP/GIF from Noto. They run 0.16–2.6 MB each (measured), and decode at 1 MiB per frame with no decode-time resize on non-Blink web.
- **Distribution:** download the chosen files once at build time, **commit them as app assets** (or host them on our own origin), and never hot-link `fonts.gstatic.com`.
  - The emoji choice lives inside E2E plaintext; a CDN fetch at render time leaks it.
- **Offline/caching gap:** there is no caching SW today. Animated emoji will re-fetch after an HTTP-cache eviction and will not render offline.
  - Either accept that and fall back to the static Unicode glyph, or add a precache to `web-push-sw.js`. That is a separate decision; the SW is shared with push.
- **Own emotes:** start with **Lottie** (Glaxnimate is free and GPL tool-only; AE + Bodymovin is the pro path). Budget each emote to Telegram's **≤ 64 KB, ≤ 3 s** rules.
  - Pixel-art animated WebP is the cheapest fallback for a no-motion-designer team: ~8–20 KB per emote measured at 32 px. Only integer scaling keeps it crisp.
- **License obligations we take on:**
  - CC BY 4.0 for Noto: credit "Animated Noto Emoji by Google, CC BY 4.0" with a link to the license in Settings → About/Legal, and state that we re-encoded/trimmed files if we modify them (legalcode §3(a)).
  - The MIT notice for `lottie` (already covered by Flutter's generated NOTICES `[inference]`).
  - Nothing share-alike, unless we touch OpenMoji.
- **Open risks:**
  - `lottie` has open web bugs (#174 BlendMode.clear, #134 clipping, #390 memory). **Drive every chosen Noto emoji on release web (Chrome + Safari/Firefox) and Android before shipping.**
  - There is no primary benchmark for N concurrent Lottie views in a list, so measure it ourselves.
