#!/bin/bash
# sequential lsp references for every public symbol of the MessagingProvider library
cd /c/Users/olek2/Desktop/fireplace
D=.planning/messaging-refactor/tools
while IFS=$'\t' read -r id file line name; do
  out=$D/refs/$id.txt
  [ -s "$out" ] && continue
  lsp references --file "$file" --line "$line" --symbol "$name" --timeout 180 > "$out" 2>&1
done < $D/queries.tsv
echo done
