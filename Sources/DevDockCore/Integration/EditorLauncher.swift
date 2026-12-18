import AppKit
import Foundation

/// Resolves and launches installed macOS code editors using NSWorkspace without
/// assuming CLI launchers or inventing unverified bundle identifiers.
public enum EditorLauncher {
    public struct ResolvedEditor: Sendable, Equatable {
        public let choice: EditorChoice
        public let appURL: URL
        public let displayName: String

        public init(choice: EditorChoice, appURL: URL, displayName: String) {
            self.choice = choice
            self.appURL = appURL
            self.displayName = displayName
        }
    }

    public enum LaunchError: Error, LocalizedError, Sendable {
        case folderUnavailable(String)
        case editorNotFound(String)
        case workspaceOpenFailed(String)

        public var errorDescription: String? {
            switch self {
            case .folderUnavailable(let path):
                return "Project folder could not be found at \(path)."
            case .editorNotFound(let name):
                return "\(name) was not found on this Mac. Choose another editor or select an application bundle manually."
            case .workspaceOpenFailed(let reason):
                return "Could not open editor: \(reason)"
            }
        }
    }

    public static func resolveEditor(
        _ choice: EditorChoice,
        defaultChoice: EditorChoice,
        fileManager: FileManager = .default
    ) -> ResolvedEditor? {
        let effective = choice == .appDefault ? defaultChoice : choice
        switch effective {
        case .appDefault:
            return resolveEditor(.visualStudioCode, defaultChoice: .visualStudioCode, fileManager: fileManager)

        case .visualStudioCode:
            return findApplication(
                choice: .visualStudioCode,
                bundleIdentifiers: ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders"],
                appBundleNames: ["Visual Studio Code.app", "Visual Studio Code - Insiders.app"],
                displayName: "Visual Studio Code",
                fileManager: fileManager
            )

        case .cursor:
            return findApplication(
                choice: .cursor,
                bundleIdentifiers: [],
                appBundleNames: ["Cursor.app"],
                displayName: "Cursor",
                fileManager: fileManager
            )

        case .antigravity:
            return findApplication(
                choice: .antigravity,
                bundleIdentifiers: ["com.google.antigravity", "com.google.antigravity-ide"],
                appBundleNames: ["Antigravity.app", "Antigravity IDE.app"],
                displayName: "Antigravity",
                fileManager: fileManager
            )

        case .xcode:
            return findApplication(
                choice: .xcode,
                bundleIdentifiers: ["com.apple.dt.Xcode"],
                appBundleNames: ["Xcode.app"],
                displayName: "Xcode",
                fileManager: fileManager
            )

        case .custom(let appPath, let displayName, let bundleIdentifier):
            if fileManager.fileExists(atPath: appPath) {
                return ResolvedEditor(
                    choice: effective,
                    appURL: URL(fileURLWithPath: appPath),
                    displayName: displayName
                )
            }
            if let bundleIdentifier,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
                return ResolvedEditor(choice: effective, appURL: url, displayName: displayName)
            }
            return nil
        }
    }

    public static func isInstalled(_ choice: EditorChoice, defaultChoice: EditorChoice = .visualStudioCode) -> Bool {
        resolveEditor(choice, defaultChoice: defaultChoice) != nil
    }

    @MainActor
    public static func openProjectFolder(
        _ project: Project,
        defaultEditor: EditorChoice
    ) async -> Result<ResolvedEditor, LaunchError> {
        guard project.folderExists else {
            return .failure(.folderUnavailable(project.folderPath))
        }

        let effective = project.preferredEditor == .appDefault ? defaultEditor : project.preferredEditor
        guard let resolved = resolveEditor(effective, defaultChoice: defaultEditor) else {
            return .failure(.editorNotFound(effective.displayName))
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = true

        do {
            _ = try await NSWorkspace.shared.open(
                [project.folderURL],
                withApplicationAt: resolved.appURL,
                configuration: config
            )
            return .success(resolved)
        } catch {
            return .failure(.workspaceOpenFailed(error.localizedDescription))
        }
    }

    /// Reads CFBundleDisplayName / CFBundleName / CFBundleIdentifier from a user-selected .app bundle.
    public static func inspectCustomApplication(at appURL: URL) -> EditorChoice {
        let bundle = Bundle(url: appURL)
        let bundleID = bundle?.bundleIdentifier
        let name = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        return .custom(appPath: appURL.path, displayName: name, bundleIdentifier: bundleID)
    }

    private static func findApplication(
        choice: EditorChoice,
        bundleIdentifiers: [String],
        appBundleNames: [String],
        displayName: String,
        fileManager: FileManager
    ) -> ResolvedEditor? {
        for bundleID in bundleIdentifiers {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return ResolvedEditor(choice: choice, appURL: url, displayName: displayName)
            }
        }

        let searchRoots = [
            "/Applications",
            "\(NSHomeDirectory())/Applications",
            "/System/Applications"
        ]
        for root in searchRoots {
            for bundleName in appBundleNames {
                let candidate = "\(root)/\(bundleName)"
                if fileManager.fileExists(atPath: candidate) {
                    return ResolvedEditor(
                        choice: choice,
                        appURL: URL(fileURLWithPath: candidate),
                        displayName: displayName
                    )
                }
            }
        }

        return nil
    }
}
