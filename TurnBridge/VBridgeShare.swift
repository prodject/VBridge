import Foundation
import Darwin
import SwiftUI
import Combine
import UIKit
import Network
import WireGuardKit
import WireGuardKitGo

/// Portable SRTP fields only. Account credentials are not part of this format.
struct VBridgeShareProfile: Codable {
    var mode = "srtp"
    var name: String
    var host: String
    var port: Int
    var workers: Int
    var wgQuickConfig: String
    var useUDP: Bool
    var useDION: Bool
    var hashes: [String]

    init(_ profile: VPNProfile) throws {
        guard profile.transportMode == .srtp,
              let endpoint = URLComponents(string: "//" + profile.peerAddr),
              let host = endpoint.host, let port = endpoint.port else { throw VBridgeShare.failure() }
        self.name = profile.name
        self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        self.port = port
        workers = profile.nValue
        wgQuickConfig = profile.wgQuickConfig
        useUDP = profile.useUdp
        useDION = profile.useDION
        hashes = profile.useDION ? [] : profile.vkLink.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ","))).filter { !$0.isEmpty }
    }

    func importedProfile() throws -> VPNProfile {
        guard mode == "srtp", !name.isEmpty, name.utf8.count <= 160,
              !host.isEmpty, host.utf8.count <= 253, (1...65535).contains(port),
              (1...100).contains(workers), wgQuickConfig.utf8.count <= 32768,
              hashes.count <= 6 else { throw VBridgeShare.failure() }
        let configuration = try TunnelConfiguration(fromWgQuickConfig: wgQuickConfig)
        guard configuration.peers.count == 1, !configuration.interface.addresses.isEmpty else { throw VBridgeShare.failure() }
        return VPNProfile(name: name, transportMode: .srtp,
                          vkLink: hashes.joined(separator: ", "), useDION: useDION,
                          peerAddr: host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)",
                          nValue: workers, wgQuickConfig: wgQuickConfig, useUdp: useUDP)
    }

    var json: String? { (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } }
}

private struct VBridgeShareStatus: Decodable {
    var id: String?
    var state: String
    var direction: String?
    var peer: String?
    var code: String?
    var payload: String?
    var profile_name: String?
}

struct VBridgeSharePeer: Identifiable {
    var id: String
    var name: String
    var service: NetService
}

