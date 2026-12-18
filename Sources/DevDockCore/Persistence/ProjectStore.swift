import Foundation

/// Persists projects, groups, workspaces, and user preferences safely in Application Support.
@MainActor
public final class ProjectStore: ObservableObject {
    @Published public private(set) var projects: [Project] = []
    @Published public private(set) var workspaces: [Workspace] = []
    @Published public private(set) var explicitGroups: [String] = []
    @Published public var settings: AppSettings = .default
    @Published public private(set) var lastPersistenceWarning: String?

    public let storageFileURL: URL
    private let secretStore: SecretStoring
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(
        storageFileURL: URL? = nil,
        secretStore: SecretStoring = KeychainSecretStore(),
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        self.secretStore = secretStore
        self.storageFileURL = storageFileURL ?? Self.defaultStorageURL(fileManager: fileManager)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder

        load()
    }

    public static func defaultStorageURL(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("DevDock", isDirectory: true)
            .appendingPathComponent("config.json", isDirectory: false)
    }

    /// All distinct group names (derived from projects + explicitly added groups), sorted alphabetically.
    public var allGroupNames: [String] {
        var set = Set(explicitGroups.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
        for project in projects {
            if let g = project.groupName?.trimmingCharacters(in: .whitespacesAndNewlines), !g.isEmpty {
                set.insert(g)
            }
        }
        return set.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: - Load & Migration

    public func load() {
        lastPersistenceWarning = nil
        guard fileManager.fileExists(atPath: storageFileURL.path) else {
            projects = []
            workspaces = []
            explicitGroups = []
            settings = .default
            return
        }

        do {
            let data = try Data(contentsOf: storageFileURL)
            if data.isEmpty {
                projects = []
                workspaces = []
                explicitGroups = []
                settings = .default
                return
            }

            let decoded = try decoder.decode(PersistedStoreData.self, from: data)
            let migrated = migrateIfNeeded(decoded)
            self.projects = migrated.projects.map(redactingSecrets)
            self.workspaces = migrated.workspaces
            self.explicitGroups = migrated.groups
            self.settings = migrated.settings

            if migrated.schemaVersion != decoded.schemaVersion {
                save()
            }
        } catch {
            preserveCorruptedFile(at: storageFileURL)
            projects = []
            workspaces = []
            explicitGroups = []
            settings = .default
            lastPersistenceWarning = "Saved configuration was corrupted and backed up. Starting with a clean configuration (\(error.localizedDescription))."
        }
    }

    private func migrateIfNeeded(_ storeData: PersistedStoreData) -> PersistedStoreData {
        var updated = storeData
        if updated.schemaVersion < PersistedStoreData.currentSchemaVersion {
            updated.schemaVersion = PersistedStoreData.currentSchemaVersion
        }
        return updated
    }

    private func preserveCorruptedFile(at url: URL) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let backupURL = url.deletingLastPathComponent()
            .appendingPathComponent("config.corrupted-\(stamp).json")
        try? fileManager.copyItem(at: url, to: backupURL)
    }

    // MARK: - Save

    @discardableResult
    public func save() -> Bool {
        do {
            let directory = storageFileURL.deletingLastPathComponent()
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

            let sanitizedProjects = projects.map(redactingSecrets)
            let payload = PersistedStoreData(
                schemaVersion: PersistedStoreData.currentSchemaVersion,
                projects: sanitizedProjects,
                workspaces: workspaces,
                groups: explicitGroups,
                settings: settings
            )
            let data = try encoder.encode(payload)
            try data.write(to: storageFileURL, options: [.atomic])
            lastPersistenceWarning = nil
            return true
        } catch {
            lastPersistenceWarning = "Failed to save configuration: \(error.localizedDescription)"
            return false
        }
    }

    public func updateSettings(_ transform: (inout AppSettings) -> Void) {
        var next = settings
        transform(&next)
        settings = next
        save()
    }

    // MARK: - Project CRUD

    public func project(withID id: UUID) -> Project? {
        projects.first { $0.id == id }
    }

    public func addProject(_ project: Project) {
        var normalized = project
        normalized.updatedAt = Date()
        persistSecrets(for: normalized, previous: nil)
        projects.append(redactingSecrets(normalized))
        save()
    }

    public func updateProject(_ project: Project) {
        guard let index = projects.firstIndex(where: { $0.id == project.id }) else {
            addProject(project)
            return
        }
        let previous = projects[index]
        var normalized = project
        normalized.updatedAt = Date()
        persistSecrets(for: normalized, previous: previous)
        projects[index] = redactingSecrets(normalized)
        save()
    }

    @discardableResult
    public func duplicateProject(_ project: Project) -> Project {
        var copy = project
        copy.id = UUID()
        copy.name = uniqueCopyName(basedOn: project.name)
        copy.createdAt = Date()
        copy.updatedAt = Date()

        // Hydrate secrets from original project so duplicate receives its own Keychain entries.
        var hydratedOverrides: [EnvironmentVariableItem] = []
        for item in project.environmentOverrides {
            if item.isSecret {
                let existingSecret = (try? secretStore.getSecret(projectID: project.id, key: item.key)) ?? item.value
                hydratedOverrides.append(EnvironmentVariableItem(key: item.key, value: existingSecret, isSecret: true))
            } else {
                hydratedOverrides.append(EnvironmentVariableItem(key: item.key, value: item.value, isSecret: false))
            }
        }
        copy.environmentOverrides = hydratedOverrides
        addProject(copy)
        return redactingSecrets(copy)
    }

    /// Removes a project configuration only; never deletes project files on disk.
    public func deleteProject(id: UUID) {
        if let existing = project(withID: id) {
            let secretKeys = existing.environmentOverrides.filter(\.isSecret).map(\.key)
            secretStore.deleteAllSecrets(for: id, keys: secretKeys)
        }
        projects.removeAll { $0.id == id }
        for idx in workspaces.indices {
            workspaces[idx].projectIDs.removeAll { $0 == id }
        }
        save()
    }

    public func relocateProjectFolder(id: UUID, newFolderURL: URL) {
        guard let idx = projects.firstIndex(where: { $0.id == id }) else { return }
        projects[idx].folderPath = newFolderURL.path
        projects[idx].updatedAt = Date()
        save()
    }

    // MARK: - Groups

    public func addGroup(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !explicitGroups.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            explicitGroups.append(trimmed)
            save()
        }
    }

