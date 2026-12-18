import DevDockCore
import SwiftUI

struct WorkspaceDetailView: View {
    let workspace: Workspace
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var projectStore: ProjectStore
    @ObservedObject var processManager: ProcessManager

    var body: some View {
        let projects = projectStore.projects(in: workspace)
        let runningCount = coordinator.runningCount(in: workspace)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            Text(workspace.name)
                                .font(.title2.weight(.semibold))

                            Text("\(runningCount) of \(projects.count) running")
                                .font(.caption.weight(.medium))
                                .monospacedDigit()
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    (runningCount > 0 ? Color.green : Color.secondary).opacity(0.14),
                                    in: Capsule()
                                )
                        }

                        if let notes = workspace.notes, !notes.isEmpty {
                            Text(notes)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Spacer()

                    HStack(spacing: 8) {
                        Button {
                            Task { await coordinator.startWorkspace(workspace) }
                        } label: {
                            Label("Start All", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(projects.isEmpty)

                        Button {
                            Task { await coordinator.stopWorkspace(workspace) }
                        } label: {
                            Label("Stop All", systemImage: "stop.fill")
                        }
                        .disabled(runningCount == 0)

                        Button("Edit…") {
                            coordinator.editingWorkspace = workspace
                        }
                    }
                }

                if let batch = coordinator.lastWorkspaceBatchResults[workspace.id] {
                    batchResultBanner(batch)
                }

                if projects.isEmpty {
                    ContentUnavailableView {
                        Label("No Projects in Workspace", systemImage: "square.stack.3d.up")
                    } description: {
                        Text("Edit this workspace to assign projects like your frontend and backend servers.")
                    } actions: {
                        Button("Edit Workspace…") {
                            coordinator.editingWorkspace = workspace
                        }
                    }
                } else {
                    VStack(spacing: 8) {
                        ForEach(projects) { project in
                            workspaceProjectRow(project)
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func batchResultBanner(_ batch: WorkspaceBatchResult) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("\(batch.actionName) Summary")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(batch.succeededCount) succeeded, \(batch.failedCount) failed")
                        .font(.caption)
                        .foregroundStyle(batch.failedCount > 0 ? .red : .secondary)
                }

                ForEach(batch.projectResults) { item in
                    HStack(spacing: 6) {
                        Image(systemName: item.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(item.succeeded ? .green : .red)
                            .font(.caption)
                        Text(item.projectName)
                            .font(.caption.weight(.medium))
                        Text("— \(item.message)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .padding(4)
        }
    }

    private func workspaceProjectRow(_ project: Project) -> some View {
        let runtime = processManager.status(for: project.id)
        return GroupBox {
            HStack(spacing: 12) {
                ProcessStatusDot(state: runtime.state)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Button {
                            coordinator.selection = .project(project.id)
                        } label: {
                            Text(project.name)
                                .font(.headline)
                        }
                        .buttonStyle(.plain)

                        ProcessStatusBadge(state: runtime.state)

                        if runtime.state == .running {
                            ReadinessBadge(readiness: runtime.readiness)
                        }
                    }

                    Text(project.startCommand)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)

                    if let failure = runtime.failureMessage, runtime.state == .failed {
                        Text(failure)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Spacer()

                HStack(spacing: 6) {
                    if runtime.state.isActive {
                        Button {
                            Task { await coordinator.stopProject(project) }
                        } label: {
                            Label("Stop", systemImage: "stop.fill")
                        }
                        .disabled(runtime.state == .stopping)
                    } else {
                        Button {
                            Task { await coordinator.startProject(project) }
                        } label: {
                            Label("Start", systemImage: "play.fill")
                        }
                        .disabled(!project.folderExists)
                    }

                    if project.resolvedLocalhostURL != nil {
                        Button {
                            coordinator.openInBrowser(project)
                        } label: {
                            Image(systemName: "safari")
                        }
                        .help("Open in Browser")
                    }

                    Button {
                        coordinator.selection = .project(project.id)
                    } label: {
                        Text("Logs")
                    }
                }
                .controlSize(.small)
            }
            .padding(4)
        }
    }
}
