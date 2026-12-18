import DevDockCore
import SwiftUI

struct SidebarView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var projectStore: ProjectStore
    @ObservedObject var processManager: ProcessManager

    @State private var projectPendingDeletion: Project?
    @State private var workspacePendingDeletion: Workspace?

    var body: some View {
        List(selection: $coordinator.selection) {
            if !projectStore.workspaces.isEmpty {
                Section("Workspaces") {
                    ForEach(projectStore.workspaces) { workspace in
                        workspaceRow(workspace)
                            .tag(SidebarSelection.workspace(workspace.id))
                    }
                }
            }

            if !groupedProjects.isEmpty || !ungroupedProjects.isEmpty {
                ForEach(groupedProjects, id: \.group) { bucket in
                    Section(bucket.group) {
                        ForEach(bucket.projects) { project in
                            projectRow(project)
                                .tag(SidebarSelection.project(project.id))
                        }
                    }
                }

                if !ungroupedProjects.isEmpty {
                    Section(groupedProjects.isEmpty ? "Projects" : "Ungrouped") {
                        ForEach(ungroupedProjects) { project in
                            projectRow(project)
                                .tag(SidebarSelection.project(project.id))
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("DevDock")
        .safeAreaInset(edge: .bottom) {
            sidebarFooter
        }
        .confirmationDialog(
            "Delete Project Configuration?",
            isPresented: Binding(
                get: { projectPendingDeletion != nil },
                set: { if !$0 { projectPendingDeletion = nil } }
            ),
            presenting: projectPendingDeletion
        ) { project in
            Button("Delete Configuration", role: .destructive) {
                Task { await coordinator.deleteProject(project) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { project in
            Text("Removing \"\(project.name)\" deletes its saved DevDock configuration only. Your source files on disk will not be touched.")
        }
        .confirmationDialog(
            "Delete Workspace?",
            isPresented: Binding(
                get: { workspacePendingDeletion != nil },
                set: { if !$0 { workspacePendingDeletion = nil } }
            ),
            presenting: workspacePendingDeletion
        ) { workspace in
            Button("Delete Workspace", role: .destructive) {
                projectStore.deleteWorkspace(id: workspace.id)
                if case .workspace(workspace.id) = coordinator.selection {
                    coordinator.selection = projectStore.projects.first.map { .project($0.id) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { workspace in
            Text("Delete workspace \"\(workspace.name)\"? Projects inside it will remain saved.")
        }
    }

    private var groupedProjects: [(group: String, projects: [Project])] {
        var buckets: [String: [Project]] = [:]
        for project in projectStore.projects {
            if let group = project.groupName, !group.isEmpty {
                buckets[group, default: []].append(project)
            }
        }
        return buckets.keys
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { key in
                (
                    group: key,
                    projects: (buckets[key] ?? []).sorted {
                        $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                    }
                )
            }
    }

    private var ungroupedProjects: [Project] {
        projectStore.projects
            .filter { $0.groupName == nil || $0.groupName?.isEmpty == true }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func projectRow(_ project: Project) -> some View {
        let runtime = processManager.status(for: project.id)
        return HStack(spacing: 8) {
            ProcessStatusDot(state: runtime.state)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(project.name)
                        .font(.body)
                        .lineLimit(1)
                    if !project.folderExists {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .help("Project folder missing")
                    }
                }
                Text(project.startCommand)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if let port = project.effectivePort {
                Text(":\(port)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            if runtime.state.isActive {
                Button("Stop") { Task { await coordinator.stopProject(project) } }
                Button("Restart") { Task { await coordinator.restartProject(project) } }
            } else {
                Button("Start") { Task { await coordinator.startProject(project) } }
            }
            if let _ = project.resolvedLocalhostURL {
                Button("Open Localhost") { coordinator.openInBrowser(project) }
            }
            Button("Open in Editor") { Task { await coordinator.openInEditor(project) } }
            Divider()
            Button("Edit…") { coordinator.editingProject = project }
            Button("Duplicate") { coordinator.duplicateProject(project) }
            Divider()
            Button("Delete…", role: .destructive) { projectPendingDeletion = project }
        }
    }

    private func workspaceRow(_ workspace: Workspace) -> some View {
        let total = projectStore.projects(in: workspace).count
        let running = coordinator.runningCount(in: workspace)
        return HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.caption)
                .foregroundStyle(running > 0 ? Color.accentColor : Color.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(workspace.name)
                    .lineLimit(1)
                Text("\(running)/\(total) running")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("Start All") { Task { await coordinator.startWorkspace(workspace) } }
            Button("Stop All") { Task { await coordinator.stopWorkspace(workspace) } }
            Divider()
            Button("Edit Workspace…") { coordinator.editingWorkspace = workspace }
            Button("Delete Workspace…", role: .destructive) { workspacePendingDeletion = workspace }
        }
    }

    private var sidebarFooter: some View {
        HStack(spacing: 8) {
            Button {
                coordinator.showingAddProjectSheet = true
            } label: {
                Label("Add Project", systemImage: "plus")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Add Project")

            Spacer()

            Button {
                coordinator.showingAddWorkspaceSheet = true
            } label: {
                Label("Workspace", systemImage: "square.stack.3d.up")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("New Workspace")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }
}
