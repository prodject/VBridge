import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import CoreImage.CIFilterBuiltins
import Security

struct ServerManagementView: View {
    let target: ServerManagementTarget?
    let canConnect: Bool

    @State private var isLoadingClients = false
    @State private var serverClients: [ServerAdminClientInfo] = []
    @State private var showCreateClientSheet = false
    @State private var editingClient: ServerAdminClientInfo?
    @State private var newClientLabel = ""
    @State private var newClientHash = ""
    @State private var newClientPorts = "56000,56001,9000"
    @State private var newClientDays = 30
    @State private var newClientPassword = ""
    @State private var newCSQTTPeerPort = 46000
    @State private var newCSQTTLocalPort = 0
    @State private var newCSQTTWorkers = 0
    @State private var newCSQTTToken = false
    @State private var editedCSQTTPeerPort = 46000
    @State private var editedCSQTTLocalPort = 0
    @State private var editedCSQTTWorkers = 0
    @State private var editedCSQTTToken = false
    @State private var isUpdatingClient = false
    @State private var editedLabel = ""
    @State private var editedHash = ""
    @State private var editedPorts = "56000,56001,9000"
    @State private var editedExpiryDays = 30
    @State private var editedNeverExpires = false
    @State private var editedNewPassword = ""
    @State private var resultTitle = ""
    @State private var resultMessage = ""
    @State private var showAlert = false
    @State private var showImportPicker = false
    @State private var shareItems: [Any] = []
    @State private var copiedCurrentPassword = false
    @State private var backupStatus: ServerBackupStatus?
    @State private var isLoadingBackups = false
    @State private var backupEnabled = false
    @State private var backupIntervalHours = 24
    @State private var backupRetentionCount = 14
    @State private var pendingBackupDelete: ServerBackupSummary?
    private let clientDurationOptions: [(title: String, value: Int)] = [
        ("30", 30),
        ("180", 180),
        ("365", 365),
        ("Unlimited", 0)
    ]

