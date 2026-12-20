#!/usr/bin/env python3
"""Builds the animated-emoji pack the app ships (Noto Animated Emoji, CC BY 4.0).

One zip, fetched whole (web) or read from the APK (Android): a request per emoji, even to
our own server, would tell that server which emoji a chat holds (docs/agents/traps.md).
Each entry is `<key>.json`, a Lottie file; `<key>` is the emoji's code points in lowercase
hex joined by `_`, as Google's catalogue names them (`2764_fe0f` for ❤️).

Run from the repo root:
    pip install -r frontend/tool/emoji_font/requirements.txt
    python frontend/tool/emoji_font/build_animated.py           # verify against the lock
    python frontend/tool/emoji_font/build_animated.py --update  # re-pin changed sources

Outputs (committed; `check.py` verifies them in CI):
    frontend/assets/emoji/animated.zip
    frontend/tool/emoji_font/animated.lock.json
"""

from __future__ import annotations

import hashlib
import io
import json
import pathlib
import sys
import urllib.request
import zipfile

HERE = pathlib.Path(__file__).resolve().parent
FRONTEND = HERE.parent.parent
OUT_PACK = FRONTEND / "assets" / "emoji" / "animated.zip"
LOCK = HERE / "animated.lock.json"

CATALOGUE_URL = "https://googlefonts.github.io/noto-emoji-animation/data/api.json"
LOTTIE_URL = "https://fonts.gstatic.com/s/e/notoemoji/latest/{key}/lottie.json"

# The quick reactions and the picker's suggested row first (lib/widgets/message/
# message_context_menu_overlay.dart, lib/widgets/emoji/fireplace_emoji_picker.dart), then
# the most-sent emoji (Unicode's emoji frequency list) that Noto animates. Order is not
# significant; the pack is keyed by code points.
CURATED = """
👍 ❤️ 😂 😮 😢 🔥 👏 🙏 😍
🤣 😭 😘 🥰 😊 🎉 😁 💕 🥺 😅 ☺️ 🙄 😆 🤗 😉 🎂 🤔 🙂 😳 🥳 😎 👌 💜 😔 💪 ✨ 💖 👀
😋 😏 👉 💯 🌹 💙 😃 😡 😜 🙈 🤞 😄 🤤 🙌 🤪 😀 💋 💀 💔 😌 🤩 🙃 😬 😱 😴 🤭 😐 🌞 😒
😇 😈 ✌️ 🥵 😞 💚 🖤 👑 🎁 💥 👋 🤮 😤 🤢 🌟 😥 🌈 💛 😝 😲 🤯 💃 👊 🤬 😕 ⚡ ☕ 🍀 ⭐
🦋 🤨 😹 🤘 🤝 😓 🍻 😟 😣 🧐 😠 🤠 😻 😛 🤙 🙊 🫶 🥹 🫠 🤡 👻 🎈 ✅ ❌
""".split()


def key_of(emoji: str) -> str:
    return "_".join(f"{ord(c):x}" for c in emoji)


def fetch(url: str) -> bytes:
    request = urllib.request.Request(url, headers={"User-Agent": "umbra-emoji-pack-build"})
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


def catalogue_key(emoji: str, catalogue: set[str]) -> str:
    """The catalogue's name for [emoji]: exact, else with/without a trailing VS16."""
    key = key_of(emoji)
    for candidate in (key, key.replace("_fe0f", ""), key + "_fe0f"):
        if candidate in catalogue:
            return candidate
    raise SystemExit(f"{emoji} ({key}) has no Noto animation")


def main() -> None:
    update = "--update" in sys.argv[1:]
    lock = json.loads(LOCK.read_text(encoding="utf-8")) if LOCK.exists() else {"sources": {}}
    catalogue = {icon["codepoint"] for icon in json.loads(fetch(CATALOGUE_URL))["icons"]}

    keys = sorted({catalogue_key(emoji, catalogue) for emoji in CURATED})
    sources: dict[str, str] = {}
    entries: dict[str, bytes] = {}
    for key in keys:
        raw = fetch(LOTTIE_URL.format(key=key))
        sha = hashlib.sha256(raw).hexdigest()
        pinned = lock["sources"].get(key)
        if pinned is not None and pinned != sha and not update:
            raise SystemExit(f"{key}: upstream changed (sha256 {sha} != pinned {pinned}); rerun with --update")
        sources[key] = sha
        # Re-serialised compactly: same animation, a third of the bytes.
        entries[key] = json.dumps(json.loads(raw), separators=(",", ":"), ensure_ascii=False).encode("utf-8")

    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as pack:
        for key in keys:
            # Fixed timestamp: same sources, same bytes.
            info = zipfile.ZipInfo(f"{key}.json", date_time=(2026, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            pack.writestr(info, entries[key], compresslevel=9)
    data = buffer.getvalue()
    OUT_PACK.parent.mkdir(parents=True, exist_ok=True)
    OUT_PACK.write_bytes(data)

    LOCK.write_text(
        json.dumps(
            {
                "licence": "Noto Animated Emoji, CC BY 4.0, https://creativecommons.org/licenses/by/4.0/",
                "catalogue_url": CATALOGUE_URL,
                "lottie_url": LOTTIE_URL,
                "output": OUT_PACK.relative_to(FRONTEND).as_posix(),
                "output_bytes": len(data),
                "output_sha256": hashlib.sha256(data).hexdigest(),
                "sources": sources,
            },
            indent=2,
        )
        + "\n",
        encoding="utf-8",
        newline="\n",
    )
    raw_total = sum(len(e) for e in entries.values())
    print(f"wrote {OUT_PACK} ({len(data):,} B from {raw_total:,} B), {len(keys)} animations")


if __name__ == "__main__":
    main()
