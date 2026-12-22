#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_PATH="$PROJECT_DIR/outputs/Silver.app"

if [[ ! -d "$APP_PATH" ]]; then
  printf 'Build the app first with scripts/build-app.sh\n' >&2
  exit 1
fi

APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist")"
OUTPUT_PATH="$PROJECT_DIR/outputs/Silver-$APP_VERSION.dmg"

TEMP_DIR="$(mktemp -d "/private/tmp/Silver-DMG.XXXXXX")"
trap 'rm -rf "$TEMP_DIR"' EXIT
ROOT_PATH="$TEMP_DIR/Silver"
mkdir -p "$ROOT_PATH"
ditto --norsrc --noextattr "$APP_PATH" "$ROOT_PATH/Silver.app"
xattr -dr com.apple.FinderInfo "$ROOT_PATH/Silver.app" 2>/dev/null || true
codesign --verify --strict --verbose=2 "$ROOT_PATH/Silver.app"
ln -s /Applications "$ROOT_PATH/Applications"

hdiutil makehybrid \
  -hfs \
  -iso \
  -joliet \
  -default-volume-name "Silver $APP_VERSION" \
  -o "$TEMP_DIR/Silver" \
  "$ROOT_PATH"

hdiutil convert "$TEMP_DIR/Silver.iso" \
  -format UDZO \
  -imagekey zlib-level=9 \
  -ov \
  -o "$OUTPUT_PATH"

printf 'Created %s\n' "$OUTPUT_PATH"
