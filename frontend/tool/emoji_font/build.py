#!/usr/bin/env python3
"""Builds the color-emoji font the web app ships (docs/research/2026-12-animated-emoji.md §12).

Flutter's web engine draws every glyph itself. Without a font of our own it downloads
Noto Color Emoji from fonts.gstatic.com in 12 pieces (a group-level signal to Google) and
draws some emoji from a CJK font (a black-and-white sun). This script turns a pinned
upstream Noto build into the asset `lib/utils/emoji_font.dart` registers.

Run from the repo root:
    pip install -r frontend/tool/emoji_font/requirements.txt
    python frontend/tool/emoji_font/build.py

Outputs (all committed; `check.py` verifies them in CI):
    frontend/assets/emoji/NotoColorEmoji.woff2   the font
    frontend/assets/emoji/NotoColorEmoji-OFL.txt its licence, shipped with it as OFL 1.1 asks
    frontend/tool/emoji_font/font_cmap.txt        every code point the font maps
    frontend/tool/emoji_font/required_codepoints.txt  every code point of every RGI emoji
    frontend/tool/emoji_font/font.lock.json       sources, hashes, sizes
"""

from __future__ import annotations

import hashlib
import io
import json
import pathlib
import urllib.request

from fontTools.ttLib import TTFont
from fontTools.ttLib.tables._g_l_y_f import Glyph

HERE = pathlib.Path(__file__).resolve().parent
FRONTEND = HERE.parent.parent
OUT_FONT = FRONTEND / "assets" / "emoji" / "NotoColorEmoji.woff2"
OUT_LICENCE = FRONTEND / "assets" / "emoji" / "NotoColorEmoji-OFL.txt"
LOCK = HERE / "font.lock.json"
CMAP_LIST = HERE / "font_cmap.txt"
REQUIRED_LIST = HERE / "required_codepoints.txt"

# Noto Color Emoji 2.057 (Emoji 18.0), COLRv1, OFL 1.1.
SOURCE_URL = (
    "https://raw.githubusercontent.com/googlefonts/noto-emoji/"
    "1ffdd21391dd1f25c081fa93a9dea0c7c029442b/2D/fonts/Noto-COLRv1.ttf"
)
SOURCE_SHA256 = "b8e25ea68db82f9e4d0aee921f4420be2be39887bd5c893a2ad98710531f9d0c"
LICENCE_URL = (
    "https://raw.githubusercontent.com/googlefonts/noto-emoji/"
    "1ffdd21391dd1f25c081fa93a9dea0c7c029442b/2D/fonts/LICENSE"
)
LICENCE_SHA256 = "6a73f9541c2de74158c0e7cf6b0a58ef774f5a780bf191f2d7ec9cc53efe2bf2"
EMOJI_TEST_URL = "https://www.unicode.org/Public/18.0.0/emoji/emoji-test.txt"
EMOJI_TEST_SHA256 = "8f3735cda1f92a779d78af67cf86066bb1f07143dc22f2ac29394d9bc57ab21a"

# CanvasKit asks the fallback fonts for ANY code point of a text run that the run's own
# fonts lack, and then re-falls-back the whole run. Noto's full font has no glyph for the
# variation selectors, so every "❤️" would still reach Google without these.
VARIATION_SELECTORS = (0xFE0E, 0xFE0F)


def fetch(url: str, sha256: str) -> bytes:
    request = urllib.request.Request(url, headers={"User-Agent": "umbra-emoji-font-build"})
    with urllib.request.urlopen(request, timeout=120) as response:
        data = response.read()
    actual = hashlib.sha256(data).hexdigest()
    if actual != sha256:
        raise SystemExit(f"{url}: sha256 {actual} != pinned {sha256}")
    print(f"fetched {url} ({len(data):,} B, sha256 {actual})")
    return data


def required_codepoints(emoji_test: str) -> set[int]:
    """Every code point of every fully-qualified RGI sequence."""
    required: set[int] = set()
    for line in emoji_test.splitlines():
        if "; fully-qualified" not in line:
            continue
        sequence = line.split(";", 1)[0].split()
        required.update(int(cp, 16) for cp in sequence)
    return required


def add_empty_glyphs(font: TTFont, codepoints: tuple[int, ...]) -> list[int]:
    """Maps each missing code point to its OWN empty, zero-advance glyph.

    Never alias an existing glyph such as ZWJ's: GSUB then reads the variation selector as
    a joiner and forms ligatures nobody sent (research §13: "❤️🔥" became "❤️‍🔥").
    """
    added = []
    order = list(font.getGlyphOrder())
    for codepoint in codepoints:
        if codepoint in font.getBestCmap():
            continue
        name = f"uni{codepoint:04X}"
        order.append(name)
        font["glyf"].glyphs[name] = Glyph()
        font["hmtx"].metrics[name] = (0, 0)
        if "vmtx" in font:
            font["vmtx"].metrics[name] = (0, 0)
        for table in font["cmap"].tables:
            if table.isUnicode():
                table.cmap[codepoint] = name
        added.append(codepoint)
    font.setGlyphOrder(order)
    font["glyf"].glyphOrder = order
    return added


def main() -> None:
    source = fetch(SOURCE_URL, SOURCE_SHA256)
    OUT_LICENCE.parent.mkdir(parents=True, exist_ok=True)
    OUT_LICENCE.write_bytes(fetch(LICENCE_URL, LICENCE_SHA256))
    emoji_test = fetch(EMOJI_TEST_URL, EMOJI_TEST_SHA256).decode("utf-8")

    # recalcTimestamp=False keeps head.modified from the source: same input, same bytes.
    font = TTFont(io.BytesIO(source), recalcTimestamp=False)
    added = add_empty_glyphs(font, VARIATION_SELECTORS)
    font.flavor = "woff2"
    OUT_FONT.parent.mkdir(parents=True, exist_ok=True)
    font.save(OUT_FONT)

    built = TTFont(OUT_FONT)
    cmap = sorted(built.getBestCmap())
    required = sorted(required_codepoints(emoji_test))
    missing = sorted(set(required) - set(cmap))
    if missing:
        raise SystemExit("font lacks required code points: " + " ".join(f"{c:04X}" for c in missing))

    CMAP_LIST.write_text("".join(f"{c:04X}\n" for c in cmap), encoding="utf-8", newline="\n")
    REQUIRED_LIST.write_text("".join(f"{c:04X}\n" for c in required), encoding="utf-8", newline="\n")
    out = OUT_FONT.read_bytes()
    LOCK.write_text(
        json.dumps(
            {
                "source_url": SOURCE_URL,
                "source_sha256": SOURCE_SHA256,
                "source_version": built["name"].getDebugName(5),
                "emoji_test_url": EMOJI_TEST_URL,
                "emoji_test_sha256": EMOJI_TEST_SHA256,
                "added_empty_glyphs": [f"{c:04X}" for c in added],
                "output": OUT_FONT.relative_to(FRONTEND).as_posix(),
                "output_bytes": len(out),
                "output_sha256": hashlib.sha256(out).hexdigest(),
                "cmap_size": len(cmap),
                "required_size": len(required),
            },
            indent=2,
        )
        + "\n",
        encoding="utf-8",
        newline="\n",
    )
    print(f"wrote {OUT_FONT} ({len(out):,} B), {len(cmap)} mapped, {len(required)} required, added {added}")


if __name__ == "__main__":
    main()
