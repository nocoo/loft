import AppKit
import LoftCore
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum ServiceFormPanels {
    @MainActor
    static func chooseFolder(prompt: String) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    @MainActor
    static func chooseIconFile() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .webP, .icns]
        panel.prompt = "Choose Icon"
        return panel.runModal() == .OK ? panel.url : nil
    }
}

struct PreparedIconSubmission {
    let persistedPath: String?
    let createdNewManagedFile: Bool
}

@Observable
@MainActor
final class ServiceIconPickerState {
    var githubRepoText = ""
    var fetchedPayload: HexlyIconPayload?
    var localIconPath: String?
    var statusText: String?
    var isFetching = false
    private var generation = 0

    init(initialLocalPath: String? = nil) {
        self.localIconPath = initialLocalPath
    }

    var hasCustomSelection: Bool {
        fetchedPayload != nil || localIconPath != nil
    }

    func invalidate() {
        generation += 1
        isFetching = false
    }

    func reset(status: String? = nil) {
        invalidate()
        fetchedPayload = nil
        localIconPath = nil
        statusText = status
    }

    func fetchPreview(
        using viewModel: LoftViewModel,
        loadingMessage: String? = nil,
        savedHint: String,
        onSuccess: ((HexlyIconPayload) -> Void)? = nil
    ) {
        let repo = githubRepoText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !repo.isEmpty else { return }
        generation += 1
        let expected = generation
        isFetching = true
        statusText = loadingMessage ?? "Fetching icon preview from hexly.ai for \(repo)…"
        Task {
            let result = await viewModel.fetchHexlyIconPreview(ownerRepo: repo)
            guard generation == expected else { return }
            isFetching = false
            switch result {
            case let .success(payload):
                fetchedPayload = payload
                localIconPath = nil
                statusText = "Previewing '\(payload.identity.title)' icon from hexly.ai (\(savedHint))."
                onSuccess?(payload)
            case let .failure(err):
                statusText = err.message
            }
        }
    }

    func chooseLocalIcon(onPicked: (() -> Void)? = nil) {
        guard let url = ServiceFormPanels.chooseIconFile() else { return }
        invalidate()
        fetchedPayload = nil
        localIconPath = url.path
        statusText = "Using local icon: \(url.lastPathComponent)"
        onPicked?()
    }

    func prepareForSubmission(
        using viewModel: LoftViewModel,
        targetSlug: String
    ) -> Result<PreparedIconSubmission, LoftError> {
        invalidate()
        guard let payload = fetchedPayload else {
            if let local = localIconPath {
                viewModel.beginManagedIconSubmission(atPath: local)
            }
            return .success(PreparedIconSubmission(persistedPath: localIconPath, createdNewManagedFile: false))
        }
        switch viewModel.persistHexlyIcon(payload, targetSlug: targetSlug) {
        case let .success(saved):
            viewModel.beginManagedIconSubmission(atPath: saved.localIconPath)
            return .success(PreparedIconSubmission(
                persistedPath: saved.localIconPath,
                createdNewManagedFile: saved.createdNewFile
            ))
        case let .failure(err):
            return .failure(err)
        }
    }

    func finishSubmission(_ submission: PreparedIconSubmission, succeeded: Bool, viewModel: LoftViewModel) {
        guard let path = submission.persistedPath else { return }
        viewModel.endManagedIconSubmission(
            atPath: path,
            cleanupIfCreated: !succeeded && submission.createdNewManagedFile
        )
    }
}

struct ServiceLabeledField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    var height: CGFloat = LoftPalette.compactControlHeight
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.detail)
            TextField(placeholder, text: $text)
                .focused($isFocused)
                .loftField(height: height, focused: isFocused)
        }
    }
}

struct ServiceScriptPillsView: View {
    let options: [ProjectScriptOption]
    let currentCommandLine: String
    let onSelect: (ProjectScriptOption) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Text("Scripts:")
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.detail)
                ForEach(options) { option in
                    let active = currentCommandLine == CommandTokenizer.format(option.command)
                    Button { onSelect(option) } label: {
                        HStack(spacing: 4) {
                            Text(option.name)
                                .font(.system(size: 11, weight: active ? .semibold : .medium, design: .monospaced))
                            if let port = option.detectedPort {
                                Text(verbatim: ":\(port)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(active ? Color.white.opacity(0.85) : LoftPalette.muted)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .foregroundStyle(active ? Color.white : Color.primary)
                        .background(active ? LoftPalette.accent : LoftPalette.inset.opacity(0.82), in: Capsule())
                    }
                    .buttonStyle(PressFeedback())
                }
            }
        }
    }
}

struct ServiceIconPickerSection: View {
    let title: String
    let placeholder: String
    @Bindable var state: ServiceIconPickerState
    var resetStatus: String?
    var isDisabled: Bool = false
    let onFetch: () -> Void
    let onChooseLocal: () -> Void
    @FocusState private var repoFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title)
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.detail)
                Spacer()
                if state.hasCustomSelection {
                    Button("Reset Icon") { state.reset(status: resetStatus) }
                        .buttonStyle(.plain)
                        .font(LoftPalette.micro)
                        .foregroundStyle(LoftPalette.muted)
                        .disabled(isDisabled)
                }
            }
            HStack(spacing: 8) {
                TextField(placeholder, text: Binding(
                    get: { state.githubRepoText },
                    set: { val in
                        state.githubRepoText = val
                        state.invalidate()
                    }
                ))
                .focused($repoFocused)
                .loftField(height: LoftPalette.compactControlHeight, focused: repoFocused)
                .disabled(isDisabled)
                Button(state.isFetching ? "Fetching…" : "Fetch Icon", action: onFetch)
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                    .disabled(
                        isDisabled
                            || state.isFetching
                            || state.githubRepoText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                Button("Local…", action: onChooseLocal)
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                    .disabled(isDisabled || state.isFetching)
            }
            if let status = state.statusText {
                Text(status)
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
