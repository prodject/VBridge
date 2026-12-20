import SwiftUI

struct ServerAdminView: View {
    var body: some View {
        List {
            Section {
                NavigationLink(destination: ServerCatalogManagementView()) {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Management")
                            Text("Deploy, clients, backups and server settings")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "server.rack")
                    }
                }
                NavigationLink(destination: MultiLinkAdminView()) {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Multi-Link")
                            Text("Prepare a shared list of servers")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "link")
                    }
                }
            }
        }
        .navigationTitle("Server")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct MultiLinkAdminView: View {
    @State private var drafts: [MultiLinkDraft] = []
    @State private var editingDraft: MultiLinkDraft?
    @State private var pendingDeletion: MultiLinkDraft?
    @State private var errorMessage: String?
    @State private var loaded = false
    private let repository = MultiLinkDraftRepository()

    var body: some View {
        List {
            Section {
                NavigationLink(destination: SubscriptionAdminView()) {
                    Label("Published Multi-Links", systemImage: "network")
                }
                Text("Manage published multi-links on your servers, including compatible existing subscriptions.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Button {
                    editingDraft = MultiLinkDraft()
                } label: {
                    Label("New Multi-Link", systemImage: "plus.circle")
                }
                .disabled(!loaded)
            }
            Section("Drafts") {
                if drafts.isEmpty {
                    Text("No multi-links yet")
                        .foregroundStyle(.secondary)
                }
                ForEach(drafts) { draft in
                    Button {
                        editingDraft = draft
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(draft.name).foregroundStyle(.primary)
                                Spacer()
                                Text("Draft").font(.caption).foregroundStyle(.secondary)
                            }
                            Text("\(draft.clients.count) selected clients")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(draft.lifetime.title)
                                .font(.caption).foregroundStyle(.secondary)
                            Text(draft.updatedAt, style: .date)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { pendingDeletion = draft }
                    }
                }
            }
        }
        .navigationTitle("Multi-Link")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !loaded else { return }
            do {
                drafts = try repository.load()
                loaded = true
            } catch { errorMessage = error.localizedDescription }
        }
        .sheet(item: $editingDraft) { draft in
            NavigationStack {
                MultiLinkDraftEditor(draft: draft, otherDrafts: drafts.filter { $0.id != draft.id }) { updated in
                    // Reload before save so another editor cannot assign the
                    // same client through an older snapshot of the draft list.
                    let latest = try repository.load()
                    let occupied = latest.filter { $0.id != updated.id }.flatMap(\.clients)
                    guard !updated.clients.contains(where: { reference in occupied.contains { reference.conflicts(with: $0) } }) else {
                        throw NSError(domain: "MultiLinkDraft", code: 1, userInfo: [
                            NSLocalizedDescriptionKey: "A selected client is already used by another multi-link."
                        ])
                    }
                    var next = latest
                    if let index = next.firstIndex(where: { $0.id == updated.id }) {
                        next[index] = updated
                    } else {
                        next.append(updated)
                    }
                    try repository.save(next)
                    drafts = next
                }
            }
        }
        .confirmationDialog("Delete this draft?", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), titleVisibility: .visible) {
            Button("Delete Draft", role: .destructive) {
                guard let draft = pendingDeletion else { return }
                _ = persist(drafts.filter { $0.id != draft.id })
                pendingDeletion = nil
            }
        } message: {
            Text("This removes only the local draft.")
        }
        .alert("Unable to Save or Load Drafts", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { }
        } message: { Text(errorMessage ?? "") }
    }

    private func persist(_ next: [MultiLinkDraft]) -> Bool {
        do {
            try repository.save(next)
            drafts = next
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}

private struct MultiLinkDraftEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: MultiLinkDraft
    let otherDrafts: [MultiLinkDraft]
    let onSave: (MultiLinkDraft) throws -> Void
    @State private var saveError: String?
    @ObservedObject private var serverStore = ServerStore.shared
    @StateObject private var loader = ServerClientLoader()
    @State private var refreshGeneration = 0

    private var occupied: [MultiLinkClientReference] {
        otherDrafts.flatMap(\.clients)
    }

    var body: some View {
        Form {
            Section("Multi-Link") {
                TextField("Name", text: $draft.name)
                Picker("Valid for", selection: $draft.lifetime) {
                    ForEach(MultiLinkDraft.Lifetime.allCases, id: \.self) { lifetime in
                        Text(lifetime.title).tag(lifetime)
                    }
                }
            }
            Section("Publication Server") {
                Picker("Host", selection: $draft.publicationServerID) {
                    Text("Choose a server").tag(nil as UUID?)
                    ForEach(serverStore.servers) { server in
                        Text(server.displayName).tag(Optional(server.id))
                    }
                    if let id = draft.publicationServerID,
                       !serverStore.servers.contains(where: { $0.id == id }) {
                        Text("Unavailable server").tag(Optional(id))
                    }
                }
                Text("The link will be hosted on this VPS. Clients can belong to any of your servers.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Button {
                    refreshGeneration += 1
                } label: {
                    HStack {
                        Label("Load Clients from All Servers", systemImage: "arrow.clockwise")
                        if loader.isLoading { Spacer(); ProgressView() }
                    }
                }
                .disabled(loader.isLoading || serverStore.servers.isEmpty || !serverStore.isLoaded)
                if serverStore.servers.isEmpty {
                    Text("Add servers in Server → Management first.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let error = serverStore.loadError {
                    Text(error).font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text("Use a separate client for each user and device. Clients selected in another local multi-link are marked as already used. Existing server assignments are checked again before publishing.")
            }
            ForEach(serverStore.servers) { server in
                Section(server.displayName) {
                    clientRows(server)
                }
            }
            if !draft.clients.isEmpty {
                Section("Selected Clients") {
                    ForEach(draft.clients) { reference in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(reference.name.isEmpty ? reference.entryID : reference.name)
                                Text(reference.peer).font(.caption).foregroundStyle(.secondary)
                                if !serverStore.servers.contains(where: { $0.id == reference.serverID }) {
                                    Text("Server is no longer saved").font(.caption).foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                            Button {
                                draft.clients.removeAll { $0.id == reference.id }
                            } label: { Image(systemName: "minus.circle") }
                                .accessibilityLabel("Remove client")
                        }
                    }
                }
            }
            Section {
                NavigationLink {
                    SubscriptionAdminView(initialServerID: draft.publicationServerID, draft: draft)
                } label: {
                    Label("Publish Multi-Link", systemImage: "link.badge.plus")
                }
                .disabled(draft.publicationServerID == nil || draft.clients.isEmpty || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: {
                Text("Saving a draft does not publish it. Publication checks current client configurations and keeps the URL stable when an existing link is edited.")
            }
        }
        .task(id: refreshGeneration) {
            guard refreshGeneration > 0 else { return }
            await loader.load(serverStore.servers)
            guard !Task.isCancelled else { return }
            // Refresh metadata only from successful protocol results. Keep
            // missing or unavailable selections until explicitly removed.
            draft.clients = draft.clients.map { reference in
                guard let inventory = loader.inventories[reference.serverID],
                      inventory.serverError == nil, inventory.errors[reference.provider] == nil,
                      let client = inventory.clients[reference.provider]?.first(where: { $0.id == reference.entryID }) else {
                    return reference
                }
                return client.reference(serverID: reference.serverID)
            }
        }
        .alert("Unable to Save Draft", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) { Button("OK", role: .cancel) { } } message: { Text(saveError ?? "") }
        .navigationTitle("Multi-Link Draft")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save Draft") {
                    draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.updatedAt = Date()
                    do { try onSave(draft); dismiss() }
                    catch { saveError = error.localizedDescription }
                }
                .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    @ViewBuilder
    private func clientRows(_ server: SavedServer) -> some View {
        if let inventory = loader.inventories[server.id] {
            if let error = inventory.serverError {
                Text(error).font(.footnote).foregroundStyle(.orange)
            }
            ForEach(ServerClientProvider.allCases, id: \.self) { provider in
                if let error = inventory.errors[provider] {
                    Text("\(provider.rawValue.uppercased()): \(error)")
                        .font(.footnote).foregroundStyle(.orange)
                }
                if let clients = inventory.clients[provider] {
                    if clients.isEmpty {
                        Text("\(provider.rawValue.uppercased()): no clients")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(clients) { client in
                        clientRow(client, serverID: server.id)
                    }
                }
            }
        } else {
            Text(loader.isLoading ? "Loading clients…" : "Clients not loaded")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func clientRow(_ client: ServerCatalogClient, serverID: UUID) -> some View {
        let reference = client.reference(serverID: serverID)
        let selected = draft.clients.contains { $0.id == reference.id }
        let used = occupied.contains { reference.conflicts(with: $0) } || draft.clients.contains { $0.id != reference.id && reference.conflicts(with: $0) }
        return Button {
            if selected {
                draft.clients.removeAll { $0.id == reference.id }
            } else if !used && client.enabled {
                draft.clients.append(reference)
            }
        } label: {
            HStack {
                Image(systemName: selected ? "checkmark.square.fill" : "square")
                VStack(alignment: .leading, spacing: 4) {
                    Text(client.name.isEmpty ? client.id : client.name)
                        .foregroundStyle(.primary)
                    Text("\(client.provider.rawValue.uppercased()) · \(client.peer)")
                        .font(.caption).foregroundStyle(.secondary)
                    if used { Text("Already used").font(.caption).foregroundStyle(.orange) }
                    if !client.enabled { Text("Inactive or expired").font(.caption).foregroundStyle(.secondary) }
                }
            }
        }
        .disabled(!selected && (used || !client.enabled))
    }
}

private extension MultiLinkDraft.Lifetime {
    var title: LocalizedStringKey {
        switch self {
        case .unlimited: return "Unlimited"
        case .days30: return "30 days"
        case .days90: return "90 days"
        case .year: return "1 year"
        }
    }
}
