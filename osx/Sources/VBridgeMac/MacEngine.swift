import AppKit
import Combine
import Foundation
import WireGuardKit

struct MacHelperClient {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()
    @discardableResult func request(_ path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:41737/v1/" + path)!)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.timeoutInterval = path == "tunnel/start" ? 180 : (body == nil ? 3 : 20)
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw failure("The VBridge helper did not respond.") }
        guard (200..<300).contains(http.statusCode) else {
            throw failure(String(data: data.prefix(1000), encoding: .utf8) ?? "The helper rejected this request (HTTP \(http.statusCode)).")
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}

@MainActor final class MacEngine: ObservableObject {
    enum Phase: String { case disconnected = "Disconnected", connecting = "Connecting", connected = "Connected", disconnecting = "Disconnecting", unavailable = "Status unavailable" }
    @Published private(set) var phase: Phase = .disconnected
    @Published private(set) var helperAvailable = false
    @Published private(set) var interfaceName = ""
    @Published private(set) var callURL = ""
    @Published private(set) var uploaded: Int64 = 0
    @Published private(set) var downloaded: Int64 = 0
    @Published private(set) var workers = 0
    @Published private(set) var target = 0
    @Published private(set) var logText = ""
    @Published var error: String?
    @Published private(set) var activeProfileID: UUID?
    private let helper = MacHelperClient()
    private var operation: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var generation = UUID()
    var resolveProfile: ((VPNProfile) async throws -> VPNProfile)?
    var busy: Bool { phase == .connecting || phase == .disconnecting }
    var active: Bool { phase != .disconnected }