// Used by iPhone and the Mac Catalyst app. Bonjour and socket lifetimes follow
// the app's foreground lifecycle; the VPN extension never advertises a service.
final class VBridgeShare: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    static let shared = VBridgeShare()
    static let serviceType = "_vbridge-share._tcp."
    @Published var peers: [VBridgeSharePeer] = []
    @Published var message = "Откройте VBridge на другом устройстве в той же Wi-Fi-сети."
    @Published var busy = false
    private let browser = NetServiceBrowser()
    private var publication: NetService?
    private var timer: Timer?
    private var serviceName = ""
    private var discoveryFailed = false
    private var selectedPayload: String?
    private var resolving: NetService?
    private var presentedIDs = Set<String>()
    private var receivedIDs = Set<String>()
    private var alert: UIAlertController?
    private var importProfile: ((VPNProfile) -> Void)?

    static func failure() -> NSError {
        NSError(domain: "VBridge.Share", code: 1, userInfo: [NSLocalizedDescriptionKey: "Не удалось передать SRTP-профиль. Проверьте локальную сеть и повторите попытку."])
    }

    private func control(_ request: [String: Any]) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: request)
        guard let raw = String(data: data, encoding: .utf8),
              let pointer = raw.withCString({ VBridgeShareControl($0) }) else { throw Self.failure() }
        defer { VBridgeWGFreeCString(pointer) }
        guard let value = try JSONSerialization.jsonObject(with: Data(String(cString: pointer).utf8)) as? [String: Any],
              value["error"] == nil else { throw Self.failure() }
        return value
    }

    func start(importProfile: @escaping (VPNProfile) -> Void) {
        self.importProfile = importProfile
        if timer != nil {
            guard discoveryFailed, !busy else { return }
            stop()
        }
        discoveryFailed = false
        do {
            let description = try control(["command": "start", "name": UIDevice.current.name])
            guard let port = description["port"] as? Int, let name = description["service_name"] as? String else { throw Self.failure() }
            serviceName = name
            let service = NetService(domain: "local.", type: Self.serviceType, name: name, port: Int32(port))
            service.delegate = self
            publication = service
            service.publish()
            browser.delegate = self
            browser.searchForServices(ofType: Self.serviceType, inDomain: "local.")
            timer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.poll() }
            message = "Откройте VBridge на другом устройстве в той же Wi-Fi-сети."
        } catch { stop(); message = error.localizedDescription }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        browser.stop(); publication?.stop(); publication = nil
        resolving?.stop(); resolving = nil; selectedPayload = nil
        _ = try? control(["command": "stop"])
        peers = []; busy = false
        presentedIDs.removeAll(); receivedIDs.removeAll()
        alert?.dismiss(animated: false); alert = nil
    }

    func send(_ profile: VBridgeShareProfile, to peer: VBridgeSharePeer) {
        guard !busy, let payload = profile.json else { return }
        busy = true
        message = "Подключаемся к \(peer.name)…"
        selectedPayload = payload
        resolving = peer.service
        peer.service.delegate = self
        peer.service.resolve(withTimeout: 8)
    }

    func cancel() {
        if let status = try? control(["command": "status"]), let id = status["id"] as? String {
            _ = try? control(["command": "clear", "id": id])
        }
        resolving?.stop(); resolving = nil; selectedPayload = nil; busy = false
        message = "Передача отменена."
    }

    func retryDiscovery() {
        guard !busy, let importProfile else { return }
        stop()
        start(importProfile: importProfile)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard service.name != serviceName, peers.count < 64 else { return }
        let id = service.domain + service.type + service.name
        if !peers.contains(where: { $0.id == id }) { peers.append(.init(id: id, name: service.name, service: service)) }
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        peers.removeAll { $0.id == service.domain + service.type + service.name }
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        discoveryFailed = true
        message = "Поиск недоступен. Разрешите VBridge доступ к локальной сети."
    }
    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        discoveryFailed = true
        message = "Устройство не удалось объявить в локальной сети. Проверьте разрешение доступа."
    }
    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        resolving = nil; selectedPayload = nil; busy = false
        message = "Устройство недоступно. Убедитесь, что VBridge открыт на нём."
    }
    func netServiceDidResolveAddress(_ sender: NetService) {
        guard resolving === sender, let payload = selectedPayload else { return }
        defer { resolving = nil; selectedPayload = nil }
        var addresses: [String] = []
        for data in sender.addresses ?? [] {
            data.withUnsafeBytes { bytes in
                guard let address = bytes.baseAddress?.assumingMemoryBound(to: sockaddr.self) else { return }
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                guard getnameinfo(address, socklen_t(data.count), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { return }
                let name = String(cString: host)
                addresses.append(address.pointee.sa_family == AF_INET6 ? "[\(name)]:\(sender.port)" : "\(name):\(sender.port)")
            }
        }
        // Prefer IPv4 for older automotive stacks; an IPv6-only LAN still works.
        addresses.sort { !$0.hasPrefix("[") && $1.hasPrefix("[") }
        guard let address = addresses.first,
              (try? control(["command": "send", "address": address, "profile": payload])) != nil else {
            busy = false; message = Self.failure().localizedDescription; return
        }
    }

    private func poll() {
        guard let dictionary = try? control(["command": "status"]),
              let data = try? JSONSerialization.data(withJSONObject: dictionary),
              let status = try? JSONDecoder().decode(VBridgeShareStatus.self, from: data), let id = status.id, !id.isEmpty else {
            busy = resolving != nil
            return
        }
        busy = !["done", "error"].contains(status.state)
        if status.state == "confirm", !presentedIDs.contains(id), let code = status.code {
            let text = "\(status.peer ?? "VBridge")\nПрофиль: \(status.profile_name ?? "SRTP")\n\nКод: \(code)\n\nСверьте код на обоих устройствах. Авторизация DION не передаётся."
            if present(title: "VBridge Share", message: text, confirm: { [weak self] in
                _ = try? self?.control(["command": "confirm", "id": id, "code": code, "accepted": true])
                self?.message = "Ожидаем подтверждения на другом устройстве…"
            }, cancel: { [weak self] in self?.cancel() }) { presentedIDs.insert(id) }
        } else if status.state == "received", !receivedIDs.contains(id), let payload = status.payload {
            receivedIDs.insert(id)
            do {
                let portable = try JSONDecoder().decode(VBridgeShareProfile.self, from: Data(payload.utf8))
                let profile = try portable.importedProfile()
                guard let importProfile else { throw Self.failure() }
                importProfile(profile)
                _ = try control(["command": "complete", "id": id, "accepted": true])
            } catch { _ = try? control(["command": "complete", "id": id, "accepted": false]) }
        } else if ["done", "error"].contains(status.state) {
            if presentedIDs.contains(id), let alert, alert.presentingViewController != nil {
                alert.dismiss(animated: false)
                self.alert = nil
                presentedIDs.remove(id)
            }
            let text = status.state == "done"
                ? (status.direction == "receive" ? "SRTP-профиль сохранён. Подключение запускается вручную. Для DION войдите в аккаунт на этом устройстве." : "SRTP-профиль передан.")
                : "Передача не завершена. Проверьте Wi-Fi и повторите попытку."
            if present(title: "VBridge Share", message: text) {
                message = text
                _ = try? control(["command": "clear", "id": id])
                presentedIDs.remove(id); receivedIDs.remove(id)
            }
        }
    }

    // Present on the topmost controller, including an open Settings/Share sheet.
    // This lets a receiving device confirm without first navigating to Share.
    private func present(title: String, message: String, confirm: (() -> Void)? = nil, cancel: (() -> Void)? = nil) -> Bool {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive }),
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return false }
        var top = root
        while let next = top.presentedViewController { top = next }
        guard !(top is UIAlertController), !top.isBeingDismissed else { return false }
        let controller = UIAlertController(title: title, message: message, preferredStyle: .alert)
        if let confirm {
            controller.addAction(UIAlertAction(title: "Коды совпадают", style: .default) { _ in confirm() })
            controller.addAction(UIAlertAction(title: "Отмена", style: .cancel) { _ in cancel?() })
        } else { controller.addAction(UIAlertAction(title: "OK", style: .default)) }
        alert = controller
        top.present(controller, animated: true)
        return true
    }
}

