#!/usr/bin/env bash
set -euo pipefail
android_root=$(cd -- "$(dirname -- "$0")/.." && pwd)
: "${ANDROID_HOME:?Set ANDROID_HOME to the Android SDK directory}"
go_bin=${GO_BIN:-$(command -v go)}
export PATH="$(dirname "$go_bin"):$PATH"
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-$ANDROID_HOME/ndk/27.2.12479018}"
export GOBIN="$android_root/build/go-tools"
mkdir -p "$GOBIN" "$android_root/app/libs"
export PATH="$GOBIN:$PATH"
mobile_version=v0.0.0-20261202152028-1141fba19917
"$go_bin" install "golang.org/x/mobile/cmd/gomobile@$mobile_version"
"$go_bin" install "golang.org/x/mobile/cmd/gobind@$mobile_version"
cd "$android_root/core"
# anet's Android interface enumeration uses net.zoneCache. Go 1.26's linker
# requires this explicit compatibility flag for that upstream dependency.
gomobile bind -ldflags="-checklinkname=0 -extldflags=-Wl,-z,max-page-size=16384" -target="${ANDROID_ABIS:-android/arm64,android/arm,android/amd64}" \
  -androidapi 26 -javapkg=com.prodject.vbridge.core -o "$android_root/app/libs/vbridge-core.aar" ./mobile
