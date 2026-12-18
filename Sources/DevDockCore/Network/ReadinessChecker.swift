import Foundation
import Network

/// Performs asynchronous, bounded TCP port probes and localhost HTTP readiness checks
/// without blocking the main thread or terminating external processes.
public enum ReadinessChecker {
    /// Checks whether a local TCP port is currently accepting connections.
    /// Never assumes the port remains available or occupied after returning.
    public static func isTCPPortOpen(
        host: String = "127.0.0.1",
        port: Int,
        timeoutSeconds: Double = 0.75
    ) async -> Bool {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), (1...65535).contains(port) else {
            return false
        }

        let endpointHost = NWEndpoint.Host(host)
        let connection = NWConnection(host: endpointHost, port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "com.devdock.portprobe.\(port)")

        return await withCheckedContinuation { continuation in
            let gate = ProbeCompletionGate()

            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                if gate.tryFinish() {
                    connection.cancel()
                    continuation.resume(returning: false)
                }
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if gate.tryFinish() {
                        connection.cancel()
                        continuation.resume(returning: true)
                    }
                case .failed, .cancelled:
                    if gate.tryFinish() {
                        connection.cancel()
                        continuation.resume(returning: false)
                    }
                default:
                    break
                }
            }

            connection.start(queue: queue)
        }
    }

    /// Checks readiness for a project's configured localhost URL and/or expected port.
    public static func checkReadiness(
        for project: Project,
        portWasOccupiedAtLaunch: Bool,
        timeoutSeconds: Double = 1.5
    ) async -> ReadinessState {
        let port = project.effectivePort
        let url = project.resolvedLocalhostURL

        guard port != nil || url != nil else {
            return .unconfigured
        }

        if let port, portWasOccupiedAtLaunch {
            let stillOpen = await isTCPPortOpen(host: "127.0.0.1", port: port, timeoutSeconds: min(0.5, timeoutSeconds))
            if stillOpen {
                return .portOccupied(
                    port: port,
                    detail: "Port \(port) was already occupied before DevDock launched this project."
                )
            }
        }

        if let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            let httpResult = await probeHTTP(url: url, timeoutSeconds: timeoutSeconds)
            switch httpResult {
            case .reachable(let statusCode):
                return .ready(detail: "Ready (\(url.absoluteString) • HTTP \(statusCode))")
            case .unreachable:
                if let port {
                    return .waiting(detail: "Running — waiting for \(url.host ?? "localhost"):\(port)…")
                }
                return .waiting(detail: "Running — waiting for \(url.absoluteString)…")
            }
        }

        if let port {
            let host = url?.host ?? "127.0.0.1"
            let open = await isTCPPortOpen(host: host, port: port, timeoutSeconds: min(0.8, timeoutSeconds))
            if open {
                return .ready(detail: "Ready (port \(port) listening)")
            }
            return .waiting(detail: "Running — waiting for port \(port)…")
        }

        return .unconfigured
    }

    private enum HTTPProbeResult {
        case reachable(statusCode: Int)
        case unreachable
    }

    private static func probeHTTP(url: URL, timeoutSeconds: Double) async -> HTTPProbeResult {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = timeoutSeconds
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        do {
            let (_, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse {
                return .reachable(statusCode: http.statusCode)
            }
            return .reachable(statusCode: 200)
        } catch {
            return .unreachable
        }
    }
}

private final class ProbeCompletionGate: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false

    func tryFinish() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if finished { return false }
        finished = true
        return true
    }
}
