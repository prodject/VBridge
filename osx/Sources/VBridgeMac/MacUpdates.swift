import AppKit
import Combine
import CryptoKit
import Foundation
import SwiftUI

private struct MacRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browser_download_url: URL
        let size: Int64
        let digest: String?
    }
    let tag_name: String
    let draft: Bool
    let assets: [Asset]
}
struct MacUpdate: Identifiable, Sendable {
    let version: String
    let url: URL
    let size: Int64
    let sha256: String
    var id: String { version }
}
private final class MacUpdateRedirects: NSObject, URLSessionTaskDelegate {
    static let hosts: Set<String> = ["api.github.com", "github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"]
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, url.scheme == "https", let host = url.host, Self.hosts.contains(host),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { completionHandler(nil); return }
        completionHandler(request)
    }
}

@MainActor final class MacUpdates: ObservableObject {
    static let preferenceKey = "mac.autoupdate"
    @Published private(set) var checking = false
    @Published private(set) var downloading = false
    @Published private(set) var status = "Updates are downloaded from the VBridge GitHub releases."
    @Published private(set) var available: MacUpdate?
    @Published private(set) var isInstalling = false
    private var monitor: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?
    private var offeredVersion: String?
    private var window: NSWindow?
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 600
        return URLSession(configuration: config, delegate: MacUpdateRedirects(), delegateQueue: nil)
    }()
    var automatic: Bool { UserDefaults.standard.object(forKey: Self.preferenceKey) == nil || UserDefaults.standard.bool(forKey: Self.preferenceKey) }
    func start() {
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.automatic { await self.check(manual: false) }
                try? await Task.sleep(for: .seconds(21600))
            }
        }
    }
    func check(manual: Bool) async {
        guard !checking, !downloading, !isInstalling else { return }
        checking = true
        defer { checking = false }
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/prodject/VBridge/releases?per_page=30")!)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("VBridge-macOS", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 4 * 1024 * 1024 else { throw failure("GitHub could not provide the release list. Try again later.") }
            let releases = try JSONDecoder().decode([MacRelease].self, from: data)
            let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0"
            var candidates: [MacUpdate] = []
            for release in releases where !release.draft {
                guard let match = release.tag_name.range(of: #"^vbridge-([0-9]+\.[0-9]+(?:\.[0-9]+)?)-[0-9a-f]{40}$"#, options: .regularExpression) else { continue }
                let tag = String(release.tag_name[match])
                let version = String(tag.dropFirst("vbridge-".count).dropLast(41))
                guard version.compare(current, options: .numeric) == .orderedDescending else { continue }
                for asset in release.assets {
                    let url = asset.browser_download_url
                    guard asset.name.hasSuffix("-\(version)-macos.dmg"), asset.name.hasPrefix("vbridge-"),
                          url.scheme == "https", url.host == "github.com", url.user == nil, url.password == nil,
                          url.path.hasPrefix("/prodject/VBridge/releases/download/"), url.lastPathComponent == asset.name,
                          asset.size > 0, asset.size <= 1024 * 1024 * 1024,
                          let digest = asset.digest, digest.range(of: #"^sha256:[0-9a-fA-F]{64}$"#, options: .regularExpression) != nil else { continue }
                    candidates.append(MacUpdate(version: version, url: url, size: asset.size, sha256: String(digest.dropFirst(7)).lowercased()))
                }
            }
            available = candidates.max { $0.version.compare($1.version, options: .numeric) == .orderedAscending }
            if let update = available {
                status = "VBridge \(update.version) is available."
                if manual || (automatic && offeredVersion != update.version) {
                    offeredVersion = update.version
                    present()
                }
            } else { status = "You're running the latest available Mac version." }
        } catch {
            if error is CancellationError { return }
            status = "Update check failed: \(error.localizedDescription)"
        }
    }
    private func present() {
        if let window { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let view = MacUpdateView(updates: self, engine: MacWorkspace.shared.engine)
        let controller = NSHostingController(rootView: view)
        let panel = NSWindow(contentViewController: controller)
        panel.title = "VBridge Update"
        panel.styleMask = [.titled, .closable]
        panel.isReleasedWhenClosed = false
        panel.center(); panel.makeKeyAndOrderFront(nil)
        window = panel
        NSApp.activate(ignoringOtherApps: true)
    }
    func later() { window?.close(); window = nil }
    func install() {
        guard let update = available, !downloading, !isInstalling else { return }
        downloading = true
        downloadTask = Task {
            do {
                let destination = Bundle.main.bundleURL.resolvingSymlinksInPath()
                guard destination.pathExtension == "app", FileManager.default.isWritableFile(atPath: destination.deletingLastPathComponent().path),
                      (try destination.resourceValues(forKeys: [.volumeIsReadOnlyKey])).volumeIsReadOnly != true else {
                    throw failure("Move VBridge into Applications or another writable folder before updating.")
                }
                let work = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                    .appendingPathComponent("com.prodject.vbridge.mac/updates/\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                status = "Downloading VBridge \(update.version)…"
                let (temporary, response) = try await session.download(from: update.url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw failure("The update download failed.") }
                let dmg = work.appendingPathComponent("VBridge.dmg")
                try FileManager.default.moveItem(at: temporary, to: dmg)
                status = "Verifying the download…"
                try await Task.detached(priority: .utility) { try Self.verify(dmg, update: update) }.value
                try Task.checkCancellation()
                status = "Preparing the update…"
                let staged = try await Task.detached(priority: .utility) { try Self.prepare(dmg: dmg, work: work, update: update) }.value
                try Task.checkCancellation()
                guard let installer = Bundle.main.url(forResource: "update-app", withExtension: "sh") else { throw failure("The update installer is missing from this app.") }
                let script = work.appendingPathComponent("update-app.sh")
                try FileManager.default.copyItem(at: installer, to: script)
                let log = work.appendingPathComponent("installer.log")
                FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
                let output = try FileHandle(forWritingTo: log)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/sh")
                process.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), staged.path,
                                     destination.path, work.path, update.version]
                process.standardOutput = output; process.standardError = output
                try process.run()
                try? output.close()
                isInstalling = true
                // The user explicitly approved this restart. Keep the independent
                // VPN helper running; helper installation is offered after restart.
                NSApp.terminate(nil)
            } catch {
                isInstalling = false
                if !(error is CancellationError) { status = "Update failed: \(error.localizedDescription)" }
                downloading = false
            }
        }
    }
    nonisolated private static func verify(_ file: URL, update: MacUpdate) throws {
        let size = (try file.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? -1
        guard Int64(size) == update.size else { throw failure("The downloaded file is incomplete or has an unexpected size.") }
        let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == update.sha256 else { throw failure("The update checksum did not match GitHub's published SHA-256.") }
    }
    nonisolated private static func prepare(dmg: URL, work: URL, update: MacUpdate) throws -> URL {
        let mount = work.appendingPathComponent("volume", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        _ = try run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, dmg.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path]) }
        let source = mount.appendingPathComponent("VBridge.app", isDirectory: true)
        guard let bundle = Bundle(url: source), bundle.bundleIdentifier == "com.prodject.vbridge.mac",
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == update.version else {
            throw failure("The update does not contain the expected VBridge application.")
        }
        _ = try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", source.path])
        let staged = work.appendingPathComponent("VBridge.app", isDirectory: true)
        _ = try run("/usr/bin/ditto", [source.path, staged.path])
        return staged
    }
    nonisolated private static func run(_ executable: String, _ arguments: [String]) throws -> Data {
        let process = Process(); let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments
        process.standardOutput = output; process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw failure(String(data: data.prefix(1500), encoding: .utf8) ?? "Update preparation failed.") }
        return data
    }
}

private struct MacUpdateView: View {
    @ObservedObject var updates: MacUpdates
    @ObservedObject var engine: MacEngine
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Label("A new VBridge is ready.", systemImage: "arrow.down.app").font(.title2.bold())
            if let update = updates.available { Text("Version \(update.version)").font(.headline) }
            Text("Download and install the new version from GitHub? VBridge will restart. You can update its VPN helper afterward with macOS administrator approval.").foregroundStyle(.secondary)
            if updates.downloading { ProgressView().controlSize(.small) }
            Text(updates.status).font(.caption).textSelection(.enabled)
            if engine.busy { Text("Wait for the current connection operation to finish before installing.").font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button("Later") { updates.later() }.disabled(updates.downloading)
                Spacer()
                Button(updates.downloading ? "Preparing…" : "Download & Install") { updates.install() }
                    .buttonStyle(.glassProminent).disabled(updates.downloading || engine.busy)
            }
        }.padding(28).frame(width: 520)
    }
}
