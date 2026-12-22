#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_DIR"

SIGNING_IDENTITY="${SILVER_SIGNING_IDENTITY:--}"
SIGNING_OPTIONS=()
if [[ "${SILVER_SIGNING_MODE:-distribution}" == "local" ]]; then
  if [[ "$SIGNING_IDENTITY" == "-" ]]; then
    printf 'Set SILVER_SIGNING_IDENTITY to the existing local signing certificate fingerprint.\n' >&2
    exit 1
  fi
  SIGNING_OPTIONS=(--options runtime --timestamp=none --entitlements "$PROJECT_DIR/Resources/Silver.entitlements")
elif [[ "$SIGNING_IDENTITY" != "-" ]]; then
  SIGNING_OPTIONS=(--options runtime --timestamp --entitlements "$PROJECT_DIR/Resources/Silver.entitlements")
fi

ICONSET_PATH="$PROJECT_DIR/work/AppIcon.iconset"
mkdir -p "$ICONSET_PATH"
ICON_MASTER="$PROJECT_DIR/work/AppIcon-1024.png"
swift "$PROJECT_DIR/scripts/FrameIcon.swift" "$PROJECT_DIR/Resources/SilverIcon-1024.png" "$ICON_MASTER"
cp "$ICON_MASTER" "$ICONSET_PATH/icon_512x512@2x.png"
for SIZE in 16 32 128 256 512; do
  sips -z "$SIZE" "$SIZE" "$ICON_MASTER" --out "$ICONSET_PATH/icon_${SIZE}x${SIZE}.png" >/dev/null
  DOUBLE_SIZE=$((SIZE * 2))
  sips -z "$DOUBLE_SIZE" "$DOUBLE_SIZE" "$ICON_MASTER" --out "$ICONSET_PATH/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
done
python3 "$PROJECT_DIR/scripts/MakeIcns.py" "$ICONSET_PATH" "$PROJECT_DIR/work/AppIcon.icns"

SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
for ARCH in arm64 x86_64; do
  mkdir -p "$PROJECT_DIR/work/module-cache-$ARCH"
  swiftc \
    -O \
    -parse-as-library \
    -target "$ARCH-apple-macosx14.0" \
    -sdk "$SDK_PATH" \
    -module-cache-path "$PROJECT_DIR/work/module-cache-$ARCH" \
    -framework AppKit \
    -framework SwiftUI \
    -framework Foundation \
    -framework MusicKit \
    -framework AVFoundation \
    -framework WebKit \
    -framework iTunesLibrary \
    "$PROJECT_DIR"/Sources/CoverCue/*.swift \
    -o "$PROJECT_DIR/work/Silver-$ARCH"
done
lipo -create "$PROJECT_DIR/work/Silver-arm64" "$PROJECT_DIR/work/Silver-x86_64" -output "$PROJECT_DIR/work/Silver"

APP_PATH="$PROJECT_DIR/outputs/Silver.app"
rm -rf "$APP_PATH"
mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
cp "$PROJECT_DIR/work/Silver" "$APP_PATH/Contents/MacOS/Silver"
cp "$PROJECT_DIR/work/AppIcon.icns" "$APP_PATH/Contents/Resources/AppIcon.icns"
cp "$PROJECT_DIR/Resources/Info.plist" "$APP_PATH/Contents/Info.plist"
xattr -dr com.apple.FinderInfo "$APP_PATH" 2>/dev/null || true
codesign --force --sign "$SIGNING_IDENTITY" --identifier com.codex.CoverCue ${SIGNING_OPTIONS[@]+"${SIGNING_OPTIONS[@]}"} "$APP_PATH"
codesign --verify --strict "$APP_PATH"

printf 'Built %s\n' "$APP_PATH"
