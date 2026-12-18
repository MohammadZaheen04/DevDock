import DevDockCore
import SwiftUI

struct ProjectDetailView: View {
    let project: Project
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var projectStore: ProjectStore
    @ObservedObject var processManager: ProcessManager

    @State private var showingDeleteConfirm = false
    @State private var livePortWarning: String?

    var body: some View {
        let runtime = processManager.status(for: project.id)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerSection(runtime: runtime)

                if !project.folderExists {
                    missingFolderBanner
                }

                if case .portOccupied(let port, let detail) = runtime.readiness {
                    portOccupiedBanner(port: port, message: detail)
                } else if let livePortWarning {
                    portOccupiedBanner(port: project.effectivePort ?? 0, message: livePortWarning)
                }

                if runtime.state == .failed, let failureMessage = runtime.failureMessage {
                    failedBanner(message: failureMessage)
                }

                configurationCard(runtime: runtime)
            }
            .padding(16)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: project.id) {
            await refreshPortPrecheck()
        }
        .confirmationDialog(
            "Delete Project Configuration?",
            isPresented: $showingDeleteConfirm
        ) {
            Button("Delete Configuration", role: .destructive) {
                Task { await coordinator.deleteProject(project) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removing \"\(project.name)\" deletes its saved DevDock configuration only. Your source files on disk will not be touched.")
        }
    }

    private func headerSection(runtime: ProjectRuntimeStatus) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Text(project.name)
                        .font(.title2.weight(.semibold))

                    ProcessStatusBadge(state: runtime.state)

                    if runtime.state == .running || runtime.readiness != .idle && runtime.readiness != .unconfigured {
                        ReadinessBadge(readiness: runtime.readiness)
                    }
                }

                HStack(spacing: 8) {
                    if let group = project.groupName, !group.isEmpty {
                        Label(group, systemImage: "folder")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let pid = runtime.pid {
                        Text("PID \(pid)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let pgid = runtime.processGroupID {
                        Text("PGID \(pgid)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    if let started = runtime.startedAt, runtime.state == .running {
                        Text("Started \(started, style: .relative) ago")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            HStack(spacing: 8) {
                if runtime.state.isActive {
                    Button {
                        Task { await coordinator.stopProject(project) }
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .disabled(runtime.state == .stopping)

                    Button {
                        Task { await coordinator.restartProject(project) }
                    } label: {
                        Label("Restart", systemImage: "arrow.clockwise")
                    }
                    .disabled(runtime.state == .stopping || !project.folderExists)
                } else {
                    Button {
                        Task { await coordinator.startProject(project) }
                    } label: {
                        Label("Start", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!project.folderExists)
                }

                if project.resolvedLocalhostURL != nil {
                    Button {
                        coordinator.openInBrowser(project)
                    } label: {
                        Label("Open Browser", systemImage: "safari")
                    }
                }

                Button {
                    Task { await coordinator.openInEditor(project) }
                } label: {
                    Label("Editor", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .disabled(!project.folderExists)

                Menu {
                    Button("Edit Project…") {
                        coordinator.editingProject = project
                    }
                    Button("Duplicate Project") {
                        coordinator.duplicateProject(project)
                    }
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.folderPath)
                    }
                    .disabled(!project.folderExists)
                    Divider()
                    Button("Delete Configuration…", role: .destructive) {
                        showingDeleteConfirm = true
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .frame(width: 28)
                .accessibilityLabel("More project actions")
            }
        }
    }

    private var missingFolderBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.badge.questionmark")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Project folder is unavailable")
                    .font(.subheadline.weight(.medium))
                Text("No folder exists at \(project.folderPath). It may have been moved or renamed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Locate Folder…") {
                coordinator.locateFolder(for: project)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(12)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func portOccupiedBanner(port: Int, message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 2) {
                Text("Port \(port) already in use")
                    .font(.subheadline.weight(.medium))
                Text("\(message) DevDock will never automatically terminate processes it did not launch.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func failedBanner(message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text("Last run failed")
                    .font(.subheadline.weight(.medium))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private func configurationCard(runtime: ProjectRuntimeStatus) -> some View {
        GroupBox {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    labelCell("Folder")
                    HStack(spacing: 6) {
                        Text(project.folderPath)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if project.folderExists {
                            Button("Reveal") {
                                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: project.folderPath)
                            }
                            .controlSize(.small)
                        }
                    }
                }

                Divider()

                GridRow {
                    labelCell("Command")
                    Text(project.startCommand)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                }

                Divider()

                GridRow {
                    labelCell("Localhost")
                    HStack(spacing: 10) {
                        if let url = project.resolvedLocalhostURL {
                            Button {
                                coordinator.openInBrowser(project)
                            } label: {
                                Text(url.absoluteString)
                                    .font(.system(.callout, design: .monospaced))
                            }
                            .buttonStyle(.link)
                        } else {
                            Text("Not configured")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }

                        if let port = project.effectivePort {
                            Text("Port \(port)")
                                .font(.caption.monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.secondary.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }

                Divider()

                GridRow {
                    labelCell("Editor")
                    let resolved = EditorLauncher.resolveEditor(
                        project.preferredEditor,
                        defaultChoice: projectStore.settings.defaultEditor
                    )
                    HStack(spacing: 8) {
                        Text(project.preferredEditor == .appDefault
                             ? "App Default (\(projectStore.settings.defaultEditor.displayName))"
                             : project.preferredEditor.displayName)
                            .font(.callout)

                        if resolved != nil {
                            Label("Installed", systemImage: "checkmark.circle")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Label("Not Found", systemImage: "exclamationmark.circle")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Divider()

                GridRow {
                    labelCell("Environment")
                    if project.environmentOverrides.isEmpty {
                        Text("None")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else {
                        FlowBadgeRow(items: project.environmentOverrides)
                    }
                }

                Divider()

                GridRow {
                    labelCell("Auto-Restart")
                    if project.autoRestartPolicy.isEnabled {
                        Text("Enabled (up to \(project.autoRestartPolicy.maxAttempts) attempts, \(String(format: "%.1f", project.autoRestartPolicy.backoffSeconds))s delay)")
                            .font(.callout)
                    } else {
                        Text("Disabled")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(6)
        }
    }

    private func labelCell(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .frame(width: 96, alignment: .trailing)
    }

    private func refreshPortPrecheck() async {
        livePortWarning = nil
        let runtime = processManager.status(for: project.id)
        guard !runtime.state.isActive, let port = project.effectivePort else { return }
        let open = await ReadinessChecker.isTCPPortOpen(host: "127.0.0.1", port: port, timeoutSeconds: 0.4)
        guard !Task.isCancelled else { return }
        if open && !processManager.status(for: project.id).state.isActive {
            livePortWarning = "Port \(port) is currently accepting connections before start."
        }
    }
}

private struct FlowBadgeRow: View {
    let items: [EnvironmentVariableItem]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(items) { item in
                HStack(spacing: 4) {
                    if item.isSecret {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                    }
                    Text(item.isSecret ? "\(item.key)=••••••" : "\(item.key)=\(item.value)")
                        .font(.system(.caption, design: .monospaced))
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
            }
        }
    }
}
