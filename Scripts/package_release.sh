#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
: "${SIGN_IDENTITY:?Set SIGN_IDENTITY to the Developer ID Application certificate name or fingerprint}"
: "${NOTARY_KEYCHAIN_PROFILE:?Set NOTARY_KEYCHAIN_PROFILE to an existing notarytool Keychain profile}"
: "${ECHO_LENS_VERSION:?Set ECHO_LENS_VERSION to the release version}"
: "${ECHO_LENS_BUILD:?Set ECHO_LENS_BUILD to an increasing integer}"
if [[ ! "$ECHO_LENS_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! "$ECHO_LENS_BUILD" =~ ^[1-9][0-9]*$ ]]; then
  echo "Use a three-part version and a positive integer build number." >&2
  exit 2
fi
if [[ -n "${ECHO_LENS_UPDATE_MANIFEST_URL:-}" || -n "${ECHO_LENS_RELEASE_PAGE:-}" ]]; then
  https_url='^https://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]+)?([/?#][^[:space:]]*)?$'
  if [[ ! "${ECHO_LENS_UPDATE_MANIFEST_URL:-}" =~ $https_url || ! "${ECHO_LENS_RELEASE_PAGE:-}" =~ $https_url ]]; then
    echo "Set both the public HTTPS update manifest URL and release page, or leave both unset." >&2
    exit 2
  fi
fi

out="$ROOT/build/releases"
mkdir -p "$out"
name="EchoLens-${ECHO_LENS_VERSION}-${ECHO_LENS_BUILD}"
if [[ -e "$out/$name.dmg" || -e "$out/$name.json" ]]; then
  echo "Release $name already exists." >&2
  exit 2
fi
stage="$(mktemp -d "$out/.package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
ECHO_LENS_BUILD_DIR="$stage/build" ECHO_LENS_SIGN_TIMESTAMP=1 "$ROOT/Scripts/build_app.sh" release
app="$stage/build/EchoLens.app"
if ! /usr/bin/codesign -dv --verbose=4 "$app" 2>&1 | /usr/bin/awk '/^Authority=Developer ID Application:/ { found=1 } END { exit !found }'; then
  echo "The app must be signed with a Developer ID Application certificate." >&2
  exit 2
fi

if [[ -n "${ECHO_LENS_RELEASE_PAGE:-}" ]]; then
  plist="$app/Contents/Info.plist"
  manifest="$stage/update.plist"
  /usr/bin/plutil -create xml1 "$manifest"
  /usr/bin/plutil -insert bundleIdentifier -string "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$plist")" "$manifest"
  /usr/bin/plutil -insert version -string "$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$plist")" "$manifest"
  /usr/bin/plutil -insert build -integer "$(/usr/bin/plutil -extract CFBundleVersion raw "$plist")" "$manifest"
  /usr/bin/plutil -insert downloadPage -string "$(/usr/bin/plutil -extract EchoLensReleasePage raw "$plist")" "$manifest"
  /usr/bin/plutil -convert json -o "$stage/$name.json" "$manifest"
fi
mkdir "$stage/payload"
ditto "$app" "$stage/payload/EchoLens.app"
ln -s /Applications "$stage/payload/Applications"
/usr/bin/hdiutil create -quiet -format UDZO -volname "EchoLens" -srcfolder "$stage/payload" "$stage/$name.dmg"
/usr/bin/codesign --force --timestamp --sign "$SIGN_IDENTITY" "$stage/$name.dmg"
if ! /usr/bin/xcrun notarytool submit "$stage/$name.dmg" --keychain-profile "$NOTARY_KEYCHAIN_PROFILE" --wait --output-format json > "$stage/notarization.json"; then
  cat "$stage/notarization.json" >&2
  exit 1
fi
if [[ "$(/usr/bin/plutil -extract status raw "$stage/notarization.json")" != Accepted ]]; then
  cat "$stage/notarization.json" >&2
  exit 1
fi
/usr/bin/xcrun stapler staple "$stage/$name.dmg"
/usr/bin/xcrun stapler validate "$stage/$name.dmg"
/usr/bin/codesign --verify --strict "$stage/$name.dmg"

mv "$stage/$name.dmg" "$out/$name.dmg"
if [[ -f "$stage/$name.json" ]]; then mv "$stage/$name.json" "$out/$name.json"; fi
printf '%s\n' "$out/$name.dmg"
