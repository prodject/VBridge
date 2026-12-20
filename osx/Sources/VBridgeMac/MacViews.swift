import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

private enum MacPage: String, CaseIterable, Identifiable {
    case connection = "Connection", profiles = "Profiles", multiLinks = "Multi-Links", servers = "Servers", activity = "Activity"
    var id: String { rawValue }
    var icon: String { switch self { case .connection: "shield.lefthalf.filled"; case .profiles: "rectangle.stack"; case .multiLinks: "link"; case .servers: "server.rack"; case .activity: "waveform.path.ecg" } }
}

struct MacRootView: View {
    @ObservedObject var store: MacStore
    @ObservedObject var engine: MacEngine
    @AppStorage("mac.appearance") private var appearance = "system"
    @State private var page: MacPage? = .connection
    @State private var importing = false
    @State private var editing: VPNProfile?
    @State private var sharing = false
    @State private var connectionHeight: CGFloat = 760
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    Image(systemName: "shield.lefthalf.filled").font(.title).foregroundStyle(.indigo)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("VBridge").font(.title2.bold())
                        Text("PRIVATE BY DESIGN").font(.system(size: 8, weight: .semibold, design: .rounded)).tracking(2).foregroundStyle(.secondary)
                    }
                }.padding(.horizontal, 16).padding(.top, 28)
                List(MacPage.allCases, selection: $page) { item in Label(item.rawValue, systemImage: item.icon).tag(item) }
                    .listStyle(.sidebar)
                VStack(alignment: .leading, spacing: 10) {
                    Label(engine.phase.rawValue, systemImage: engine.phase == .connected ? "circle.fill" : "circle")
                        .font(.caption).foregroundStyle(engine.phase == .connected ? .green : .secondary)
                    Button { openSettings() } label: { Label("Settings", systemImage: "gearshape") }.buttonStyle(.plain)
                }.padding(20)
            }
            .navigationSplitViewColumnWidth(min: 195, ideal: 220, max: 260)
        } detail: {
            ZStack {
                LinearGradient(colors: [.indigo.opacity(0.08), .clear, .purple.opacity(0.04)], startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea()
                Group {
                    switch page ?? .connection {
                    case .connection: connection
                    case .profiles: profiles
                    case .multiLinks: MacMultiLinksView(store: store, onImport: { importing = true })
                    case .servers: MacServersView()
                    case .activity: activity
                    }
                }.padding(32)
            }
            .toolbar {
                ToolbarItemGroup {
                    Button { sharing = true } label: { Label("VBridge Share", systemImage: "antenna.radiowaves.left.and.right") }
                    Button { importing = true } label: { Label("Import Profile", systemImage: "plus") }
                }
            }
        }
        .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
        .tint(.indigo)
        .sheet(isPresented: $importing) { MacImportView(store: store) }
        .sheet(item: $editing) { profile in MacProfileEditor(profile: profile, store: store) }
        .sheet(isPresented: $sharing) { VBridgeShareView(profile: store.current.flatMap { try? VBridgeShareProfile($0) }).frame(width: 590, height: 550) }
        .onReceive(NotificationCenter.default.publisher(for: .macImportProfile)) { _ in importing = true }
        .alert("VBridge", isPresented: Binding(get: { store.error != nil || engine.error != nil }, set: { if !$0 { store.error = nil; engine.error = nil } })) {
            Button("OK", role: .cancel) { store.error = nil; engine.error = nil }
        } message: { Text(store.error ?? engine.error ?? "") }
    }
    private var connection: some View {
        GeometryReader { geometry in
            let width = max(700, min(850, geometry.size.width))
            let scale = min(1, min(geometry.size.width / width, max(1, geometry.size.height - 2) / max(1, connectionHeight)))
            connectionContent
                .frame(width: width)
                .fixedSize(horizontal: false, vertical: true)
                .background(GeometryReader { content in
                    Color.clear.preference(key: ConnectionHeightKey.self, value: content.size.height)
                })
                .scaleEffect(scale)
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .center)
        }
        .onPreferenceChange(ConnectionHeightKey.self) { height in
            if height > 0 && abs(height - connectionHeight) > 0.5 { connectionHeight = height }
        }
    }
    private var connectionContent: some View {
        Group {
            VStack(alignment: .leading, spacing: 28) {
                title("Your private connection", subtitle: "A quieter way to stay connected.")
                if !engine.helperAvailable { helperNotice }
                VStack(spacing: 22) {
                    HStack(spacing: 7) {
                        Circle().fill(engine.phase == .connected ? Color.green : .secondary).frame(width: 6, height: 6)
                        Text(engine.phase.rawValue.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(2).foregroundStyle(.secondary)
                    }
                    GlassEffectContainer {
                        Button {
                            if engine.active { engine.disconnect() }
                            else if let profile = store.current { engine.connect(profile) }
                            else { importing = true }
                        } label: {
                            ZStack {
                                Circle().strokeBorder(.indigo.opacity(0.1), lineWidth: 1).frame(width: 160, height: 160)
                                Circle().strokeBorder(.indigo.opacity(0.13), lineWidth: 1).frame(width: 138, height: 138)
                                Image(systemName: "power").font(.system(size: 38, weight: .light)).foregroundStyle(.indigo)
                                    .frame(width: 110, height: 110)
                                    .glassEffect(.regular.tint(.indigo.opacity(0.15)).interactive(), in: .circle)
                            }
                        }.buttonStyle(.plain).disabled(engine.phase == .disconnecting)
                            .accessibilityLabel(engine.active ? "Disconnect VPN" : "Connect VPN")
                    }
                    VStack(spacing: 8) {
                        Text(engine.phase == .connected ? "You're connected." : engine.busy ? "Finding your path…" : "Make yourself at home.")
                            .font(.system(size: 29, weight: .medium, design: .rounded))
                        Text(engine.phase == .connected ? "Your IPv4 traffic uses the selected VPN server." : "Choose a profile. We'll take care of the connection.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if engine.busy { ProgressView().controlSize(.small) }
                    if engine.phase == .connected, let profile = store.profiles.first(where: { $0.id == engine.activeProfileID }) {
                        Button("Reconnect", systemImage: "arrow.clockwise") { engine.disconnect(reconnect: profile) }.buttonStyle(.glass)
                    }
                }.frame(maxWidth: .infinity).padding(.vertical, 24)
                VStack(alignment: .leading, spacing: 12) {
                    Text("ACTIVE PROFILE").font(.system(size: 10, weight: .semibold)).tracking(1.5).foregroundStyle(.secondary)
                    HStack(spacing: 14) {
                        Image(systemName: "server.rack").font(.title2).foregroundStyle(.indigo).frame(width: 44, height: 44).background(.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 13))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(store.current?.name ?? "Add your first profile").font(.headline)
                            Text(store.current.map { "\($0.transportMode.title) · \($0.peerAddr) · \($0.useDION ? "DION" : "VK")" } ?? "Import a link or configuration file").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Choose") { page = .profiles }.buttonStyle(.glass).disabled(engine.active)
                    }
                }.padding(20).background(.background.opacity(0.7), in: RoundedRectangle(cornerRadius: 22))
                if store.current?.subId != nil {
                    MultiLinkServerPicker(store: store.library, selection: store.multiLinkSelection, locked: engine.active)
                        .padding(.horizontal, 20).padding(.vertical, 6)
                        .background(.background.opacity(0.7), in: RoundedRectangle(cornerRadius: 18))
                }
                HStack(spacing: 16) {
                    metric("Downloaded", value: ByteCountFormatter.string(fromByteCount: engine.downloaded, countStyle: .binary), icon: "arrow.down.left")
                    metric("Uploaded", value: ByteCountFormatter.string(fromByteCount: engine.uploaded, countStyle: .binary), icon: "arrow.up.right")
                    metric("Connections", value: "\(engine.workers) / \(engine.target)", icon: "point.3.connected.trianglepath.dotted")
                }
                if let url = URL(string: engine.callURL), url.scheme == "https", url.host == "dion.vc" { Link("Open DION call", destination: url).font(.caption) }
            }.frame(maxWidth: 850).frame(maxWidth: .infinity)
        }
    }
    private var profiles: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack { title("Profiles", subtitle: "Your servers, kept close."); Spacer(); Button("Add Profile", systemImage: "plus") { importing = true }.buttonStyle(.glassProminent) }
            if store.profiles.isEmpty { ContentUnavailableView("No profiles yet", systemImage: "rectangle.stack", description: Text("Import an SRTP, CSQTT or WDTT profile to get started.")) }
            else { ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(store.profiles) { profile in
                        HStack(spacing: 16) {
                            Image(systemName: "server.rack").font(.title2).foregroundStyle(.indigo)
                            VStack(alignment: .leading, spacing: 5) {
                                HStack { Text(profile.name).font(.headline); if profile.subId != nil { Label("Multi-Link", systemImage: "link").font(.caption).foregroundStyle(.indigo) } }
                                Text("\(profile.transportMode.title) · \(profile.peerAddr)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if store.selected == profile.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(.indigo) }
                            Button("Use") {
                                store.selected = profile.id
                                if let subID = profile.subId, store.error == nil { store.multiLinkSelection.setAutomatic(false, for: subID) }
                            }.disabled(engine.active)
                            Menu {
                                Button("Edit") { editing = profile }.disabled(engine.active || profile.subId != nil)
                                if profile.subId != nil { Button("Manage Multi-Link") { page = .multiLinks } }
                                Button("Export JSON…") { exportProfile(profile) }
                                Button("Delete", role: .destructive) { delete(profile) }.disabled(engine.active)
                            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).frame(width: 25)
                        }.padding(20).background(.background.opacity(0.7), in: RoundedRectangle(cornerRadius: 20))
                    }
                }
            } }
        }
    }
    private var activity: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack { title("Activity", subtitle: "Details when you need them."); Spacer(); Button("Export Logs…", systemImage: "square.and.arrow.up") { exportLogs() }.buttonStyle(.glass) }
            TextEditor(text: .constant(engine.logText.isEmpty ? "Connection logs will appear here after the helper starts." : engine.logText))
                .font(.system(size: 11, design: .monospaced)).scrollContentBackground(.hidden)
                .padding(14).background(.background.opacity(0.75), in: RoundedRectangle(cornerRadius: 18))
        }
    }
    private var helperNotice: some View {
        HStack(spacing: 12) {
            Image(systemName: "puzzlepiece.extension").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("One small step before connecting").font(.headline)
                Text("Install the VBridge Helper and approve the macOS administrator prompt.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Install Helper") { engine.installHelper() }.buttonStyle(.glass)
        }.padding(16).background(.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
    }
    private func title(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 7) { Text(title).font(.system(size: 30, weight: .bold, design: .rounded)); Text(subtitle).foregroundStyle(.secondary) }
    }
    private func metric(_ title: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 23, weight: .medium, design: .rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(20).background(.background.opacity(0.6), in: RoundedRectangle(cornerRadius: 20))
    }
    private func delete(_ profile: VPNProfile) {
        let alert = NSAlert(); alert.messageText = "Delete \(profile.name)?"; alert.informativeText = "The profile will be removed from this Mac."
        alert.addButton(withTitle: "Delete"); alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { do { try store.remove(profile.id) } catch { store.error = error.localizedDescription } }
    }
    private func exportProfile(_ profile: VPNProfile) {
        guard !profile.csqttHasAccessToken || profile.useDION else {
            store.error = "This CSQTT profile uses a separate Keychain token. Transfer its original CSQTT link instead."
            return
        }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "vbridge-profile.json"; panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try JSONEncoder().encode(profile).write(to: url, options: .atomic) } catch { store.error = error.localizedDescription }
    }
    private func exportLogs() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "vbridge-mac-logs.txt"; panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try engine.logText.write(to: url, atomically: true, encoding: .utf8) } catch { store.error = error.localizedDescription }
    }
}

