import Darwin
import Foundation

/// Dedicated process-management layer separate from UI views.
/// Uses Foundation.Process + Pipe, dedicated process groups via job-control wrapper,
/// and Darwin libproc descendant tracking for reliable graceful + bounded escalated shutdown.
@MainActor
public final class ProcessManager: ObservableObject {
    @Published public private(set) var statuses: [UUID: ProjectRuntimeStatus] = [:]

    private let logStore: LogStore
    private var activeRuns: [UUID: ManagedRun] = [:]
    private var stopTasks: [UUID: Task<Void, Never>] = [:]
    private var readinessTasks: [UUID: Task<Void, Never>] = [:]
    private var autoRestartTasks: [UUID: Task<Void, Never>] = [:]
    private var readinessEnabled: Bool = true

    private let gracefulShutdownTimeoutSeconds: Double = 3.0

    public init(logStore: LogStore) {
        self.logStore = logStore
    }

    public func setReadinessCheckingEnabled(_ enabled: Bool) {
        readinessEnabled = enabled
        if !enabled {
            for task in readinessTasks.values {
                task.cancel()
            }
            readinessTasks.removeAll()
        }
    }

    public func status(for projectID: UUID) -> ProjectRuntimeStatus {
        statuses[projectID] ?? .stopped
    }

    public var runningProjectCount: Int {
        statuses.values.filter { $0.state == .running || $0.state == .starting }.count
    }

    public var hasActiveProcesses: Bool {
        statuses.values.contains { $0.state.isActive }
    }

    public func activeProjectIDs() -> [UUID] {
        statuses.compactMap { id, status in
            status.state.isActive ? id : nil
        }
    }

    // MARK: - Start / Stop / Restart

