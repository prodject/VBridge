import Foundation

enum PendingShortcutAction: String {
    case toggle
    case connect
    case disconnect
    case reconnect
}

extension Notification.Name {
    static let pendingShortcutActionDidChange = Notification.Name("pendingShortcutActionDidChange")
}

enum PendingShortcutActionStore {
    private static let key = "pending.shortcut.action"

    private static var defaults: UserDefaults {
        if let groupID = appGroupID, let shared = UserDefaults(suiteName: groupID) { return shared }
        // LiveActivityIntent executes in the app process, including re-signed
        // builds without an App Group. Its foreground UI uses this same store.
        return .standard
    }

    private static var appGroupID: String? {
        let candidates = [
            "group.com.prodject.vbridge",
            Bundle.main.bundleIdentifier.map { "group.\($0.replacingOccurrences(of: ".network-extension", with: ""))" }
        ].compactMap { $0 }

        for candidate in candidates {
            if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: candidate) != nil {
                return candidate
            }
        }
        return nil
    }

    static var isAvailable: Bool {
        true
    }

    static func store(_ action: PendingShortcutAction) {
        let defaults = Self.defaults
        defaults.set(action.rawValue, forKey: key)
        defaults.synchronize()
        NotificationCenter.default.post(name: .pendingShortcutActionDidChange, object: nil)
    }

    static func consume() -> PendingShortcutAction? {
        let defaults = Self.defaults
        defer {
            defaults.removeObject(forKey: key)
            defaults.synchronize()
        }
        guard let rawValue = defaults.string(forKey: key) else { return nil }
        return PendingShortcutAction(rawValue: rawValue)
    }
}
