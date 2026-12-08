#!/usr/bin/env bash
# Publishes what `make signed` left in .local-build/release/upload: as a GitHub release and on dev.stillworks.de (Mittwald).
# From then on every installed reo offers the update. Separate on purpose, so a release can be tried first.
set -euo pipefail
cd "$(dirname "$0")/.."
source ../Horder/Config/upload.env # UPLOAD_HOST; its UPLOAD_DIR is Horder's
DIR=/home/p-tldq3c/html/dev_stillworks/apps/reo
URL=https://dev.stillworks.de/apps/reo
cd .local-build/release/upload

archive="$(ls reo-[0-9]*.zip)"
[[ "$(wc -l <<< "$archive")" -eq 1 ]] || { echo "error: more than one release in the upload folder" >&2; exit 1; }
grep -q "$URL/$archive\" length=\"$(stat -f %z "$archive")\"" appcast.xml || { echo "error: appcast.xml does not belong to $archive" >&2; exit 1; }
cmp "$archive" reo.zip

# First the GitHub release: its tag makes the source of this build public, which the GPL asks for.
REPO=danielscherber/reo
build="${archive#reo-}"; build="${build%.zip}"
version="${build%-*}"
if ! gh release view "v$build" -R "$REPO" > /dev/null 2>&1; then
    tail -n +2 "../../../docs/releases/reo-$version.md" \
        | gh release create "v$build" reo.zip -R "$REPO" --target "$(cat ../commit)" --title "reo $version" --notes-file -
fi

# Under temporary names first, then renamed, the feed last: nobody gets half a file or a feed without its archive.
files=("$archive" reo.zip appcast.xml)
for file in "${files[@]}"; do scp -q -o BatchMode=yes "$file" "$UPLOAD_HOST:$DIR/.$file.new"; done
ssh -o BatchMode=yes "$UPLOAD_HOST" "cd '$DIR' && chmod 644 .*.new && for f in ${files[*]}; do mv \".\$f.new\" \"\$f\" || exit 1; done"

for file in "${files[@]}"; do
    curl -sf "$URL/$file" | cmp - "$file" || { echo "error: $file comes back different from the server" >&2; exit 1; }
    echo "$file online and identical"
done
