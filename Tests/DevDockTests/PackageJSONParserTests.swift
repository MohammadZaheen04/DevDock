import Foundation
import Testing
@testable import DevDockCore

@Suite("PackageJSONParser Tests")
struct PackageJSONParserTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("devdock-pkg-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Returns nil when package.json does not exist")
    func missingPackageJSON() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(PackageJSONParser.inspect(folderURL: dir) == nil)
    }

    @Test("Parses scripts and prioritizes packageManager field over lockfiles")
    func packageManagerFieldPrecedence() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Put both a yarn.lock and packageManager: pnpm@9.1.0; packageManager field should win
        try "".write(to: dir.appendingPathComponent("yarn.lock"), atomically: true, encoding: .utf8)

        let pkg = """
        {
          "name": "lms-frontend",
          "packageManager": "pnpm@9.1.0",
          "scripts": {
            "build": "vite build",
            "dev": "vite",
            "lint": "eslint ."
          }
        }
        """
        try pkg.write(to: dir.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)

        let inspection = try #require(PackageJSONParser.inspect(folderURL: dir))
        #expect(inspection.packageName == "lms-frontend")
        #expect(inspection.packageManager == .pnpm)
        #expect(inspection.detectionSource == .packageManagerField(rawValue: "pnpm@9.1.0"))
        #expect(inspection.scripts.first?.name == "dev")
        #expect(inspection.scripts.first?.suggestedCommand == "pnpm run dev")
        #expect(inspection.parseWarning == nil)
    }

    @Test("Detects yarn, bun, and npm from lockfiles")
    func lockfileDetection() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pkg = """
        {
          "scripts": {
            "start": "node server.js"
          }
        }
        """
        try pkg.write(to: dir.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        try "".write(to: dir.appendingPathComponent("bun.lock"), atomically: true, encoding: .utf8)

        let bunInspection = try #require(PackageJSONParser.inspect(folderURL: dir))
        #expect(bunInspection.packageManager == .bun)
        #expect(bunInspection.detectionSource == .lockfile(filename: "bun.lock"))
        #expect(bunInspection.preferredStartCommand == "bun run start")

        try FileManager.default.removeItem(at: dir.appendingPathComponent("bun.lock"))
        try "".write(to: dir.appendingPathComponent("yarn.lock"), atomically: true, encoding: .utf8)

        let yarnInspection = try #require(PackageJSONParser.inspect(folderURL: dir))
        #expect(yarnInspection.packageManager == .yarn)
        #expect(yarnInspection.preferredStartCommand == "yarn start")
    }

    @Test("Handles malformed JSON and invalid scripts type gracefully")
    func malformedPackageJSON() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        try "{ invalid".write(to: dir.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        let broken = try #require(PackageJSONParser.inspect(folderURL: dir))
        #expect(broken.scripts.isEmpty)
        #expect(broken.parseWarning != nil)

        try #"{"name":"bad-scripts","scripts":"not-an-object"}"#.write(
            to: dir.appendingPathComponent("package.json"),
            atomically: true,
            encoding: .utf8
        )
        let badScripts = try #require(PackageJSONParser.inspect(folderURL: dir))
        #expect(badScripts.packageName == "bad-scripts")
        #expect(badScripts.scripts.isEmpty)
        #expect(badScripts.parseWarning != nil)
    }
}
