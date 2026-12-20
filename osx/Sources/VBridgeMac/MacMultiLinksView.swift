import AppKit
import SwiftUI

struct MacMultiLinksView: View {
    @ObservedObject var store: MacStore
    let onImport: () -> Void
    var body: some View {
        MacSubscriptionCards(library: store.library, controller: store.subscriptions, onImport: onImport)
    }
}

private struct MacSubscriptionCards: View {
    @ObservedObject var library: ProfileStore
    @ObservedObject var controller: ClientSubscriptionController
    let onImport: () -> Void
    @State private var deleting: ClientSubscription?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Your servers, one link.").font(.system(size: 30, weight: .bold, design: .rounded))
                    Text("A list that stays up to date. Your saved connections stay available offline.").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Add Multi-Link", systemImage: "plus") { onImport() }.buttonStyle(.glassProminent)
            }
            if library.subscriptions.isEmpty {
                ContentUnavailableView {
                    Label("One link. All your servers.", systemImage: "link")
                } description: { Text("Add a subscription URL to bring your server list to this Mac.") }
                actions: { Button("Import Multi-Link") { onImport() }.buttonStyle(.glassProminent) }
            } else {
                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(library.subscriptions) { subscription in card(subscription) }
                    }.padding(.bottom, 20)
                }
            }
        }
        .confirmationDialog("Remove this multi-link and its profiles?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Remove", role: .destructive) {
                if let deleting {
                    do { try library.removeSubscription(deleting.id) } catch { self.error = error.localizedDescription }
                }
                deleting = nil
            }
        }
        .alert("Multi-Link", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { }
        } message: { Text(error ?? "") }
    }

    private func card(_ subscription: ClientSubscription) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "link").font(.title2).foregroundStyle(.indigo)
                    .frame(width: 48, height: 48).background(.indigo.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 4) {
                    Text(subscription.name).font(.title3.bold())
                    Text(URL(string: subscription.url)?.host ?? "Multi-Link").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if controller.isBusy { ProgressView().controlSize(.small) }
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await controller.refresh(subscription.id, in: library, validate: ClientSubscriptionValidation.validate) }
                }.buttonStyle(.glass).disabled(controller.isBusy)
                Menu {
                    Button("Copy URL") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(subscription.url, forType: .string) }
                    ShareLink(item: subscription.url) { Text("Share URL") }
                    Divider()
                    Button("Remove Multi-Link", role: .destructive) { deleting = subscription }
                } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).frame(width: 24)
            }
            HStack(spacing: 20) {
                Label("\(subscription.entryIds.count) servers", systemImage: "server.rack")
                Label { Text(subscription.lastSyncAt, style: .relative) } icon: { Image(systemName: "clock") }
                Spacer()
                if let expires = subscription.expiresAt {
                    Text("Expires \(Date(timeIntervalSince1970: Double(expires) / 1000), format: .dateTime.day().month().year())")
                } else { Text("No expiry") }
            }.font(.caption).foregroundStyle(.secondary)
            if let error = controller.lastErrors[subscription.id] {
                Label(error, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.orange)
            }
            Divider().opacity(0.5)
            ForEach(library.profiles.filter { $0.subId == subscription.id }) { profile in
                HStack {
                    Circle().fill(.indigo.opacity(0.5)).frame(width: 6, height: 6)
                    Text(profile.name).font(.callout.weight(.medium))
                    Spacer()
                    Text(profile.transportMode.title).font(.caption).foregroundStyle(.secondary)
                    Text(profile.peerAddr).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
        }.padding(24).background(.background.opacity(0.7), in: RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24).stroke(.primary.opacity(0.04)))
    }
}
