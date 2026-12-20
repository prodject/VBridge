#!/bin/sh
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_directory=$(mktemp -d "${TMPDIR:-/tmp}/vbridge-client-subs.XXXXXXXX")
trap 'rm -rf "$test_directory"' EXIT HUP INT TERM
# Uses injected storage/network/token cleanup; never accesses a real Keychain/VPS.
swiftc "$project_root/TurnBridge/VPNProfile.swift" \
    "$project_root/TurnBridge/ConfigParser.swift" \
    "$project_root/TurnBridge/CSQTT25Link.swift" \
    "$project_root/TurnBridge/CSQTTTokenStore.swift" \
    "$project_root/TurnBridge/ServerClientCatalog.swift" \
    "$project_root/TurnBridge/MultiLinkDraft.swift" \
    "$project_root/TurnBridge/SubscriptionAdminModels.swift" \
    "$project_root/TurnBridge/ClientSubscription.swift" \
    "$project_root/TurnBridge/ProfileLibraryKeychain.swift" \
    "$project_root/TurnBridge/ProfileImportMapping.swift" \
    "$project_root/TurnBridge/ClientSubscriptionSync.swift" \
    "$project_root/TurnBridge/ProfileStore.swift" \
    "$project_root/TurnBridge/MultiLinkSelection.swift" \
    "$project_root/TurnBridge/ClientSubscriptionController.swift" \
    "$project_root/script/tests/ClientSubscriptionTests.swift" -o "$test_directory/tests"
"$test_directory/tests" "$project_root/script/tests/csqtt_link_vectors.json"
