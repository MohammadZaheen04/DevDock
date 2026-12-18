import Foundation
import Network
import Testing
@testable import DevDockCore

@Suite("ReadinessChecker and ShellPathResolver Tests")
struct ReadinessAndPathTests {
    @Test("Builds Apple Silicon PATH with user overrides and deduplication")
    func pathResolution() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("devdock-path-\(UUID().uuidString)", isDirectory: true)
        let customBin = dir.appendingPathComponent("custom/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: customBin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let resolved = ShellPathResolver.buildEffectivePATH(
            existingPATH: "/usr/bin:/bin:/usr/bin",
            additionalEntries: [customBin.path],
            homeDirectory: dir.path
        )
        let parts = resolved.split(separator: ":").map(String.init)
        #expect(parts.first == customBin.path)
        // Deduplicated
        #expect(parts.filter { $0 == "/usr/bin" }.count == 1)
        if FileManager.default.fileExists(atPath: "/opt/homebrew/bin") {
            #expect(parts.contains("/opt/homebrew/bin"))
        }
    }

    @Test("Detects closed vs listening TCP port cleanly")
    func tcpPortProbe() async throws {
        let queue = DispatchQueue(label: "test.listener")
        let listener = try NWListener(using: .tcp, on: .any)

        let boundPort: Int = try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if let p = listener.port {
                        continuation.resume(returning: Int(p.rawValue))
                    }
                case .failed(let error):
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { conn in
                conn.start(queue: queue)
                conn.cancel()
            }
            listener.start(queue: queue)
        }

        let openWhileListening = await ReadinessChecker.isTCPPortOpen(host: "127.0.0.1", port: boundPort, timeoutSeconds: 0.75)
        #expect(openWhileListening == true)

        let project = Project(
            name: "Port Check",
            folderPath: "/tmp",
            startCommand: "echo test",
            expectedPort: boundPort
        )
        let occupied = await ReadinessChecker.checkReadiness(for: project, portWasOccupiedAtLaunch: true)
        if case .portOccupied(let port, _) = occupied {
            #expect(port == boundPort)
        } else {
            Issue.record("Expected portOccupied readiness state, got \(occupied)")
        }

        listener.cancel()
        try await Task.sleep(for: .milliseconds(100))

        let openAfterCancel = await ReadinessChecker.isTCPPortOpen(host: "127.0.0.1", port: boundPort, timeoutSeconds: 0.5)
        #expect(openAfterCancel == false)
    }
}
