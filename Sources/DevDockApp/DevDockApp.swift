import AppKit
import DevDockCore
import SwiftUI

@main
struct DevDockApp: App {
    @NSApplicationDelegateAdaptor(DevDockAppDelegate.self) private var appDelegate
    @StateObject private var coordinator: AppCoordinator

    init() {
        let coord = AppCoordinator()
        _coordinator = StateObject(wrappedValue: coord)
        appDelegate.coordinator = coord
    }

    var body: some Scene {
        Window("DevDock", id: "main-window") {
            MainWindowView(
                coordinator: coordinator,
                projectStore: coordinator.projectStore,
                processManager: coordinator.processManager
            )
            .preferredColorScheme(coordinator.preferredColorScheme)
            .frame(minWidth: 960, minHeight: 620)
        }
        .defaultSize(width: 1220, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Project…") {
                    coordinator.showingAddProjectSheet = true
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("New Workspace…") {
                    coordinator.showingAddWorkspaceSheet = true
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            }

            CommandMenu("Project") {
                Button("Start") {
                    guard let project = coordinator.selectedProject else { return }
                    Task { await coordinator.startProject(project) }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(coordinator.selectedProject == nil)

                Button("Stop") {
                    guard let project = coordinator.selectedProject else { return }
                    Task { await coordinator.stopProject(project) }
                }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(coordinator.selectedProject == nil)

                Button("Restart") {
                    guard let project = coordinator.selectedProject else { return }
                    Task { await coordinator.restartProject(project) }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(coordinator.selectedProject == nil)

                Divider()

                Button("Open in Editor") {
                    guard let project = coordinator.selectedProject else { return }
                    Task { await coordinator.openInEditor(project) }
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(coordinator.selectedProject == nil)

                Button("Open Localhost in Browser") {
                    guard let project = coordinator.selectedProject else { return }
                    coordinator.openInBrowser(project)
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(coordinator.selectedProject?.resolvedLocalhostURL == nil)
            }
        }

        Settings {
            SettingsView(
                coordinator: coordinator,
                projectStore: coordinator.projectStore
            )
            .preferredColorScheme(coordinator.preferredColorScheme)
        }

        MenuBarExtra(
            isInserted: Binding(
                get: { coordinator.projectStore.settings.showMenuBarExtra },
                set: { newValue in
                    coordinator.updateSettings { $0.showMenuBarExtra = newValue }
                }
            )
        ) {
            MenuBarView(
                coordinator: coordinator,
                projectStore: coordinator.projectStore,
                processManager: coordinator.processManager
            )
            .preferredColorScheme(coordinator.preferredColorScheme)
        } label: {
            MenuBarLabelView(processManager: coordinator.processManager)
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class DevDockAppDelegate: NSObject, NSApplicationDelegate {
    weak var coordinator: AppCoordinator?
    private var isTerminatingAfterStop = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    /// Keep DevDock alive in the menu bar when the main window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Reopen main window when user clicks the Dock icon after closing the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            for window in sender.windows where window.canBecomeMain {
                window.makeKeyAndOrderFront(nil)
                break
            }
        }
        return true
    }

    /// Prompt before quitting if development servers are still running so no orphaned processes remain.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isTerminatingAfterStop {
            return .terminateNow
        }
        guard let coordinator, coordinator.processManager.hasActiveProcesses else {
            return .terminateNow
        }

        let runningCount = max(1, coordinator.processManager.activeProjectIDs().count)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = runningCount == 1
            ? "A development server is still running."
            : "\(runningCount) development servers are still running."
        alert.informativeText = "Stop all running project processes before quitting DevDock so no background servers are left behind."
        alert.addButton(withTitle: "Stop Projects and Quit")
        alert.addButton(withTitle: "Cancel")

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            Task { @MainActor [weak self] in
                await coordinator.processManager.stopAll()
                self?.isTerminatingAfterStop = true
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        } else {
            return .terminateCancel
        }
    }
}
