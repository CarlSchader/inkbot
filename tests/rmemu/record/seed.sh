#!/usr/bin/env bash
# The UI and the host's document tools get the same synthetic, two-page PDF.
set -euo pipefail
umask 077
[[ $# == 1 ]] || exit 1
doc=$1/b473265c-210e-4a56-a1c1-438bcff31f3a
# Only a successful exclusive mkdir gives us ownership. On failure leave
# anything unrelated alone, even in a directory we just created.
mkdir -m 700 -- "$1"
trap 'rm -f -- "$doc.pdf" "$doc.content" "$doc.metadata"; rmdir -- "$1"' EXIT
cp -- "$(dirname "$0")/fox-hollow.pdf" "$doc.pdf"
bytes=$(stat -c %s "$doc.pdf")
jq -n --arg bytes "$bytes" '{
    fileType:"pdf", formatVersion:1, orientation:"portrait", coverPageNumber:0,
    pageCount:2, originalPageCount:2, redirectionPageMap:[0,1], sizeInBytes:$bytes,
    pages:["3d0044a2-e80d-4008-91b0-ce42e64898cf","68b6e304-94c8-438f-9d19-55ee3d6dc2bc"]
}' > "$doc.content"
printf '%s\n' '{"visibleName":"Fox Hollow","type":"DocumentType","parent":"","version":1,"lastModified":"1700000000000","lastOpenedPage":0,"deleted":false,"pinned":false,"synced":false}' > "$doc.metadata"
trap - EXIT # complete fixture now belongs to the caller
