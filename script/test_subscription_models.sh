#!/bin/sh
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_directory=$(mktemp -d "${TMPDIR:-/tmp}/vbridge-sub-models.XXXXXXXX")
trap 'rm -rf "$test_directory"' EXIT HUP INT TERM
# Compile actual model/token/patch sources; no SSH or Keychain access occurs.
swiftc "$project_root/TurnBridge/MultiLinkDraft.swift" \
    "$project_root/TurnBridge/ServerClientCatalog.swift" \
    "$project_root/TurnBridge/SubscriptionAdminModels.swift" \
    "$project_root/script/tests/SubscriptionAdminModelsTests.swift" -o "$test_directory/tests"
"$test_directory/tests"
