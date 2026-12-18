import Foundation

/// Resolves PATH and shell executables for GUI-launched macOS apps on Apple Silicon,
/// where Finder does not inherit interactive terminal PATH entries.
public enum ShellPathResolver {
    /// Builds an ordered, deduplicated PATH string combining user overrides,
    /// Apple Silicon Homebrew, common developer toolchain shims, and existing PATH.
    public static func buildEffectivePATH(
        existingPATH: String? = ProcessInfo.processInfo.environment["PATH"],
        additionalEntries: [String] = [],
        homeDirectory: String = NSHomeDirectory(),
        fileManager: FileManager = .default
    ) -> String {
        var candidates: [String] = []

        // 1. Explicit user-configured entries take highest priority.
        for raw in additionalEntries {
            let expanded = (raw as NSString).expandingTildeInPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !expanded.isEmpty {
                candidates.append(expanded)
            }
        }

        // 2. Apple Silicon Homebrew & standard local tool locations.
        let standardDeveloperDirs = [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/local/sbin",
            "\(homeDirectory)/.bun/bin",
            "\(homeDirectory)/.volta/bin",
            "\(homeDirectory)/.local/share/mise/shims",
            "\(homeDirectory)/.asdf/shims",
            "\(homeDirectory)/.pyenv/shims",
            "\(homeDirectory)/.cargo/bin",
            "\(homeDirectory)/.local/bin",
            "\(homeDirectory)/Library/pnpm",
            "\(homeDirectory)/.fnm/aliases/default/bin",
            "\(homeDirectory)/Library/Application Support/fnm/aliases/default/bin",
            "/Library/Frameworks/Python.framework/Versions/Current/bin"
        ]

        for dir in standardDeveloperDirs where directoryExists(dir, fileManager: fileManager) {
            candidates.append(dir)
        }

        // 3. Support nvm-installed Node versions if present.
        let nvmVersionsDir = "\(homeDirectory)/.nvm/versions/node"
        if let versions = try? fileManager.contentsOfDirectory(atPath: nvmVersionsDir) {
            let sorted = versions.sorted { lhs, rhs in
                lhs.compare(rhs, options: .numeric) == .orderedDescending
            }
            for version in sorted {
                let binDir = "\(nvmVersionsDir)/\(version)/bin"
                if directoryExists(binDir, fileManager: fileManager) {
                    candidates.append(binDir)
                    break
                }
            }
        }

        // 4. Existing inherited PATH entries.
        if let existingPATH {
            for part in existingPATH.split(separator: ":").map(String.init) where !part.isEmpty {
                candidates.append(part)
            }
        }

        // 5. Baseline system paths guaranteed as fallback.
        candidates.append(contentsOf: ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])

        var seen = Set<String>()
        var deduplicated: [String] = []
        for entry in candidates {
            if seen.insert(entry).inserted {
                deduplicated.append(entry)
            }
        }
        return deduplicated.joined(separator: ":")
    }

    public static func resolveShellExecutable(
        preferredShell: String,
        fileManager: FileManager = .default
    ) -> String {
        let trimmed = preferredShell.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && fileManager.isExecutableFile(atPath: trimmed) {
            return trimmed
        }
        if fileManager.isExecutableFile(atPath: "/bin/zsh") {
            return "/bin/zsh"
        }
        return "/bin/sh"
    }

    /// Merges base environment, resolved PATH, and per-project overrides without mutating sensitive secrets into logs.
    public static func buildSubprocessEnvironment(
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        additionalPathEntries: [String] = [],
        projectOverrides: [String: String] = [:],
        homeDirectory: String = NSHomeDirectory(),
        fileManager: FileManager = .default
    ) -> [String: String] {
        var env = baseEnvironment
        let effectivePATH = buildEffectivePATH(
            existingPATH: projectOverrides["PATH"] ?? baseEnvironment["PATH"],
            additionalEntries: additionalPathEntries,
            homeDirectory: homeDirectory,
            fileManager: fileManager
        )
        env["PATH"] = effectivePATH
        for (key, value) in projectOverrides {
            if key == "PATH" {
                env["PATH"] = buildEffectivePATH(
                    existingPATH: value,
                    additionalEntries: additionalPathEntries,
                    homeDirectory: homeDirectory,
                    fileManager: fileManager
                )
            } else {
                env[key] = value
            }
        }
        // Ensure color/CI tools behave cleanly while keeping output readable.
        if env["TERM"] == nil {
            env["TERM"] = "xterm-256color"
        }
        return env
    }

    private static func directoryExists(_ path: String, fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}
