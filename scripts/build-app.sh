#!/usr/bin/env bash
# Build Shotter.app from the Swift package and sign it.
#
#   scripts/build-app.sh [--debug] [--out DIR]
#
# Signing: uses $SHOTTER_SIGN_IDENTITY if set, otherwise the first
# "Apple Development" or "Developer ID Application" identity in your
# keychain, otherwise ad-hoc ("-"). A stable identity matters: macOS ties
# the Screen Recording permission to the signature, so an ad-hoc build asks
# for permission again after every rebuild.
set -euo pipefail

cd "$(dirname "$0")/.."
CONFIG=release
OUT=build
while [[ $# -gt 0 ]]; do
  case "$1" in
    --debug) CONFIG=debug ;;
    --out) OUT="$2"; shift ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done

echo "==> swift build ($CONFIG)"
swift build -c "$CONFIG" --product Shotter
BIN="$(swift build -c "$CONFIG" --show-bin-path)/Shotter"

APP="$OUT/Shotter.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Shotter"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Stamp the build with the git revision so `doctor` can tell builds apart.
REV="$(git rev-parse --short HEAD 2>/dev/null || echo dev)"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $REV" "$APP/Contents/Info.plist" >/dev/null 2>&1 || true

if command -v iconutil >/dev/null 2>&1; then
  iconutil -c icns Resources/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
fi

IDENTITY="${SHOTTER_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]] && command -v security >/dev/null 2>&1; then
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | grep -E '"(Apple Development|Developer ID Application|Mac Developer)' \
    | head -n1 | sed -E 's/.*"(.*)"/\1/' || true)"
fi
if [[ -z "$IDENTITY" ]]; then
  IDENTITY="-"
  echo "==> No signing certificate found; signing ad-hoc."
  echo "    Screen Recording permission will reset after each rebuild."
  echo "    Set SHOTTER_SIGN_IDENTITY or install an Apple Development certificate (Xcode → Settings → Accounts)."
else
  echo "==> Signing with: $IDENTITY"
fi
codesign --force --sign "$IDENTITY" --options runtime --timestamp=none \
  --entitlements Resources/Shotter.entitlements --identifier dev.shotter.Shotter "$APP"
codesign --verify --strict "$APP"
echo "==> Built $APP ($REV)"
