import SwiftUI

struct MacServerClientsView: View {
    let server: SavedServer
    @Binding var busy: Bool
    @State private var srtp: [SRTPAdminClientInfo] = []
    @State private var csqtt: [ServerAdminClientInfo] = []
    @State private var name = ""
    @State private var error: String?
    @State private var deleting: String?
    private var isSRTP: Bool { server.settings.deployKind == "srtp" }
    private var srtpTarget: SRTPAdminTarget {
        let s = server.settings
        return SRTPAdminTarget(host: s.host, user: s.user, password: s.password, port: s.sshPort, dtlsPort: s.srtpDtlsPort)
    }
    private var csqttTarget: CSQTTAdminTarget {
        let s = server.settings
        return CSQTTAdminTarget(host: s.host, user: s.user, password: s.password, port: s.sshPort, webPort: s.csqttWebPort,
            peerPort: s.csqttPeerPort, webUser: s.csqttWebUser, webPassword: s.csqttWebPassword)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Clients").font(.title3.bold())
                Spacer()
                Button("Load Clients", systemImage: "arrow.clockwise") { perform { try await load() } }.buttonStyle(.glass).disabled(busy)
            }
            HStack {
                TextField("Name for a new client", text: $name).textFieldStyle(.roundedBorder)
                Button("Create Client", systemImage: "person.badge.plus") {
                    perform {
                        if isSRTP { _ = try await SRTPAdminBridge.create(srtpTarget, label: name) }
                        else { _ = try await CSQTTAdminBridge.create(csqttTarget, label: name, peerPort: server.settings.csqttPeerPort,
                            localPort: 9000, days: 30, workers: 18, vkHash: "", useVKToken: false, password: "") }
                        name = ""
                        try await load()
                    }
                }.buttonStyle(.glass).disabled(busy || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if isSRTP {
                ForEach(srtp) { client in row(client.label, detail: client.address, id: client.id) }
            } else {
                ForEach(csqtt) { client in row(client.label ?? "Client", detail: client.status ?? "—", id: client.password) }
            }
            if let error { Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange) }
        }
        .confirmationDialog("Delete this server client?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete Client", role: .destructive) {
                guard let id = deleting else { return }
                deleting = nil
                perform {
                    if isSRTP { _ = try await SRTPAdminBridge.delete(srtpTarget, id: id) }
                    else { _ = try await CSQTTAdminBridge.run(.delete, target: csqttTarget, clientPassword: id) }
                    try await load()
                }
            }
        } message: { Text("This removes access on the VPS. Multi-links using this client will need to be updated.") }
    }
    private func row(_ title: String, detail: String, id: String) -> some View {
        HStack {
            Image(systemName: "person.crop.circle").foregroundStyle(.indigo)
            Text(title.isEmpty ? "Client" : title)
            Spacer()
            Text(detail).font(.caption).foregroundStyle(.secondary)
            Button(role: .destructive) { deleting = id } label: { Image(systemName: "trash") }.buttonStyle(.borderless).disabled(busy)
        }.padding(.vertical, 8)
    }
    private func load() async throws {
        if isSRTP { srtp = try await SRTPAdminBridge.list(srtpTarget) }
        else { csqtt = try await CSQTTAdminBridge.list(csqttTarget) }
    }
    private func perform(_ operation: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await operation() } catch { self.error = error.localizedDescription }
        }
    }
}