    @discardableResult
    public func start(
        project: Project,
        environmentOverrides: [String: String],
        settings: AppSettings
    ) async -> Result<Void, ProcessLaunchError> {
        let projectID = project.id
        autoRestartTasks[projectID]?.cancel()
        autoRestartTasks[projectID] = nil

        let currentState = status(for: projectID).state
        if currentState == .starting || currentState == .running || currentState == .stopping {
            return .failure(.alreadyActive(currentState))
        }

        let trimmedCommand = project.startCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCommand.isEmpty else {
            let err = ProcessLaunchError.emptyCommand
            setFailedStatus(projectID: projectID, message: err.localizedDescription, exitCode: nil)
            logStore.appendSystem(err.localizedDescription, projectID: projectID)
            return .failure(err)
        }

        guard project.folderExists else {
            let err = ProcessLaunchError.missingFolder(project.folderPath)
            setFailedStatus(projectID: projectID, message: err.localizedDescription, exitCode: nil)
            logStore.appendSystem(err.localizedDescription, projectID: projectID)
            return .failure(err)
        }

        let prevAttempt = statuses[projectID]?.autoRestartAttempt ?? 0
        statuses[projectID] = ProjectRuntimeStatus(
            state: .starting,
            pid: nil,
            processGroupID: nil,
            startedAt: nil,
            lastExitCode: nil,
            failureMessage: nil,
            autoRestartAttempt: prevAttempt,
            readiness: project.effectivePort != nil || project.resolvedLocalhostURL != nil ? .checking : .unconfigured
        )

        // Bounded non-destructive check to warn if the configured port is already occupied.
        var portOccupiedBeforeLaunch = false
        if let port = project.effectivePort {
            let open = await ReadinessChecker.isTCPPortOpen(host: "127.0.0.1", port: port, timeoutSeconds: 0.35)
            // Re-verify state wasn't cancelled while checking port.
            if status(for: projectID).state != .starting {
                return .failure(.cancelledDuringStartup)
            }
            if open {
                portOccupiedBeforeLaunch = true
                logStore.appendSystem(
                    "Warning: Port \(port) is already accepting connections. DevDock will not terminate the existing process.",
                    projectID: projectID
                )
            }
        }

        let shellExecutable = ShellPathResolver.resolveShellExecutable(preferredShell: settings.shellPath)
        let subprocessEnv = ShellPathResolver.buildSubprocessEnvironment(
            additionalPathEntries: settings.additionalPathEntries,
            projectOverrides: environmentOverrides
        )

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.currentDirectoryURL = project.folderURL
        process.environment = subprocessEnv
        process.standardInput = FileHandle.nullDevice

        // Launch user command inside a dedicated process group via job control (`set -m` / `set +m`),
        // passing the user command and shell as positional parameters ($1 and $2) without string interpolation.
        let wrapperScript = """
        set -m
        "$2" -c "$1" &
        child=$!
        set +m
        trap 'kill -TERM -"$child" 2>/dev/null; wait "$child" 2>/dev/null' TERM INT
        wait "$child"
        exit $?
        """
        process.arguments = ["-c", wrapperScript, "_", trimmedCommand, shellExecutable]

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let run = ManagedRun(
            project: project,
            environmentOverrides: environmentOverrides,
            settings: settings,
            process: process,
            stdoutPipe: stdoutPipe,
            stderrPipe: stderrPipe,
            portOccupiedAtLaunch: portOccupiedBeforeLaunch
        )
        activeRuns[projectID] = run

        logStore.appendSystem("Starting in \(project.folderPath): \(trimmedCommand)", projectID: projectID)

        attachStreamReaders(for: run)

        process.terminationHandler = { [weak self] terminatedProcess in
            let exitCode = terminatedProcess.terminationStatus
            let reason = terminatedProcess.terminationReason
            Task { @MainActor [weak self] in
                self?.handleProcessTermination(
                    projectID: projectID,
                    run: run,
                    exitCode: exitCode,
                    reason: reason
                )
            }
        }

        do {
            try process.run()
        } catch {
            cleanupPipes(for: run)
            activeRuns.removeValue(forKey: projectID)
            let msg = "Failed to launch process: \(error.localizedDescription)"
            setFailedStatus(projectID: projectID, message: msg, exitCode: nil)
            logStore.appendSystem(msg, projectID: projectID)
            return .failure(.spawnFailed(error.localizedDescription))
        }

        let wrapperPID = process.processIdentifier
        run.wrapperPID = wrapperPID

        // Poll briefly off the main actor to discover the child process group ID.
        Task { @MainActor [weak self, weak run] in
            try? await Task.sleep(for: .milliseconds(80))
            guard let run else { return }
            let pgid = await Task.detached(priority: .utility) {
                let descendants = ProcessTreeInspector.descendantPIDs(of: wrapperPID)
                return descendants.first.flatMap { ProcessTreeInspector.processGroupID(of: $0) }
            }.value
            run.discoveredChildPGID = pgid
            if var current = self?.statuses[projectID], current.state == .running {
                current.processGroupID = pgid
                self?.statuses[projectID] = current
            }
        }

        let initialReadiness: ReadinessState
        if portOccupiedBeforeLaunch, let port = project.effectivePort {
            initialReadiness = .portOccupied(
                port: port,
                detail: "Port \(port) was already occupied before DevDock launched this project."
            )
        } else if project.effectivePort != nil || project.resolvedLocalhostURL != nil {
            initialReadiness = .waiting(detail: "Process running — checking server readiness…")
        } else {
            initialReadiness = .unconfigured
        }

        statuses[projectID] = ProjectRuntimeStatus(
            state: .running,
            pid: wrapperPID,
            processGroupID: run.discoveredChildPGID,
            startedAt: Date(),
            lastExitCode: nil,
            failureMessage: nil,
            autoRestartAttempt: prevAttempt,
            readiness: initialReadiness
        )

        startReadinessPolling(for: project, run: run)
        return .success(())
    }

