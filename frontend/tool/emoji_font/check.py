#!/usr/bin/env python3
"""CI check for the shipped emoji font (`build.py`) and animated-emoji pack (`build_animated.py`).

Fails when the committed font drifts from what `build.py` recorded, when it stops covering
every code point of every RGI emoji (CanvasKit would then fetch Google's Noto for the whole
text run), when a variation selector is aliased to the ZWJ glyph (false ligatures), or when
the animation pack drifts from its lock.

Run from the repo root:  python frontend/tool/emoji_font/check.py
"""

from __future__ import annotations

import hashlib
import json
import pathlib
import sys
import zipfile

from fontTools.ttLib import TTFont

HERE = pathlib.Path(__file__).resolve().parent
FRONTEND = HERE.parent.parent
ZWJ = 0x200D
VARIATION_SELECTORS = (0xFE0E, 0xFE0F)


def read_list(path: pathlib.Path) -> list[int]:
    return [int(line, 16) for line in path.read_text(encoding="utf-8").split()]


def main() -> int:
    lock = json.loads((HERE / "font.lock.json").read_text(encoding="utf-8"))
    font_path = FRONTEND / lock["output"]
    data = font_path.read_bytes()
    failures = []

    sha = hashlib.sha256(data).hexdigest()
    if sha != lock["output_sha256"]:
        failures.append(f"{font_path.name}: sha256 {sha} != font.lock.json {lock['output_sha256']} (rebuild with build.py)")

    font = TTFont(font_path)
    cmap = font.getBestCmap()
    if sorted(cmap) != read_list(HERE / "font_cmap.txt"):
        failures.append("font_cmap.txt does not match the font's cmap (rebuild with build.py)")

    missing = sorted(set(read_list(HERE / "required_codepoints.txt")) - set(cmap))
    if missing:
        failures.append("font lacks RGI code points: " + " ".join(f"{c:04X}" for c in missing[:40]))

    for vs in VARIATION_SELECTORS:
        glyph = cmap.get(vs)
        if glyph is None:
            failures.append(f"U+{vs:04X} is unmapped: CanvasKit would fall back to Google for every run holding it")
        elif glyph == cmap.get(ZWJ):
            failures.append(f"U+{vs:04X} shares the ZWJ glyph: GSUB would join emoji nobody joined")

    animated = json.loads((HERE / "animated.lock.json").read_text(encoding="utf-8"))
    pack_path = FRONTEND / animated["output"]
    pack = pack_path.read_bytes()
    pack_sha = hashlib.sha256(pack).hexdigest()
    if pack_sha != animated["output_sha256"]:
        failures.append(f"{pack_path.name}: sha256 {pack_sha} != animated.lock.json (rebuild with build_animated.py)")
    with zipfile.ZipFile(pack_path) as archive:
        names = sorted(archive.namelist())
    if names != sorted(f"{key}.json" for key in animated["sources"]):
        failures.append(f"{pack_path.name}: entries differ from animated.lock.json sources")

    for failure in failures:
        print(f"emoji font check: {failure}", file=sys.stderr)
    if not failures:
        print(
            f"emoji font check: OK ({len(cmap)} code points, {len(data):,} B; "
            f"{len(names)} animations, {len(pack):,} B)"
        )
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
