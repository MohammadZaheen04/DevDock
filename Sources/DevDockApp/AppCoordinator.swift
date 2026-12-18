import AppKit
import DevDockCore
import Foundation
import SwiftUI

/// Sidebar selection target in the main window.
public enum SidebarSelection: Hashable {
    case project(UUID)
    case workspace(UUID)
}

/// Coordinates ProjectStore, ProcessManager, LogStore, and EditorLauncher for all UI scenes.
@MainActor
public final class AppCoordinator: ObservableObject {
    public let projectStore: ProjectStore
    public let logStore: LogStore
    public let processManager: ProcessManager

    @Published public var selection: SidebarSelection?
    @Published public var showingAddProjectSheet = false
    @Published public var editingProject: Project?
    @Published public var showingAddWorkspaceSheet = false
    @Published public var editingWorkspace: Workspace?
    @Published public var alertMessage: AlertBanner?
    @Published public var lastWorkspaceBatchResults: [UUID: WorkspaceBatchResult] = [:]

    public struct AlertBanner: Identifiable {
        public let id = UUID()
        public let title: String
        public let message: String
    }

    public init(
        projectStore: ProjectStore? = nil,
        logStore: LogStore? = nil
    ) {
        let store = projectStore ?? ProjectStore()
        let logs = logStore ?? LogStore(retentionLimit: store.settings.logRetentionLimit)
        self.projectStore = store
        self.logStore = logs
        self.processManager = ProcessManager(logStore: logs)
        self.processManager.setReadinessCheckingEnabled(store.settings.readinessCheckEnabled)

        if let first = store.projects.first {
            self.selection = .project(first.id)
        } else if let firstWS = store.workspaces.first {
            self.selection = .workspace(firstWS.id)
        }
    }

    public var selectedProject: Project? {
        guard case .project(let id) = selection else { return nil }
        return projectStore.project(withID: id)
    }

    public var selectedWorkspace: Workspace? {
        guard case .workspace(let id) = selection else { return nil }
        return projectStore.workspace(withID: id)
    }

    public var preferredColorScheme: ColorScheme? {
        switch projectStore.settings.appearance {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    // MARK: - Project Actions

    public func startProject(_ project: Project) async {
        let env = projectStore.resolvedEnvironmentOverrides(for: project)
        let result = await processManager.start(
            project: project,
            environmentOverrides: env,
            settings: projectStore.settings
        )
        if case .failure(let error) = result {
            if case .alreadyActive = error {
                return
            }
            alertMessage = AlertBanner(
                title: "Could Not Start \(project.name)",
                message: error.localizedDescription
            )
        }
    }

    public func stopProject(_ project: Project) async {
        await processManager.stop(projectID: project.id)
    }

    public func restartProject(_ project: Project) async {
        let env = projectStore.resolvedEnvironmentOverrides(for: project)
        let result = await processManager.restart(
            project: project,
            environmentOverrides: env,
            settings: projectStore.settings
        )
        if case .failure(let error) = result {
            alertMessage = AlertBanner(
                title: "Could Not Restart \(project.name)",
                message: error.localizedDescription
            )
        }
    }

    public func openInBrowser(_ project: Project) {
        guard let url = project.resolvedLocalhostURL else {
            alertMessage = AlertBanner(
                title: "No Localhost URL Configured",
                message: "Set a localhost URL or expected port for \(project.name) to open it in your browser."
            )
            return
        }
        NSWorkspace.shared.open(url)
    }

    public func openInEditor(_ project: Project) async {
        let result = await EditorLauncher.openProjectFolder(
            project,
            defaultEditor: projectStore.settings.defaultEditor
        )
        if case .failure(let error) = result {
            alertMessage = AlertBanner(
                title: "Unable to Open Editor",
                message: error.localizedDescription
            )
        }
    }

    public func duplicateProject(_ project: Project) {
        let copy = projectStore.duplicateProject(project)
        selection = .project(copy.id)
    }

    public func deleteProject(_ project: Project) async {
        if processManager.status(for: project.id).state.isActive {
            await processManager.stop(projectID: project.id)
        }
        projectStore.deleteProject(id: project.id)
        if case .project(project.id) = selection {
            selection = projectStore.projects.first.map { .project($0.id) }
        }
    }

    public func locateFolder(for project: Project) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Folder"
        panel.message = "Locate the project folder for \(project.name)."
        if panel.runModal() == .OK, let url = panel.url {
            projectStore.relocateProjectFolder(id: project.id, newFolderURL: url)
        }
    }

    // MARK: - Workspace Actions

    public func startWorkspace(_ workspace: Workspace) async {
        let projects = projectStore.projects(in: workspace)
        var results: [WorkspaceProjectActionResult] = []

        for project in projects {
            let currentState = processManager.status(for: project.id).state
            if currentState == .running || currentState == .starting {
                results.append(WorkspaceProjectActionResult(
                    projectID: project.id,
                    projectName: project.name,
                    succeeded: true,
                    message: "Already \(currentState.displayName.lowercased())."
                ))
                continue
            }
            let env = projectStore.resolvedEnvironmentOverrides(for: project)
            let outcome = await processManager.start(
                project: project,
                environmentOverrides: env,
                settings: projectStore.settings
            )
            switch outcome {
            case .success:
                results.append(WorkspaceProjectActionResult(
                    projectID: project.id,
                    projectName: project.name,
                    succeeded: true,
                    message: "Started."
                ))
            case .failure(let error):
                results.append(WorkspaceProjectActionResult(
                    projectID: project.id,
                    projectName: project.name,
                    succeeded: false,
                    message: error.localizedDescription
                ))
            }
        }

        lastWorkspaceBatchResults[workspace.id] = WorkspaceBatchResult(
            workspaceID: workspace.id,
            actionName: "Start All",
            projectResults: results
        )
    }

    public func stopWorkspace(_ workspace: Workspace) async {
        let projects = projectStore.projects(in: workspace)
        var results: [WorkspaceProjectActionResult] = []

        let tasks = projects.map { project in
            Task { @MainActor in
                await self.processManager.stop(projectID: project.id)
                return WorkspaceProjectActionResult(
                    projectID: project.id,
                    projectName: project.name,
                    succeeded: true,
                    message: "Stopped."
                )
            }
        }
        for task in tasks {
            results.append(await task.value)
        }

        let orderedResults = projects.compactMap { p in results.first { $0.projectID == p.id } }
        lastWorkspaceBatchResults[workspace.id] = WorkspaceBatchResult(
            workspaceID: workspace.id,
            actionName: "Stop All",
            projectResults: orderedResults
        )
    }

    public func runningCount(in workspace: Workspace) -> Int {
        projectStore.projects(in: workspace).filter {
            let s = processManager.status(for: $0.id).state
            return s == .running || s == .starting
        }.count
    }

    // MARK: - Settings

    public func updateSettings(_ transform: (inout AppSettings) -> Void) {
        projectStore.updateSettings(transform)
        logStore.updateRetentionLimit(projectStore.settings.logRetentionLimit)
        processManager.setReadinessCheckingEnabled(projectStore.settings.readinessCheckEnabled)
    }

    // MARK: - Window / Quit Coordination

    public func openMainWindow(openWindowAction: OpenWindowAction) {
        NSApp.activate(ignoringOtherApps: true)
        if let existing = NSApp.windows.first(where: { $0.identifier?.rawValue == "main-window" || $0.title == "DevDock" }) {
            existing.makeKeyAndOrderFront(nil)
        } else {
            openWindowAction(id: "main-window")
        }
    }
}
