import SwiftUI

struct MacMultiLinkComposer: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: MultiLinkDraft
    @ObservedObject private var catalog = ServerStore.shared
    @StateObject private var loader = ServerClientLoader()
    @State private var refresh = 0
    @State private var saved: [MultiLinkDraft] = []
    @State private var error: String?
    var body: some View {
        NavigationStack {
            Form {
                Section("Multi-Link") {
                    TextField("Name", text: $draft.name)
                    Picker("Publication server", selection: $draft.publicationServerID) {
                        Text("Choose a VPS").tag(nil as UUID?)
                        ForEach(catalog.servers) { server in Text(server.displayName).tag(Optional(server.id)) }
                    }
                    Picker("Valid for", selection: $draft.lifetime) {
                        Text("No expiry").tag(MultiLinkDraft.Lifetime.unlimited)
                        Text("30 days").tag(MultiLinkDraft.Lifetime.days30)
                        Text("90 days").tag(MultiLinkDraft.Lifetime.days90)
                        Text("1 year").tag(MultiLinkDraft.Lifetime.year)
                    }
                }
                Section {
                    HStack {
                        Text("Select a separate client for this user and device.").foregroundStyle(.secondary)
                        Spacer()
                        if loader.isLoading { ProgressView().controlSize(.small) }
                        Button("Load Clients", systemImage: "arrow.clockwise") { refresh += 1 }.disabled(loader.isLoading)
                    }
                }
                ForEach(catalog.servers) { server in
                    Section(server.displayName) {
                        if let inventory = loader.inventories[server.id] {
                            if let error = inventory.serverError { Text(error).font(.caption).foregroundStyle(.orange) }
                            ForEach(ServerClientProvider.allCases, id: \.self) { provider in
                                if let error = inventory.errors[provider] { Text("\(provider.rawValue.uppercased()): \(error)").font(.caption).foregroundStyle(.orange) }
                                ForEach(inventory.clients[provider] ?? []) { client in clientToggle(client, server: server) }
                            }
                        } else { Text("Clients not loaded").font(.caption).foregroundStyle(.secondary) }
                    }
                }
                Section {
                    Label("\(draft.clients.count) clients selected", systemImage: "checkmark.circle")
                    NavigationLink {
                        MacPublishedLinksView(initialServerID: draft.publicationServerID, draft: draft)
                    } label: { Label("Continue to Publication", systemImage: "arrow.up.right.circle") }
                        .disabled(draft.clients.isEmpty || draft.publicationServerID == nil || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let error { Section { Text(error).font(.caption).foregroundStyle(.red) } }
            }.formStyle(.grouped)
            .navigationTitle("New Multi-Link")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save Draft") {
                        do {
                            var values = try MultiLinkDraftRepository().load().filter { $0.id != draft.id }
                            draft.updatedAt = Date(); values.append(draft)
                            try MultiLinkDraftRepository().save(values)
                            dismiss()
                        } catch { self.error = error.localizedDescription }
                    }.disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .task { do { saved = try MultiLinkDraftRepository().load() } catch { self.error = error.localizedDescription } }
            .task(id: refresh) { if refresh > 0 { await loader.load(catalog.servers) } }
        }.frame(width: 760, height: 700)
    }
    private func clientToggle(_ client: ServerCatalogClient, server: SavedServer) -> some View {
        let reference = client.reference(serverID: server.id)
        let selected = draft.clients.contains { $0.id == reference.id }
        let used = saved.filter { $0.id != draft.id }.flatMap(\.clients).contains { reference.conflicts(with: $0) } || draft.clients.contains { $0.id != reference.id && reference.conflicts(with: $0) }
        return Toggle(isOn: Binding(get: { selected }, set: { enabled in
            if enabled { if !draft.clients.contains(where: { $0.id == reference.id }) { draft.clients.append(reference) } } else { draft.clients.removeAll { $0.id == reference.id } }
        })) {
            HStack {
                Text(client.name.isEmpty ? "Client" : client.name)
                Spacer()
                Text(used ? "Already used" : client.provider.rawValue.uppercased()).font(.caption).foregroundStyle(.secondary)
            }
        }.disabled(!selected && (used || !client.enabled))
    }
}
