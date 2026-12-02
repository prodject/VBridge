#!/bin/sh
set -eu
project_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
test_directory=$(mktemp -d "${TMPDIR:-/tmp}/vbridge-csqtt-auth.XXXXXXXX")
trap 'rm -rf "$test_directory"' EXIT HUP INT TERM
# Compile the actual Foundation/Security store without the UIKit/WebKit views.
# Tests exercise its pure validity check and never access the user's Keychain.
python3 - "$project_root" "$test_directory" <<'PYTHON'
import sys
from pathlib import Path
source = (Path(sys.argv[1]) / "TurnBridge/VKCallURLCreatorView.swift").read_text()
store = source[source.index("enum VKCookieStore {"):source.index("struct VKAuthorizationView:")]
(Path(sys.argv[2]) / "VKCookieStore.swift").write_text("import Foundation\nimport Security\n" + store)
PYTHON
swiftc "$test_directory/VKCookieStore.swift" "$project_root/TurnBridge/VPNProfile.swift" \
    "$project_root/TurnBridge/VKCallsStartAPI.swift" \
    "$project_root/TurnBridge/CSQTTConnectionPreparation.swift" \
    "$project_root/script/tests/CSQTTAuthorizationTests.swift" -o "$test_directory/tests"
"$test_directory/tests"
