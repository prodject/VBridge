import SwiftUI
import AppKit

struct MacPublishedLinksView: View {
    @ObservedObject private var servers = ServerStore.shared
    @StateObject private var store = SubscriptionAdminStore()
    @State private var selectedServerID: UUID?
    @State private var serviceID = ""
    @State private var port = 18080
    @State private var editing: RemoteSubscription?
    @State private var confirmInstall = false
    private let draft: MultiLinkDraft?

    init(initialServerID: UUID? = nil, draft: MultiLinkDraft? = nil) {
        self.draft = draft
        _selectedServerID = State(initialValue: initialServerID ?? ServerStore.shared.selectedID ?? ServerStore.shared.servers.first?.id)
    }

    private var server: SavedServer? { servers.servers.first { $0.id == selectedServerID } }
    private var canMutate: Bool { !store.isBusy && !store.needsReload && store.loadedServerID == selectedServerID }

    var body: some View {
        List {
            serverSection
            if let server, store.loadedServerID == server.id {
                hostingSections(server)
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .navigationTitle("Published Multi-Links")
        
        .task(id: selectedServerID) {
            if let server { await reload(server) }
        }
        .onChange(of: store.lastPublished?.url) { url in
            if let url { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(url, forType: .string) }
        }
        .sheet(item: $editing) { record in
            if let server {
                NavigationStack {
                    MacRemoteSubscriptionEditor(record: record, serviceID: serviceID, server: server, store: store)
                }.frame(width: 700, height: 650)
            }
        }
        .confirmationDialog("Enable or update Multi-Link hosting?", isPresented: $confirmInstall, titleVisibility: .visible) {
            Button("Continue") {
                if let server { Task { await store.install(server, port: port) } }
            }
        } message: { Text("The subscription service will be installed or updated. Compatible existing services are managed in place.") }
        .alert("Multi-Link", isPresented: Binding(
            get: { store.errorMessage != nil && editing == nil }, set: { if !$0 { store.errorMessage = nil } }
        )) { Button("OK", role: .cancel) { } } message: { Text(store.errorMessage ?? "") }
        .onChange(of: store.installations.map(\.serviceID)) { ids in
            if !ids.contains(serviceID) { serviceID = ids.first ?? "" }
        }
    }

    private var serverSection: some View {
        Section("Publication Server") {
            Picker("Server", selection: $selectedServerID) {
                Text("Choose a server").tag(nil as UUID?)
                ForEach(servers.servers) { server in Text(server.displayName).tag(Optional(server.id)) }
                if let id = selectedServerID, !servers.servers.contains(where: { $0.id == id }) {
                    Text("Unavailable server").tag(Optional(id))
                }
            }
            .disabled(store.isBusy)
            Button {
                if let server { Task { await reload(server) } }
            } label: {
                HStack {
                    Label("Reload Subscriptions", systemImage: "arrow.clockwise")
                    if store.isBusy { Spacer(); ProgressView() }
                }
            }
            .disabled(server == nil || store.isBusy)
            if store.needsReload {
                Text("Reload subscriptions to verify the server's current state before making another change.")
                    .font(.footnote).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private func hostingSections(_ server: SavedServer) -> some View {
        if store.installations.isEmpty {
            setupSection
        } else {
            if let draft { draftSection(draft, server: server) }
            ForEach(store.installations) { installation in
                publishedSection(installation)
            }
        }
    }

    private var setupSection: some View {
        Section {
            TextField("Service Port", value: $port, format: IntegerFormatStyle<Int>.number)
                
            Button("Enable Multi-Link Hosting") { confirmInstall = true }
                .disabled(!canMutate || !(1...65535).contains(port))
        } footer: {
            Text("Installs the VBridge subscription service on this VPS. Existing VPN services and clients are kept.")
        }
    }

    private func draftSection(_ draft: MultiLinkDraft, server: SavedServer) -> some View {
        Section {
            Text(draft.name)
            Text("\(draft.clients.count) selected clients").font(.caption).foregroundStyle(.secondary)
            Picker("Service", selection: $serviceID) {
                ForEach(store.installations) { installation in
                    Text(installation.managed ? "VBridge · \(installation.port)" : "Compatible service · \(installation.port)")
                        .tag(installation.serviceID)
                }
            }
            Button("Generate Multi-Link") {
                Task { await store.publish(draft, server: server, serviceID: serviceID, knownServers: servers.servers) }
            }
            .disabled(!canMutate || serviceID.isEmpty || draft.clients.isEmpty || !store.installations.contains(where: { $0.serviceID == serviceID && $0.active }))
        } header: { Text("Publish Draft") } footer: {
            Text("Selected configurations and existing client assignments are checked again before publication. A newly created URL is copied automatically.")
        }
    }

    private func publishedSection(_ installation: SubscriptionInstallation) -> some View {
        Section {
            HStack {
                Text(installation.managed ? "VBridge" : "Compatible subscription service")
                Spacer()
                Text(installation.active ? "Running" : "Stopped").foregroundStyle(.secondary)
            }
            if installation.managed {
                Button("Update Subscription Service") { confirmInstall = true }
                    .disabled(!canMutate)
            }
            if installation.subscriptions.isEmpty { Text("No published multi-links").foregroundStyle(.secondary) }
            ForEach(installation.subscriptions) { record in
                subscriptionRow(record, service: installation.serviceID)
            }
        } header: { Text("Published Multi-Links · \(installation.port)") }
    }

    private func subscriptionRow(_ record: RemoteSubscription, service: String) -> some View {
        Button {
            serviceID = service
            editing = record
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(record.payload?.name ?? "Multi-Link").foregroundStyle(.primary)
                Text("\(record.payload?.servers.count ?? 0) clients").font(.caption).foregroundStyle(.secondary)
                if let expires = record.payload?.expiresAt {
                    Text(Date(timeIntervalSince1970: Double(expires) / 1000), style: .date)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .disabled(!canMutate)
        .contextMenu {
            Button("Copy Link") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(record.url, forType: .string) }
            ShareLink(item: record.url) { Label("Share", systemImage: "square.and.arrow.up") }
        }
    }

    private func reload(_ server: SavedServer) async {
        await store.load(server)
        if !store.installations.contains(where: { $0.serviceID == serviceID }) {
            serviceID = store.installations.first?.serviceID ?? ""
        }
    }
}

private struct MacRemoteSubscriptionEditor: View {
    @Environment(\.dismiss) private var dismiss
    let record: RemoteSubscription
    let serviceID: String
    let server: SavedServer
    @ObservedObject var store: SubscriptionAdminStore
    @ObservedObject private var servers = ServerStore.shared
    @State private var name: String
    @State private var hasExpiry: Bool
    @State private var expiry: Date
    @State private var flags: [String: Bool]
    @State private var confirmRevoke = false
    @State private var confirmReplace = false
    @State private var drafts: [MultiLinkDraft] = []
    @State private var replacementID: UUID?
    @State private var draftLoadError: String?

    init(record: RemoteSubscription, serviceID: String, server: SavedServer, store: SubscriptionAdminStore) {
        self.record = record
        self.serviceID = serviceID
        self.server = server
        self.store = store
        _name = State(initialValue: record.payload?.name ?? "")
        _hasExpiry = State(initialValue: record.payload?.expiresAt != nil)
        _expiry = State(initialValue: record.payload?.expiresAt.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? Date().addingTimeInterval(30 * 86400))
        _flags = State(initialValue: (record.payload?.servers ?? []).reduce(into: [:]) { $0[$1.identity] = $1.enabled != false })
    }

    var body: some View {
        Form {
            Section("Multi-Link") {
                TextField("Name", text: $name)
                Toggle("Expires", isOn: $hasExpiry)
                if hasExpiry { DatePicker("Expiry", selection: $expiry, displayedComponents: .date) }
                Button("Copy Link") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(record.url, forType: .string) }
                ShareLink(item: record.url) { Label("Share", systemImage: "square.and.arrow.up") }
            }
            Section("Clients") {
                ForEach(record.payload?.servers ?? [], id: \.identity) { entry in
                    Toggle(isOn: Binding(get: { flags[entry.identity] ?? true }, set: { flags[entry.identity] = $0 })) {
                        VStack(alignment: .leading) {
                            Text(entry.name ?? entry.identity)
                            Text("\(entry.provider.uppercased()) · \(entry.peer)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section {
                Picker("Saved Draft", selection: $replacementID) {
                    Text("Choose a draft").tag(nil as UUID?)
                    ForEach(drafts) { draft in Text(draft.name).tag(Optional(draft.id)) }
                }
                Button("Replace Clients from Draft") { confirmReplace = true }
                    .disabled(replacementID == nil)
                if let draftLoadError { Text(draftLoadError).font(.caption).foregroundStyle(.secondary) }
            } footer: {
                Text("Replacement keeps this link's name, expiry and URL. The draft's clients are reloaded before saving. Save name or expiry edits separately first.")
            }
            Section {
                Button("Revoke Multi-Link", role: .destructive) { confirmRevoke = true }
            }
        }
        .formStyle(.grouped)
        .disabled(store.isBusy || store.needsReload)
        .navigationTitle("Edit Multi-Link")
        
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.disabled(store.isBusy) }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    Task {
                        let timestamp = hasExpiry ? Int64((expiry.timeIntervalSince1970 * 1000).rounded()) : nil
                        await store.patch(record, serviceID: serviceID, server: server,
                            patch: SubscriptionPatch(name: name.trimmingCharacters(in: .whitespacesAndNewlines), expiresAt: timestamp, enabled: flags))
                        if store.errorMessage == nil && !store.needsReload { dismiss() }
                    }
                }
                .disabled(store.isBusy || store.needsReload || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .task {
            do { drafts = try MultiLinkDraftRepository().load().filter { !$0.clients.isEmpty } }
            catch { draftLoadError = error.localizedDescription }
        }
        .confirmationDialog("Revoke this multi-link?", isPresented: $confirmRevoke, titleVisibility: .visible) {
            Button("Revoke", role: .destructive) {
                Task {
                    await store.revoke(record, serviceID: serviceID, server: server)
                    if store.errorMessage == nil && !store.needsReload { dismiss() }
                }
            }
        } message: { Text("Future subscription downloads will be disabled. VPN client credentials on the servers are unchanged.") }
        .confirmationDialog("Replace this link's clients?", isPresented: $confirmReplace, titleVisibility: .visible) {
            Button("Replace Clients") {
                if let draft = drafts.first(where: { $0.id == replacementID }) {
                    Task {
                        await store.publish(draft, server: server, serviceID: serviceID, knownServers: servers.servers, replacing: record)
                        if store.errorMessage == nil && !store.needsReload { dismiss() }
                    }
                }
            }
        }
        .alert("Multi-Link", isPresented: Binding(
            get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } }
        )) { Button("OK", role: .cancel) { } } message: { Text(store.errorMessage ?? "") }
    }
}
