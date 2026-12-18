import Foundation
import Testing
@testable import DevDockCore

@Suite("ProjectStore Persistence Tests")
struct ProjectStoreTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("devdock-store-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Handles missing config file cleanly")
    @MainActor
    func missingConfigInitializesEmpty() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.json")
        let store = ProjectStore(storageFileURL: configURL, secretStore: InMemorySecretStore())

        #expect(store.projects.isEmpty)
        #expect(store.workspaces.isEmpty)
        #expect(store.lastPersistenceWarning == nil)
    }

    @Test("Saves and reloads projects, groups, workspaces, and redacts secrets from JSON")
    @MainActor
    func saveReloadAndSecretRedaction() throws {
        let dir = try makeTempDir()
        let projectFolder = dir.appendingPathComponent("My App With Spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: projectFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.json")
        let secrets = InMemorySecretStore()
        let store = ProjectStore(storageFileURL: configURL, secretStore: secrets)

        let project = Project(
            name: "LMS Frontend",
            folderPath: projectFolder.path,
            groupName: "LMS",
            startCommand: "npm run dev",
            localhostURL: "http://localhost:5173",
            expectedPort: 5173,
            environmentOverrides: [
                EnvironmentVariableItem(key: "PORT", value: "5173", isSecret: false),
                EnvironmentVariableItem(key: "API_TOKEN", value: "super-secret-token-123", isSecret: true)
            ],
            preferredEditor: .visualStudioCode,
            autoRestartPolicy: .disabled
        )
        store.addProject(project)

        let workspace = Workspace(name: "LMS Stack", projectIDs: [project.id], notes: "Frontend + Backend")
        store.addWorkspace(workspace)

        // Verify JSON on disk does NOT contain the secret value and includes schemaVersion
        let rawJSON = try String(contentsOf: configURL, encoding: .utf8)
        #expect(!rawJSON.contains("super-secret-token-123"))
        #expect(rawJSON.contains("\"schemaVersion\" : 1"))

        // Reload in a fresh store using the same SecretStore
        let reloaded = ProjectStore(storageFileURL: configURL, secretStore: secrets)
        #expect(reloaded.projects.count == 1)
        #expect(reloaded.workspaces.count == 1)
        #expect(reloaded.allGroupNames == ["LMS"])

        let loadedProject = try #require(reloaded.projects.first)
        #expect(loadedProject.name == "LMS Frontend")
        #expect(loadedProject.expectedPort == 5173)

        let resolvedEnv = reloaded.resolvedEnvironmentOverrides(for: loadedProject)
        #expect(resolvedEnv["PORT"] == "5173")
        #expect(resolvedEnv["API_TOKEN"] == "super-secret-token-123")

        // Duplicating copies secret to new project ID; deleting removes config ONLY (never source files)
        let copy = reloaded.duplicateProject(loadedProject)
        #expect(copy.id != loadedProject.id)
        #expect(reloaded.resolvedEnvironmentOverrides(for: copy)["API_TOKEN"] == "super-secret-token-123")

        reloaded.deleteProject(id: loadedProject.id)
        #expect(FileManager.default.fileExists(atPath: projectFolder.path))
        #expect(reloaded.projects.count == 1)
        #expect(reloaded.workspaces.first?.projectIDs.contains(loadedProject.id) == false)
    }

    @Test("Handles malformed JSON without crashing and backs up corrupted file")
    @MainActor
    func malformedJSONRecovery() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let configURL = dir.appendingPathComponent("config.json")
        try "{ not valid json !!!".write(to: configURL, atomically: true, encoding: .utf8)

        let store = ProjectStore(storageFileURL: configURL, secretStore: InMemorySecretStore())
        #expect(store.projects.isEmpty)
        #expect(store.lastPersistenceWarning != nil)

        let contents = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(contents.contains { $0.hasPrefix("config.corrupted-") })
    }
}