    var body: some View {
        Form {
            Section(header: Text("Clients")) {
                HStack {
                    Button {
                        refreshServerClients()
                    } label: {
                        Text(isLoadingClients ? "Refreshing..." : "Refresh")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!canManage || isLoadingClients || isUpdatingClient)

                    Spacer()

                    Button {
                        newClientPorts = defaultPortsValue
                        if case .csqtt(let target) = target { newCSQTTPeerPort = target.peerPort }
                        showCreateClientSheet = true
                    } label: {
                        Text("New")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!clientActionsAvailable)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if serverClients.isEmpty {
                    Text(isLoadingClients ? "Loading clients..." : "No clients loaded.")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(serverClients) { client in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(client.title)
                                        .font(.headline)
                                    Text(client.password)
                                        .font(.caption.monospaced())
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Text(client.status)
                                    .font(.caption)
                                    .foregroundColor(client.isActive ? .green : .orange)
                            }

                            if !isWDTTManagement {
                                Text("Streams: \(client.activeSessions ?? 0) active · limit: \(client.workers.flatMap { $0 > 0 ? String($0) : nil } ?? "server default")")
                                    .font(.caption).foregroundColor(.secondary)
                                if client.owner == true { Text("Server owner").font(.caption).foregroundColor(.secondary) }
                            }
                            if let ports = client.ports, !ports.isEmpty, isWDTTManagement {
                                Text("Ports: \(ports)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }

                            Text(expiryText(for: client))
                                .font(.caption)
                                .foregroundColor(.secondary)

                            Text(trafficText(for: client))
                                .font(.caption)
                                .foregroundColor(.secondary)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack {
                                    Button("Edit") {
                                        beginEditing(client)
                                    }
                                    .buttonStyle(.bordered)

                    Button("Share") {
                        shareClient(client)
                    }
                    .buttonStyle(.bordered)

                                    Button("Quick Link") {
                                        shareQuickLink(client)
                                    }
                                    .buttonStyle(.bordered)

                                    if isWDTTManagement {
                                        Menu("Other Link") {
                                            Button("VK TURN Proxy") { shareOtherLink(client, legacy: false) }
                                            Button("WDTT (classic)") { shareOtherLink(client, legacy: true) }
                                        }
                                        .buttonStyle(.bordered)
                                    }

                                    Button("QR") {
                                        shareClientQR(client)
                                    }
                                    .buttonStyle(.bordered)

                                    if client.owner != true && (isWDTTManagement || client.status != "expired") {
                                    Button(client.isActive ? "Deactivate" : "Activate") {
                                        runServerClientAction(client.isActive ? .deactivate : .activate, clientPassword: client.password)
                                    }
                                    .buttonStyle(.bordered)

                                    }
                                    Button(isWDTTManagement ? "Unbind" : "Disconnect Sessions") {
                                        runServerClientAction(.unbind, clientPassword: client.password)
                                    }
                                    .buttonStyle(.bordered)

                                    if !isWDTTManagement {
                                        Button("Reset Traffic") { runServerClientAction(.resetTraffic, clientPassword: client.password) }
                                            .buttonStyle(.bordered)
                                        if client.owner != true {
                                            Menu("Extend") {
                                                Button("30 days") { extendCSQTTClient(client, days: 30) }
                                                Button("180 days") { extendCSQTTClient(client, days: 180) }
                                                Button("365 days") { extendCSQTTClient(client, days: 365) }
                                            }.buttonStyle(.bordered)
                                        }
                                    }
                                    if client.owner != true {
                                    Button("Delete", role: .destructive) {
                                        runServerClientAction(.delete, clientPassword: client.password)
                                    }
                                    .buttonStyle(.bordered)
                                    }
                                }
                            }
                            .disabled(!clientActionsAvailable)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            if canManage && isWDTTManagement {
                Section(header: Text("Server Backups")) {
                    HStack {
                        Button(isLoadingBackups ? "Refreshing..." : "Refresh") {
                            refreshBackups()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isLoadingBackups)

                        Spacer()

                        Button("Create Now") {
                            createBackup()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isLoadingBackups)
                    }

                    Toggle("Automatic backups", isOn: $backupEnabled)
                    Stepper("Interval: \(backupIntervalHours) hours", value: $backupIntervalHours, in: 6...168, step: 6)
                    Stepper("Keep: \(backupRetentionCount)", value: $backupRetentionCount, in: 2...90)

                    Button("Save Backup Settings") {
                        saveBackupSettings()
                    }
                    .disabled(isLoadingBackups)

                    if let status = backupStatus {
                        Text("Valid: \(status.validCount) · Broken: \(status.brokenCount) · \(formatBytes(status.totalBytes))")
                            .font(.caption)
                            .foregroundColor(.secondary)

                        if status.backups.isEmpty {
                            Text("No server backups yet.")
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(status.backups) { backup in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(backupDateText(backup.createdAt))
                                            .font(.headline)
                                        Spacer()
                                        Text(backup.valid ? "Valid" : "Broken")
                                            .font(.caption)
                                            .foregroundColor(backup.valid ? .green : .red)
                                    }
                                    Text("v\(backup.serverVersion) · \(backup.passwordCount) clients · \(formatBytes(backup.sizeBytes))")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                    if let error = backup.error, !error.isEmpty {
                                        Text(error)
                                            .font(.caption)
                                            .foregroundColor(.red)
                                    }
                                    HStack {
                                        Button("Verify") { verifyBackup(backup) }
                                            .buttonStyle(.bordered)
                                            .disabled(!backup.valid || isLoadingBackups)
                                        Button("Export") { exportBackup(backup) }
                                            .buttonStyle(.bordered)
                                            .disabled(!backup.valid || isLoadingBackups)
                                        Button("Delete", role: .destructive) { pendingBackupDelete = backup }
                                            .buttonStyle(.bordered)
                                            .disabled(isLoadingBackups)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    } else {
                        Text(isLoadingBackups ? "Loading backups..." : "Backup status has not been loaded.")
                            .foregroundColor(.secondary)
                    }
                }
            }

            if canManage && isWDTTManagement {
                Section(header: Text("Extended")) {
                    Button("Cleanup Expired") {
                        runGlobalAction(.cleanupExpired)
                    }
                    .disabled(!canManage)

                    Button("Cleanup Orphans") {
                        runGlobalAction(.cleanupOrphans)
                    }
                    .disabled(!canManage)

                    Button("Export Clients") {
                        exportClients()
                    }
                    .disabled(!canManage || serverClients.isEmpty)

                    Button("Import Client") {
                        showImportPicker = true
                    }
                    .disabled(!canManage)
                }
            }

            if !canManage {
                Section {
                    Text(managementRequirementsText)
                        .foregroundColor(.secondary)
                }
            }
        }
        .navigationTitle("Management")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            refreshServerClients()
            if isWDTTManagement {
                refreshBackups()
            }
        }
        .alert(resultTitle, isPresented: $showAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(resultMessage)
        }
        .confirmationDialog(
            "Delete this server backup?",
            isPresented: Binding(
                get: { pendingBackupDelete != nil },
                set: { if !$0 { pendingBackupDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Backup", role: .destructive) {
                if let backup = pendingBackupDelete {
                    pendingBackupDelete = nil
                    deleteBackup(backup)
                }
            }
            Button("Cancel", role: .cancel) { pendingBackupDelete = nil }
        } message: {
            Text("The backup will be permanently removed from the server.")
        }
        .sheet(isPresented: Binding(
            get: { !shareItems.isEmpty },
            set: { isPresented in
                if !isPresented {
                    shareItems = []
                }
            }
        )) {
            if !shareItems.isEmpty {
                ServerManagementActivityView(items: shareItems)
            }
        }
        .sheet(isPresented: $showImportPicker) {
            DocumentPicker(
                contentTypes: [.json, .plainText, .text],
                onPick: { url in
                    showImportPicker = false
                    importClient(from: url)
                },
                onCancel: {
                    showImportPicker = false
                }
            )
        }
        .sheet(isPresented: $showCreateClientSheet) {
            NavigationStack {
                Form {
                    Section(header: Text("Client")) {
                        TextField("Label", text: $newClientLabel)
                        if isWDTTManagement {
                            TextField("VK Hash (optional)", text: $newClientHash)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Text("Leave empty to keep existing VK calls when importing Other Link → VK TURN Proxy. Classic WDTT links require a call hash.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        if isWDTTManagement {
                            TextField("Ports", text: $newClientPorts)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        } else {
                            csqttClientFields(hash: $newClientHash, token: $newCSQTTToken, peer: $newCSQTTPeerPort, local: $newCSQTTLocalPort, workers: $newCSQTTWorkers)
                            Text("The server removes expired entries when creating a client.")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Group {
                            VStack(alignment: .leading, spacing: 8) {
                                TextField(isWDTTManagement ? "Password" : "Password (optional)", text: $newClientPassword)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .font(.caption)
                                    .controlSize(.small)
                                Button("Generate") {
                                    newClientPassword = generateClientPassword()
                                }
                                .font(.caption)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Duration")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            HStack {
                                ForEach(clientDurationOptions, id: \.value) { option in
                                    Button(option.title) {
                                        newClientDays = option.value
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(newClientDays == option.value ? .accentColor : .gray.opacity(0.35))
                                }
                            }
                        }
                    }

                    Section {
                        Button("Create Client") {
                            createServerClient()
                        }
                        .disabled(!clientActionsAvailable || (!isWDTTManagement && !csqttFieldsValid(peer: newCSQTTPeerPort, local: newCSQTTLocalPort, workers: newCSQTTWorkers)))
                    }
                }
                .disabled(isUpdatingClient)
                .navigationTitle("New Client")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") {
                            showCreateClientSheet = false
                        }
                    }
                }
            }
        }
        .sheet(item: $editingClient) { client in
            NavigationStack {
                Form {
                    Section(header: Text("Client")) {
                        HStack {
                            Text(String(repeating: "•", count: max(8, client.password.count)))
                                .font(.caption.monospaced())
                                .foregroundColor(.secondary)
                            Spacer()
                            Button("Copy") {
                                UIPasteboard.general.string = client.password
                                copiedCurrentPassword = true
                            }
                            .buttonStyle(.bordered)
                        }
                        if client.owner != true { TextField("Label", text: $editedLabel) }
                        if isWDTTManagement {
                            TextField("VK Hash (optional)", text: $editedHash)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        if isWDTTManagement {
                            TextField("Ports", text: $editedPorts)
                                .textInputAutocapitalization(.never).autocorrectionDisabled()
                        } else {
                            csqttClientFields(hash: $editedHash, token: $editedCSQTTToken, peer: $editedCSQTTPeerPort, local: $editedCSQTTLocalPort, workers: $editedCSQTTWorkers, owner: client.owner == true)
                        }
                    }

                    if client.owner != true {
                    Section(header: Text("Expiry")) {
                        Toggle("Never Expires", isOn: $editedNeverExpires)
                        if !editedNeverExpires {
                            Stepper("Days: \(editedExpiryDays)", value: $editedExpiryDays, in: 1...(isWDTTManagement ? 365 : 3650))
                            if !isWDTTManagement {
                                Text("Saving changes sets this validity period from now. Use Extend to add days to the existing expiry.")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                    }

                    if isWDTTManagement {
                        Section(header: Text("Password")) {
                            VStack(alignment: .leading, spacing: 8) {
                                TextField("New Password", text: $editedNewPassword)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                Button("Generate") {
                                    editedNewPassword = generateClientPassword()
                                }
                                .font(.caption)
                                .buttonStyle(.bordered)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                        }
                    }

                    Section {
                        Button("Save Changes") {
                            saveClientEdits(client)
                        }
                        .disabled(!clientActionsAvailable || (!isWDTTManagement && !csqttFieldsValid(peer: editedCSQTTPeerPort, local: editedCSQTTLocalPort, workers: editedCSQTTWorkers)))
                    }
                }
                .disabled(isUpdatingClient)
                .navigationTitle("Edit Client")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") {
                            editingClient = nil
                        }
                    }
                }
            }
        }
        .alert("Password Copied", isPresented: $copiedCurrentPassword) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The current client password was copied to the clipboard.")
        }
    }

    private var canManage: Bool {
        canConnect && target != nil
    }

    private var clientActionsAvailable: Bool { canManage && !isUpdatingClient && !isLoadingClients }

    private var isWDTTManagement: Bool {
        if case .some(.wdtt) = target {
            return true
        }
        return false
    }

    private var managementRequirementsText: String {
        if isWDTTManagement {
            return "Fill in server host, SSH password, and WDTT main password in Deploy before opening management."
        }
        return "Fill in server host, SSH password, CSQTT web login, and CSQTT web password in Deploy before opening management."
    }

    private func refreshServerClients() {
        guard let target, !isLoadingClients else { return }
        isLoadingClients = true
        Task {
            do {
                let clients: [ServerAdminClientInfo]
                switch target {
                case .wdtt(let wdttTarget):
                    clients = try await ServerAdminBridge.list(wdttTarget)
                case .csqtt(let csqttTarget):
                    clients = try await CSQTTAdminBridge.list(csqttTarget)
                }
                await MainActor.run {
                    serverClients = clients.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
                    isLoadingClients = false
                }
            } catch {
                await MainActor.run {
                    isLoadingClients = false
                    resultTitle = "Clients Refresh Failed"
                    resultMessage = error.localizedDescription
                    showAlert = true
                }
            }
        }
    }

    private func createServerClient() {
        guard let target, clientActionsAvailable else { return }
        isUpdatingClient = true
        let trimmedLabel = newClientLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHash = newClientHash.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPorts = normalizedPortsInput(newClientPorts)
        let trimmedPassword = newClientPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { isUpdatingClient = false }
            do {
                switch target {
                case .wdtt(let wdttTarget):
                    _ = try await ServerAdminBridge.create(wdttTarget, request: ServerAdminCreateRequest(
                        label: trimmedLabel,
                        vkHash: trimmedHash,
                        ports: trimmedPorts,
                        days: newClientDays,
                        clientPassword: trimmedPassword
                    ))
                case .csqtt(let csqttTarget):
                    let response = try await CSQTTAdminBridge.create(csqttTarget, label: trimmedLabel, peerPort: newCSQTTPeerPort, localPort: newCSQTTLocalPort, days: newClientDays, workers: newCSQTTWorkers, vkHash: trimmedHash, useVKToken: newCSQTTToken, password: trimmedPassword)
                    showCSQTTWarning(response)
                }
                await MainActor.run {
                    newClientLabel = ""
                    newClientHash = ""
                    newClientPorts = defaultPortsValue
                    newClientDays = 30
                    newClientPassword = ""
                    newCSQTTLocalPort = 0
                    newCSQTTWorkers = 0
                    newCSQTTToken = false
                    showCreateClientSheet = false
                    refreshServerClients()
                }
            } catch {
                await MainActor.run {
                    resultTitle = "Create Client Failed"
                    resultMessage = error.localizedDescription
                    showAlert = true
                }
            }
        }
    }

    @ViewBuilder
    private func csqttClientFields(hash: Binding<String>, token: Binding<Bool>, peer: Binding<Int>, local: Binding<Int>, workers: Binding<Int>, owner: Bool = false) -> some View {
        Toggle("Use server VK token", isOn: token)
            .onChange(of: token.wrappedValue) { enabled in if enabled { hash.wrappedValue = "" } }
        if token.wrappedValue {
            Text("Requires a VK token configured in the server web panel. The shared link includes that token.")
                .font(.caption).foregroundColor(.secondary)
        } else {
            TextField("VK call hashes or links (optional, comma separated)", text: hash)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
        }
        if !owner {
            TextField("Peer port", value: peer, format: .number).keyboardType(.numberPad)
            TextField("Local port (0 = automatic)", value: local, format: .number).keyboardType(.numberPad)
        }
        Toggle("Server default stream limit", isOn: Binding(get: { workers.wrappedValue == 0 }, set: { workers.wrappedValue = $0 ? 0 : 3 }))
        if workers.wrappedValue > 0 {
            Stepper("Streams: \(workers.wrappedValue)", value: workers, in: 3...100)
        }
        if !csqttFieldsValid(peer: peer.wrappedValue, local: local.wrappedValue, workers: workers.wrappedValue) {
            Text("Peer port: 1–65535; local port: 0–65535; streams: server default or 3–100.")
                .font(.caption).foregroundColor(.red)
        }
    }

    private func csqttFieldsValid(peer: Int, local: Int, workers: Int) -> Bool {
        (1...65535).contains(peer) && (0...65535).contains(local) && (workers == 0 || (3...100).contains(workers))
    }

    private func showCSQTTWarning(_ response: ServerAdminEnvelope) {
        if let warning = response.warning, !warning.isEmpty {
            resultTitle = "Saved With Warning"
            resultMessage = warning
            showAlert = true
        }
    }

    private func extendCSQTTClient(_ client: ServerAdminClientInfo, days: Int) {
        guard case .csqtt(let target) = target, clientActionsAvailable else { return }
        isUpdatingClient = true
        Task {
            defer { isUpdatingClient = false }
            do {
                let response = try await CSQTTAdminBridge.run(.extend, target: target, clientPassword: client.password, days: days)
                showCSQTTWarning(response)
                refreshServerClients()
            } catch {
                resultTitle = "Extension Failed"
                resultMessage = error.localizedDescription
                showAlert = true
            }
        }
    }

    private func refreshBackups() {
        guard case .some(.wdtt(let target)) = self.target, !isLoadingBackups else { return }
        isLoadingBackups = true
        Task {
            do {
                let status = try await ServerAdminBridge.backupStatus(target)
                await MainActor.run { applyBackupStatus(status) }
            } catch {
                await MainActor.run {
                    isLoadingBackups = false
                    resultTitle = "Backup Refresh Failed"
                    resultMessage = error.localizedDescription
                    showAlert = true
                }
            }
        }
    }

    private func saveBackupSettings() {
        guard case .some(.wdtt(let target)) = self.target else { return }
        isLoadingBackups = true
        Task {
            do {
                let status = try await ServerAdminBridge.configureBackups(
                    target,
                    enabled: backupEnabled,
                    intervalHours: backupIntervalHours,
                    retentionCount: backupRetentionCount
                )
                await MainActor.run {
                    applyBackupStatus(status)
                    resultTitle = "Backup Settings Saved"
                    resultMessage = "Server backup settings were updated."
                    showAlert = true
                }
            } catch {
                await MainActor.run { showBackupError("Backup Settings Failed", error) }
            }
        }
    }

    private func createBackup() {
        guard case .some(.wdtt(let target)) = self.target else { return }
        isLoadingBackups = true
        Task {
            do {
                let response = try await ServerAdminBridge.createBackup(target)
                await MainActor.run {
                    if let status = response.state?.backupStatus {
                        applyBackupStatus(status)
                    } else {
                        isLoadingBackups = false
                    }
                    resultTitle = "Backup Created"
                    resultMessage = response.message
                    showAlert = true
                }
            } catch {
                await MainActor.run { showBackupError("Backup Failed", error) }
            }
        }
    }

    private func verifyBackup(_ backup: ServerBackupSummary) {
        guard case .some(.wdtt(let target)) = self.target else { return }
        Task {
            do {
                let response = try await ServerAdminBridge.verifyBackup(target, id: backup.id)
                await MainActor.run {
                    resultTitle = "Backup Verified"
                    resultMessage = response.message
                    showAlert = true
                }
            } catch {
                await MainActor.run { showBackupError("Verification Failed", error) }
            }
        }
    }

    private func exportBackup(_ backup: ServerBackupSummary) {
        guard case .some(.wdtt(let target)) = self.target else { return }
        Task {
            do {
                let text = try await ServerAdminBridge.exportBackup(target, id: backup.id)
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("wdtt-backup-\(backup.id).json")
                try text.write(to: url, atomically: true, encoding: .utf8)
                await MainActor.run { shareItems = [url] }
            } catch {
                await MainActor.run { showBackupError("Export Failed", error) }
            }
        }
    }

    private func deleteBackup(_ backup: ServerBackupSummary) {
        guard case .some(.wdtt(let target)) = self.target else { return }
        isLoadingBackups = true
        Task {
            do {
                let response = try await ServerAdminBridge.deleteBackup(target, id: backup.id)
                await MainActor.run {
                    if let status = response.state?.backupStatus {
                        applyBackupStatus(status)
                    } else {
                        isLoadingBackups = false
                    }
                    resultTitle = "Backup Deleted"
                    resultMessage = response.message
                    showAlert = true
                }
            } catch {
                await MainActor.run { showBackupError("Delete Failed", error) }
            }
        }
    }

    private func applyBackupStatus(_ status: ServerBackupStatus) {
        backupStatus = status
        backupEnabled = status.policy.enabled
        backupIntervalHours = status.policy.intervalHours
        backupRetentionCount = status.policy.retentionCount
        isLoadingBackups = false
    }

    private func showBackupError(_ title: String, _ error: Error) {
        isLoadingBackups = false
        resultTitle = title
        resultMessage = error.localizedDescription
        showAlert = true
    }

    private func backupDateText(_ timestamp: Int64) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(timestamp)))
    }

    private func beginEditing(_ client: ServerAdminClientInfo) {
        editingClient = client
        editedLabel = client.label ?? ""
        editedHash = client.vkHash ?? ""
        editedPorts = client.ports ?? defaultPortsValue
        editedNewPassword = ""
        editedCSQTTToken = client.vkToken ?? false
        if !isWDTTManagement && editedCSQTTToken { editedHash = "" }
        editedCSQTTWorkers = client.workers ?? 0
        let ports = (client.ports ?? "46000,0,0").split(separator: ",")
        editedCSQTTPeerPort = ports.first.flatMap { Int($0) } ?? 46000
        editedCSQTTLocalPort = ports.last.flatMap { Int($0) } ?? 0
        if let expiresAt = client.expiresAt, expiresAt > 0 {
            let now = Int64(Date().timeIntervalSince1970)
            let seconds = max(Int64(0), expiresAt - now)
            editedExpiryDays = max(1, Int(ceil(Double(seconds) / 86400.0)))
            editedNeverExpires = false
        } else {
            editedExpiryDays = 30
            editedNeverExpires = true
        }
    }

    private func saveClientEdits(_ client: ServerAdminClientInfo) {
        guard let target, clientActionsAvailable else { return }
        isUpdatingClient = true
        let trimmedPassword = editedNewPassword.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLabel = editedLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHash = editedHash.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPorts = normalizedPortsInput(editedPorts)
        let currentExpiresAt = client.expiresAt ?? 0
        let expiryNeedsUpdate: Bool = {
            if editedNeverExpires {
                return currentExpiresAt != 0
            }
            guard currentExpiresAt > 0 else { return true }
            let currentDays = max(1, Int(ceil(Double(max(0, currentExpiresAt - Int64(Date().timeIntervalSince1970))) / 86400.0)))
            return currentDays != editedExpiryDays
        }()
        let detailsNeedUpdate =
            trimmedLabel != (client.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines) ||
            trimmedHash != (client.vkHash ?? "").trimmingCharacters(in: .whitespacesAndNewlines) ||
            trimmedPorts != (client.ports ?? defaultPortsValue).trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { isUpdatingClient = false }
            do {
                switch target {
                case .wdtt(let wdttTarget):
                    if detailsNeedUpdate {
                        _ = try await ServerAdminBridge.update(wdttTarget, request: ServerAdminUpdateRequest(
                            clientPassword: client.password,
                            label: trimmedLabel,
                            vkHash: trimmedHash,
                            ports: trimmedPorts,
                            days: nil,
                            expiresAt: nil,
                            newPassword: ""
                        ))
                    }

                    if expiryNeedsUpdate {
                        _ = try await ServerAdminBridge.setExpiry(
                            wdttTarget,
                            clientPassword: client.password,
                            days: editedNeverExpires ? nil : editedExpiryDays,
                            expiresAt: editedNeverExpires ? 0 : nil
                        )
                    }

                    if !trimmedPassword.isEmpty {
                        _ = try await ServerAdminBridge.setPassword(
                            wdttTarget,
                            clientPassword: client.password,
                            newPassword: trimmedPassword
                        )
                    }
                case .csqtt(let csqttTarget):
                    let days = editedNeverExpires ? 0 : editedExpiryDays
                    let ports = "\(editedCSQTTPeerPort),0,\(editedCSQTTLocalPort)"
                    if detailsNeedUpdate || expiryNeedsUpdate || ports != client.ports || editedCSQTTWorkers != (client.workers ?? 0) || editedCSQTTToken != (client.vkToken ?? false) {
                        let response = try await CSQTTAdminBridge.update(csqttTarget, clientPassword: client.password, label: trimmedLabel, peerPort: editedCSQTTPeerPort, localPort: editedCSQTTLocalPort, days: days, workers: editedCSQTTWorkers, vkHash: trimmedHash, useVKToken: editedCSQTTToken)
                        showCSQTTWarning(response)
                    }
                }

                await MainActor.run {
                    editingClient = nil
                    refreshServerClients()
                }
            } catch {
                await MainActor.run {
                    resultTitle = "Update Client Failed"
                    resultMessage = error.localizedDescription
                    showAlert = true
                }
            }
        }
    }

    private func runServerClientAction(_ action: ServerAdminAction, clientPassword: String) {
        guard let target, clientActionsAvailable else { return }
        isUpdatingClient = true
        Task {
            defer { isUpdatingClient = false }
            do {
                switch target {
                case .wdtt(let wdttTarget):
                    _ = try await ServerAdminBridge.run(action, target: wdttTarget, clientPassword: clientPassword)
                case .csqtt(let csqttTarget):
                    let csqttAction: CSQTTAdminAction
                    switch action {
                    case .unbind: csqttAction = .unbind
                    case .delete: csqttAction = .delete
                    case .activate: csqttAction = .activate
                    case .deactivate: csqttAction = .deactivate
                    case .resetTraffic: csqttAction = .resetTraffic
                    default: return
                    }
                    let response = try await CSQTTAdminBridge.run(csqttAction, target: csqttTarget, clientPassword: clientPassword)
                    showCSQTTWarning(response)
                }
                await MainActor.run {
                    refreshServerClients()
                }
            } catch {
                await MainActor.run {
                    resultTitle = "Client Action Failed"
                    resultMessage = error.localizedDescription
                    showAlert = true
                }
            }
        }
    }

    private func runGlobalAction(_ action: ServerAdminAction) {
        guard let target else { return }
        Task {
            do {
                guard case .wdtt(let wdttTarget) = target else { return }
                let response = try await ServerAdminBridge.run(action, target: wdttTarget)
                await MainActor.run {
                    resultTitle = "Management Complete"
                    resultMessage = response.message
                    showAlert = true
                    refreshServerClients()
                }
            } catch {
                await MainActor.run {
                    resultTitle = "Management Failed"
                    resultMessage = error.localizedDescription
                    showAlert = true
                }
            }
        }
    }

    private func shareClient(_ client: ServerAdminClientInfo) {
        switch target {
        case .wdtt:
            do {
                let transfer = try ServerAdminBridge.exportClient(client)
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("wdtt-client-\(client.password).json")
                try transfer.write(to: url, atomically: true, encoding: .utf8)
                shareItems = [url]
            } catch {
                resultTitle = "Export Failed"
                resultMessage = error.localizedDescription
                showAlert = true
            }
        case .csqtt(let csqttTarget):
            guard let link = CSQTTAdminBridge.quickLink(csqttTarget, client: client) else {
                resultTitle = "Share Failed"
                resultMessage = "This client does not have enough data for a quick link."
                showAlert = true
                return
            }
            shareItems = [link]
        case .none:
            return
        }
    }

    private func shareQuickLink(_ client: ServerAdminClientInfo) {
        guard let link = quickLink(for: client) else {
            resultTitle = "Share Failed"
            resultMessage = "This client does not have enough data for a quick link."
            showAlert = true
            return
        }
        shareItems = [link]
    }

    private func shareOtherLink(_ client: ServerAdminClientInfo, legacy: Bool) {
        guard case .wdtt(let server) = target else { return }
        do {
            let ports = client.ports?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            shareItems = [try ExternalClientLinks.wdtt(
                host: server.host, ports: ports.isEmpty ? "56000,56001,9000" : ports,
                password: client.password, hashes: client.vkHash ?? "",
                name: client.label ?? "WDTT", legacy: legacy
            )]
        } catch {
            resultTitle = "Share Failed"
            resultMessage = error.localizedDescription
            showAlert = true
        }
    }

    private func shareClientQR(_ client: ServerAdminClientInfo) {
        guard let link = quickLink(for: client) else {
            resultTitle = "QR Failed"
            resultMessage = "This client does not have enough data for a quick link."
            showAlert = true
            return
        }
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.setValue(Data(link.utf8), forKey: "inputMessage")
        guard let outputImage = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cgImage = context.createCGImage(outputImage, from: outputImage.extent) else {
            resultTitle = "QR Failed"
            resultMessage = "Failed to generate the QR image."
            showAlert = true
            return
        }
        let image = UIImage(cgImage: cgImage)
        guard let data = image.pngData() else {
            resultTitle = "QR Failed"
            resultMessage = "Failed to encode the QR image."
            showAlert = true
            return
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("client-\(UUID().uuidString)-qr.png")
        do {
            try data.write(to: url)
            shareItems = [url]
        } catch {
            resultTitle = "QR Failed"
            resultMessage = error.localizedDescription
            showAlert = true
        }
    }

    private func importClient(from url: URL) {
        guard let target else { return }
        Task {
            do {
                guard case .wdtt(let wdttTarget) = target else { return }
                let access = url.startAccessingSecurityScopedResource()
                defer {
                    if access {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                let data = try Data(contentsOf: url)
                guard let text = String(data: data, encoding: .utf8) else {
                    throw NSError(domain: "ServerManagementView", code: 1, userInfo: [NSLocalizedDescriptionKey: "The selected file is not valid UTF-8 text."])
                }
                let response = try await ServerAdminBridge.importClient(wdttTarget, transferText: text)
                await MainActor.run {
                    resultTitle = "Import Complete"
                    resultMessage = response.message
                    showAlert = true
                    refreshServerClients()
                }
            } catch {
                await MainActor.run {
                    resultTitle = "Import Failed"
                    resultMessage = error.localizedDescription
                    showAlert = true
                }
            }
        }
    }

    private func exportClients() {
        guard let target, !serverClients.isEmpty else { return }

        do {
            let text: String
            let filenamePrefix: String

            switch target {
            case .wdtt:
                text = try ServerAdminBridge.exportClients(serverClients)
                filenamePrefix = "wdtt-clients"
            case .csqtt:
                text = try CSQTTAdminBridge.exportClients(serverClients)
                filenamePrefix = "csqtt-clients"
            }

            let timestamp = ISO8601DateFormatter.compactFileNameTimestamp.string(from: Date())
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(filenamePrefix)-\(timestamp).json")
            try text.write(to: url, atomically: true, encoding: .utf8)
            shareItems = [url]
        } catch {
            resultTitle = "Export Failed"
            resultMessage = error.localizedDescription
            showAlert = true
        }
    }

    private func quickLink(for client: ServerAdminClientInfo) -> String? {
        guard let target else {
            return nil
        }
        if case .csqtt(let csqttTarget) = target {
            return CSQTTAdminBridge.quickLink(csqttTarget, client: client)
        }
        guard case .wdtt(let wdttTarget) = target else { return nil }
        let rawHash = client.vkHash?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let ports = (client.ports?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? client.ports! : "56000,56001,9000")
        let parts = ports.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 3 else { return nil }
        var components = URLComponents()
        components.scheme = "wdtt"
        components.host = "connect"
        var queryItems = [
            URLQueryItem(name: "v", value: "1"),
            URLQueryItem(name: "host", value: wdttTarget.host),
            URLQueryItem(name: "dtls", value: parts[0]),
            URLQueryItem(name: "wg", value: parts[1]),
            URLQueryItem(name: "local", value: parts[2]),
            URLQueryItem(name: "password", value: client.password)
        ]
        if !rawHash.isEmpty {
            queryItems.append(URLQueryItem(name: "hashes", value: rawHash))
        }
        if let label = client.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            queryItems.append(URLQueryItem(name: "name", value: label))
        }
        components.queryItems = queryItems
        return components.url?.absoluteString
    }

    private func expiryText(for client: ServerAdminClientInfo) -> String {
        guard let expiresAt = client.expiresAt, expiresAt > 0 else {
            return "Expires: Never"
        }
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return "Expires: \(formatter.string(from: Date(timeIntervalSince1970: TimeInterval(expiresAt))))"
    }

    private func trafficText(for client: ServerAdminClientInfo) -> String {
        let total = max(0, (client.downBytes ?? 0) + (client.upBytes ?? 0))
        return "Traffic: \(formatBytes(total))"
    }

    private var defaultPortsValue: String {
        isWDTTManagement ? "56000,56001,9000" : "46000,0,0"
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .binary
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter.string(fromByteCount: bytes)
    }

    private func normalizedPortsInput(_ value: String) -> String {
        value
            .components(separatedBy: .newlines)
            .joined()
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: ",")
    }

    private func generateClientPassword(length: Int = 16) -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZabcdefghjkmnpqrstuvwxyz23456789")
        var bytes = [UInt8](repeating: 0, count: max(length, 12))
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            return String((0..<max(length, 12)).map { _ in
                alphabet.randomElement() ?? "A"
            })
        }
        return String(bytes.map { alphabet[Int($0) % alphabet.count] })
    }
}

private extension ISO8601DateFormatter {
    static let compactFileNameTimestamp: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withYear, .withMonth, .withDay, .withTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()
}

struct ServerManagementActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
