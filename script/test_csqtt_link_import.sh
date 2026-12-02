#!/bin/sh
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_directory=$(mktemp -d "${TMPDIR:-/tmp}/vbridge-csqtt-import.XXXXXXXX")
trap 'rm -rf "$test_directory"' EXIT HUP INT TERM
# Compile the production parser, mapper and Keychain implementation. The tests
# inject token storage; they never modify the developer's Keychain.
cat "$project_root/TurnBridge/ConfigParser.swift" \
    "$project_root/TurnBridge/VPNProfile.swift" \
    "$project_root/TurnBridge/CSQTT25Link.swift" \
    "$project_root/TurnBridge/CSQTTProfileImport.swift" \
    "$project_root/TurnBridge/CSQTTTokenStore.swift" \
    "$project_root/script/tests/CSQTTLinkImportTests.swift" > "$test_directory/main.swift"
swiftc "$test_directory/main.swift" -o "$test_directory/tests"
"$test_directory/tests" "$project_root/script/tests/csqtt_link_vectors.json"
# Set GO_BIN to additionally regenerate and compare the cross-language vectors.
if [ -n "${GO_BIN:-}" ]; then
    "$GO_BIN" -C "$project_root/wireguard-apple/Sources/WireGuardKitGo" run "$project_root/script/tests/csqtt_link_vectors.go" > "$test_directory/vectors.json"
    cmp "$project_root/script/tests/csqtt_link_vectors.json" "$test_directory/vectors.json"
fi
