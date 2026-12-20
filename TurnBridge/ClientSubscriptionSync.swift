import Foundation

/// Pure planning: validate every entry and build a replacement snapshot before
/// touching storage. Existing IDs and unrelated/manual profiles are retained.
enum ClientSubscriptionSync {
    static func plan(_ result: ClientSubscriptionResult, current: ProfileLibraryState, now: Date = Date(),
                     validate: (VPNProfile) throws -> Void = { _ in }) throws -> ProfileLibraryState {
        var next = current
        let previous = current.subscriptions.first { $0.id == result.id }
        guard previous == nil || previous?.url == result.url else { throw ClientSubscriptionFailure.invalid }
        if result.notModified {
            guard var subscription = previous, let cached = subscription.etag,
                  result.etag == cached else { throw ClientSubscriptionFailure.invalid }
            if let expires = subscription.expiresAt, expires <= Int64(now.timeIntervalSince1970 * 1000) {
                throw ClientSubscriptionFailure(code: "expired", message: "Multi-link has expired; saved profiles were kept.")
            }
            subscription.lastSyncAt = now
            subscription.etag = result.etag ?? subscription.etag
            next.subscriptions.removeAll { $0.id == subscription.id }
            next.subscriptions.append(subscription)
            return next
        }
        guard let payload = result.payload, payload.version == 1 else { throw ClientSubscriptionFailure.invalid }
        if let expires = payload.expiresAt, expires <= Int64(now.timeIntervalSince1970 * 1000) {
            throw ClientSubscriptionFailure(code: "expired", message: "Multi-link has expired; saved profiles were kept.")
        }
        var managed: [VPNProfile] = []
        var ids = Set<String>()
        let oldProfiles = current.profiles.filter { $0.subId == result.id }
        // Tokens remain in this same atomic envelope, not in sidecar writes.
        for profile in oldProfiles { next.tokens[profile.id.uuidString] = nil }
        for entry in payload.servers where entry.enabled != false {
            guard !entry.identity.isEmpty, ids.insert(entry.identity).inserted else { throw ClientSubscriptionFailure.invalid }
            let old = oldProfiles.first { $0.subEntryId == entry.identity }
            let id = old?.id ?? UUID()
            var profile: VPNProfile
            var token: String?
            do {
                if entry.provider == "csqtt", entry.link.hasPrefix(ConfigParser.csqttScheme) {
                    let config = try ConfigParser.parseCSQTT(from: entry.link)
                    profile = VPNProfile(id: id, name: entry.name ?? config.profileName ?? "CSQTT", transportMode: .csqtt,
                        vkLink: "dion:auto", useDION: true, peerAddr: entry.peer.isEmpty ? config.peerAddr : entry.peer,
                        nValue: 18, csqttPassword: config.password)
                    token = config.accessToken
                    profile.csqttHasAccessToken = token != nil
                } else {
                    let config = try ConfigParser.parse(from: entry.link)
                    guard (entry.provider == "srtp" && config.mode == "srtp") || (entry.provider == "csqtt" && config.mode == "csqtt") else {
                        throw ClientSubscriptionFailure.invalid
                    }
                    profile = ProfileImportMapping.turn(config, fallbackName: entry.name ?? entry.provider.uppercased(), id: id)
                    if let name = entry.name, !name.isEmpty { profile.name = name }
                    if !entry.peer.isEmpty { profile.peerAddr = entry.peer }
                }
                profile.useDION = true
                profile.vkLink = "dion:auto" // CSQTT hashes are never VK calls here.
                profile.turnHost = ""
                profile.turnPort = ""
                profile.subId = result.id
                profile.subEntryId = entry.identity
                if let old {
                    profile.csqttDeviceID = old.csqttDeviceID
                    if old.dnsMode != .server {
                        profile.dnsMode = old.dnsMode
                        profile.dnsPrimary = old.dnsPrimary
                        profile.dnsSecondary = old.dnsSecondary
                    }
                }
                try validate(profile)
            } catch { throw ClientSubscriptionFailure.invalid }
            if let token { next.tokens[id.uuidString] = token }
            managed.append(profile)
        }
        next.profiles.removeAll { $0.subId == result.id }
        next.profiles.append(contentsOf: managed)
        let subscription = ClientSubscription(id: result.id, url: result.url, name: payload.name,
            updatedAt: payload.updatedAt, expiresAt: payload.expiresAt, entryIds: managed.compactMap(\.subEntryId), lastSyncAt: now, etag: result.etag)
        next.subscriptions.removeAll { $0.id == result.id }
        next.subscriptions.append(subscription)
        if next.selectedProfileID == nil || !next.profiles.contains(where: { $0.id == next.selectedProfileID }) {
            next.selectedProfileID = managed.first?.id ?? next.profiles.first?.id
        }
        return next
    }

    static func removing(_ id: String, from current: ProfileLibraryState) -> ProfileLibraryState {
        var next = current
        let removed = next.profiles.filter { $0.subId == id }
        for profile in removed { next.tokens[profile.id.uuidString] = nil }
        next.profiles.removeAll { $0.subId == id }
        next.subscriptions.removeAll { $0.id == id }
        if !next.profiles.contains(where: { $0.id == next.selectedProfileID }) { next.selectedProfileID = next.profiles.first?.id }
        return next
    }
}
