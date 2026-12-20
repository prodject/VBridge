import SwiftUI

struct MacServersView: View {
    @ObservedObject private var catalog = ServerStore.shared
    @State private var selectedID: UUID?
    @State private var section = 0
    @State private var editing: SavedServer?
    @State private var composing: MultiLinkDraft?
    @State private var deleting: SavedServer?
    @State private var drafts: [MultiLinkDraft] = []
    @State private var error: String?
    private var selected: SavedServer? { catalog.servers.first { $0.id == selectedID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Your own corner of the internet.").font(.system(size: 30, weight: .bold, design: .rounded))
                    Text("Manage your VPS and share a server list that stays current.").foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    Button("Add Server", systemImage: "server.rack") { editing = SavedServer(name: "", settings: ServerDeploymentSettings()) }
                    Button("New Multi-Link", systemImage: "link") { composing = MultiLinkDraft() }.disabled(catalog.servers.isEmpty)
                    ForEach(drafts) { draft in Button("Draft: " + draft.name) { composing = draft } }
                } label: { Label("Create", systemImage: "plus") }.buttonStyle(.glassProminent)
            }
            Picker("Server tools", selection: $section) {
                Text("Management").tag(0)
                Text("Multi-Link").tag(1)
            }.pickerStyle(.segmented).frame(width: 300)
            if let message = catalog.loadError {
                Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                Button("Retry") { catalog.reload() }
            } else if section == 1 {
                MacPublishedLinksView(initialServerID: selectedID)
                    .background(.background.opacity(0.65), in: RoundedRectangle(cornerRadius: 22))
            } else if catalog.servers.isEmpty {
                ContentUnavailableView("A home for your connections", systemImage: "server.rack", description: Text("Add a VPS to manage services, clients and multi-links."))
            } else {
                HStack {
                    Picker("Server", selection: $selectedID) {
                        ForEach(catalog.servers) { server in Text(server.displayName).tag(Optional(server.id)) }
                    }.frame(maxWidth: 420)
                    Spacer()
                    if let selected {
                        Button("Settings", systemImage: "slider.horizontal.3") { editing = selected }.buttonStyle(.glass)
                        Button(role: .destructive) { deleting = selected } label: { Image(systemName: "trash") }.buttonStyle(.glass)
                    }
                }
                if let selected { MacManagedServerView(server: selected).id(selected.id) }
            }
        }
        .onAppear {
            if selectedID == nil { selectedID = catalog.selectedID ?? catalog.servers.first?.id }
            do { drafts = try MultiLinkDraftRepository().load() } catch { self.error = error.localizedDescription }
        }
        .sheet(item: $editing) { MacServerEditor(server: $0, catalog: catalog) }
        .sheet(item: $composing, onDismiss: {
            do { drafts = try MultiLinkDraftRepository().load() } catch { self.error = error.localizedDescription }
        }) { draft in MacMultiLinkComposer(draft: draft) }
        .confirmationDialog("Remove this saved VPS?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Remove", role: .destructive) {
                if let deleting {
                    do { try catalog.delete(deleting.id); selectedID = catalog.servers.first?.id }
                    catch { self.error = error.localizedDescription }
                }
                deleting = nil
            }
        } message: { Text("Services, clients and published links on the server stay unchanged.") }
        .alert("Server", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { }
        } message: { Text(error ?? "") }
    }
}

private struct MacServerEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var server: SavedServer
    @ObservedObject var catalog: ServerStore
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Server settings").font(.title2.bold())
            Form {
                Section("Connection") {
                    TextField("Name", text: $server.name)
                    TextField("IP address or domain", text: $server.settings.host)
                    TextField("SSH user", text: $server.settings.user)
                    SecureField("SSH password", text: $server.settings.password)
                    TextField("SSH port", value: $server.settings.sshPort, format: .number)
                }
                Section("Services") {
                    Picker("Deploy", selection: $server.settings.deployKind) {
                        ForEach(DeployServerKind.deployOptions) { kind in Text(kind.title).tag(kind.rawValue) }
                    }
                    Picker("Architecture", selection: $server.settings.serverArch) {
                        Text("x86-64").tag("amd64"); Text("ARM64").tag("arm64")
                    }
                    TextField("SRTP port", value: $server.settings.srtpDtlsPort, format: .number)
                    TextField("CSQTT port", value: $server.settings.csqttPeerPort, format: .number)
                    TextField("CSQTT panel port", value: $server.settings.csqttWebPort, format: .number)
                    TextField("CSQTT panel user", text: $server.settings.csqttWebUser)
                    SecureField("CSQTT panel password", text: $server.settings.csqttWebPassword)
                    SecureField("CSQTT tunnel password", text: $server.settings.csqttTunnelPassword)
                }
                DisclosureGroup("Advanced deployment") {
                    SecureField("Main password", text: $server.settings.mainPassword)
                    SecureField("Bot token", text: $server.settings.botToken)
                    TextField("Admin ID", text: $server.settings.adminId)
                    TextField("WDTT port", value: $server.settings.wdttDtlsPort, format: .number)
                    TextField("WireGuard port", value: $server.settings.wdttWgPort, format: .number)
                    TextField("Primary DNS", text: $server.settings.dns1)
                    TextField("Secondary DNS", text: $server.settings.dns2)
                }
            }.formStyle(.grouped)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Text("Credentials are saved in Keychain.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") {
                    do {
                        server.settings.host = server.settings.host.trimmingCharacters(in: .whitespacesAndNewlines)
                        if server.settings.host.hasPrefix("["), server.settings.host.hasSuffix("]") {
                            server.settings.host = String(server.settings.host.dropFirst().dropLast())
                        }
                        try catalog.saveServer(server)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.glassProminent)
                    .disabled(server.settings.host.isEmpty || server.settings.password.isEmpty || !(1...65535).contains(server.settings.sshPort))
            }
        }.padding(24).frame(width: 620, height: 700)
    }
}

