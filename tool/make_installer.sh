#!/bin/bash
#
# Builds the macOS app and wraps it in a disk image.
#
# The result is the ordinary macOS install gesture: open the image, drag the
# app onto the Applications folder beside it.
#
# Two things it deliberately does not do.
#
# It does not sign or notarise. That needs an Apple Developer ID, and without
# one Gatekeeper stops the app on any Mac but the one that built it — the
# first launch there has to be a right-click and Open. Signing changes only
# that gesture, not what the app can do.
#
# It does not bundle the pipeline. The window drives `dart run`, which in turn
# calls ffmpeg, a local speech synthesizer and, for some stages, Ollama. On a
# machine without those the app opens and cannot run a single stage, so this
# installs the front end for someone who already has the project.

set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="shorts_factory_app"
VOLUME_NAME="Shorts Factory"
BUILD_DIR="app/build/macos/Build/Products/Release"
OUT_DIR="dist"
DMG="$OUT_DIR/ShortsFactory.dmg"

echo "==> Building the release app"
(cd app && flutter build macos --release)

APP_PATH="$BUILD_DIR/$APP_NAME.app"
if [ ! -d "$APP_PATH" ]; then
  echo "Build produced no app at $APP_PATH" >&2
  exit 1
fi

echo "==> Staging"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

cp -R "$APP_PATH" "$STAGE/"
# The drop target, so the image explains its own use without a README.
ln -s /Applications "$STAGE/Applications"

echo "==> Building the disk image"
mkdir -p "$OUT_DIR"
rm -f "$DMG"

hdiutil create \
  -volname "$VOLUME_NAME" \
  -srcfolder "$STAGE" \
  -ov \
  -format UDZO \
  "$DMG" >/dev/null

SIZE=$(du -h "$DMG" | cut -f1)
echo
echo "Done: $DMG ($SIZE)"
echo
echo "On this Mac: open it and drag the app to Applications."
echo "On any other Mac it is unsigned, so the first launch has to be"
echo "right-click -> Open. It also needs the project folder, ffmpeg,"
echo "the Dart SDK and Ollama to do anything beyond opening."
