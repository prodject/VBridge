#!/bin/bash
# Independent native macOS build. Invoke in GitHub Actions, not the iOS project.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="$ROOT/build/VBridgeMac.app"
"$ROOT/osx/scripts/prepare-sources.sh"
PLATFORM_NAME=macosx SDKROOT="$(xcrun --sdk macosx --show-sdk-path)" ARCHS="arm64 x86_64" \
    MACOSX_DEPLOYMENT_TARGET=26.0 "$ROOT/script/build_wireguard_go_bridge.sh"
for arch in arm64 x86_64; do
    swift build --package-path "$ROOT/osx" --scratch-path "$ROOT/osx/.build/$arch" \
        --configuration release --arch "$arch" --product VBridgeMac
    BIN="$(swift build --package-path "$ROOT/osx" --scratch-path "$ROOT/osx/.build/$arch" --configuration release --arch "$arch" --show-bin-path)"
    mkdir -p "$ROOT/osx/.build/binaries"
    cp "$BIN/VBridgeMac" "$ROOT/osx/.build/binaries/VBridgeMac-$arch"
done
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "$ROOT/osx/.build/binaries/VBridgeMac-arm64" "$ROOT/osx/.build/binaries/VBridgeMac-x86_64" -output "$APP/Contents/MacOS/VBridgeMac"
cp "$ROOT/osx/Resources/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/osx/Resources/update-app.sh" "$APP/Contents/Resources/update-app.sh"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${APP_VERSION:?}" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${APP_BUILD:?}" "$APP/Contents/Info.plist"
# Use the existing brand artwork; create a proper native Mac icon from it.
ICONSET="$ROOT/osx/.build/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$ROOT/TurnBridge/Assets.xcassets/AppIcon.appiconset/universal.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$ROOT/TurnBridge/Assets.xcassets/AppIcon.appiconset/universal.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
# Keep deployment resources common with the other clients.
if [ -d "$ROOT/TurnBridge/DeployAssets" ]; then ditto "$ROOT/TurnBridge/DeployAssets" "$APP/Contents/Resources/DeployAssets"; fi
codesign --force --sign - --timestamp=none "$APP"
