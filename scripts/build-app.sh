#!/usr/bin/env bash
# Builds build/HeadPilot.app (universal: Apple silicon + Intel) and signs it.
#
#   scripts/build-app.sh                       # auto-picks a signing identity
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" scripts/build-app.sh
#   ARCHS=arm64 scripts/build-app.sh           # faster, single-arch
#
# Signing matters: macOS ties the Accessibility permission to the app's signature.
# With ad-hoc signing ("-"), every rebuild looks like a new app unless a stable
# designated requirement is applied (or you sign with an Apple Development /
# Developer ID certificate). In CI, releases use "HeadPilot Release Signing".
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="HeadPilot"
BUNDLE_ID="io.github.vishisht245.HeadPilot"
CONFIG="${CONFIG:-release}"
ARCHS="${ARCHS:-arm64 x86_64}"
APP="build/${APP_NAME}.app"

arch_flags=()
for a in $ARCHS; do arch_flags+=(--arch "$a"); done

echo "▸ Building ($CONFIG; $ARCHS)"
swift build -c "$CONFIG" "${arch_flags[@]}"
BIN_DIR="$(swift build -c "$CONFIG" "${arch_flags[@]}" --show-bin-path)"

if [[ ! -f Resources/AppIcon.icns ]]; then
  echo "▸ Generating icon"
  swift scripts/make-icon.swift "$PWD"
fi

echo "▸ Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
if [[ -x bin/sony-head-tracker-macos ]]; then
  cp bin/sony-head-tracker-macos "$APP/Contents/Resources/sony-head-tracker-macos"
  chmod +x "$APP/Contents/Resources/sony-head-tracker-macos"
fi
cp docs/gestures.html "$APP/Contents/Resources/gestures.html"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Version: VERSION from the release workflow, else the latest release tag, so local builds
# report a real version (the in-app update check compares against it).
VERSION="${VERSION:-$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null | sed 's/^v//' || true)}"
if [[ -n "$VERSION" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
fi
if [[ -n "${BUILD_NUMBER:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | grep -E '"(Developer ID Application|Apple Development)' | head -1 \
    | sed -E 's/.*"(.*)"/\1/' || true)"
fi
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

echo "▸ Signing with: $SIGN_IDENTITY"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  if [[ -f "$APP/Contents/Resources/sony-head-tracker-macos" ]]; then
    codesign --force --sign - "$APP/Contents/Resources/sony-head-tracker-macos"
  fi
  codesign --force --sign - --entitlements Resources/HeadPilot.entitlements --requirements "=designated => identifier \"$BUNDLE_ID\"" "$APP"
  echo "  (ad-hoc with designated requirement: Accessibility stays tied to $BUNDLE_ID)"
else
  # Apple-issued certificates get a secure timestamp. The self-signed release
  # certificate ("HeadPilot Release Signing") doesn't need one.
  case "$SIGN_IDENTITY" in
    "Developer ID"*|"Apple Development"*) timestamp=(--timestamp) ;;
    *) timestamp=(--timestamp=none) ;;
  esac
  if [[ -f "$APP/Contents/Resources/sony-head-tracker-macos" ]]; then
    codesign --force --options runtime "${timestamp[@]}" \
      --sign "$SIGN_IDENTITY" "$APP/Contents/Resources/sony-head-tracker-macos"
  fi
  codesign --force --options runtime "${timestamp[@]}" \
    --entitlements Resources/HeadPilot.entitlements --sign "$SIGN_IDENTITY" "$APP"
fi
codesign --verify --deep --strict --verbose=1 "$APP"

echo "✓ Built $APP"