struct VBridgeShareView: View {
    let profile: VBridgeShareProfile?
    @ObservedObject private var share = VBridgeShare.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("VBridge Share · Wi-Fi") {
                    Text(share.message)
                    Text("Оба устройства должны быть в одной локальной сети с открытым VBridge. Передаётся только профиль, без входа DION и VK.")
                        .font(.caption).foregroundColor(.secondary)
                    Text("При включённом VPN разрешите доступ к LAN.").font(.caption).foregroundColor(.secondary)
                    Text("Это копия того же WireGuard-клиента. Не подключайте её одновременно на двух устройствах.")
                        .font(.caption).foregroundColor(.secondary)
                    if let profile { Text("Профиль: \(profile.name)").font(.headline) }
                    else { Text("Это устройство готово принимать SRTP-профили.") }
                }
                if profile != nil {
                    Section("Устройства рядом") {
                        if share.peers.isEmpty { HStack { ProgressView(); Text("Ищем устройства…") } }
                        ForEach(share.peers) { peer in
                            Button(peer.name) { if let profile { share.send(profile, to: peer) } }.disabled(share.busy)
                        }
                    }
                }
                if share.busy { Button("Отменить передачу", role: .destructive) { share.cancel() } }
            }
            .navigationTitle("VBridge Share")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { if share.busy { share.cancel() }; dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Повторить поиск") { share.retryDiscovery() }.disabled(share.busy) }
            }
        }
    }
}