struct MacImportView: View {
    @ObservedObject var store: MacStore
    @Environment(\.dismiss) private var dismiss
    @State private var manual = false
    @State private var text = ""
    @State private var error: String?
    @State private var isImporting = false
    @State private var importJob: Task<Void, Never>?
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Bring your connection along.").font(.system(size: 27, weight: .bold, design: .rounded))
            Text("Paste a multi-link URL, a VBridge / CSQTT / WDTT link, or choose a saved profile.").foregroundStyle(.secondary)
            TextEditor(text: $text).font(.system(.body, design: .monospaced)).frame(height: 150).padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
            HStack {
                Button("Choose File…") { chooseFile() }
                Button("Create Manually") { manual = true }
                Spacer()
                if isImporting { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { importJob?.cancel(); dismiss() }
                Button("Import") {
                    isImporting = true
                    importJob = Task {
                        defer { isImporting = false }
                        do { try await store.importText(text); dismiss() }
                        catch is CancellationError { }
                        catch { self.error = error.localizedDescription }
                    }
                }.buttonStyle(.glassProminent).disabled(text.isEmpty || isImporting)
            }
        }.padding(32).frame(width: 620)
        .onDisappear { importJob?.cancel() }
        .sheet(isPresented: $manual) { MacProfileEditor(profile: VPNProfile(name: "New profile", transportMode: .srtp), store: store) }
    }
    private func chooseFile() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json, .plainText, UTType(filenameExtension: "vbridge") ?? .data]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 65537) <= 65536 else { throw failure("Maximum profile size is 64 KB.") }
            text = try String(contentsOf: url, encoding: .utf8)
        } catch { self.error = error.localizedDescription }
    }
}

private struct ConnectionHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 760
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
