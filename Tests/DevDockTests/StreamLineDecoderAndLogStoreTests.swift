import Foundation
import Testing
@testable import DevDockCore

@Suite("StreamLineDecoder and LogStore Tests")
struct StreamLineDecoderAndLogStoreTests {
    @Test("Decodes partial lines and UTF-8 sequences split across chunks")
    func partialLinesAndSplitUTF8() {
        var decoder = StreamLineDecoder()

        // "Hello 🚀\nWorld" where the 4-byte emoji "🚀" (F0 9F 9A 80) is split across two reads
        let bytes = Array("Hello 🚀\nSecond line".utf8)
        let splitIndex = 8 // right in the middle of 🚀
        let chunk1 = Data(bytes[0..<splitIndex])
        let chunk2 = Data(bytes[splitIndex..<bytes.count])

        let lines1 = decoder.append(chunk1)
        #expect(lines1.isEmpty)

        let lines2 = decoder.append(chunk2)
        #expect(lines2 == ["Hello 🚀"])

        let flushed = decoder.finish()
        #expect(flushed == ["Second line"])
    }

    @Test("Strips ANSI CSI/OSC escape codes and handles CRLF")
    func ansiAndCRLF() {
        var decoder = StreamLineDecoder()
        let raw = "\u{1B}[32mVITE v5.4.0\u{1B}[0m ready in \u{1B}[1m142 ms\u{1B}[22m\r\n\u{1B}]8;;http://localhost:5173\u{07}Local\u{1B}]8;;\u{07}\r\n"
        let lines = decoder.append(Data(raw.utf8))
        #expect(lines == ["VITE v5.4.0 ready in 142 ms", "Local"])
    }

    @Test("Enforces bounded log retention and pauses display while still capturing")
    @MainActor
    func logRetentionAndPauseBehavior() {
        let projectID = UUID()
        let logStore = LogStore(retentionLimit: 100)
        let buffer = logStore.buffer(for: projectID)

        let initialLines = (1...120).map { "line \($0)" }
        logStore.append(lines: initialLines, stream: .stdout, projectID: projectID)
        logStore.flushNow()

        #expect(buffer.displayedEntries.count == 100)
        #expect(buffer.displayedEntries.first?.text == "line 21")
        #expect(buffer.displayedEntries.last?.text == "line 120")

        // Pause display while continuing to capture
        buffer.isPaused = true
        logStore.append(lines: ["line 121", "line 122"], stream: .stderr, projectID: projectID)
        logStore.flushNow()

        // Displayed entries stay frozen while paused
        #expect(buffer.displayedEntries.last?.text == "line 120")
        #expect(buffer.allRetainedEntries().last?.text == "line 122")

        // Resuming reveals captured lines
        buffer.isPaused = false
        #expect(buffer.displayedEntries.last?.text == "line 122")

        let exported = logStore.exportFormattedLogs(
            for: projectID,
            includeTimestamps: false,
            filterText: "line 122",
            allRetained: true
        )
        #expect(exported == "[stderr] line 122")
    }
}
