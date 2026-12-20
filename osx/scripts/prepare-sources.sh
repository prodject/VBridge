#!/bin/sh
# Stage only platform-neutral model/API sources, never iOS views or app lifecycle.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
shared="$root/osx/Sources/VBridgeMac/Shared"
mkdir -p "$shared"
for name in MultiLinkSelection MultiLinkProbeBridge MultiLinkServerPicker ProfileStore ClientSubscriptionController ClientSubscriptionValidation ServerAdminClient ClientSubscription ProfileLibraryKeychain ClientSubscriptionSync ProfileImportMapping ClientSubscriptionBridge SubscriptionAdminModels SubscriptionAdminBridge SubscriptionAdminStore ServerCatalog ServerCatalogKeychain ServerStore ServerClientCatalog ServerCatalogBridge ServerClientLoader MultiLinkDraft VPNProfile ConfigParser CSQTT25Link CSQTTProfileImport CSQTTTokenStore CSQTTConnectionPreparation VKCallsStartAPI DIONAuthorizationRecord DIONAuthorizationCapture; do
    cp "$root/TurnBridge/$name.swift" "$shared/$name.swift"
done