    public func stop(projectID: UUID) async {
        autoRestartTasks[projectID]?.cancel()
        autoRestartTasks[projectID] = nil

        if let existingStop = stopTasks[projectID] {
            await existingStop.value
            return
        }

        guard let run = activeRuns[projectID] else {
            if let current = statuses[projectID], current.state.isActive {
                statuses[projectID] = ProjectRuntimeStatus(state: .stopped, lastExitCode: current.lastExitCode)
            }
            return
        }

        let stopTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performStop(projectID: projectID, run: run)
        }
        stopTasks[projectID] = stopTask
        await stopTask.value
        stopTasks.removeValue(forKey: projectID)
    }

    @discardableResult
    public func restart(
        project: Project,
        environmentOverrides: [String: String],
        settings: AppSettings
    ) async -> Result<Void, ProcessLaunchError> {
        await stop(projectID: project.id)
        if var s = statuses[project.id] {
            s.autoRestartAttempt = 0
            statuses[project.id] = s
        }
        return await start(project: project, environmentOverrides: environmentOverrides, settings: settings)
    }

    /// Stops all currently active projects concurrently and waits for shutdown completion.
    public func stopAll() async {
        for task in autoRestartTasks.values {
            task.cancel()
        }
        autoRestartTasks.removeAll()

        let ids = activeProjectIDs()
        await withTaskGroup(of: Void.self) { group in
            for id in ids {
                group.addTask { [weak self] in
                    await self?.stop(projectID: id)
                }
            }
        }
    }

    // MARK: - Shutdown Mechanics

    private func performStop(projectID: UUID, run: ManagedRun) async {
        run.wasManuallyStopped = true
        readinessTasks[projectID]?.cancel()
        readinessTasks[projectID] = nil

        var current = statuses[projectID] ?? .stopped
        current.state = .stopping
        statuses[projectID] = current

        logStore.appendSystem("Stopping process gracefully…", projectID: projectID)

        let wrapperPID = run.wrapperPID ?? run.process.processIdentifier
        // Snapshot descendants and their PGIDs BEFORE sending SIGTERM in case parent exits first.
        let snapshot = await Task.detached(priority: .userInitiated) {
            ProcessTreeInspector.snapshotTree(rootPID: wrapperPID, knownPGID: run.discoveredChildPGID)
        }.value

        // Phase 1: Graceful SIGTERM to wrapper and all child process groups.
        await Task.detached(priority: .userInitiated) {
            if wrapperPID > 0 {
                _ = Darwin.kill(wrapperPID, SIGTERM)
            }
            for pgid in snapshot.processGroupIDs where pgid > 1 {
                _ = Darwin.kill(-pgid, SIGTERM)
            }
            for pid in snapshot.descendantPIDs where pid > 1 {
                _ = Darwin.kill(pid, SIGTERM)
            }
        }.value

        // Wait bounded duration for graceful exit.
        let deadline = Date().addingTimeInterval(gracefulShutdownTimeoutSeconds)
        while run.process.isRunning && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(60))
        }

        // Also check if any descendant in the snapshot is still alive even if wrapper exited.
        let survivors = await Task.detached(priority: .userInitiated) {
            ProcessTreeInspector.livingPIDs(from: snapshot)
        }.value

        if run.process.isRunning || !survivors.isEmpty {
            logStore.appendSystem("Graceful shutdown timed out; escalating to SIGKILL for process group.", projectID: projectID)
            await Task.detached(priority: .userInitiated) {
                for pgid in snapshot.processGroupIDs where pgid > 1 {
                    _ = Darwin.kill(-pgid, SIGKILL)
                }
                for pid in snapshot.descendantPIDs where pid > 1 {
                    _ = Darwin.kill(pid, SIGKILL)
                }
                for pid in survivors where pid > 1 {
                    _ = Darwin.kill(pid, SIGKILL)
                }
                if wrapperPID > 0 {
                    _ = Darwin.kill(wrapperPID, SIGKILL)
                }
            }.value

            let killDeadline = Date().addingTimeInterval(1.0)
            while run.process.isRunning && Date() < killDeadline {
                try? await Task.sleep(for: .milliseconds(40))
            }
        }

        // Ensure termination handler settles.
        let settleDeadline = Date().addingTimeInterval(0.5)
        while !run.didFinishTermination && Date() < settleDeadline {
            try? await Task.sleep(for: .milliseconds(30))
        }

        if !run.didFinishTermination {
            cleanupPipes(for: run)
            activeRuns.removeValue(forKey: projectID)
            statuses[projectID] = ProjectRuntimeStatus(
                state: .stopped,
                lastExitCode: nil,
                autoRestartAttempt: 0,
                readiness: .idle
            )
        }
    }

    // MARK: - Pipe Streaming & Termination

    private func attachStreamReaders(for run: ManagedRun) {
        let projectID = run.project.id
        let logStore = self.logStore

        let stdoutHandle = run.stdoutPipe.fileHandleForReading
        let stderrHandle = run.stderrPipe.fileHandleForReading

        stdoutHandle.readabilityHandler = { [weak run] handle in
            let data = handle.availableData
            guard let run else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            run.ioQueue.async {
                let lines = run.stdoutDecoder.append(data)
                if !lines.isEmpty {
                    logStore.append(lines: lines, stream: .stdout, projectID: projectID)
                }
            }
        }

        stderrHandle.readabilityHandler = { [weak run] handle in
            let data = handle.availableData
            guard let run else { return }
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            run.ioQueue.async {
                let lines = run.stderrDecoder.append(data)
                if !lines.isEmpty {
                    logStore.append(lines: lines, stream: .stderr, projectID: projectID)
                }
            }
        }
    }

    private func cleanupPipes(for run: ManagedRun) {
        let projectID = run.project.id
        let logStore = self.logStore

        run.stdoutPipe.fileHandleForReading.readabilityHandler = nil
        run.stderrPipe.fileHandleForReading.readabilityHandler = nil

        let outRemaining = (try? run.stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
        let errRemaining = (try? run.stderrPipe.fileHandleForReading.readToEnd()) ?? Data()

        run.ioQueue.sync {
            if !outRemaining.isEmpty {
                let lines = run.stdoutDecoder.append(outRemaining)
                if !lines.isEmpty {
                    logStore.append(lines: lines, stream: .stdout, projectID: projectID)
                }
            }
            let outTail = run.stdoutDecoder.finish()
            if !outTail.isEmpty {
                logStore.append(lines: outTail, stream: .stdout, projectID: projectID)
            }

            if !errRemaining.isEmpty {
                let lines = run.stderrDecoder.append(errRemaining)
                if !lines.isEmpty {
                    logStore.append(lines: lines, stream: .stderr, projectID: projectID)
                }
            }
            let errTail = run.stderrDecoder.finish()
            if !errTail.isEmpty {
                logStore.append(lines: errTail, stream: .stderr, projectID: projectID)
            }
        }

        try? run.stdoutPipe.fileHandleForReading.close()
        try? run.stderrPipe.fileHandleForReading.close()
        logStore.flushNow()
    }

    private func handleProcessTermination(
        projectID: UUID,
        run: ManagedRun,
        exitCode: Int32,
        reason: Process.TerminationReason
    ) {
        // Ignore stale termination callbacks from superseded runs.
        guard activeRuns[projectID] === run else { return }

        run.didFinishTermination = true
        cleanupPipes(for: run)
        readinessTasks[projectID]?.cancel()
        readinessTasks[projectID] = nil
        activeRuns.removeValue(forKey: projectID)

        if run.wasManuallyStopped {
            logStore.appendSystem("Process stopped.", projectID: projectID)
            statuses[projectID] = ProjectRuntimeStatus(
                state: .stopped,
                pid: nil,
                processGroupID: nil,
                startedAt: nil,
                lastExitCode: exitCode,
                failureMessage: nil,
                autoRestartAttempt: 0,
                readiness: .idle
            )
            return
        }

        if exitCode == 0 && reason == .exit {
            logStore.appendSystem("Process exited cleanly (exit code 0).", projectID: projectID)
            statuses[projectID] = ProjectRuntimeStatus(
                state: .stopped,
                pid: nil,
                processGroupID: nil,
                startedAt: nil,
                lastExitCode: 0,
                failureMessage: nil,
                autoRestartAttempt: 0,
                readiness: .idle
            )
            return
        }

        let failureDescription = reason == .uncaughtSignal
            ? "Process terminated by signal (status \(exitCode))."
            : "Process exited unexpectedly with code \(exitCode)."
        logStore.appendSystem(failureDescription, projectID: projectID)

        let policy = run.project.autoRestartPolicy
        let currentAttempt = statuses[projectID]?.autoRestartAttempt ?? 0

        statuses[projectID] = ProjectRuntimeStatus(
            state: .failed,
            pid: nil,
            processGroupID: nil,
            startedAt: nil,
            lastExitCode: exitCode,
            failureMessage: failureDescription,
            autoRestartAttempt: currentAttempt,
            readiness: .idle
        )

        if policy.isEnabled && currentAttempt < policy.maxAttempts {
            let nextAttempt = currentAttempt + 1
            logStore.appendSystem(
                "Auto-restart scheduled (attempt \(nextAttempt)/\(policy.maxAttempts) in \(String(format: "%.1f", policy.backoffSeconds))s)…",
                projectID: projectID
            )
            autoRestartTasks[projectID] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(policy.backoffSeconds))
                guard let self, !Task.isCancelled else { return }
                guard self.status(for: projectID).state == .failed else { return }
                if var s = self.statuses[projectID] {
                    s.autoRestartAttempt = nextAttempt
                    self.statuses[projectID] = s
                }
                _ = await self.start(
                    project: run.project,
                    environmentOverrides: run.environmentOverrides,
                    settings: run.settings
                )
            }
        }
    }

    private func startReadinessPolling(for project: Project, run: ManagedRun) {
        readinessTasks[project.id]?.cancel()
        readinessTasks[project.id] = nil

        guard readinessEnabled else { return }
        guard project.effectivePort != nil || project.resolvedLocalhostURL != nil else { return }

        readinessTasks[project.id] = Task { @MainActor [weak self, weak run] in
            guard let self, let run else { return }
            while !Task.isCancelled {
                guard self.activeRuns[project.id] === run,
                      self.status(for: project.id).state == .running else {
                    break
                }

                let result = await ReadinessChecker.checkReadiness(
                    for: project,
                    portWasOccupiedAtLaunch: run.portOccupiedAtLaunch
                )

                guard !Task.isCancelled,
                      self.activeRuns[project.id] === run,
                      var current = self.statuses[project.id],
                      current.state == .running else {
                    break
                }

                current.readiness = result
                self.statuses[project.id] = current

                let delay: Double
                switch result {
                case .ready:
                    delay = 5.0
                case .portOccupied:
                    delay = 4.0
                default:
                    delay = 1.0
                }
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    private func setFailedStatus(projectID: UUID, message: String, exitCode: Int32?) {
        statuses[projectID] = ProjectRuntimeStatus(
            state: .failed,
            pid: nil,
            processGroupID: nil,
            startedAt: nil,
            lastExitCode: exitCode,
            failureMessage: message,
            autoRestartAttempt: statuses[projectID]?.autoRestartAttempt ?? 0,
            readiness: .idle
        )
    }
}

public enum ProcessLaunchError: Error, LocalizedError, Equatable, Sendable {
    case alreadyActive(ProcessLifecycleState)
    case emptyCommand
    case missingFolder(String)
    case cancelledDuringStartup
    case spawnFailed(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyActive(let state):
            return "Project is already \(state.displayName.lowercased())."
        case .emptyCommand:
            return "Start command is empty."
        case .missingFolder(let path):
            return "Project folder does not exist: \(path)"
        case .cancelledDuringStartup:
            return "Launch was cancelled before starting."
        case .spawnFailed(let reason):
            return "Failed to start process: \(reason)"
        }
    }
}

private final class ManagedRun: @unchecked Sendable {
    let project: Project
    let environmentOverrides: [String: String]
    let settings: AppSettings
    let process: Process
    let stdoutPipe: Pipe
    let stderrPipe: Pipe
    let portOccupiedAtLaunch: Bool

    let ioQueue = DispatchQueue(label: "com.devdock.process.io.\(UUID().uuidString)")
    var stdoutDecoder = StreamLineDecoder()
    var stderrDecoder = StreamLineDecoder()

    var wrapperPID: Int32?
    var discoveredChildPGID: Int32?
    var wasManuallyStopped = false
    var didFinishTermination = false

    init(
        project: Project,
        environmentOverrides: [String: String],
        settings: AppSettings,
        process: Process,
        stdoutPipe: Pipe,
        stderrPipe: Pipe,
        portOccupiedAtLaunch: Bool
    ) {
        self.project = project
        self.environmentOverrides = environmentOverrides
        self.settings = settings
        self.process = process
        self.stdoutPipe = stdoutPipe
        self.stderrPipe = stderrPipe
        self.portOccupiedAtLaunch = portOccupiedAtLaunch
    }
}

/// Inspects descendant PIDs and process groups using macOS Darwin `libproc`
/// so DevDock only targets processes belonging to its own launched tree.
public enum ProcessTreeInspector {
    public struct TreeSnapshot: Sendable {
        public let descendantPIDs: [Int32]
        public let processGroupIDs: [Int32]
    }

    public static func descendantPIDs(of rootPID: Int32) -> [Int32] {
        guard rootPID > 0 else { return [] }
        var visited = Set<Int32>()
        var queue: [Int32] = [rootPID]
        var descendants: [Int32] = []

        while let current = queue.first {
            queue.removeFirst()
            for child in directChildPIDs(of: current) where child > 0 && visited.insert(child).inserted {
                descendants.append(child)
                queue.append(child)
            }
        }
        return descendants
    }

    public static func directChildPIDs(of pid: Int32) -> [Int32] {
        let initialCount = proc_listchildpids(pid, nil, 0)
        guard initialCount > 0 else { return [] }

        let capacity = Int(initialCount) + 16
        var buffer = [pid_t](repeating: 0, count: capacity)
        let bytesReturned = buffer.withUnsafeMutableBytes { rawBuffer in
            proc_listchildpids(pid, rawBuffer.baseAddress, Int32(rawBuffer.count))
        }
        guard bytesReturned > 0 else { return [] }
        let count = Int(bytesReturned) / MemoryLayout<pid_t>.stride
        return Array(buffer.prefix(count)).filter { $0 > 0 }
    }

    public static func processGroupID(of pid: Int32) -> Int32? {
        guard pid > 0 else { return nil }
        let pgid = Darwin.getpgid(pid)
        return pgid > 0 ? pgid : nil
    }

    public static func snapshotTree(rootPID: Int32, knownPGID: Int32?) -> TreeSnapshot {
        let selfPGID = Darwin.getpgrp()
        let descendants = descendantPIDs(of: rootPID)
        var pgids = Set<Int32>()
        if let knownPGID, knownPGID > 1, knownPGID != selfPGID {
            pgids.insert(knownPGID)
        }
        for pid in descendants {
            if let pgid = processGroupID(of: pid), pgid > 1, pgid != selfPGID {
                pgids.insert(pgid)
            }
        }
        return TreeSnapshot(descendantPIDs: descendants, processGroupIDs: Array(pgids))
    }

    public static func livingPIDs(from snapshot: TreeSnapshot) -> [Int32] {
        snapshot.descendantPIDs.filter { pid in
            Darwin.kill(pid, 0) == 0 || errno == EPERM
        }
    }
}
