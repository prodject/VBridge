import SwiftUI

struct ServerCatalogManagementView: View {
    @ObservedObject private var store = ServerStore.shared
    @State private var newServer: NewServer?
    @State private var deleting: SavedServer?
    @State private var renaming: SavedServer?
    @State private var serverName = ""
    @State private var errorMessage: String?

    private struct NewServer: Identifiable { let id = UUID() }

    var body: some View {
        List {
            if let error = store.loadError {
                Section {
                    Text(error).foregroundStyle(.secondary)
                    Button("Try Again") { store.reload() }
                }
            }
            Section {
                Button {
                    newServer = NewServer()
                } label: { Label("Add Server", systemImage: "plus.circle") }
                    .disabled(!store.isLoaded)
            }
            Section("Saved Servers") {
                if store.servers.isEmpty && store.isLoaded {
                    Text("Add a VPS to deploy services or manage existing clients.")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.servers) { server in
                    NavigationLink {
                        DeployView(serverID: server.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(server.displayName.isEmpty ? "Server" : server.displayName)
                                if store.selectedID == server.id {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                                }
                            }
                            Text("\(server.settings.host) · SSH \(server.settings.sshPort)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        Button("Rename") {
                            serverName = server.displayName
                            renaming = server
                        }
                        Button("Delete", role: .destructive) { deleting = server }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { deleting = server }
                    }
                }
            }
        }
        .navigationTitle("Management")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $newServer) { server in
            NavigationStack { DeployView(serverID: server.id) }
        }
        .alert("Rename Server", isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        )) {
            TextField("Name", text: $serverName)
            Button("Save") {
                if let server = renaming { perform { try store.rename(server.id, to: serverName) } }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("Remove this saved server?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible) {
            Button("Remove Server", role: .destructive) {
                if let server = deleting { perform { try store.delete(server.id) } }
                deleting = nil
            }
        } message: {
            Text("Only the saved settings and credentials are removed. Services and clients on the VPS are unchanged. Existing multi-link selections are retained as unavailable references.")
        }
        .alert("Unable to Save Server", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("OK", role: .cancel) { } } message: { Text(errorMessage ?? "") }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { errorMessage = error.localizedDescription }
    }
}
