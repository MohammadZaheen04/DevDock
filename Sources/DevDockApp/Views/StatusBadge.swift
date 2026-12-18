import DevDockCore
import SwiftUI

/// Consistent, accessible status indicator for running, starting, stopping, stopped, and failed states.
struct ProcessStatusBadge: View {
    let state: ProcessLifecycleState

    var body: some View {
        HStack(spacing: 6) {
            statusDot
            Text(state.displayName)
                .font(.caption.weight(.medium))
                .foregroundStyle(textColor)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(backgroundColor, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Process status: \(state.displayName)")
    }

    @ViewBuilder
    private var statusDot: some View {
        if state == .starting || state == .stopping {
            ProgressView()
                .controlSize(.mini)
        } else {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
        }
    }

    private var dotColor: Color {
        switch state {
        case .running: .green
        case .starting, .stopping: .orange
        case .failed: .red
        case .stopped: .secondary.opacity(0.6)
        }
    }

    private var textColor: Color {
        switch state {
        case .running: .green
        case .starting, .stopping: .orange
        case .failed: .red
        case .stopped: .secondary
        }
    }

    private var backgroundColor: Color {
        switch state {
        case .running: .green.opacity(0.14)
        case .starting, .stopping: .orange.opacity(0.14)
        case .failed: .red.opacity(0.14)
        case .stopped: .secondary.opacity(0.12)
        }
    }
}

struct ProcessStatusDot: View {
    let state: ProcessLifecycleState

    var body: some View {
        Group {
            if state == .starting || state == .stopping {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 10, height: 10)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
            }
        }
        .accessibilityLabel(state.displayName)
    }

    private var color: Color {
        switch state {
        case .running: .green
        case .starting, .stopping: .orange
        case .failed: .red
        case .stopped: .secondary.opacity(0.45)
        }
    }
}

struct ReadinessBadge: View {
    let readiness: ReadinessState

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: iconName)
                .font(.caption2)
            Text(readiness.displayLabel)
                .font(.caption)
                .lineLimit(1)
        }
        .foregroundStyle(foregroundColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(foregroundColor.opacity(0.12), in: Capsule())
        .accessibilityLabel("Server readiness: \(readiness.displayLabel)")
    }

    private var iconName: String {
        switch readiness {
        case .ready: "checkmark.circle.fill"
        case .checking, .waiting: "clock"
        case .portOccupied: "exclamationmark.triangle.fill"
        case .unreachable: "wifi.slash"
        case .idle, .unconfigured: "circle.dashed"
        }
    }

    private var foregroundColor: Color {
        switch readiness {
        case .ready: .blue
        case .checking, .waiting: .orange
        case .portOccupied: .yellow
        case .unreachable: .red
        case .idle, .unconfigured: .secondary
        }
    }
}