    func startMonitoring() {
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
    func refresh() async {
        do {
            let state = try await helper.request("tunnel/status")
            helperAvailable = true
            if !busy && state["status"] as? String != "busy" {
                phase = state["status"] as? String == "started" ? .connected : .disconnected
                if phase == .disconnected { activeProfileID = nil }
                else if activeProfileID == nil {
                    activeProfileID = UserDefaults.standard.string(forKey: "mac.activeProfileID").flatMap(UUID.init(uuidString:))
                }
            }
            interfaceName = state["interface"] as? String ?? ""
            if let stats = state["stats"] as? [String: Any] {
                uploaded = (stats["tx_bytes"] as? NSNumber)?.int64Value ?? 0
                downloaded = (stats["rx_bytes"] as? NSNumber)?.int64Value ?? 0
                workers = (stats["active_conns"] as? NSNumber)?.intValue ?? 0
                target = (stats["total_conns"] as? NSNumber)?.intValue ?? 0
                callURL = stats["call_url"] as? String ?? ""
            } else { uploaded = 0; downloaded = 0; workers = 0; target = 0; callURL = "" }
        } catch {
            helperAvailable = false
            if phase == .connected { phase = .unavailable }
            // A missing helper is not evidence that an existing tunnel stopped.
            // Keep the last known connection state and show the availability issue.
        }
        let text = await Task.detached(priority: .utility) {
            guard let file = try? FileHandle(forReadingFrom: URL(fileURLWithPath: "/Users/Shared/VBridge/vpn_tunnel.log")) else { return "" }
            defer { try? file.close() }
            guard let size = try? file.seekToEnd() else { return "" }
            try? file.seek(toOffset: size > 131072 ? size - 131072 : 0)
            return (try? file.readToEnd()).map { String(decoding: $0, as: UTF8.self) } ?? ""
        }.value
        logText = text
    }
    func connect(_ profile: VPNProfile) {
        guard !active else { return }
        let attempt = UUID(); generation = attempt
        phase = .connecting; error = nil
        operation = Task {
            do {
                let profile = try await resolveProfile?(profile) ?? profile
                try Task.checkCancellation()
                let prepared = try await CSQTTConnectionPreparation.prepare(profile,
                    loadToken: { try CSQTTTokenStore.load(for: $0) }, createCall: { try await VKCallsStartAPI.createCall(accessToken: $0) })
                try Task.checkCancellation()
                let body = try configuration(prepared)
                guard generation == attempt else { return }
                try await helper.request("tunnel/start", body: body)
                guard generation == attempt else { return }
                phase = .connected; activeProfileID = profile.id
                UserDefaults.standard.set(profile.id.uuidString, forKey: "mac.activeProfileID")
                await refresh()
            } catch {
                guard generation == attempt else { return }
                phase = .disconnected
                if !(error is CancellationError) { self.error = error.localizedDescription }
            }
        }
    }
    func disconnect(reconnect profile: VPNProfile? = nil) {
        guard phase != .disconnecting else { return }
        let previousPhase = phase
        generation = UUID(); operation?.cancel(); phase = .disconnecting
        operation = Task {
            do {
                try await helper.request("tunnel/stop", body: [:])
                phase = .disconnected; activeProfileID = nil
                if let profile { connect(profile) }
            } catch { self.error = error.localizedDescription; phase = previousPhase == .disconnected ? .disconnected : .unavailable; await refresh() }
        }
    }
    func shutdown() async throws {
        generation = UUID(); operation?.cancel()
        try await helper.request("tunnel/stop", body: [:])
        phase = .disconnected; activeProfileID = nil
    }
    func installHelper() {
        guard let url = Bundle.main.url(forResource: "VBridge Helper", withExtension: "pkg") else {
            error = "Open VBridge Helper.pkg from the VBridge DMG, approve the administrator prompt, then try again."
            return
        }
        NSWorkspace.shared.open(url)
    }
    private func configuration(_ p: VPNProfile) throws -> [String: Any] {
        guard [.srtp, .srtpCommunity, .csqtt, .wdtt].contains(p.transportMode) else {
            throw failure("This Mac engine supports SRTP, SRTP-Community, CSQTT and WDTT profiles.")
        }
        var result = try JSONSerialization.jsonObject(with: JSONEncoder().encode(p)) as! [String: Any]
        result["vkLink"] = p.effectiveCallLink
        result["useVKCookieAuth"] = false
        if p.useDION {
            guard let auth = DIONAuthorizationStore.load(), auth.isWellFormed, let json = auth.json else {
                throw failure("Open Settings → DION Authorization and sign in before connecting.")
            }
            result["dionAuthorizationJSON"] = json
        } else if let cookie = try MacKeychain.read("vk-cookie"), let value = String(data: cookie, encoding: .utf8), !value.isEmpty {
            let expiry = UserDefaults.standard.double(forKey: "mac.vkCookieExpiry")
            guard expiry > Date().timeIntervalSince1970 else { throw failure("The VK session expired. Sign in again in Settings.") }
            result["useVKCookieAuth"] = true; result["vkCookieHeader"] = value; result["vkCookieExpiry"] = expiry
        }
        // Never accept an imported non-loopback listener for the local WG leg.
        result["listenAddr"] = "127.0.0.1:9000"
        if p.transportMode == .srtp || p.transportMode == .srtpCommunity {
            let lines = p.wgQuickConfig.components(separatedBy: .newlines)
            let rewritten = lines.map { line -> String in
                let key = line.split(separator: "=", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces).lowercased()
                return key == "endpoint" ? "Endpoint = 127.0.0.1:9000" : line
            }.joined(separator: "\n")
            let config = try TunnelConfiguration(fromWgQuickConfig: rewritten)
            guard config.peers.count == 1, let address = config.interface.addresses.first?.stringRepresentation else {
                throw failure("The SRTP WireGuard profile needs an interface address and exactly one peer.")
            }
            result["wgQuickConfig"] = rewritten
            result["wgUAPI"] = PacketTunnelSettingsGenerator(tunnelConfiguration: config, resolvedEndpoints: config.peers.map(\.endpoint)).uapiConfigurationString()
            result["wgAddress"] = address
            result["wgDNS"] = config.interface.dns.first?.stringRepresentation
            result["wgMTU"] = config.interface.mtu.map(Int.init) ?? 1280
        }
        return result
    }
}
