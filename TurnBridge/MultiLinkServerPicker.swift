import SwiftUI

/// A compact home-screen control, shared by Apple clients. Management stays in
/// its existing page; this popover only chooses the connection destination.
struct MultiLinkServerPicker: View {
    @ObservedObject var store: ProfileStore
    @ObservedObject var selection: MultiLinkSelectionController
    var locked: Bool
    @State private var expanded = false
    @State private var error: String?

    private var subID: String? { store.selectedProfile?.subId }
    private var profiles: [VPNProfile] { store.profiles.filter { $0.subId == subID && subID != nil } }
    private var automatic: Bool { selection.isAutomatic(subID) }

    var body: some View {
        if subID != nil {
            Button { expanded.toggle() } label: {
                HStack(spacing: 10) {
                    Label("Multilink", systemImage: "link").font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    if selection.isChecking { ProgressView().controlSize(.small) }
                    Text(automatic ? "Auto-select" : (store.selectedProfile?.name ?? "Select Server"))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle()).padding(.vertical, 8)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Multilink server selection")
            .popover(isPresented: $expanded) {
                contents
#if os(iOS)
                    .presentationCompactAdaptation(.popover)
#endif
            }
            .onChange(of: subID) { _ in expanded = false; selection.cancel() }
        }
    }

    private var contents: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Multilink").font(.headline)
                    Text(store.subscriptions.first { $0.id == subID }?.name ?? "Servers")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button { expanded = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Close")
            }.padding(16)
            Divider()
            ScrollView {
                VStack(spacing: 3) {
                    Button {
                        if let subID { selection.setAutomatic(true, for: subID); expanded = false }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "bolt.fill").foregroundStyle(.tint)
                            Text("Auto-select").fontWeight(.medium)
                            Spacer()
                            if automatic { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }.padding(12).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(locked)
                    Divider().padding(.horizontal, 12)
                    ForEach(profiles) { profile in
                        Button { choose(profile) } label: {
                            HStack(spacing: 10) {
                                Text(profile.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                Text(profile.transportMode.title).font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary).padding(.horizontal, 6).padding(.vertical, 4)
                                    .background(.quaternary, in: Capsule())
                                Text(selection.sample(for: profile)?.text ?? "—")
                                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                Image(systemName: "checkmark").foregroundStyle(.tint)
                                    .opacity(!automatic && store.selectedProfileID == profile.id ? 1 : 0)
                            }.padding(12).contentShape(Rectangle())
                                .background(store.selectedProfileID == profile.id ? Color.accentColor.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain).disabled(locked)
                    }
                }.padding(6)
            }.frame(height: min(CGFloat(profiles.count + 1) * 48 + 20, 290))
            Divider()
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(locked ? "Disconnect to change server." : "Lowest latency before connecting.")
                    Text("ICMP ping may be blocked. Your selected server is kept if none reply.")
                }.font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button {
                    Task { await selection.refresh(profiles, force: true) }
                } label: {
                    if selection.isChecking { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.clockwise") }
                }.buttonStyle(.plain).disabled(locked || selection.isChecking).accessibilityLabel("Refresh latency")
            }.padding(14)
            if let error { Text(error).font(.caption).foregroundStyle(.orange).padding(.horizontal, 14).padding(.bottom, 12) }
        }
        .frame(idealWidth: 380, maxWidth: 420)
        .task { if !locked { await selection.refresh(profiles) } }
    }

    private func choose(_ profile: VPNProfile) {
        guard !locked, let subID else { return }
        do {
            var state = store.library; state.selectedProfileID = profile.id
            try store.commit(state)
            selection.setAutomatic(false, for: subID)
            expanded = false
        } catch { self.error = error.localizedDescription }
    }
}
