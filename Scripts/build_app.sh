#!/usr/bin/env bash
# Build EchoLens.app from the Xcode project.
# Usage: Scripts/build_app.sh [debug|release]
# Env:   SIGN_IDENTITY  codesign identity (default: first "Apple Development" identity, else ad-hoc "-")
#        A stable identity keeps macOS privacy permissions (mic / system audio) across rebuilds.
set -euo pipefail

case "${1:-debug}" in
  debug)
    CONFIG=Debug
    ENTITLEMENTS=EchoLens.Debug.entitlements
    ;;
  release)
    CONFIG=Release
    ENTITLEMENTS=EchoLens.entitlements
    ;;
  *) echo "Usage: Scripts/build_app.sh [debug|release]" >&2; exit 2 ;;
esac
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${ECHO_LENS_BUILD_DIR:-$ROOT/build}"
DERIVED_DATA="$BUILD_DIR/DerivedData"
APP="$BUILD_DIR/EchoLens.app"
BUILD_SETTINGS=()
if [[ -n "${ECHO_LENS_VERSION:-}" ]]; then BUILD_SETTINGS+=("MARKETING_VERSION=$ECHO_LENS_VERSION"); fi
if [[ -n "${ECHO_LENS_BUILD:-}" ]]; then BUILD_SETTINGS+=("CURRENT_PROJECT_VERSION=$ECHO_LENS_BUILD"); fi
if [[ -n "${ECHO_LENS_SOURCE_PACKAGES:-}" ]]; then
  BUILD_SETTINGS+=(-clonedSourcePackagesDirPath "$ECHO_LENS_SOURCE_PACKAGES" -disableAutomaticPackageResolution -skipPackageUpdates)
fi
mkdir -p "$BUILD_DIR"

xcodebuild -project "$ROOT/EchoLens.xcodeproj" \
  -scheme EchoLens \
  -configuration "$CONFIG" \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO ${BUILD_SETTINGS[@]+"${BUILD_SETTINGS[@]}"} build

STAGING="$(mktemp -d "$BUILD_DIR/.echolens.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
STAGED_APP="$STAGING/EchoLens.app"
ditto "$DERIVED_DATA/Build/Products/$CONFIG/EchoLens.app" "$STAGED_APP"
if [[ -n "${ECHO_LENS_UPDATE_MANIFEST_URL:-}" ]]; then
  /usr/bin/plutil -replace EchoLensUpdateManifestURL -string "$ECHO_LENS_UPDATE_MANIFEST_URL" "$STAGED_APP/Contents/Info.plist"
fi
if [[ -n "${ECHO_LENS_RELEASE_PAGE:-}" ]]; then
  /usr/bin/plutil -replace EchoLensReleasePage -string "$ECHO_LENS_RELEASE_PAGE" "$STAGED_APP/Contents/Info.plist"
fi

if [ -z "${SIGN_IDENTITY:-}" ]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null |
    awk '/"Apple Development:/ && !found { print $2; found=1 }' || true)"
  SIGN_IDENTITY="${SIGN_IDENTITY:--}"
fi

SIGN_OPTIONS=()
if [[ "$SIGN_IDENTITY" == 'Developer ID Application:'* || "${ECHO_LENS_SIGN_TIMESTAMP:-0}" == 1 ]]; then
  SIGN_OPTIONS+=(--timestamp)
fi
if [[ -d "$STAGED_APP/Contents/Frameworks" ]]; then
  while IFS= read -r -d '' item; do
    codesign --force --sign "$SIGN_IDENTITY" \
      --options runtime \
      ${SIGN_OPTIONS[@]+"${SIGN_OPTIONS[@]}"} \
      "$item"
  done < <(find "$STAGED_APP/Contents/Frameworks" -name '*.dylib' -print0)
  while IFS= read -r -d '' item; do
    codesign --force --sign "$SIGN_IDENTITY" \
      --options runtime \
      ${SIGN_OPTIONS[@]+"${SIGN_OPTIONS[@]}"} \
      "$item"
  done < <(find "$STAGED_APP/Contents/Frameworks" -name '*.framework' -print0)
fi

codesign --force --sign "$SIGN_IDENTITY" \
  --entitlements "$ROOT/Resources/$ENTITLEMENTS" \
  --options runtime \
  ${SIGN_OPTIONS[@]+"${SIGN_OPTIONS[@]}"} \
  "$STAGED_APP"

codesign --verify --deep --strict "$STAGED_APP"
rm -rf "$APP"
mv "$STAGED_APP" "$APP"

echo "Built and verified $APP"
