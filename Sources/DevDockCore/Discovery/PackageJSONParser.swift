import Foundation

/// Package manager detected for a JavaScript/TypeScript project folder.
public enum PackageManagerKind: String, CaseIterable, Sendable, Equatable {
    case npm
    case pnpm
    case yarn
    case bun

    public var displayName: String { rawValue }

    public func command(forScript scriptName: String) -> String {
        switch self {
        case .npm:
            return "npm run \(scriptName)"
        case .pnpm:
            return "pnpm run \(scriptName)"
        case .yarn:
            return "yarn \(scriptName)"
        case .bun:
            return "bun run \(scriptName)"
        }
    }
}

/// Source of the package manager suggestion.
public enum PackageManagerDetectionSource: Sendable, Equatable {
    case packageManagerField(rawValue: String)
    case lockfile(filename: String)
    case fallbackDefault
}

/// A parsed script from package.json along with a suggested runnable command.
public struct PackageScriptSuggestion: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public let name: String
    public let rawScript: String
    public let suggestedCommand: String

    public init(name: String, rawScript: String, suggestedCommand: String) {
        self.name = name
        self.rawScript = rawScript
        self.suggestedCommand = suggestedCommand
    }
}

/// Result of inspecting a project folder's package.json and lockfiles without executing anything.
public struct PackageJSONInspection: Sendable, Equatable {
    public let packageName: String?
    public let packageManager: PackageManagerKind
    public let detectionSource: PackageManagerDetectionSource
    public let scripts: [PackageScriptSuggestion]
    public let parseWarning: String?

    public init(
        packageName: String?,
        packageManager: PackageManagerKind,
        detectionSource: PackageManagerDetectionSource,
        scripts: [PackageScriptSuggestion],
        parseWarning: String?
    ) {
        self.packageName = packageName
        self.packageManager = packageManager
        self.detectionSource = detectionSource
        self.scripts = scripts
        self.parseWarning = parseWarning
    }

    public var preferredStartCommand: String? {
        scripts.first?.suggestedCommand
    }
}

/// Safely reads and parses package.json and lockfiles without executing any JavaScript or scripts.
public enum PackageJSONParser {
    private static let preferredScriptOrder = ["dev", "start", "serve", "preview", "develop", "watch"]

    public static func inspect(folderURL: URL, fileManager: FileManager = .default) -> PackageJSONInspection? {
        let packageJSONURL = folderURL.appendingPathComponent("package.json", isDirectory: false)
        guard fileManager.fileExists(atPath: packageJSONURL.path) else {
            return nil
        }

        let data: Data
        do {
            data = try Data(contentsOf: packageJSONURL)
        } catch {
            let (pm, source) = detectPackageManager(packageManagerField: nil, folderURL: folderURL, fileManager: fileManager)
            return PackageJSONInspection(
                packageName: nil,
                packageManager: pm,
                detectionSource: source,
                scripts: [],
                parseWarning: "Could not read package.json: \(error.localizedDescription)"
            )
        }

        guard let jsonObject = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = jsonObject as? [String: Any] else {
            let (pm, source) = detectPackageManager(packageManagerField: nil, folderURL: folderURL, fileManager: fileManager)
            return PackageJSONInspection(
                packageName: nil,
                packageManager: pm,
                detectionSource: source,
                scripts: [],
                parseWarning: "package.json is malformed or not a JSON object."
            )
        }

        let packageName = (root["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let pmField = (root["packageManager"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let (packageManager, source) = detectPackageManager(
            packageManagerField: pmField,
            folderURL: folderURL,
            fileManager: fileManager
        )

        var warning: String? = nil
        var parsedScripts: [(String, String)] = []

        if let rawScripts = root["scripts"] {
            if let dict = rawScripts as? [String: Any] {
                for (key, value) in dict {
                    if let cmd = value as? String {
                        parsedScripts.append((key, cmd))
                    }
                }
            } else {
                warning = "package.json \"scripts\" field is not an object."
            }
        }

        let sortedScripts = parsedScripts.sorted { lhs, rhs in
            let lIdx = preferredScriptOrder.firstIndex(of: lhs.0)
            let rIdx = preferredScriptOrder.firstIndex(of: rhs.0)
            switch (lIdx, rIdx) {
            case let (l?, r?):
                return l < r
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.0.localizedCaseInsensitiveCompare(rhs.0) == .orderedAscending
            }
        }

        let suggestions = sortedScripts.map { name, raw in
            PackageScriptSuggestion(
                name: name,
                rawScript: raw,
                suggestedCommand: packageManager.command(forScript: name)
            )
        }

        return PackageJSONInspection(
            packageName: packageName,
            packageManager: packageManager,
            detectionSource: source,
            scripts: suggestions,
            parseWarning: warning
        )
    }

    public static func detectPackageManager(
        packageManagerField: String?,
        folderURL: URL,
        fileManager: FileManager = .default
    ) -> (PackageManagerKind, PackageManagerDetectionSource) {
        if let raw = packageManagerField?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let lower = raw.lowercased()
            let managerName = lower.split(separator: "@", maxSplits: 1).first.map(String.init) ?? lower
            if let matched = PackageManagerKind(rawValue: managerName) {
                return (matched, .packageManagerField(rawValue: raw))
            }
        }

        let lockfiles: [(String, PackageManagerKind)] = [
            ("pnpm-lock.yaml", .pnpm),
            ("yarn.lock", .yarn),
            ("bun.lockb", .bun),
            ("bun.lock", .bun),
            ("package-lock.json", .npm),
            ("npm-shrinkwrap.json", .npm)
        ]

        for (filename, kind) in lockfiles {
            let path = folderURL.appendingPathComponent(filename, isDirectory: false).path
            if fileManager.fileExists(atPath: path) {
                return (kind, .lockfile(filename: filename))
            }
        }

        return (.npm, .fallbackDefault)
    }
}
