import SwiftUI
import Security
import UIKit

struct PocketBaseCredentials: Codable, Equatable {
    var server: String
    var identity: String
    var password: String
}

enum PocketBaseKeychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.guangong.mmex.pocketbase",
        kSecAttrAccount as String: "credentials"
    ]

    static func load() throws -> PocketBaseCredentials? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data else {
            throw PocketBaseSettingsError.invalidKeychainData
        }
        return try JSONDecoder().decode(PocketBaseCredentials.self, from: data)
    }

    static func save(_ credentials: PocketBaseCredentials) throws {
        let data = try JSONEncoder().encode(credentials)
        let status = SecItemUpdate(query as CFDictionary, [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ] as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            try check(SecItemAdd(attributes as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private static func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

enum PocketBaseSettingsError: LocalizedError {
    case invalidKeychainData
    case invalidSettings
    case unsavedSettings
    case noPersistentDatabase
    case databaseChangedDuringReload
    case reloadFailed
    case missingConflictChoice

    var errorDescription: String? {
        switch self {
        case .invalidKeychainData: return String(localized: "Invalid PocketBase credentials in Keychain.")
        case .invalidSettings: return String(localized: "Enter a valid server URL, username and password.")
        case .unsavedSettings: return String(localized: "Save the current PocketBase settings before synchronizing.")
        case .noPersistentDatabase: return String(localized: "Open a saved database before synchronizing.")
        case .databaseChangedDuringReload: return String(localized: "The active database changed during synchronization. The report refers to the previous database.")
        case .reloadFailed: return String(localized: "Synchronization finished, but some data could not be reloaded. Reopen the database to refresh it.")
        case .missingConflictChoice: return String(localized: "Choose an option for each conflict before syncing.")
        }
    }
}

struct PocketBaseView: View {
    @EnvironmentObject private var vm: ViewModel
    @EnvironmentObject private var pref: Preference
    @State private var server = ""
    @State private var identity = ""
    @State private var password = ""
    @State private var message: String?
    @State private var showError = false
    @State private var status: LocalizedStringKey?
    @State private var showConfirmation = false
    @State private var pendingCredentials: PocketBaseCredentials?
    @State private var pendingResolutions: [PocketBaseConflictResolution] = []
    @State private var conflictChoices: [String: PocketBaseConflictChoice] = [:]

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("PocketBase Sync")
                        .font(.headline)
                    Text("BETA")
                        .font(.caption2)
                        .fontWeight(.bold)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.15))
                        .foregroundColor(.orange)
                        .clipShape(Capsule())
                }
                Text("Sync your database with a PocketBase server to access it across devices.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            Section {
                TextField("Server URL", text: $server)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Email or username", text: $identity)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Password", text: $password)
                Button("Save Settings", action: save)
                Button("Remove Settings", role: .destructive, action: remove)
            } header: {
                Text("Connection")
            } footer: {
                Text("Credentials are stored in Keychain on this device. Use HTTPS to protect them in transit.")
            }
            Section {
                Button("Synchronize Now") { prepareSync() }
                    .disabled(vm.pocketBaseSyncInProgress || !vm.isDatabaseConnected)
            } header: {
                Text("Synchronization")
            } footer: {
                Text("Experimental: not all MMEX data is synchronized. Back up your database and stop other clients before syncing.")
            }
            if let error = vm.pocketBaseSyncError {
                Section("Synchronization Error") {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                    Button("Copy Error") { copy(error) }
                }
            }
            if let report = vm.pocketBaseSyncReport {
                Section("Synchronization Report") {
                    LabeledContent("Created on server", value: "\(report.createdOnServer)")
                    LabeledContent("Updated on server", value: "\(report.updatedOnServer)")
                    LabeledContent("Inserted locally", value: "\(report.insertedLocally)")
                    LabeledContent("Updated locally", value: "\(report.updatedLocally)")
                    if report.blockingConflicts > 0 || report.unsupportedDeletions > 0 {
                        Text("Synchronization stopped before writing because some changes require review.")
                            .foregroundStyle(.orange)
                    } else if vm.pocketBaseSyncError == nil &&
                                (report.protectedTransactions > 0 || report.protectedSplitTransactions > 0 || report.skippedRecords > 0) {
                        Text("Some records were skipped; other eligible records were synchronized.")
                            .foregroundStyle(.orange)
                    }
                    if !report.reviewConflicts.isEmpty {
                        Section("Review Conflicts") {
                            Text("Choosing a version replaces the entire record on the other side. Skipped records and their dependents remain unsynchronized.")
                                .font(.footnote)
                            ForEach(report.reviewConflicts) { conflict in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text(conflict.collection)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text("#\(conflict.businessId)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if !conflict.displayName.isEmpty {
                                            Text(conflict.displayName)
                                                .font(.subheadline)
                                                .fontWeight(.medium)
                                        }
                                    }
                                    DisclosureGroup("Local version") {
                                        Text(prettySnapshot(conflict.localSnapshot))
                                            .font(.system(.caption, design: .monospaced))
                                            .textSelection(.enabled)
                                    }
                                    DisclosureGroup("Server version") {
                                        Text(prettySnapshot(conflict.remoteSnapshot))
                                            .font(.system(.caption, design: .monospaced))
                                            .textSelection(.enabled)
                                    }
                                    Picker("Resolution", selection: Binding(
                                        get: { conflictChoices[conflict.id] },
                                        set: { conflictChoices[conflict.id] = $0 }
                                    )) {
                                        Text("Choose an option").tag(PocketBaseConflictChoice?.none)
                                        Text("Use Local").tag(PocketBaseConflictChoice?.some(.local))
                                        Text("Use Server").tag(PocketBaseConflictChoice?.some(.remote))
                                        Text("Skip").tag(PocketBaseConflictChoice?.some(.skip))
                                    }
                                }
                            }
                            Button("Apply Choices and Sync") { prepareSync(resolving: true) }
                                .disabled(report.reviewConflicts.contains { conflictChoices[$0.id] == nil })
                            
                            Menu("Batch Apply") {
                                Button("Use Server for All") {
                                    for conflict in report.reviewConflicts {
                                        conflictChoices[conflict.id] = .remote
                                    }
                                }
                                Button("Use Local for All") {
                                    for conflict in report.reviewConflicts {
                                        conflictChoices[conflict.id] = .local
                                    }
                                }
                                Button("Skip All") {
                                    for conflict in report.reviewConflicts {
                                        conflictChoices[conflict.id] = .skip
                                    }
                                }
                            }
                        }
                    }
                    if report.mayHaveUnconfirmedServerWrite {
                        Text("A server write may have succeeded. Review the server before retrying.")
                            .foregroundStyle(.red)
                    }
                    ForEach(Array(report.issues.enumerated()), id: \.offset) { _, issue in
                        VStack(alignment: .leading) {
                            Text([issue.collection, issue.businessId].compactMap { $0 }.joined(separator: " #"))
                                .font(.caption)
                            Text(issue.message)
                        }
                        .textSelection(.enabled)
                    }
                    VStack(alignment: .leading) {
                        Text("Not synchronized")
                        Text(report.unsupportedCollections.joined(separator: ", "))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Button("Copy Report") { copy(reportText(report)) }
                }
            }
            if let status {
                Text(status)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("PocketBase")
        .onChange(of: server) { _, _ in status = nil }
        .onChange(of: identity) { _, _ in status = nil }
        .onChange(of: password) { _, _ in status = nil }
        .task { load() }
        .alert("PocketBase", isPresented: $showError) {
            Button("OK", role: .cancel) {}
            Button("Copy Error") {
                if let message { copy(message) }
            }
        } message: {
            Text(message ?? "")
        }
        .confirmationDialog("Synchronize with PocketBase?", isPresented: $showConfirmation, titleVisibility: .visible) {
            Button("Synchronize Now") {
                guard let credentials = pendingCredentials else { return }
                let resolutions = pendingResolutions
                pendingCredentials = nil
                pendingResolutions = []
                conflictChoices = [:]
                Task { await vm.synchronizePocketBase(credentials, preference: pref, resolutions: resolutions) }
            }
            Button("Cancel", role: .cancel) { pendingCredentials = nil; pendingResolutions = [] }
        } message: {
            if pendingResolutions.isEmpty {
                Text("Back up your database and stop all other clients. Some data and deletions are not synchronized.")
            } else {
                Text("Selected versions will replace records on the other side. Back up your database and stop all other clients.")
            }
        }
        .sheet(isPresented: $vm.pocketBaseSyncInProgress) {
            VStack(spacing: 20) {
                Text("Synchronizing with PocketBase").font(.headline)
                progressDetails
                Text("Please keep the app open until synchronization finishes.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(32)
            .presentationDetents([.medium])
            .interactiveDismissDisabled()
        }
    }

    private var progressDetails: some View {
        VStack(spacing: 6) {
            switch vm.pocketBaseSyncProgress.stage {
            case .preparing: Text("Preparing local database")
            case .authenticating: Text("Connecting and checking schema")
            case .readingServer: Text("Reading server data")
            case .checking: Text("Checking references and changes")
            case .creatingServer: Text("Creating server records")
            case .updatingServer: Text("Updating server records")
            case .importing: Text("Processing local records (not yet committed)")
            case .reloading: Text("Reloading app data")
            }
            if let collection = vm.pocketBaseSyncProgress.collection {
                Text(collection).font(.caption).textSelection(.enabled)
            }
            if let completed = vm.pocketBaseSyncProgress.tablesCompleted,
               let count = vm.pocketBaseSyncProgress.tableCount {
                ProgressView(value: Double(completed), total: Double(max(count, 1))) {
                    Text("Tables completed: \(completed) / \(count)").font(.caption)
                }
            }
            if let completed = vm.pocketBaseSyncProgress.completed,
               let total = vm.pocketBaseSyncProgress.total {
                ProgressView(value: Double(total == 0 ? 1 : completed), total: Double(max(total, 1))) {
                    Text("Records processed: \(completed) / \(total)").font(.caption)
                }
            }
            if vm.pocketBaseSyncProgress.tableCount == nil && vm.pocketBaseSyncProgress.total == nil {
                ProgressView()
            }
        }
        .progressViewStyle(.linear)
        .foregroundStyle(.secondary)
    }

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
        status = "Copied."
    }

    private func reportText(_ report: PocketBaseSyncReport) -> String {
        var lines: [String] = []
        if let error = vm.pocketBaseSyncError { lines.append(error) }
        lines += [
            "\(String(localized: "Created on server")): \(report.createdOnServer)",
            "\(String(localized: "Updated on server")): \(report.updatedOnServer)",
            "\(String(localized: "Inserted locally")): \(report.insertedLocally)",
            "\(String(localized: "Updated locally")): \(report.updatedLocally)"
        ]
        if report.mayHaveUnconfirmedServerWrite {
            lines.append(String(localized: "A server write may have succeeded. Review the server before retrying."))
        }
        lines += report.issues.map { issue in
            "\([issue.collection, issue.businessId].compactMap { $0 }.joined(separator: " #")): \(issue.message)"
        }
        lines.append("\(String(localized: "Not synchronized")): \(report.unsupportedCollections.joined(separator: ", "))")
        return lines.joined(separator: "\n")
    }

    private func prettySnapshot(_ snapshot: String) -> String {
        guard let data = snapshot.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
              let result = String(data: pretty, encoding: .utf8) else { return snapshot }
        return result
    }

    private func prepareSync(resolving: Bool = false) {
        do {
            guard vm.db != nil, vm.databaseURL != nil else { throw PocketBaseSettingsError.noPersistentDatabase }
            let current = PocketBaseCredentials(
                server: server.trimmingCharacters(in: .whitespacesAndNewlines),
                identity: identity.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password
            )
            guard let saved = try PocketBaseKeychain.load(), saved == current else {
                throw PocketBaseSettingsError.unsavedSettings
            }
            if resolving {
                guard let conflicts = vm.pocketBaseSyncReport?.reviewConflicts, !conflicts.isEmpty,
                      conflicts.allSatisfy({ conflictChoices[$0.id] != nil }) else {
                    throw PocketBaseSettingsError.missingConflictChoice
                }
                pendingResolutions = conflicts.compactMap { conflict in
                    conflictChoices[conflict.id].map { .init(conflict: conflict, choice: $0) }
                }
            } else {
                pendingResolutions = []
            }
            pendingCredentials = saved
            showConfirmation = true
        } catch {
            show(error)
        }
    }

    private func load() {
        do {
            if let credentials = try PocketBaseKeychain.load() {
                server = credentials.server
                identity = credentials.identity
                password = credentials.password
            }

        } catch {
            show(error)
        }
    }

    private func save() {
        do {
            let trimmedServer = server.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedIdentity = identity.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URLComponents(string: trimmedServer),
                  ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                  !trimmedIdentity.isEmpty, !password.isEmpty else {
                throw PocketBaseSettingsError.invalidSettings
            }
            try PocketBaseKeychain.save(.init(server: trimmedServer, identity: trimmedIdentity, password: password))
            server = trimmedServer
            identity = trimmedIdentity
            status = "Settings saved."
        } catch {
            show(error)
        }
    }

    private func remove() {
        do {
            try PocketBaseKeychain.delete()
            server = ""
            identity = ""
            password = ""
            status = "Settings removed."
        } catch {
            show(error)
        }
    }

    private func show(_ error: Error) {
        status = nil
        message = error.localizedDescription
        showError = true
    }
}

