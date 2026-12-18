import AppKit
import DevDockCore
import SwiftUI
import UniformTypeIdentifiers

struct LogPanelView: View {
    let project: Project
    @ObservedObject var logBuffer: ProjectLogBuffer
    let logStore: LogStore

    @State private var searchText: String = ""
    @State private var showTimestamps: Bool = true
    @State private var showStdout: Bool = true
    @State private var showStderr: Bool = true
    @State private var showSystem: Bool = true
    @State private var autoScrollEnabled: Bool = true
    @State private var isNearBottom: Bool = true
    @State private var selectedEntryIDs: Set<UInt64> = []

    var body: some View {
        VStack(spacing: 0) {
            toolbarBar
            Divider()
            logContentArea
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var filteredEntries: [LogEntry] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return logBuffer.displayedEntries.filter { entry in
            switch entry.stream {
            case .stdout:
                if !showStdout { return false }
            case .stderr:
                if !showStderr { return false }
            case .system:
                if !showSystem { return false }
            }
            if trimmed.isEmpty { return true }
            return entry.text.localizedCaseInsensitiveContains(trimmed)
        }
    }

    private var toolbarBar: some View {
        HStack(spacing: 8) {
            Text("Live Logs")
                .font(.headline)

            if logBuffer.isPaused {
                Text("Display Paused (still capturing)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.orange.opacity(0.14), in: Capsule())
            }

            Spacer()

            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                TextField("Filter logs…", text: $searchText)
                    .textFieldStyle(.plain)
                    .frame(width: 150)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear log filter")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))

            Menu {
                Toggle("stdout", isOn: $showStdout)
                Toggle("stderr", isOn: $showStderr)
                Toggle("DevDock events", isOn: $showSystem)
                Divider()
                Toggle("Show Timestamps", isOn: $showTimestamps)
                Toggle("Auto-Scroll", isOn: $autoScrollEnabled)
            } label: {
                Label("Options", systemImage: "line.3.horizontal.decrease.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Log display filters and timestamps")

            Button {
                logBuffer.isPaused.toggle()
            } label: {
                Label(
                    logBuffer.isPaused ? "Resume" : "Pause",
                    systemImage: logBuffer.isPaused ? "play.circle" : "pause.circle"
                )
            }
            .help(logBuffer.isPaused ? "Resume live log display" : "Pause live log display (process keeps running)")

            Button {
                copySelectedOrAll()
            } label: {
                Label(selectedEntryIDs.isEmpty ? "Copy All" : "Copy Selected", systemImage: "doc.on.doc")
            }
            .disabled(filteredEntries.isEmpty)
            .help(selectedEntryIDs.isEmpty ? "Copy all retained logs" : "Copy selected log lines")

            Button {
                exportLogs()
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .disabled(logBuffer.allRetainedEntries().isEmpty)
            .help("Export logs to a text file")

            Button {
                selectedEntryIDs.removeAll()
                logStore.clearLogs(for: project.id)
            } label: {
                Label("Clear", systemImage: "trash")
            }
            .disabled(logBuffer.displayedEntries.isEmpty)
            .help("Clear displayed logs")
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var logContentArea: some View {
        ZStack(alignment: .bottomTrailing) {
            if filteredEntries.isEmpty {
                ContentUnavailableView {
                    Label(
                        logBuffer.displayedEntries.isEmpty ? "No Logs Yet" : "No Matching Log Lines",
                        systemImage: "text.alignleft"
                    )
                } description: {
                    Text(
                        logBuffer.displayedEntries.isEmpty
                            ? "Start \(project.name) to stream stdout and stderr output here."
                            : "Adjust your search query or stream filters."
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List(selection: $selectedEntryIDs) {
                        ForEach(filteredEntries) { entry in
                            LogLineRow(entry: entry, showTimestamps: showTimestamps)
                                .tag(entry.id)
                                .listRowInsets(EdgeInsets(top: 1, leading: 10, bottom: 1, trailing: 10))
                                .listRowSeparator(.hidden)
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("log-bottom-anchor")
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .onAppear {
                                isNearBottom = true
                            }
                            .onDisappear {
                                isNearBottom = false
                            }
                    }
                    .listStyle(.plain)
                    .font(.system(.caption, design: .monospaced))
                    .onChange(of: filteredEntries.last?.id) { _, _ in
                        if autoScrollEnabled && isNearBottom && !logBuffer.isPaused {
                            proxy.scrollTo("log-bottom-anchor", anchor: .bottom)
                        }
                    }
                    .onCopyCommand {
                        selectedLogItemProviders()
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if !isNearBottom && autoScrollEnabled {
                            Button {
                                isNearBottom = true
                                withAnimation(.easeOut(duration: 0.15)) {
                                    proxy.scrollTo("log-bottom-anchor", anchor: .bottom)
                                }
                            } label: {
                                Label("Jump to Latest", systemImage: "arrow.down.to.line")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .padding(14)
                        }
                    }
                }
            }
        }
    }

    private func selectedLogItemProviders() -> [NSItemProvider] {
        let text = selectedOrAllFormattedText()
        guard !text.isEmpty else { return [] }
        return [NSItemProvider(object: text as NSString)]
    }

    private func selectedOrAllFormattedText() -> String {
        if !selectedEntryIDs.isEmpty {
            let selectedLines = filteredEntries
                .filter { selectedEntryIDs.contains($0.id) }
                .map { $0.formattedLine(includeTimestamp: showTimestamps) }
            if !selectedLines.isEmpty {
                return selectedLines.joined(separator: "\n")
            }
        }
        return logStore.exportFormattedLogs(
            for: project.id,
            includeTimestamps: showTimestamps,
            allRetained: true
        )
    }

    private func copySelectedOrAll() {
        let content = selectedOrAllFormattedText()
        guard !content.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
    }

    private func exportLogs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        let sanitized = project.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: " ", with: "-")
        panel.nameFieldStringValue = "\(sanitized)-logs.txt"
        panel.prompt = "Export Logs"

        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let content = logStore.exportFormattedLogs(
            for: project.id,
            includeTimestamps: showTimestamps,
            allRetained: true
        )
        try? content.write(to: destination, atomically: true, encoding: .utf8)
    }
}

private struct LogLineRow: View {
    let entry: LogEntry
    let showTimestamps: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if showTimestamps {
                Text(LogEntry.defaultTimestampFormatter.string(from: entry.timestamp))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if entry.stream != .stdout {
                Text(entry.stream == .stderr ? "ERR" : "SYS")
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(entry.stream == .stderr ? Color.red : Color.blue)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(
                        (entry.stream == .stderr ? Color.red : Color.blue).opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 3)
                    )
            }

            Text(entry.text)
                .foregroundStyle(lineColor)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 1)
    }

    private var lineColor: Color {
        switch entry.stream {
        case .stdout: .primary
        case .stderr: .red.opacity(0.92)
        case .system: .secondary
        }
    }
}
