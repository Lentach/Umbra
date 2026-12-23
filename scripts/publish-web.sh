#!/usr/bin/env bash
# Publishes an uploaded web bundle. Runs ON the server.
#
#   bash publish-web.sh [site folder] [upload folder]
#   defaults:           ~/fireplace   ~/web-staging
#
# deploy-web.ps1 uploads this file and the bundle (<upload folder>/web) and
# runs it. It packs the text-like files for nginx `gzip_static` and swaps the
# bundle into <site folder>/frontend-build.
#
# Everything is prepared in the upload folder, never in the live one: nginx
# would send a half-written .gz, and it never compares a .gz with its file, so
# an old .gz beside a new file would send the old app without any error.
#
# Any failure before PUBLISHED_OK leaves the live folder as it was. Only
# `kill -9` or a power cut between the two `mv` can leave no live folder; the
# next run repairs that first, and so does this one command:
#   mv ~/fireplace/frontend-old ~/fireplace/frontend-build
set -euo pipefail

site="${1:-$HOME/fireplace}"
upload="${2:-$HOME/web-staging}"
next="$upload/web"
live="$site/frontend-build"
old="$site/frontend-old"

put_old_back() {
  if [ ! -e "$live" ] && [ -d "$old" ]; then
    mv -T "$old" "$live"
    echo "The previous version is back in $live." >&2
  fi
}

# The last run may have broken off between its two `mv`.
put_old_back

for file in version.json index.html main.dart.js; do
  if [ ! -s "$next/$file" ]; then
    echo "ABORT: the upload is incomplete, $next/$file is missing or empty." >&2
    exit 1
  fi
done

# nginx builds the ETag from time and size. A file that did not change keeps
# its time, so browsers keep their copy (304) instead of loading it again.
find "$next" -type f -printf '%P\0' | while IFS= read -r -d '' file; do
  if cmp -s "$next/$file" "$live/$file"; then
    touch -r "$live/$file" "$next/$file"
  fi
done

# Left out on purpose: png, woff2 and zip are compressed already, wav is played
# with range requests, and the app never loads *.symbols.
# -k gives the .gz the time of its file, -n makes equal files pack equally,
# -f replaces a half-written .gz of a run that broke off.
find "$next" -type f -size +1024c \( \
  -name '*.js' -o -name '*.wasm' -o -name '*.json' -o -name '*.html' \
  -o -name '*.ttf' -o -name '*.otf' -o -name '*.bin' -o -name '*.svg' \
  -o -name NOTICES \) -exec gzip -9 -k -n -f {} +

# scp creates folders with mode 700; nginx (www-data) must be able to read.
chmod -R a+rX "$next"

rm -rf "$old"
# From here a lost connection must not stop the script half way.
trap '' HUP INT TERM PIPE
trap put_old_back EXIT
if [ -d "$live" ]; then
  mv -T "$live" "$old"
fi
mv -T "$next" "$live"

rm -rf "$old" || echo "Published, but $old could not be removed." >&2
echo PUBLISHED_OK
