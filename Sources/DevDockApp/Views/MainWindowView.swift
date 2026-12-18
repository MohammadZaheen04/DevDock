import DevDockCore
import SwiftUI

struct MainWindowView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var projectStore: ProjectStore
    @ObservedObject var processManager: ProcessManager

    var body: some View {
        NavigationSplitView {
            SidebarView(
                coordinator: coordinator,
                projectStore: projectStore,
                processManager: processManager
            )
            .navigationSplitViewColumnWidth(min: 220, ideal: 260, max: 360)
        } detail: {
            detailContent
        }
        .toolbar {
            toolbarContent
        }
        .sheet(isPresented: $coordinator.showingAddProjectSheet) {
            ProjectEditorSheet(
                coordinator: coordinator,
                projectStore: projectStore,
                existingProject: nil
            )
        }
        .sheet(item: $coordinator.editingProject) { project in
            ProjectEditorSheet(
                coordinator: coordinator,
                projectStore: projectStore,
                existingProject: project
            )
        }
        .sheet(isPresented: $coordinator.showingAddWorkspaceSheet) {
            WorkspaceEditorSheet(
                coordinator: coordinator,
                projectStore: projectStore,
                existingWorkspace: nil
            )
        }
        .sheet(item: $coordinator.editingWorkspace) { workspace in
            WorkspaceEditorSheet(
                coordinator: coordinator,
                projectStore: projectStore,
                existingWorkspace: workspace
            )
        }
        .alert(item: $coordinator.alertMessage) { banner in
            Alert(
                title: Text(banner.title),
                message: Text(banner.message),
                dismissButton: .default(Text("OK"))
            )
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        if let warning = projectStore.lastPersistenceWarning {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(warning)
                        .font(.caption)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.orange.opacity(0.12))
                Divider()
                selectedDetailBody
            }
        } else {
            selectedDetailBody
        }
    }

    @ViewBuilder
    private var selectedDetailBody: some View {
        if let project = coordinator.selectedProject {
            VSplitView {
                ProjectDetailView(
                    project: project,
                    coordinator: coordinator,
                    projectStore: projectStore,
                    processManager: processManager
                )
                .frame(minHeight: 220, idealHeight: 280)

                LogPanelView(
                    project: project,
                    logBuffer: coordinator.logStore.buffer(for: project.id),
                    logStore: coordinator.logStore
                )
                .frame(minHeight: 220, idealHeight: 340)
            }
        } else if let workspace = coordinator.selectedWorkspace {
            WorkspaceDetailView(
                workspace: workspace,
                coordinator: coordinator,
                projectStore: projectStore,
                processManager: processManager
            )
        } else {
            emptyStateView
        }
    }

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("No Project Selected", systemImage: "terminal")
        } description: {
            if projectStore.projects.isEmpty {
                Text("Add a local development project folder to start servers, view live logs, check localhost readiness, and launch your editor.")
            } else {
                Text("Select a project or workspace from the sidebar, or add a new project.")
            }
        } actions: {
            Button {
                coordinator.showingAddProjectSheet = true
            } label: {
                Label("Add Project", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                coordinator.showingAddProjectSheet = true
            } label: {
                Label("Add Project", systemImage: "plus")
            }
            .help("Add a new project (⌘N)")

            if let project = coordinator.selectedProject {
                let state = processManager.status(for: project.id).state

                Button {
                    Task { await coordinator.startProject(project) }
                } label: {
                    Label("Start", systemImage: "play.fill")
                }
                .disabled(state.isActive || !project.folderExists)
                .help("Start development server (⌘R)")

                Button {
                    Task { await coordinator.stopProject(project) }
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .disabled(!state.isActive || state == .stopping)
                .help("Stop development server (⌘.)")

                Button {
                    Task { await coordinator.restartProject(project) }
                } label: {
                    Label("Restart", systemImage: "arrow.clockwise")
                }
                .disabled(state == .stopping || !project.folderExists)
                .help("Restart development server (⇧⌘R)")

                Button {
                    Task { await coordinator.openInEditor(project) }
                } label: {
                    Label("Open in Editor", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .disabled(!project.folderExists)
                .help("Open project folder in editor (⇧⌘O)")
            } else if let workspace = coordinator.selectedWorkspace {
                Button {
                    Task { await coordinator.startWorkspace(workspace) }
                } label: {
                    Label("Start All", systemImage: "play.fill")
                }
                .help("Start all projects in workspace")

                Button {
                    Task { await coordinator.stopWorkspace(workspace) }
                } label: {
                    Label("Stop All", systemImage: "stop.fill")
                }
                .help("Stop all projects in workspace")
            }
        }
    }
}
