import AppKit
import LoftCore
import Observation
import SwiftUI

@MainActor
@Observable
final class ServiceLogLoader {
    var logLines: [String] = []
    var logLoadError: String?
    private var requestToken = 0
    private var activeTask: Task<Void, Never>?

    func reload(serviceID: String, isLaunchd: Bool, clearExisting: Bool) {
        activeTask?.cancel()
        requestToken += 1
        let token = requestToken
        if clearExisting {
            logLines = []
            logLoadError = nil
        }
        activeTask = Task { [weak self] in
            let outcome = await Self.readTailOnBackground(serviceID: serviceID, isLaunchd: isLaunchd)
            guard let self, !Task.isCancelled, self.requestToken == token else { return }
            switch outcome {
            case let .success(lines):
                self.logLoadError = nil
                self.logLines = lines
            case let .failure(err):
                self.logLoadError = err.message
                self.logLines = []
            }
        }
    }

    func clear(serviceID: String, isLaunchd: Bool) {
        activeTask?.cancel()
        requestToken += 1
        let token = requestToken
        logLines = []
        logLoadError = nil
        activeTask = Task { [weak self] in
            let outcome = await Self.truncateOnBackground(serviceID: serviceID, isLaunchd: isLaunchd)
            guard let self, !Task.isCancelled, self.requestToken == token else { return }
            if case let .failure(err) = outcome {
                self.logLoadError = err.message
            }
        }
    }

    private static func truncateOnBackground(
        serviceID: String,
        isLaunchd: Bool
    ) async -> Result<Void, LoftError> {
        await Task.detached(priority: .userInitiated) {
            do {
                let paths = try ConfigPaths.resolve()
                let logURL = isLaunchd ? paths.launchdLogURL(for: serviceID) : paths.modeALogURL(for: serviceID)
                guard FileManager.default.fileExists(atPath: logURL.path) else {
                    return .success(())
                }
                let handle = try FileHandle(forWritingTo: logURL)
                defer { try? handle.close() }
                try handle.truncate(atOffset: 0)
                return .success(())
            } catch let err as LoftError {
                return .failure(err)
            } catch {
                return .failure(LoftError(code: .runtimeError, message: error.localizedDescription))
            }
        }.value
    }

    private static func readTailOnBackground(
        serviceID: String,
        isLaunchd: Bool
    ) async -> Result<[String], LoftError> {
        await Task.detached(priority: .userInitiated) {
            do {
                let paths = try ConfigPaths.resolve()
                let logURL = isLaunchd ? paths.launchdLogURL(for: serviceID) : paths.modeALogURL(for: serviceID)
                guard FileManager.default.fileExists(atPath: logURL.path) else {
                    return .success([])
                }
                let lines = try ManagedProcessRunner.readLogTail(logURL: logURL, maxLines: 500).lines
                return .success(lines)
            } catch let err as LoftError {
                return .failure(err)
            } catch {
                return .failure(LoftError(code: .runtimeError, message: error.localizedDescription))
            }
        }.value
    }
}

