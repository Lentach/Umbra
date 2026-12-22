#!/bin/sh
# Reads text on stdin; fails when it names a person who uses the app.
# The list is private: one name per line, in the main folder's gitignored .planning/.
main=$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")
list="$main/.planning/people.txt"
names=$(tr -d '\r' < "$list" 2>/dev/null | sed '/^[[:space:]]*$/d')
if [ -z "$names" ]; then
  echo "BLOCKED: no list of names at $list (ask the owner; it is never committed)."
  exit 1
fi
if grep -aniwF -e "$names"; then
  echo "BLOCKED: a person is named above. Write A, B, C instead."
  exit 1
fi
