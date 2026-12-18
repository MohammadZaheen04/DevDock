import Foundation

/// Lifecycle phase of a managed project process.
public enum ProcessLifecycleState: String, Sendable, Equatable {
    case stopped
    case starting
    case running
    case stopping
    case failed

    public var displayName: String {
        switch self {
        case .stopped: "Stopped"
        case .starting: "Starting"
        case .running: "Running"
        case .stopping: "Stopping"
        case .failed: "Failed"
        }
    }

    public var isActive: Bool {
        self == .starting || self == .running || self == .stopping
    }
}

/// Readiness state of a project's configured localhost port or URL (distinct from process liveness).
public enum ReadinessState: Equatable, Sendable {
    case unconfigured
    case idle
    case checking
    case ready(detail: String)
    case waiting(detail: String)
    case portOccupied(port: Int, detail: String)
    case unreachable(detail: String)

    public var displayLabel: String {
        switch self {
        case .unconfigured:
            return "No Port/URL"
        case .idle:
            return "Not Checked"
        case .checking:
            return "Checking…"
        case .ready(let detail):
            return detail
        case .waiting(let detail):
            return detail
        case .portOccupied(let port, _):
            return "Port \(port) Occupied"
        case .unreachable(let detail):
            return detail
        }
    }
}

/// Snapshot of runtime status for a single project (never persisted across app launches).
public struct ProjectRuntimeStatus: Equatable, Sendable {
    public var state: ProcessLifecycleState
    public var pid: Int32?
    public var processGroupID: Int32?
    public var startedAt: Date?
    public var lastExitCode: Int32?
    public var failureMessage: String?
    public var autoRestartAttempt: Int
    public var readiness: ReadinessState

    public init(
        state: ProcessLifecycleState = .stopped,
        pid: Int32? = nil,
        processGroupID: Int32? = nil,
        startedAt: Date? = nil,
        lastExitCode: Int32? = nil,
        failureMessage: String? = nil,
        autoRestartAttempt: Int = 0,
        readiness: ReadinessState = .idle
    ) {
        self.state = state
        self.pid = pid
        self.processGroupID = processGroupID
        self.startedAt = startedAt
        self.lastExitCode = lastExitCode
        self.failureMessage = failureMessage
        self.autoRestartAttempt = autoRestartAttempt
        self.readiness = readiness
    }

    public static let stopped = ProjectRuntimeStatus()
}

/// Outcome for an individual project during a workspace Start All / Stop All operation.
public struct WorkspaceProjectActionResult: Identifiable, Sendable, Equatable {
    public var id: UUID { projectID }
    public var projectID: UUID
    public var projectName: String
    public var succeeded: Bool
    public var message: String

    public init(projectID: UUID, projectName: String, succeeded: Bool, message: String) {
        self.projectID = projectID
        self.projectName = projectName
        self.succeeded = succeeded
        self.message = message
    }
}

/// Aggregated result of a workspace batch operation.
public struct WorkspaceBatchResult: Sendable, Equatable {
    public var workspaceID: UUID
    public var actionName: String
    public var timestamp: Date
    public var projectResults: [WorkspaceProjectActionResult]

    public init(
        workspaceID: UUID,
        actionName: String,
        timestamp: Date = Date(),
        projectResults: [WorkspaceProjectActionResult]
    ) {
        self.workspaceID = workspaceID
        self.actionName = actionName
        self.timestamp = timestamp
        self.projectResults = projectResults
    }

    public var succeededCount: Int {
        projectResults.filter(\.succeeded).count
    }

    public var failedCount: Int {
        projectResults.filter { !$0.succeeded }.count
    }
}
