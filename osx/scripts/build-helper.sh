#!/bin/bash
# Mac owns the entry point and network lifecycle. Protocol implementations are shared.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
COMMON="$ROOT/wireguard-apple/Sources/WireGuardKitGo"
STAGE="$ROOT/osx/.build/engine"
OUTPUT="${1:-$ROOT/build/vbridge-helper}"
mkdir -p "$STAGE" "$OUTPUT"
# Clean only this generated staging directory so removed common files cannot linger.
find "$STAGE" -maxdepth 1 -type f -delete
for file in "$COMMON"/*.go "$COMMON"/*.c "$COMMON"/*.h "$COMMON"/*.s; do
    [ -f "$file" ] || continue
    case "$(basename "$file")" in vbridge_helper_*.go|*_test.go) continue ;; esac
    cp "$file" "$STAGE/"
done
# Required by vbridge_deploy_database.go's go:embed directive.
cp "$COMMON/wdtt_database_migration.py" "$COMMON/vbridge_server_catalog_probe.py" "$COMMON/vbridge_sub_server.py" "$COMMON/vbridge_sub_admin.py" "$STAGE/"
cp "$ROOT"/osx/core/*.go "$ROOT/osx/core/go.mod" "$ROOT/osx/core/go.sum" "$STAGE/"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
cd "$STAGE"
go mod edit -replace "github.com/amnezia-vpn/amneziawg-apple=$COMMON"
for arch in arm64 amd64; do
    clang_arch="$arch"
    [ "$arch" != amd64 ] || clang_arch=x86_64
    CGO_ENABLED=1 CC=clang GOOS=darwin GOARCH="$arch" \
      CGO_CFLAGS="-mmacosx-version-min=26.0 -isysroot $SDK -arch $clang_arch" \
      CGO_LDFLAGS="-mmacosx-version-min=26.0 -isysroot $SDK -arch $clang_arch" \
      go build -mod=mod -tags vbridge_helper -trimpath -ldflags '-s -w' \
        -o "$OUTPUT/com.prodject.vbridge.helper-$arch" .
done
lipo -create "$OUTPUT/com.prodject.vbridge.helper-arm64" "$OUTPUT/com.prodject.vbridge.helper-amd64" \
    -output "$OUTPUT/com.prodject.vbridge.helper"
codesign --force --sign - --timestamp=none "$OUTPUT/com.prodject.vbridge.helper"
