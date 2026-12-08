#!/usr/bin/env bash
# Builds reo, signs it with Developer ID, has Apple notarize it, then puts it in ~/Downloads and,
# zipped, in EXTRA_APP_COPY_DIR. Notarized apps open on any Mac without a Gatekeeper warning.
# Also prepares the Sparkle update in .local-build/release/upload; scripts/reo-upload.sh publishes it.
# One-time setup: a "Developer ID Application" certificate, then either an App Store Connect API key
# (~/.config/reo/notary.env, preferred) or `make release-setup` (keychain profile).
set -euo pipefail
cd "$(dirname "$0")/.."

TEAM_ID="M4XAVU5WN2"
NOTARY_PROFILE="${REO_NOTARY_PROFILE:-reo-Notarization}"
EXTRA_APP_COPY_DIR="${EXTRA_APP_COPY_DIR:-}"
OUT="$PWD/.local-build/release"
ARCHIVE_ONLY="${ARCHIVE_ONLY:-0}"

# The newest release notes set the version. The build number, which Sparkle compares, is the commit count.
NOTES="$(ls docs/releases/reo-*.md | sort -V | tail -1)"
VERSION="$(basename "$NOTES" .md)"; VERSION="${VERSION#reo-}"
BUILD_NUMBER="$(git rev-list --count HEAD)"
[[ -z "$(git status --porcelain)" ]] || { echo "error: commit first, the build number and the source archive come from the commit" >&2; exit 1; }

rm -rf "$OUT"
mkdir -p "$OUT"

echo "==> Archiving"
# LOCAL_BUILD keeps reo free of VoiceInk's license gate.
xcodebuild -project VoiceInk.xcodeproj -scheme VoiceInk -configuration Release \
    -archivePath "$OUT/reo.xcarchive" \
    DEVELOPMENT_TEAM="$TEAM_ID" CODE_SIGN_STYLE=Automatic \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    CODE_SIGN_ENTITLEMENTS="$PWD/VoiceInk/VoiceInk.local.entitlements" \
    SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) LOCAL_BUILD' \
    -allowProvisioningUpdates -skipPackagePluginValidation -skipMacroValidation \
    archive > "$OUT/archive.log" 2>&1 || { tail -30 "$OUT/archive.log"; exit 1; }
[[ "$ARCHIVE_ONLY" == 1 ]] && { echo "Archive ready: $OUT/reo.xcarchive"; exit 0; }

echo "==> Exporting with Developer ID"
xcodebuild -exportArchive -archivePath "$OUT/reo.xcarchive" -exportPath "$OUT/export" \
    -exportOptionsPlist release/ExportOptions.plist -allowProvisioningUpdates > "$OUT/export.log" 2>&1 \
    || { tail -30 "$OUT/export.log"; exit 1; }
APP="$(find "$OUT/export" -maxdepth 1 -name '*.app' | head -1)"
[[ -d "$APP" ]] || { echo "error: exported app not found" >&2; exit 1; }

echo "==> Notarizing (takes a few minutes)"
ditto -c -k --keepParent "$APP" "$OUT/notarize.zip"
# Preferred: an App Store Connect API key file, which can't vanish from the keychain like the profile did.
# ~/.config/reo/notary.env holds NOTARY_KEY_ID and NOTARY_ISSUER; the key is ~/.appstoreconnect/private_keys/AuthKey_<id>.p8
NOTARY_ENV="$HOME/.config/reo/notary.env"
if [[ -f "$NOTARY_ENV" ]]; then
    # shellcheck source=/dev/null
    source "$NOTARY_ENV"
    KEY_FILE="$HOME/.appstoreconnect/private_keys/AuthKey_${NOTARY_KEY_ID}.p8"
    [[ -f "$KEY_FILE" ]] || { echo "error: $KEY_FILE not found" >&2; exit 1; }
    xcrun notarytool submit "$OUT/notarize.zip" --key "$KEY_FILE" --key-id "$NOTARY_KEY_ID" \
        --issuer "$NOTARY_ISSUER" --wait
else
    xcrun notarytool submit "$OUT/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
fi
xcrun stapler staple "$APP"
spctl --assess --type execute --verbose "$APP"

echo "==> Copying"
rm -rf "$HOME/Downloads/reo.app"
ditto "$APP" "$HOME/Downloads/reo.app"
# Without extended attributes: unpackers other than Apple's leave them as "._" files, which break the signature.
# Packed from a copy named reo.app that Finder and Hazel don't tag.
ditto "$APP" "$OUT/reo.app"
ditto -c -k --norsrc --noextattr --noqtn --noacl --keepParent "$OUT/reo.app" "$OUT/reo.zip"
unzip -q "$OUT/reo.zip" -d "$OUT/unpacked"
codesign --verify --deep --strict "$OUT/unpacked/reo.app"
xcrun stapler validate "$OUT/unpacked/reo.app"
spctl --assess --type execute --verbose "$OUT/unpacked/reo.app"
rm -rf "$OUT/unpacked"
if [[ -n "$EXTRA_APP_COPY_DIR" && -d "$EXTRA_APP_COPY_DIR" ]]; then
    cp "$OUT/reo.zip" "$EXTRA_APP_COPY_DIR/reo.zip"
    echo "Also zipped to $EXTRA_APP_COPY_DIR/reo.zip"
fi

echo "==> Preparing the update"
UPLOAD="$OUT/upload"
NAME="reo-$VERSION-$BUILD_NUMBER"
mkdir -p "$UPLOAD"
cp "$OUT/reo.zip" "$UPLOAD/$NAME.zip"
cp "$NOTES" "$UPLOAD/$NAME.md" # same name as the archive, so generate_appcast embeds it
SPARKLE_BIN="$(xcodebuild -project VoiceInk.xcodeproj -scheme VoiceInk -configuration Release -showBuildSettings 2>/dev/null \
    | sed -n 's/^ *BUILD_DIR = //p' | head -1)/../../SourcePackages/artifacts/sparkle/Sparkle/bin"
# Signs with the Sparkle key in the login keychain, the same one Horder uses.
"$SPARKLE_BIN/generate_appcast" --download-url-prefix "https://dev.stillworks.de/apps/reo/" \
    --link "https://dev.stillworks.de/apps/reo/" --embed-release-notes "$UPLOAD"
rm "$UPLOAD/$NAME.md"
# Only after the feed: generate_appcast refuses two identical archives in one folder.
cp "$OUT/reo.zip" "$UPLOAD/reo.zip"
# GPL: whoever gets the app must be able to get its source.
git archive --format=zip --prefix="$NAME/" -o "$UPLOAD/reo-source.zip" HEAD
echo "Done: ~/Downloads/reo.app $VERSION ($BUILD_NUMBER), notarized. Publish with scripts/reo-upload.sh"
