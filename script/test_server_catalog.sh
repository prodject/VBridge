#!/bin/sh
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_directory=$(mktemp -d "${TMPDIR:-/tmp}/vbridge-server-catalog.XXXXXXXX")
trap 'rm -rf "$test_directory"' EXIT HUP INT TERM
# Uses an injected memory vault; never reads or writes the real Keychain.
swiftc "$project_root/TurnBridge/ServerCatalog.swift" \
    "$project_root/TurnBridge/ServerCatalogKeychain.swift" \
    "$project_root/TurnBridge/ServerStore.swift" \
    "$project_root/TurnBridge/ServerClientCatalog.swift" \
    "$project_root/TurnBridge/MultiLinkDraft.swift" \
    "$project_root/script/tests/ServerCatalogTests.swift" -o "$test_directory/tests"
"$test_directory/tests"
