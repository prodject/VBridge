import SwiftUI

struct ServerAdminView: View {
    var body: some View {
        List {
            Section {
                NavigationLink(destination: DeployView()) {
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
                Text("Multi-links are not published yet. You can save a draft now; server and client selection will be available when publishing is connected.")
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
                MultiLinkDraftEditor(draft: draft) { updated in
                    var next = drafts
                    if let index = next.firstIndex(where: { $0.id == updated.id }) {
                        next[index] = updated
                    } else {
                        next.append(updated)
                    }
                    return persist(next)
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
    let onSave: (MultiLinkDraft) -> Bool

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
            Section("Servers and Clients") {
                Label("Server selection is not available yet", systemImage: "server.rack")
                    .foregroundStyle(.secondary)
                Text("Use a separate client for each user and device. A client must not be shared between different users' multi-links.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Button("Generate Multi-Link") { }
                    .disabled(true)
            } footer: {
                Text("Publishing is not available yet. Saving a draft does not create a URL or install anything on your servers. The validity period starts when the link is published.")
            }
        }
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
                    if onSave(draft) { dismiss() }
                }
                .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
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