struct ServiceLogConsoleView: View {
    let service: ServiceDefinition
    @State private var logFilter = ""
    @State private var loader = ServiceLogLoader()
    @State private var jumpToBottomTrigger = 0
    @FocusState private var filterFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            toolbar
            consoleSurface
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .loftSurface()
        .background(
            Button { filterFocused = true } label: { EmptyView() }
                .frame(width: 0, height: 0)
                .opacity(0)
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityHidden(true)
        )
        .onAppear {
            loader.reload(serviceID: service.id, isLaunchd: service.mode == .launchd, clearExisting: false)
        }
        .onChange(of: service.id) { _, _ in
            logFilter = ""
            loader.reload(serviceID: service.id, isLaunchd: service.mode == .launchd, clearExisting: true)
        }
        .onChange(of: service.mode) { _, _ in
            loader.reload(serviceID: service.id, isLaunchd: service.mode == .launchd, clearExisting: false)
        }
    }

    private var toolbar: some View {
        let copyHelp = logFilter.trimmingCharacters(in: .whitespaces).isEmpty ? "Copy All Logs" : "Copy Filtered Logs"
        return HStack(spacing: 8) {
            Text("Log Tail")
                .font(LoftPalette.heading)
            StatusPill(text: "\(filteredLogs.count) lines", tint: LoftPalette.accent)
            Spacer()
            LoftSearchField(
                placeholder: "Filter logs…",
                text: $logFilter,
                height: 30,
                isFocused: $filterFocused
            )
            .frame(maxWidth: 210)
            ToolbarAction(
                title: copyHelp,
                symbol: "doc.on.doc",
                feedback: { ToolbarFeedback(symbol: "checkmark", color: LoftPalette.success) },
                action: { copyLogs() }
            )
            .disabled(filteredLogs.isEmpty)
            ToolbarAction(title: "Scroll to Bottom", symbol: "chevron.down.2") {
                jumpToBottomTrigger += 1
            }
            .disabled(filteredLogs.isEmpty)
            ToolbarAction(
                title: "Clear Log File",
                symbol: "trash",
                feedback: { ToolbarFeedback(symbol: "checkmark", color: LoftPalette.success) },
                action: { loader.clear(serviceID: service.id, isLaunchd: service.mode == .launchd) }
            )
            .disabled(loader.logLines.isEmpty)
            ToolbarAction(
                title: "Reload Logs",
                symbol: "arrow.clockwise",
                feedback: { ToolbarFeedback(symbol: "arrow.clockwise", color: LoftPalette.accent, spins: true) },
                action: {
                    loader.reload(serviceID: service.id, isLaunchd: service.mode == .launchd, clearExisting: false)
                }
            )
        }
    }

    private var consoleSurface: some View {
        Group {
            if let loadError = loader.logLoadError {
                Text("Failed to read log: \(loadError)")
                    .font(LoftPalette.mono)
                    .foregroundStyle(Color(red: 0.99, green: 0.55, blue: 0.60))
                    .padding(14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredLogs.isEmpty {
                Text(loader.logLines.isEmpty ? "No log output captured yet." : "No lines match filter.")
                    .font(LoftPalette.mono)
                    .foregroundStyle(Color(white: 0.62))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2.5) {
                            ForEach(Array(filteredLogs.enumerated()), id: \.offset) { _, line in
                                Text(ANSILogParser.render(line, defaultColor: lineColor(line)))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                            Color.clear
                                .frame(height: 1)
                                .id("log-bottom-anchor")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .onChange(of: jumpToBottomTrigger) { _, _ in
                        scrollToBottom(proxy: proxy, animated: !reduceMotion)
                    }
                    .onChange(of: loader.logLines.count) { _, newCount in
                        if newCount > 0 {
                            scrollToBottom(proxy: proxy, animated: false)
                        }
                    }
                    .onAppear {
                        scrollToBottom(proxy: proxy, animated: false)
                    }
                }
            }
        }
        .background(LoftPalette.console, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(0.08), lineWidth: 0.7)
        }
        .frame(maxHeight: .infinity)
    }

    private var filteredLogs: [String] {
        let query = logFilter.trimmingCharacters(in: .whitespaces).lowercased()
        if query.isEmpty { return loader.logLines }
        return loader.logLines.filter { ANSILogParser.stripANSI($0).lowercased().contains(query) }
    }

    private func lineColor(_ line: String) -> Color {
        let lower = ANSILogParser.stripANSI(line).lowercased()
        if lower.contains("error") || lower.contains("fatal") || lower.contains("panic") {
            return Color(red: 0.99, green: 0.56, blue: 0.62)
        }
        if lower.contains("warn") {
            return Color(red: 0.99, green: 0.80, blue: 0.38)
        }
        return Color(white: 0.90)
    }

    private func scrollToBottom(proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.18)) {
                proxy.scrollTo("log-bottom-anchor", anchor: .bottom)
            }
        } else {
            proxy.scrollTo("log-bottom-anchor", anchor: .bottom)
        }
    }

    private func copyLogs() {
        NSPasteboard.general.clearContents()
        let plain = filteredLogs.map { ANSILogParser.stripANSI($0) }.joined(separator: "\n")
        NSPasteboard.general.setString(plain, forType: .string)
    }
}
