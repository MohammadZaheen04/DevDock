import Foundation

/// Per-project observable log buffer with bounded retention, pause/resume display,
/// and batched UI updates so noisy subprocesses don't saturate the main thread.
@MainActor
public final class ProjectLogBuffer: ObservableObject, Identifiable {
    public let id: UUID
    /// Lines currently visible in the UI (frozen when `isPaused` is true).
    @Published public private(set) var displayedEntries: [LogEntry] = []
    @Published public var isPaused: Bool = false {
        didSet {
            if !isPaused && oldValue {
                displayedEntries = retainedEntries
            }
        }
    }
    @Published public private(set) var totalCapturedCount: Int = 0

    private var retainedEntries: [LogEntry] = []
    private var maxRetentionLines: Int

    public init(projectID: UUID, maxRetentionLines: Int = 2000) {
        self.id = projectID
        self.maxRetentionLines = max(100, maxRetentionLines)
    }

    public func updateRetentionLimit(_ limit: Int) {
        maxRetentionLines = max(100, limit)
        trimIfNeeded()
        if !isPaused {
            displayedEntries = retainedEntries
        }
    }

    public func appendBatch(_ newEntries: [LogEntry]) {
        guard !newEntries.isEmpty else { return }
        retainedEntries.append(contentsOf: newEntries)
        totalCapturedCount += newEntries.count
        trimIfNeeded()
        if !isPaused {
            displayedEntries = retainedEntries
        }
    }

    public func clear() {
        retainedEntries.removeAll(keepingCapacity: false)
        displayedEntries.removeAll(keepingCapacity: false)
    }

    public func allRetainedEntries() -> [LogEntry] {
        retainedEntries
    }

    private func trimIfNeeded() {
        let overflow = retainedEntries.count - maxRetentionLines
        if overflow > 0 {
            retainedEntries.removeFirst(overflow)
        }
    }
}

/// Thread-safe ingestion + batched main-actor delivery for all project logs.
public final class LogStore: @unchecked Sendable {
    private let lock = NSLock()
    private var pendingByProject: [UUID: [LogEntry]] = [:]
    private var nextEntryID: UInt64 = 1
    private var flushScheduled = false
    private var retentionLimit: Int

    @MainActor
    private var buffers: [UUID: ProjectLogBuffer] = [:]

    public init(retentionLimit: Int = 2000) {
        self.retentionLimit = max(100, retentionLimit)
    }

    @MainActor
    public func buffer(for projectID: UUID) -> ProjectLogBuffer {
        if let existing = buffers[projectID] {
            return existing
        }
        let created = ProjectLogBuffer(projectID: projectID, maxRetentionLines: retentionLimit)
        buffers[projectID] = created
        return created
    }

    @MainActor
    public func updateRetentionLimit(_ limit: Int) {
        let clamped = max(100, limit)
        lock.lock()
        retentionLimit = clamped
        lock.unlock()
        for buffer in buffers.values {
            buffer.updateRetentionLimit(clamped)
        }
    }

    /// Appends a batch of lines from any thread/queue. Batches UI updates to ~65ms intervals.
    public func append(lines: [String], stream: LogStreamKind, projectID: UUID, timestamp: Date = Date()) {
        guard !lines.isEmpty else { return }

        var shouldScheduleFlush = false
        lock.lock()
        var bucket = pendingByProject[projectID, default: []]
        bucket.reserveCapacity(bucket.count + lines.count)
        for line in lines {
            let entry = LogEntry(id: nextEntryID, timestamp: timestamp, stream: stream, text: line)
            nextEntryID += 1
            bucket.append(entry)
        }
        pendingByProject[projectID] = bucket
        if !flushScheduled {
            flushScheduled = true
            shouldScheduleFlush = true
        }
        lock.unlock()

        if shouldScheduleFlush {
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(65)) { [weak self] in
                Task { @MainActor [weak self] in
                    self?.flushPendingToMainActor()
                }
            }
        }
    }

    public func appendSystem(_ message: String, projectID: UUID) {
        append(lines: [message], stream: .system, projectID: projectID)
    }

    /// Immediately flushes queued lines to the main-actor buffers (useful on process exit or in tests).
    @MainActor
    public func flushNow() {
        flushPendingToMainActor()
    }

    @MainActor
    private func flushPendingToMainActor() {
        lock.lock()
        let batch = pendingByProject
        pendingByProject.removeAll(keepingCapacity: true)
        flushScheduled = false
        lock.unlock()

        for (projectID, entries) in batch {
            buffer(for: projectID).appendBatch(entries)
        }
    }

    @MainActor
    public func clearLogs(for projectID: UUID) {
        lock.lock()
        pendingByProject.removeValue(forKey: projectID)
        lock.unlock()
        buffer(for: projectID).clear()
    }

    @MainActor
    public func exportFormattedLogs(
        for projectID: UUID,
        includeTimestamps: Bool,
        filterText: String = "",
        allowedStreams: Set<LogStreamKind> = Set(LogStreamKind.allCases),
        allRetained: Bool = true
    ) -> String {
        let buf = buffer(for: projectID)
        let source = allRetained ? buf.allRetainedEntries() : buf.displayedEntries
        let trimmedQuery = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = source.filter { entry in
            guard allowedStreams.contains(entry.stream) else { return false }
            if trimmedQuery.isEmpty { return true }
            return entry.text.localizedCaseInsensitiveContains(trimmedQuery)
        }
        return filtered.map { $0.formattedLine(includeTimestamp: includeTimestamps) }.joined(separator: "\n")
    }
}
