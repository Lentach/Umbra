#!/bin/sh
# Reads text on stdin; fails when it names a person who uses the app.
# The list is private: one name per line, in the diary's repo beside the main folder.
main=$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")
list="$main/../umbra-notes/people.txt"
names=$(tr -d '\r' < "$list" 2>/dev/null | sed '/^[[:space:]]*$/d')
if [ -z "$names" ]; then
  echo "BLOCKED: no list of names at $list (clone the private repo umbra-notes beside this folder)."
  exit 1
fi
if grep -aniwF -e "$names"; then
  echo "BLOCKED: a person is named above. Write A, B, C instead."
  exit 1
fi
