import Darwin
import Foundation
import Testing
@testable import DevDockCore

@Suite("ProcessManager Lifecycle Tests")
struct ProcessManagerTests {
    private func makeTempProjectDir(name: String = "fixture project") throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("devdock-proc-\(UUID().uuidString)", isDirectory: true)
        let projectDir = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        return projectDir
    }

    @Test("Runs command in folder with spaces, applies env overrides, and prevents duplicate launches")
    @MainActor
    func startAndDuplicatePrevention() async throws {
        let projectDir = try makeTempProjectDir(name: "my dev project")
        defer { try? FileManager.default.removeItem(at: projectDir.deletingLastPathComponent()) }

        let logStore = LogStore(retentionLimit: 500)
        let manager = ProcessManager(logStore: logStore)

        let project = Project(
            name: "Echo Server",
            folderPath: projectDir.path,
            startCommand: "pwd; echo \"VAR=$TEST_CUSTOM_VAR\"; sleep 10"
        )

        let firstStart = await manager.start(
            project: project,
            environmentOverrides: ["TEST_CUSTOM_VAR": "devdock-ok"],
            settings: .default
        )
        if case .failure(let err) = firstStart {
            Issue.record("Unexpected start failure: \(err)")
        }
        #expect(manager.status(for: project.id).state == .running)

        // Duplicate start while running must be rejected
        let duplicateStart = await manager.start(
            project: project,
            environmentOverrides: [:],
            settings: .default
        )
        if case .failure(.alreadyActive(.running)) = duplicateStart {
            // expected
        } else {
            Issue.record("Expected alreadyActive(.running), got \(duplicateStart)")
        }

        // Wait briefly for stdout lines
        try await Task.sleep(for: .milliseconds(250))
        logStore.flushNow()
        let lines = logStore.buffer(for: project.id).allRetainedEntries().map(\.text)
        #expect(lines.contains { $0.contains("my dev project") })
        #expect(lines.contains("VAR=devdock-ok"))

        await manager.stop(projectID: project.id)
        #expect(manager.status(for: project.id).state == .stopped)
    }

    @Test("Reports immediate non-zero exit and launch failures")
    @MainActor
    func immediateExitAndMissingCommand() async throws {
        let projectDir = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(at: projectDir.deletingLastPathComponent()) }

        let logStore = LogStore()
        let manager = ProcessManager(logStore: logStore)

        // Missing folder failure
        let missingFolderProject = Project(
            name: "Missing Folder",
            folderPath: projectDir.path + "/does-not-exist",
            startCommand: "echo hi"
        )
        let folderResult = await manager.start(project: missingFolderProject, environmentOverrides: [:], settings: .default)
        if case .failure(.missingFolder) = folderResult {
            // expected
        } else {
            Issue.record("Expected missingFolder failure, got \(folderResult)")
        }
        #expect(manager.status(for: missingFolderProject.id).state == .failed)

        // Missing command binary (non-zero exit code 127)
        let missingBinaryProject = Project(
            name: "Missing Binary",
            folderPath: projectDir.path,
            startCommand: "devdock_nonexistent_command_xyz_123"
        )
        _ = await manager.start(project: missingBinaryProject, environmentOverrides: [:], settings: .default)

        // Wait for process exit
        for _ in 0..<30 {
            if manager.status(for: missingBinaryProject.id).state == .failed { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(manager.status(for: missingBinaryProject.id).state == .failed)
        #expect(manager.status(for: missingBinaryProject.id).lastExitCode != 0)
    }

    @Test("Stops launched command AND its spawned child processes without leaving orphans")
    @MainActor
    func stopsChildProcessesAndSupportsRestart() async throws {
        let projectDir = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(at: projectDir.deletingLastPathComponent()) }

        let pidFile = projectDir.appendingPathComponent("child.pid")
        let scriptFile = projectDir.appendingPathComponent("run.sh")
        let script = """
        #!/bin/sh
        /bin/sleep 60 &
        CHILD_PID=$!
        echo "$CHILD_PID" > "\(pidFile.path)"
        wait "$CHILD_PID"
        """
        try script.write(to: scriptFile, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptFile.path)

        let logStore = LogStore()
        let manager = ProcessManager(logStore: logStore)

        let project = Project(
            name: "Child Spawner",
            folderPath: projectDir.path,
            startCommand: "./run.sh"
        )

        let startResult = await manager.start(project: project, environmentOverrides: [:], settings: .default)
        if case .failure(let err) = startResult {
            Issue.record("Unexpected start failure: \(err)")
        }

        // Wait until child.pid is written
        var spawnedChildPID: Int32?
        for _ in 0..<40 {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               let pid = Int32(text) {
                spawnedChildPID = pid
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        let childPID = try #require(spawnedChildPID)
        #expect(Darwin.kill(childPID, 0) == 0)

        // Restart should completely stop the old child before launching replacement
        try? FileManager.default.removeItem(at: pidFile)
        let restartResult = await manager.restart(project: project, environmentOverrides: [:], settings: .default)
        if case .failure(let err) = restartResult {
            Issue.record("Unexpected restart failure: \(err)")
        }
        #expect(Darwin.kill(childPID, 0) != 0) // Old child MUST be dead

        // Wait for replacement child.pid
        var replacementPID: Int32?
        for _ in 0..<40 {
            if let text = try? String(contentsOf: pidFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               let pid = Int32(text) {
                replacementPID = pid
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        let newChildPID = try #require(replacementPID)
        #expect(newChildPID != childPID)
        #expect(Darwin.kill(newChildPID, 0) == 0)

        await manager.stopAll()
        #expect(manager.status(for: project.id).state == .stopped)
        #expect(Darwin.kill(newChildPID, 0) != 0) // Replacement child MUST also be dead
    }

    @Test("Starts real Node.js HTTP server, runs two projects concurrently, and stops cleanly")
    @MainActor
    func realNodeServerAndConcurrency() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/node")
            || FileManager.default.isExecutableFile(atPath: "/usr/local/bin/node") else {
            return
        }

        let dir1 = try makeTempProjectDir(name: "node server one")
        let dir2 = try makeTempProjectDir(name: "node server two")
        defer {
            try? FileManager.default.removeItem(at: dir1.deletingLastPathComponent())
            try? FileManager.default.removeItem(at: dir2.deletingLastPathComponent())
        }

        // Pick ephemeral high ports unlikely to collide
        let port1 = 49152 + Int.random(in: 100...900)
        let port2 = port1 + 1

        let server1JS = """
        const http = require('http');
        const server = http.createServer((req, res) => { res.writeHead(200); res.end('ok1'); });
        server.listen(\(port1), '127.0.0.1', () => { console.log('NODE1_READY'); });
        process.on('SIGTERM', () => { server.close(() => process.exit(0)); });
        """
        let server2JS = """
        const http = require('http');
        const server = http.createServer((req, res) => { res.writeHead(200); res.end('ok2'); });
        server.listen(\(port2), '127.0.0.1', () => { console.log('NODE2_READY'); });
        process.on('SIGTERM', () => { server.close(() => process.exit(0)); });
        """
        try server1JS.write(to: dir1.appendingPathComponent("server.js"), atomically: true, encoding: .utf8)
        try server2JS.write(to: dir2.appendingPathComponent("server.js"), atomically: true, encoding: .utf8)

        let logStore = LogStore()
        let manager = ProcessManager(logStore: logStore)

        let p1 = Project(
            name: "Node 1",
            folderPath: dir1.path,
            startCommand: "node server.js",
            localhostURL: "http://127.0.0.1:\(port1)",
            expectedPort: port1
        )
        let p2 = Project(
            name: "Node 2",
            folderPath: dir2.path,
            startCommand: "node server.js",
            localhostURL: "http://127.0.0.1:\(port2)",
            expectedPort: port2
        )

        let r1 = await manager.start(project: p1, environmentOverrides: [:], settings: .default)
        let r2 = await manager.start(project: p2, environmentOverrides: [:], settings: .default)
        if case .failure(let err) = r1 { Issue.record("Node 1 failed: \(err)") }
        if case .failure(let err) = r2 { Issue.record("Node 2 failed: \(err)") }

        var bothReady = false
        for _ in 0..<40 {
            if case .ready = manager.status(for: p1.id).readiness,
               case .ready = manager.status(for: p2.id).readiness {
                bothReady = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(bothReady == true)
        #expect(manager.runningProjectCount == 2)

        await manager.stopAll()
        #expect(manager.runningProjectCount == 0)
        #expect(await ReadinessChecker.isTCPPortOpen(host: "127.0.0.1", port: port1, timeoutSeconds: 0.4) == false)
        #expect(await ReadinessChecker.isTCPPortOpen(host: "127.0.0.1", port: port2, timeoutSeconds: 0.4) == false)
    }
}
