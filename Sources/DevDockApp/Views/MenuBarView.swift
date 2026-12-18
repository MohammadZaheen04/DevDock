import AppKit
import DevDockCore
import SwiftUI

struct MenuBarLabelView: View {
    @ObservedObject var processManager: ProcessManager

    var body: some View {
        let count = processManager.runningProjectCount
        HStack(spacing: 4) {
            Image(systemName: count > 0 ? "terminal.fill" : "terminal")
            if count > 0 {
                Text("\(count)")
                    .monospacedDigit()
            }
        }
        .accessibilityLabel("DevDock Menu Bar, \(count) running projects")
    }
}

struct MenuBarView: View {
    @Environment(\.openWindow) private var openWindow

    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var projectStore: ProjectStore
    @ObservedObject var processManager: ProcessManager

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("DevDock")
                    .font(.headline)
                Spacer()
                let running = processManager.runningProjectCount
                Text(running == 1 ? "1 running" : "\(running) running")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(running > 0 ? .green : .secondary)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)

            Divider()

            if projectStore.projects.isEmpty {
                Text("No saved projects yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(projectStore.projects) { project in
                            menuBarProjectRow(project)
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .frame(maxHeight: 280)
            }

            Divider()

            VStack(spacing: 4) {
                Button {
                    coordinator.openMainWindow(openWindowAction: openWindow)
                } label: {
                    HStack {
                        Label("Open DevDock", systemImage: "macwindow")
                        Spacer()
                    }
                }
                .buttonStyle(.borderless)

                Button {
                    Task { await processManager.stopAll() }
                } label: {
                    HStack {
                        Label("Stop All", systemImage: "stop.circle")
                        Spacer()
                    }
                }
                .buttonStyle(.borderless)
                .disabled(!processManager.hasActiveProcesses)

                Divider()

                Button {
                    NSApp.terminate(nil)
                } label: {
                    HStack {
                        Label("Quit DevDock", systemImage: "power")
                        Spacer()
                        Text("⌘Q")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.borderless)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
        }
        .frame(width: 320)
    }

    private func menuBarProjectRow(_ project: Project) -> some View {
        let runtime = processManager.status(for: project.id)
        return HStack(spacing: 8) {
            ProcessStatusDot(state: runtime.state)

            Button {
                coordinator.selection = .project(project.id)
                coordinator.openMainWindow(openWindowAction: openWindow)
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(project.name)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text(runtime.state.displayName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            if let _ = project.resolvedLocalhostURL {
                Button {
                    coordinator.openInBrowser(project)
                } label: {
                    Image(systemName: "safari")
                }
                .buttonStyle(.borderless)
                .help("Open localhost URL")
            }

            if runtime.state.isActive {
                Button {
                    Task { await coordinator.stopProject(project) }
                } label: {
                    Image(systemName: "stop.fill")
                        .foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .disabled(runtime.state == .stopping)
                .help("Stop \(project.name)")
            } else {
                Button {
                    Task { await coordinator.startProject(project) }
                } label: {
                    Image(systemName: "play.fill")
                        .foregroundStyle(.green)
                }
                .buttonStyle(.borderless)
                .disabled(!project.folderExists)
                .help("Start \(project.name)")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }
}
