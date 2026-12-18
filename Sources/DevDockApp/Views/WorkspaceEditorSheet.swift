import DevDockCore
import SwiftUI

struct WorkspaceEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var projectStore: ProjectStore
    let existingWorkspace: Workspace?

    @State private var name: String = ""
    @State private var notes: String = ""
    @State private var selectedProjectIDs: Set<UUID> = []
    @State private var validationError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(existingWorkspace == nil ? "New Workspace" : "Edit Workspace")
                    .font(.title3.weight(.semibold))
                Spacer()
            }
            .padding()

            Divider()

            Form {
                Section("Workspace Details") {
                    TextField("Workspace Name (e.g. LMS Stack)", text: $name)
                        .textFieldStyle(.roundedBorder)
                    TextField("Notes (optional)", text: $notes)
                        .textFieldStyle(.roundedBorder)
                }

                Section("Included Projects") {
                    if projectStore.projects.isEmpty {
                        Text("Add projects first, then group them into a workspace.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(projectStore.projects) { project in
                            Toggle(isOn: Binding(
                                get: { selectedProjectIDs.contains(project.id) },
                                set: { isOn in
                                    if isOn {
                                        selectedProjectIDs.insert(project.id)
                                    } else {
                                        selectedProjectIDs.remove(project.id)
                                    }
                                }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(project.name)
                                    Text(project.startCommand)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if let validationError {
                    Text(validationError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(existingWorkspace == nil ? "Create Workspace" : "Save") {
                    saveWorkspace()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 480, height: 460)
        .onAppear {
            if let existingWorkspace {
                name = existingWorkspace.name
                notes = existingWorkspace.notes ?? ""
                selectedProjectIDs = Set(existingWorkspace.projectIDs)
            }
        }
    }

    private func saveWorkspace() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            validationError = "Please enter a workspace name."
            return
        }

        let orderedIDs = projectStore.projects
            .map(\.id)
            .filter { selectedProjectIDs.contains($0) }

        if var updated = existingWorkspace {
            updated.name = trimmed
            updated.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : notes.trimmingCharacters(in: .whitespacesAndNewlines)
            updated.projectIDs = orderedIDs
            projectStore.updateWorkspace(updated)
            coordinator.selection = .workspace(updated.id)
        } else {
            let created = Workspace(name: trimmed, projectIDs: orderedIDs, notes: notes)
            projectStore.addWorkspace(created)
            coordinator.selection = .workspace(created.id)
        }
        dismiss()
    }
}
