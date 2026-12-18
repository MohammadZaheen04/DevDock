import AppKit
import DevDockCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var projectStore: ProjectStore

    @State private var additionalPathsText: String = ""
    @State private var shellPathText: String = ""

    var body: some View {
        Form {
            Section("Appearance & Menu Bar") {
                Picker("Appearance", selection: Binding(
                    get: { projectStore.settings.appearance },
                    set: { value in coordinator.updateSettings { $0.appearance = value } }
                )) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }

                Toggle("Show DevDock in Menu Bar", isOn: Binding(
                    get: { projectStore.settings.showMenuBarExtra },
                    set: { value in coordinator.updateSettings { $0.showMenuBarExtra = value } }
                ))

                Toggle("Check localhost port/HTTP readiness automatically", isOn: Binding(
                    get: { projectStore.settings.readinessCheckEnabled },
                    set: { value in coordinator.updateSettings { $0.readinessCheckEnabled = value } }
                ))
            }

            Section("Default Editor") {
                Picker("Editor", selection: defaultEditorTag) {
                    ForEach(EditorChoice.builtInPresets, id: \.displayName) { choice in
                        let installed = EditorLauncher.isInstalled(choice, defaultChoice: choice)
                        Text(installed ? choice.displayName : "\(choice.displayName) (Not installed)")
                            .tag(tag(for: choice))
                    }
                    if case .custom(let path, let display, _) = projectStore.settings.defaultEditor {
                        Text("\(display) (\(URL(fileURLWithPath: path).lastPathComponent))")
                            .tag("custom")
                    }
                }

                Button("Select Custom Application…") {
                    chooseCustomDefaultEditor()
                }
            }

            Section("Shell & PATH") {
                TextField("Shell Executable", text: $shellPathText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .onSubmit {
                        coordinator.updateSettings { $0.shellPath = shellPathText }
                    }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Additional PATH directories (colon-separated or one per line)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $additionalPathsText)
                        .font(.system(.caption, design: .monospaced))
                        .frame(height: 68)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(.separator, lineWidth: 1)
                        )
                    HStack {
                        Button("Apply Shell & PATH Settings") {
                            applyPathSettings()
                        }
                        Spacer()
                        Text("Automatically includes /opt/homebrew/bin, nvm, fnm, bun, volta, mise, pyenv.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Logs") {
                Picker("Retained lines per project", selection: Binding(
                    get: { projectStore.settings.logRetentionLimit },
                    set: { value in coordinator.updateSettings { $0.logRetentionLimit = value } }
                )) {
                    Text("500 lines").tag(500)
                    Text("2,000 lines (Default)").tag(2000)
                    Text("5,000 lines").tag(5000)
                    Text("10,000 lines").tag(10000)
                }
            }

            Section("Storage") {
                LabeledContent("Configuration File") {
                    Text(projectStore.storageFileURL.path)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 500)
        .onAppear {
            shellPathText = projectStore.settings.shellPath
            additionalPathsText = projectStore.settings.additionalPathEntries.joined(separator: "\n")
        }
    }

    private func applyPathSettings() {
        let entries = additionalPathsText
            .components(separatedBy: CharacterSet(charactersIn: ":\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        coordinator.updateSettings {
            $0.shellPath = shellPathText.trimmingCharacters(in: .whitespacesAndNewlines)
            $0.additionalPathEntries = entries
        }
    }

    private func chooseCustomDefaultEditor() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Select Editor"
        if panel.runModal() == .OK, let url = panel.url {
            let choice = EditorLauncher.inspectCustomApplication(at: url)
            coordinator.updateSettings { $0.defaultEditor = choice }
        }
    }

    private var defaultEditorTag: Binding<String> {
        Binding(
            get: { tag(for: projectStore.settings.defaultEditor) },
            set: { newTag in
                let next: EditorChoice
                switch newTag {
                case "vscode": next = .visualStudioCode
                case "cursor": next = .cursor
                case "antigravity": next = .antigravity
                case "xcode": next = .xcode
                default: return
                }
                coordinator.updateSettings { $0.defaultEditor = next }
            }
        )
    }

    private func tag(for choice: EditorChoice) -> String {
        switch choice {
        case .appDefault, .visualStudioCode: "vscode"
        case .cursor: "cursor"
        case .antigravity: "antigravity"
        case .xcode: "xcode"
        case .custom: "custom"
        }
    }
}
