#!/usr/bin/env bash
# Builds Thoughts locally without code signing and packages:
#   build/Thoughts.ipa  (LiveContainer / sideloading)
#   build/Thoughts.tipa          (TrollStore, fake-signed via ldid)
#
# Usage:
#   ./build.sh            # Release (default)
#   ./build.sh Debug      # Debug configuration
set -euo pipefail

CONFIG="${1:-Release}"
SCHEME="Thoughts"
PROJECT="Thoughts.xcodeproj"
APP_NAME="Thoughts"
DIST="build"
DERIVED_DATA="${DIST}/DerivedData"

echo "==> Checking prerequisites"
command -v xcodebuild >/dev/null 2>&1 \
  || { echo "error: xcodebuild not found — install Xcode"; exit 1; }

if [ ! -d "$PROJECT" ]; then
  if command -v xcodegen >/dev/null 2>&1; then
    echo "==> Generating Xcode project"
    xcodegen generate
  else
    echo "error: $PROJECT missing and xcodegen not installed (brew install xcodegen)"
    exit 1
  fi
fi

HAVE_LDID=1
if ! command -v ldid >/dev/null 2>&1; then
  HAVE_LDID=0
  echo "warning: ldid not found — .tipa will be left unsigned (brew install ldid)"
fi

echo "==> Building ($CONFIG, device arch, unsigned)"
xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration "$CONFIG" \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

APP="${DERIVED_DATA}/Build/Products/${CONFIG}-iphoneos/${APP_NAME}.app"
[ -d "$APP" ] || { echo "error: built app not found at $APP"; exit 1; }

# Only clean packaging outputs and staging dirs so build/DerivedData survives.
rm -rf \
  "$DIST/stage-ipa" \
  "$DIST/stage-tipa" \
  "$DIST/${APP_NAME}.ipa" \
  "$DIST/${APP_NAME}.tipa"
mkdir -p "$DIST"

echo "==> Packaging unsigned .ipa"
mkdir -p "$DIST/stage-ipa/Payload"
cp -R "$APP" "$DIST/stage-ipa/Payload/"
( cd "$DIST/stage-ipa" && zip -qry "../${APP_NAME}.ipa" Payload )
rm -rf "$DIST/stage-ipa"

echo "==> Packaging fake-signed .tipa"
mkdir -p "$DIST/stage-tipa/Payload"
cp -R "$APP" "$DIST/stage-tipa/Payload/"

if [ "$HAVE_LDID" -eq 1 ]; then
  # Fake-sign every Mach-O in the bundle (main binary now;
  # frameworks/extensions later, if any are ever added).
  find "$DIST/stage-tipa/Payload" -type f -print0 |
    while IFS= read -r -d '' f; do
      if file "$f" | grep -q "Mach-O"; then
        ldid -S "$f"
      fi
    done
else
  echo "    (skipping ldid fake-signing — TrollStore generally accepts unsigned too)"
fi

( cd "$DIST/stage-tipa" && zip -qry "../${APP_NAME}.tipa" Payload )
rm -rf "$DIST/stage-tipa"

echo "==> Done:"
ls -lh "$DIST"/*.ipa "$DIST"/*.tipa
