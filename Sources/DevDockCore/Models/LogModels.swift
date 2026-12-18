import Foundation

/// Source stream of a captured log line.
public enum LogStreamKind: String, Sendable, CaseIterable {
    case stdout
    case stderr
    case system

    public var displayName: String {
        switch self {
        case .stdout: "stdout"
        case .stderr: "stderr"
        case .system: "system"
        }
    }
}

/// A single decoded log line retained for display, search, copy, and export.
public struct LogEntry: Identifiable, Sendable, Hashable {
    public let id: UInt64
    public let timestamp: Date
    public let stream: LogStreamKind
    public let text: String

    public init(id: UInt64, timestamp: Date = Date(), stream: LogStreamKind, text: String) {
        self.id = id
        self.timestamp = timestamp
        self.stream = stream
        self.text = text
    }

    public func formattedLine(includeTimestamp: Bool, formatter: DateFormatter? = nil) -> String {
        let streamTag = stream == .system ? "[devdock]" : "[\(stream.rawValue)]"
        if includeTimestamp {
            let ts = (formatter ?? Self.defaultTimestampFormatter).string(from: timestamp)
            return "\(ts) \(streamTag) \(text)"
        }
        return "\(streamTag) \(text)"
    }

    public static let defaultTimestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()
}
