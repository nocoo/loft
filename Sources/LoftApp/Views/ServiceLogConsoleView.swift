import AppKit
import LoftCore
import SwiftUI

struct ServiceLogConsoleView: View {
    let service: ServiceDefinition
    @State private var logFilter = ""
    @State private var logLines: [String] = []
    @State private var logLoadError: String?
    @FocusState private var isFilterFocused: Bool

    var body: some View {
        LoftBentoCard(padding: 10) {
            VStack(alignment: .leading, spacing: 8) {
                logHeaderToolbar
                consoleBody
            }
        }
        .background(
            Button { isFilterFocused = true } label: { EmptyView() }
                .frame(width: 0, height: 0)
                .opacity(0)
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityHidden(true)
        )
        .onAppear { reloadLogs() }
        .onChange(of: service.id) { _, _ in
            logFilter = ""
            reloadLogs()
        }
        .onChange(of: service.mode) { _, _ in reloadLogs() }
    }

    private var logHeaderToolbar: some View {
        let copyTitle = logFilter.trimmingCharacters(in: .whitespaces).isEmpty ? "Copy All" : "Copy Filtered"
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text("Log Tail")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LoftTheme.inkPrimary)
                LoftMetaPill(text: "\(filteredLogs.count) lines")
                Spacer()
                filterTextField.frame(width: 170)
                Button(copyTitle) { copyLogs() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(filteredLogs.isEmpty)
                Button("Reload") { reloadLogs() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Text("Log Tail").font(.system(size: 12, weight: .semibold))
                    LoftMetaPill(text: "\(filteredLogs.count)")
                    Spacer()
                    Button(copyTitle) { copyLogs() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(filteredLogs.isEmpty)
                    LoftGhostIconButton(systemImage: "arrow.clockwise", help: "Reload Logs") { reloadLogs() }
                }
                filterTextField
            }
        }
    }

    private var filterTextField: some View {
        TextField("Filter logs…", text: $logFilter)
            .textFieldStyle(.roundedBorder)
            .focused($isFilterFocused)
            .onExitCommand {
                if !logFilter.isEmpty { logFilter = "" }
                isFilterFocused = false
            }
    }

    private var consoleBody: some View {
        Group {
            if let logLoadError {
                Text("Failed to read log: \(logLoadError)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Color(red: 0.99, green: 0.55, blue: 0.60))
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredLogs.isEmpty {
                Text(logLines.isEmpty ? "No log output captured yet." : "No lines match filter.")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Color(white: 0.65))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(filteredLogs.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(lineColor(line))
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                }
            }
        }
        .background(LoftTheme.consoleSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .frame(maxHeight: .infinity)
    }

    private var filteredLogs: [String] {
        let query = logFilter.trimmingCharacters(in: .whitespaces).lowercased()
        if query.isEmpty { return logLines }
        return logLines.filter { $0.lowercased().contains(query) }
    }

    private func lineColor(_ line: String) -> Color {
        let lower = line.lowercased()
        if lower.contains("error") || lower.contains("fatal") || lower.contains("panic") {
            return Color(red: 0.99, green: 0.55, blue: 0.60)
        }
        if lower.contains("warn") {
            return Color(red: 0.98, green: 0.80, blue: 0.35)
        }
        return Color(white: 0.88)
    }

    private func copyLogs() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(filteredLogs.joined(separator: "\n"), forType: .string)
    }

    private func reloadLogs() {
        let serviceID = service.id
        let isLaunchd = service.mode == .launchd
        Task.detached(priority: .userInitiated) {
            do {
                let paths = try ConfigPaths.resolve()
                let logURL = isLaunchd ? paths.launchdLogURL(for: serviceID) : paths.modeALogURL(for: serviceID)
                guard FileManager.default.fileExists(atPath: logURL.path) else {
                    await MainActor.run {
                        guard self.service.id == serviceID else { return }
                        self.logLoadError = nil
                        self.logLines = []
                    }
                    return
                }
                let lines = try ManagedProcessRunner.readLogTail(logURL: logURL, maxLines: 500).lines
                await MainActor.run {
                    guard self.service.id == serviceID else { return }
                    self.logLoadError = nil
                    self.logLines = lines
                }
            } catch {
                await MainActor.run {
                    guard self.service.id == serviceID else { return }
                    self.logLoadError = error.localizedDescription
                    self.logLines = []
                }
            }
        }
    }
}
