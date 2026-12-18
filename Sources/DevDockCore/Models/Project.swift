import Foundation

/// Represents the visual appearance preference for DevDock.
public enum AppAppearance: String, Codable, CaseIterable, Sendable, Identifiable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

/// Represents an editor selection for opening a project folder.
public enum EditorChoice: Codable, Hashable, Sendable {
    case appDefault
    case visualStudioCode
    case cursor
    case antigravity
    case xcode
    case custom(appPath: String, displayName: String, bundleIdentifier: String?)

    public var displayName: String {
        switch self {
        case .appDefault:
            return "App Default"
        case .visualStudioCode:
            return "Visual Studio Code"
        case .cursor:
            return "Cursor"
        case .antigravity:
            return "Antigravity"
        case .xcode:
            return "Xcode"
        case .custom(_, let displayName, _):
            return displayName
        }
    }

    public static var builtInPresets: [EditorChoice] {
        [.visualStudioCode, .cursor, .antigravity, .xcode]
    }
}

/// Automatic restart policy for unexpected exits (disabled by default).
public struct AutoRestartPolicy: Codable, Hashable, Sendable {
    public var isEnabled: Bool
    public var maxAttempts: Int
    public var backoffSeconds: Double

    public init(isEnabled: Bool = false, maxAttempts: Int = 3, backoffSeconds: Double = 2.0) {
        self.isEnabled = isEnabled
        self.maxAttempts = max(1, min(10, maxAttempts))
        self.backoffSeconds = max(0.5, min(30.0, backoffSeconds))
    }

    public static let disabled = AutoRestartPolicy(isEnabled: false, maxAttempts: 3, backoffSeconds: 2.0)
}

/// A single environment-variable override for a project.
/// When `isSecret` is true, `value` is kept empty on disk and persisted in macOS Keychain instead.
public struct EnvironmentVariableItem: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var key: String
    public var value: String
    public var isSecret: Bool

    public init(id: UUID = UUID(), key: String, value: String = "", isSecret: Bool = false) {
        self.id = id
        self.key = key
        self.value = value
        self.isSecret = isSecret
    }
}

/// A saved local development project configuration.
public struct Project: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var folderPath: String
    public var groupName: String?
    public var startCommand: String
    public var localhostURL: String?
    public var expectedPort: Int?
    public var environmentOverrides: [EnvironmentVariableItem]
    public var preferredEditor: EditorChoice
    public var autoRestartPolicy: AutoRestartPolicy
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        folderPath: String,
        groupName: String? = nil,
        startCommand: String,
        localhostURL: String? = nil,
        expectedPort: Int? = nil,
        environmentOverrides: [EnvironmentVariableItem] = [],
        preferredEditor: EditorChoice = .appDefault,
        autoRestartPolicy: AutoRestartPolicy = .disabled,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.folderPath = folderPath
        self.groupName = groupName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.startCommand = startCommand
        self.localhostURL = localhostURL?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.expectedPort = expectedPort
        self.environmentOverrides = environmentOverrides
        self.preferredEditor = preferredEditor
        self.autoRestartPolicy = autoRestartPolicy
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var folderURL: URL {
        URL(fileURLWithPath: folderPath, isDirectory: true)
    }

    public var resolvedLocalhostURL: URL? {
        if let raw = localhostURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            if let direct = URL(string: raw), direct.scheme != nil {
                return direct
            }
            if let prefixed = URL(string: "http://\(raw)") {
                return prefixed
            }
        }
        if let port = expectedPort, (1...65535).contains(port) {
            return URL(string: "http://localhost:\(port)")
        }
        return nil
    }

    public var effectivePort: Int? {
        if let expectedPort, (1...65535).contains(expectedPort) {
            return expectedPort
        }
        if let url = resolvedLocalhostURL, let port = url.port, (1...65535).contains(port) {
            return port
        }
        if let url = resolvedLocalhostURL {
            if url.scheme?.lowercased() == "https" { return 443 }
            if url.scheme?.lowercased() == "http" { return 80 }
        }
        return nil
    }

    public var folderExists: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folderPath, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

/// A workspace grouping multiple saved projects (e.g. LMS Frontend + LMS Backend).
public struct Workspace: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var projectIDs: [UUID]
    public var notes: String?

    public init(id: UUID = UUID(), name: String, projectIDs: [UUID] = [], notes: String? = nil) {
        self.id = id
        self.name = name
        self.projectIDs = projectIDs
        self.notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }
}

/// Global user preferences persisted alongside projects and workspaces.
public struct AppSettings: Codable, Hashable, Sendable {
    public var appearance: AppAppearance
    public var defaultEditor: EditorChoice
    public var shellPath: String
    public var additionalPathEntries: [String]
    public var logRetentionLimit: Int
    public var showMenuBarExtra: Bool
    public var readinessCheckEnabled: Bool

    public init(
        appearance: AppAppearance = .system,
        defaultEditor: EditorChoice = .visualStudioCode,
        shellPath: String = "/bin/zsh",
        additionalPathEntries: [String] = [],
        logRetentionLimit: Int = 2000,
        showMenuBarExtra: Bool = true,
        readinessCheckEnabled: Bool = true
    ) {
        self.appearance = appearance
        self.defaultEditor = defaultEditor
        self.shellPath = shellPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "/bin/zsh" : shellPath
        self.additionalPathEntries = additionalPathEntries
        self.logRetentionLimit = max(200, min(50_000, logRetentionLimit))
        self.showMenuBarExtra = showMenuBarExtra
        self.readinessCheckEnabled = readinessCheckEnabled
    }

    public static let `default` = AppSettings()
}

/// Versioned persistence container saved in Application Support.
public struct PersistedStoreData: Codable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var projects: [Project]
    public var workspaces: [Workspace]
    public var groups: [String]
    public var settings: AppSettings

    public init(
        schemaVersion: Int = PersistedStoreData.currentSchemaVersion,
        projects: [Project] = [],
        workspaces: [Workspace] = [],
        groups: [String] = [],
        settings: AppSettings = .default
    ) {
        self.schemaVersion = schemaVersion
        self.projects = projects
        self.workspaces = workspaces
        self.groups = groups
        self.settings = settings
    }
}

extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