    // MARK: - Workspaces

    public func workspace(withID id: UUID) -> Workspace? {
        workspaces.first { $0.id == id }
    }

    public func addWorkspace(_ workspace: Workspace) {
        workspaces.append(workspace)
        save()
    }

    public func updateWorkspace(_ workspace: Workspace) {
        if let idx = workspaces.firstIndex(where: { $0.id == workspace.id }) {
            workspaces[idx] = workspace
        } else {
            workspaces.append(workspace)
        }
        save()
    }

    public func deleteWorkspace(id: UUID) {
        workspaces.removeAll { $0.id == id }
        save()
    }

    public func projects(in workspace: Workspace) -> [Project] {
        workspace.projectIDs.compactMap { project(withID: $0) }
    }

    // MARK: - Secret Hydration & Environment Resolution

    /// Returns a copy of `environmentOverrides` with secret values loaded from Keychain (for editing UI only).
    public func editableEnvironmentOverrides(for project: Project) -> [EnvironmentVariableItem] {
        project.environmentOverrides.map { item in
            guard item.isSecret else { return item }
            let secretVal = (try? secretStore.getSecret(projectID: project.id, key: item.key)) ?? item.value
            return EnvironmentVariableItem(id: item.id, key: item.key, value: secretVal, isSecret: true)
        }
    }

    /// Resolves key-value environment overrides including Keychain secrets for subprocess launch.
    /// Never log the returned dictionary.
    public func resolvedEnvironmentOverrides(for project: Project) -> [String: String] {
        var env: [String: String] = [:]
        for item in project.environmentOverrides {
            let trimmedKey = item.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else { continue }
            if item.isSecret {
                if let secretVal = try? secretStore.getSecret(projectID: project.id, key: trimmedKey) {
                    env[trimmedKey] = secretVal
                } else if !item.value.isEmpty {
                    env[trimmedKey] = item.value
                }
            } else {
                env[trimmedKey] = item.value
            }
        }
        return env
    }

    private func persistSecrets(for project: Project, previous: Project?) {
        let newSecretKeys = Set(project.environmentOverrides.filter(\.isSecret).map {
            $0.key.trimmingCharacters(in: .whitespacesAndNewlines)
        })
        if let previous {
            for oldItem in previous.environmentOverrides where oldItem.isSecret {
                let oldKey = oldItem.key.trimmingCharacters(in: .whitespacesAndNewlines)
                if !newSecretKeys.contains(oldKey) {
                    try? secretStore.deleteSecret(projectID: project.id, key: oldKey)
                }
            }
        }

        for item in project.environmentOverrides {
            let key = item.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            if item.isSecret {
                if !item.value.isEmpty {
                    do {
                        try secretStore.setSecret(item.value, projectID: project.id, key: key)
                    } catch {
                        lastPersistenceWarning = "Could not store secret '\(key)' in Keychain: \(error.localizedDescription)"
                    }
                }
            } else {
                try? secretStore.deleteSecret(projectID: project.id, key: key)
            }
        }
    }

    private func redactingSecrets(_ project: Project) -> Project {
        var copy = project
        copy.environmentOverrides = project.environmentOverrides.map { item in
            guard item.isSecret else { return item }
            return EnvironmentVariableItem(id: item.id, key: item.key, value: "", isSecret: true)
        }
        return copy
    }

    private func uniqueCopyName(basedOn name: String) -> String {
        let base = "\(name) Copy"
        if !projects.contains(where: { $0.name == base }) {
            return base
        }
        var n = 2
        while projects.contains(where: { $0.name == "\(base) \(n)" }) {
            n += 1
        }
        return "\(base) \(n)"
    }
}