private struct MacManagedServerView: View {
    let server: SavedServer
    @State private var busy = false
    @State private var response: MacServerOperations.Response?
    @State private var error: String?
    @State private var pendingAction: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 16) {
                    Image(systemName: "server.rack").font(.largeTitle).foregroundStyle(.indigo)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(server.displayName).font(.title2.bold())
                        Text("\(server.settings.host) · SSH \(server.settings.sshPort)").foregroundStyle(.secondary)
                    }
                    Spacer()
                    if busy { ProgressView() }
                    Button("Check Status", systemImage: "arrow.clockwise") { run("status") }.buttonStyle(.glass).disabled(busy)
                }
                if let response {
                    HStack(spacing: 18) {
                        Label(response.serverConnected == true ? "SSH connected" : "Check connection", systemImage: "network")
                        Label(response.wdttInstalled == true ? "Installed" : "Not installed", systemImage: "shippingbox")
                        if let version = response.serverVersion { Text("Version \(version)") }
                    }.font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Install Service", systemImage: "arrow.down.circle") { pendingAction = "install" }.buttonStyle(.glassProminent)
                    Button("Update & Keep Clients") { pendingAction = "update_preserve" }.buttonStyle(.glass)
                    Spacer()
                    Text(DeployServerKind(rawValue: server.settings.deployKind)?.title ?? server.settings.deployKind).font(.caption).foregroundStyle(.secondary)
                }.disabled(busy)
                Divider()
                if ["srtp", "csqtt"].contains(server.settings.deployKind) {
                    MacServerClientsView(server: server, busy: $busy)
                } else {
                    Label("Multi-links use SRTP and CSQTT clients. Choose a service in server settings.", systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                }
            }.padding(24).background(.background.opacity(0.7), in: RoundedRectangle(cornerRadius: 24))
        }
        .confirmationDialog("Apply this service change to the VPS?", isPresented: Binding(get: { pendingAction != nil }, set: { if !$0 { pendingAction = nil } })) {
            Button("Continue") { if let action = pendingAction { run(action) }; pendingAction = nil }
        } message: { Text("The selected VPN service may restart. Existing clients are preserved by the update action.") }
        .alert("Server", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { }
        } message: { Text(error ?? "") }
    }
    private func run(_ action: String) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let result = try await MacServerOperations.run(action, server: server)
                let checked = action == "status" ? result : ((try? await MacServerOperations.run("status", server: server)) ?? result)
                response = checked
                if var saved = ServerStore.shared.servers.first(where: { $0.id == server.id }) {
                    if saved.settings.mainPassword.isEmpty, let value = checked.mainPassword { saved.settings.mainPassword = value }
                    if saved.settings.csqttWebPassword.isEmpty, let value = checked.csqttWebPassword { saved.settings.csqttWebPassword = value }
                    if let value = checked.csqttWebUser, !value.isEmpty { saved.settings.csqttWebUser = value }
                    if let port = checked.dtlsPort, (1...65535).contains(port) {
                        switch saved.settings.deployKind {
                        case "srtp": saved.settings.srtpDtlsPort = port
                        case "csqtt": saved.settings.csqttPeerPort = port
                        default: saved.settings.wdttDtlsPort = port
                        }
                    }
                    if let port = checked.wgPort, (1...65535).contains(port) {
                        if saved.settings.deployKind == "csqtt" { saved.settings.csqttWebPort = port }
                        else if saved.settings.deployKind == "srtp" { saved.settings.srtpWgPort = port }
                        else { saved.settings.wdttWgPort = port }
                    }
                    try ServerStore.shared.saveServer(saved)
                }
            }
            catch { self.error = error.localizedDescription }
        }
    }
}
