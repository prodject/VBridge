import SwiftUI

struct ClientSubscriptionsView: View {
    @ObservedObject var store: ProfileStore
    @ObservedObject var controller: ClientSubscriptionController
    @State private var urlText = ""
    @State private var deleting: ClientSubscription?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                TextField("HTTP or HTTPS multi-link URL", text: $urlText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .privacySensitive()
                Button {
                    Task {
                        do {
                            try await controller.importURL(urlText, into: store, validate: ClientSubscriptionValidation.validate)
                            urlText = ""
                        } catch { /* The controller presents import errors on this sheet. */ }
                    }
                } label: {
                    HStack {
                        Label("Import Multi-Link", systemImage: "link.badge.plus")
                        if controller.isBusy { Spacer(); ProgressView() }
                    }
                }
                .disabled(controller.isBusy || !store.isLoaded || urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: {
                Text("Add the URL once. Its server list updates at launch and when you refresh it. Each user and device needs a separate multi-link.")
            }
            if let error = store.persistenceError {
                Section {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                    Button("Retry Secure Storage") { store.reload() }
                }
            }
            if store.subscriptions.isEmpty {
                Section { Text("No imported multi-links").foregroundStyle(.secondary) }
            }
            ForEach(store.subscriptions) { subscription in
                subscriptionSection(subscription)
            }
        }
        .navigationTitle("Multi-Links")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove this multi-link and its profiles?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible) {
            Button("Remove Multi-Link", role: .destructive) {
                if let subscription = deleting {
                    do { try store.removeSubscription(subscription.id) }
                    catch { errorMessage = error.localizedDescription }
                }
                deleting = nil
            }
        } message: { Text("Other profiles and the remote subscription are unchanged.") }
        .alert("Multi-Link", isPresented: Binding(
            get: { errorMessage != nil || controller.importError != nil },
            set: { if !$0 { errorMessage = nil; controller.importError = nil } }
        )) { Button("OK", role: .cancel) { } } message: { Text(errorMessage ?? controller.importError ?? "") }
    }

    private func subscriptionSection(_ subscription: ClientSubscription) -> some View {
        Section {
            Text(subscription.url).font(.caption).textSelection(.enabled).privacySensitive()
            LabeledContent("Servers", value: "\(store.profiles.filter { $0.subId == subscription.id }.count)")
            if let expires = subscription.expiresAt {
                LabeledContent("Expires") { Text(Date(timeIntervalSince1970: Double(expires) / 1000), style: .date) }
            } else { LabeledContent("Expires", value: "Unlimited") }
            LabeledContent("Last Sync") { Text(subscription.lastSyncAt, style: .relative) }
            LabeledContent("Server Updated") { Text(Date(timeIntervalSince1970: Double(subscription.updatedAt) / 1000), style: .date) }
            if let error = controller.lastErrors[subscription.id] {
                Text(error).font(.footnote).foregroundStyle(.orange)
            }
            Button {
                Task { await controller.refresh(subscription.id, in: store, validate: ClientSubscriptionValidation.validate) }
            } label: { Label("Refresh Multi-Link", systemImage: "arrow.clockwise") }
                .disabled(controller.isBusy || !store.isLoaded)
            ForEach(store.profiles.filter { $0.subId == subscription.id }) { profile in
                VStack(alignment: .leading, spacing: 4) {
                    Label(profile.name, systemImage: "link")
                    Text(profile.peerAddr).font(.caption).foregroundStyle(.secondary)
                }
            }
            Button("Remove Multi-Link", role: .destructive) { deleting = subscription }
        } header: { Text(subscription.name) }
    }
}
