#!/bin/sh
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_directory=$(mktemp -d "${TMPDIR:-/tmp}/vbridge-csqtt-auth.XXXXXXXX")
trap 'rm -rf "$test_directory"' EXIT HUP INT TERM
# Compile the actual Foundation/Security store without the UIKit/WebKit views.
# Tests exercise its pure validity check and never access the user's Keychain.
swiftc "$project_root/TurnBridge/VKCookieStore.swift" "$project_root/TurnBridge/VPNProfile.swift" \
    "$project_root/TurnBridge/VKCallsStartAPI.swift" \
    "$project_root/TurnBridge/CSQTTConnectionPreparation.swift" \
    "$project_root/network-extension/ProviderVKSessionStore.swift" \
    "$project_root/TurnBridge/DIONAuthorizationRecord.swift" \
    "$project_root/TurnBridge/DIONAuthorizationStore.swift" \
    "$project_root/network-extension/ProviderDIONSessionStore.swift" \
    "$project_root/script/tests/CSQTTAuthorizationTests.swift" -o "$test_directory/tests"
"$test_directory/tests"