extension ViewModel {
    func synchronizePocketBase(_ credentials: PocketBaseCredentials, preference: Preference,
                               resolutions: [PocketBaseConflictResolution] = []) async {
        guard !pocketBaseSyncInProgress else {
            pocketBaseSyncError = PocketBaseSyncError.alreadyRunning.localizedDescription
            return
        }
        guard let db, let sessionGuard = pocketBaseSyncSessionGuard, databaseURL != nil else {
            pocketBaseSyncError = PocketBaseSettingsError.noPersistentDatabase.localizedDescription
            return
        }
        let sessionID = databaseSessionID
        pocketBaseSyncProgress = .init(stage: .preparing)
        pocketBaseSyncInProgress = true
        pocketBaseSyncReport = nil
        pocketBaseSyncError = nil
        defer { pocketBaseSyncInProgress = false }
        do {
            let service = try PocketBaseSyncService(db: db, credentials: credentials,
                                                    databaseSessionID: sessionID, sessionGuard: sessionGuard,
                                                    onProgress: { [weak self] progress in
                                                        self?.pocketBaseSyncProgress = progress
                                                    })
            let report = try await service.synchronize(resolutions: resolutions)
            pocketBaseSyncReport = report
            guard databaseSessionID == sessionID else { throw PocketBaseSettingsError.databaseChangedDuringReload }
            if report.insertedLocally > 0 || report.updatedLocally > 0 {
                pocketBaseSyncProgress = .init(stage: .reloading)
                invalidateLoadedData()
                await loadAllList(preference)
                guard databaseSessionID == sessionID else { throw PocketBaseSettingsError.databaseChangedDuringReload }
                await loadManageList(preference)
                guard databaseSessionID == sessionID else { throw PocketBaseSettingsError.databaseChangedDuringReload }
                notifyDataReloaded()
                if hasDataReloadErrors { pocketBaseSyncError = PocketBaseSettingsError.reloadFailed.localizedDescription }
            }
        } catch {
            if let report = (error as? PocketBaseSyncError)?.partialReport { pocketBaseSyncReport = report }
            pocketBaseSyncError = error.localizedDescription
        }
    }
}
