import AppKit
import DevDockCore
import SwiftUI

struct ProjectEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var projectStore: ProjectStore
    let existingProject: Project?

    @State private var name: String = ""
    @State private var folderPath: String = ""
    @State private var groupName: String = ""
    @State private var startCommand: String = ""
    @State private var localhostURL: String = ""
    @State private var expectedPortText: String = ""
    @State private var envItems: [EnvironmentVariableItem] = []
    @State private var preferredEditor: EditorChoice = .appDefault
    @State private var autoRestartEnabled: Bool = false
    @State private var autoRestartMaxAttempts: Int = 3
    @State private var autoRestartBackoff: Double = 2.0

    @State private var inspection: PackageJSONInspection?
    @State private var validationError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(existingProject == nil ? "Add Project" : "Edit Project")
                    .font(.title3.weight(.semibold))
                Spacer()
            }
            .padding()

            Divider()

            Form {
                Section("Project Location") {
                    HStack {
                        TextField("Folder Path", text: $folderPath)
                            .textFieldStyle(.roundedBorder)
                            .onChange(of: folderPath) { _, newPath in
                                inspectFolderIfPossible(path: newPath, autoFillIfBlank: false)
                            }
                        Button("Choose Folder…") {
                            chooseProjectFolder()
                        }
                    }

                    TextField("Display Name", text: $name)
                        .textFieldStyle(.roundedBorder)

                    HStack {
                        TextField("Group (optional, e.g. Work)", text: $groupName)
                            .textFieldStyle(.roundedBorder)
                        if !projectStore.allGroupNames.isEmpty {
                            Menu("Existing") {
                                Button("None") { groupName = "" }
                                Divider()
                                ForEach(projectStore.allGroupNames, id: \.self) { existing in
                                    Button(existing) { groupName = existing }
                                }
                            }
                            .fixedSize()
                        }
                    }
                }

                if let inspection {
                    Section("Detected package.json") {
                        packageInspectionView(inspection)
                    }
                }

                Section("Run & Localhost") {
                    TextField("Start Command (e.g. npm run dev)", text: $startCommand)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))

                    HStack {
                        TextField("Localhost URL (optional, e.g. http://localhost:5173)", text: $localhostURL)
                            .textFieldStyle(.roundedBorder)
                        TextField("Port", text: $expectedPortText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                    }
                }

                Section("Editor") {
                    Picker("Preferred Editor", selection: editorPickerTag) {
                        Text("App Default (\(projectStore.settings.defaultEditor.displayName))").tag("appDefault")
                        Divider()
                        ForEach(EditorChoice.builtInPresets, id: \.displayName) { choice in
                            let installed = EditorLauncher.isInstalled(choice, defaultChoice: projectStore.settings.defaultEditor)
                            Text(installed ? choice.displayName : "\(choice.displayName) (Not installed)")
                                .tag(tag(for: choice))
                        }
                        if case .custom(let path, let display, _) = preferredEditor {
                            Text("\(display) (\(URL(fileURLWithPath: path).lastPathComponent))")
                                .tag("custom")
                        }
                    }

                    HStack {
                        Button("Select Custom Application…") {
                            chooseCustomEditor()
                        }
                        Spacer()
                        if EditorLauncher.resolveEditor(preferredEditor, defaultChoice: projectStore.settings.defaultEditor) == nil {
                            Text("Selected editor was not found on this Mac.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Section("Environment Overrides") {
                    if envItems.isEmpty {
                        Text("No overrides. Secret variables marked with a lock are stored in macOS Keychain instead of config JSON.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach($envItems) { $item in
                            HStack(spacing: 8) {
                                TextField("KEY", text: $item.key)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(.body, design: .monospaced))
                                    .frame(width: 150)

                                Group {
                                    if item.isSecret {
                                        SecureField("Secret value (Keychain)", text: $item.value)
                                    } else {
                                        TextField("Value", text: $item.value)
                                    }
                                }
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.body, design: .monospaced))

                                Toggle(isOn: $item.isSecret) {
                                    Image(systemName: item.isSecret ? "lock.fill" : "lock.open")
                                }
                                .toggleStyle(.button)
                                .help("Store value in macOS Keychain")

                                Button(role: .destructive) {
                                    envItems.removeAll { $0.id == item.id }
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Button {
                        envItems.append(EnvironmentVariableItem(key: "", value: "", isSecret: false))
                    } label: {
                        Label("Add Environment Variable", systemImage: "plus")
                    }
                }

                Section("Reliability") {
                    Toggle("Automatically restart after unexpected failure", isOn: $autoRestartEnabled)
                    if autoRestartEnabled {
                        Stepper("Max retry attempts: \(autoRestartMaxAttempts)", value: $autoRestartMaxAttempts, in: 1...10)
                        Stepper("Delay: \(String(format: "%.1f", autoRestartBackoff))s", value: $autoRestartBackoff, in: 0.5...30.0, step: 0.5)
                    }
                }

                if let validationError {
                    Text(validationError)
                        .foregroundStyle(.red)
                        .font(.caption)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(existingProject == nil ? "Add Project" : "Save Changes") {
                    saveProject()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 640, height: 680)
        .onAppear {
            loadInitialValues()
        }
    }

    @ViewBuilder
    private func packageInspectionView(_ inspection: PackageJSONInspection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let warning = inspection.parseWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 6) {
                Text("Suggested manager:")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(inspection.packageManager.displayName)
                    .font(.caption.weight(.semibold))
                Text(sourceLabel(inspection.detectionSource))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if inspection.scripts.isEmpty {
                Text("No scripts found in package.json.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Click a script to populate Start Command (editable):")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(inspection.scripts) { script in
                            Button {
                                startCommand = script.suggestedCommand
                            } label: {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(script.name)
                                        .font(.caption.weight(.medium))
                                    Text(script.suggestedCommand)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
    }

    private func sourceLabel(_ source: PackageManagerDetectionSource) -> String {
        switch source {
        case .packageManagerField(let raw):
            return "(from packageManager: \(raw))"
        case .lockfile(let filename):
            return "(from \(filename))"
        case .fallbackDefault:
            return "(default)"
        }
    }

    private func loadInitialValues() {
        guard let existingProject else { return }
        name = existingProject.name
        folderPath = existingProject.folderPath
        groupName = existingProject.groupName ?? ""
        startCommand = existingProject.startCommand
        localhostURL = existingProject.localhostURL ?? ""
        expectedPortText = existingProject.expectedPort.map(String.init) ?? ""
        envItems = projectStore.editableEnvironmentOverrides(for: existingProject)
        preferredEditor = existingProject.preferredEditor
        autoRestartEnabled = existingProject.autoRestartPolicy.isEnabled
        autoRestartMaxAttempts = existingProject.autoRestartPolicy.maxAttempts
        autoRestartBackoff = existingProject.autoRestartPolicy.backoffSeconds
        inspectFolderIfPossible(path: existingProject.folderPath, autoFillIfBlank: false)
    }

    private func chooseProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Project Folder"
        if panel.runModal() == .OK, let url = panel.url {
            folderPath = url.path
            inspectFolderIfPossible(path: url.path, autoFillIfBlank: true)
        }
    }

    private func chooseCustomEditor() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Select Editor"
        if panel.runModal() == .OK, let url = panel.url {
            preferredEditor = EditorLauncher.inspectCustomApplication(at: url)
        }
    }

    private func inspectFolderIfPossible(path: String, autoFillIfBlank: Bool) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            inspection = nil
            return
        }
        let folderURL = URL(fileURLWithPath: trimmed, isDirectory: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: trimmed, isDirectory: &isDir), isDir.boolValue else {
            inspection = nil
            return
        }

        let result = PackageJSONParser.inspect(folderURL: folderURL)
        inspection = result

        if autoFillIfBlank {
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                name = result?.packageName ?? folderURL.lastPathComponent
            }
            if startCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let suggested = result?.preferredStartCommand {
                startCommand = suggested
            }
        }
    }

    private var editorPickerTag: Binding<String> {
        Binding(
            get: { tag(for: preferredEditor) },
            set: { newTag in
                switch newTag {
                case "appDefault": preferredEditor = .appDefault
                case "vscode": preferredEditor = .visualStudioCode
                case "cursor": preferredEditor = .cursor
                case "antigravity": preferredEditor = .antigravity
                case "xcode": preferredEditor = .xcode
                default: break
                }
            }
        )
    }

    private func tag(for choice: EditorChoice) -> String {
        switch choice {
        case .appDefault: "appDefault"
        case .visualStudioCode: "vscode"
        case .cursor: "cursor"
        case .antigravity: "antigravity"
        case .xcode: "xcode"
        case .custom: "custom"
        }
    }

    private func saveProject() {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPath = folderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCommand = startCommand.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanName.isEmpty else {
            validationError = "Please enter a display name."
            return
        }
        guard !cleanPath.isEmpty else {
            validationError = "Please select a project folder."
            return
        }
        guard !cleanCommand.isEmpty else {
            validationError = "Please enter a start command."
            return
        }

        let parsedPort: Int?
        let trimmedPort = expectedPortText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedPort.isEmpty {
            parsedPort = nil
        } else if let p = Int(trimmedPort), (1...65535).contains(p) {
            parsedPort = p
        } else {
            validationError = "Expected port must be a number between 1 and 65535."
            return
        }

        let cleanEnv = envItems.compactMap { item -> EnvironmentVariableItem? in
            let k = item.key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !k.isEmpty else { return nil }
            return EnvironmentVariableItem(id: item.id, key: k, value: item.value, isSecret: item.isSecret)
        }

        let policy = AutoRestartPolicy(
            isEnabled: autoRestartEnabled,
            maxAttempts: autoRestartMaxAttempts,
            backoffSeconds: autoRestartBackoff
        )

        if var updated = existingProject {
            updated.name = cleanName
            updated.folderPath = cleanPath
            updated.groupName = groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : groupName.trimmingCharacters(in: .whitespacesAndNewlines)
            updated.startCommand = cleanCommand
            updated.localhostURL = localhostURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : localhostURL.trimmingCharacters(in: .whitespacesAndNewlines)
            updated.expectedPort = parsedPort
            updated.environmentOverrides = cleanEnv
            updated.preferredEditor = preferredEditor
            updated.autoRestartPolicy = policy
            projectStore.updateProject(updated)
            coordinator.selection = .project(updated.id)
        } else {
            let newProject = Project(
                name: cleanName,
                folderPath: cleanPath,
                groupName: groupName,
                startCommand: cleanCommand,
                localhostURL: localhostURL,
                expectedPort: parsedPort,
                environmentOverrides: cleanEnv,
                preferredEditor: preferredEditor,
                autoRestartPolicy: policy
            )
            projectStore.addProject(newProject)
            coordinator.selection = .project(newProject.id)
        }
        dismiss()
    }
}
