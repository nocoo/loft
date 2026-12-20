import LoftCore
import SwiftUI

enum ModeTransitionKind: String, Identifiable {
    case promote
    case demote

    var id: String { rawValue }
}

struct ModeTransitionSheetView: View {
    private enum PromotePreviewState: Equatable {
        case loading
        case ready(String)
        case failed(String)
    }

    let kind: ModeTransitionKind
    let service: ServiceDefinition
    let isExternalRunning: Bool
    @Bindable var viewModel: LoftViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var previewState: PromotePreviewState = .loading
    @State private var takeover = false
    @State private var noStart = false
    @State private var deletePlist = false
    @State private var localError: String?
    @State private var isSubmitting = false

    private var isPreviewReady: Bool {
        if case .ready = previewState { return true }
        return false
    }

    private var previewDisplayText: String {
        switch previewState {
        case .loading:
            "Generating LaunchAgent plist preview…"
        case let .ready(xml):
            xml
        case let .failed(err):
            err
        }
    }

    private var isPreviewFailed: Bool {
        if case .failed = previewState { return true }
        return false
    }

    private var serviceIcon: LogoDescriptor {
        LogoEnricher.resolve(
            customLogoPath: service.logoPath,
            projectRoot: service.cwd,
            appBundlePath: nil,
            commandLine: service.command.joined(separator: " ")
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerSection
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if kind == .promote {
                        promoteBody
                    } else {
                        demoteBody
                    }
                    if let err = localError {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(LoftPalette.caption)
                            .foregroundStyle(LoftPalette.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxHeight: 420)
            .scrollBounceBehavior(.basedOnSize)
            footerButtons
        }
        .padding(22)
        .frame(width: 520)
        .background(LoftPalette.canvas)
        .tint(LoftPalette.action)
        .task(id: noStart) {
            guard kind == .promote else { return }
            let requestedNoStart = noStart
            previewState = .loading
            let result = await viewModel.previewPromotePlist(id: service.id, noStart: requestedNoStart)
            guard !Task.isCancelled, noStart == requestedNoStart else { return }
            switch result {
            case let .success(xml):
                previewState = .ready(xml)
            case let .failure(err):
                previewState = .failed(err.message)
            }
        }
    }

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 11) {
            GroupIconView(descriptor: serviceIcon, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(kind == .promote ? "Promote \(service.name) to LaunchAgent" : "Demote \(service.name) to Mode A")
                    .font(.system(size: 16.5, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
                let subtitle = kind == .promote
                    ? "Review generated LaunchAgent plist before switching '\(service.id)' to Mode B."
                    : "Unload LaunchAgent via launchctl bootout and switch '\(service.id)' back to Loft Mode A."
                Text(subtitle)
                    .font(LoftPalette.caption)
                    .foregroundStyle(LoftPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var promoteBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            ScrollView([.vertical, .horizontal]) {
                Text(previewDisplayText)
                    .font(LoftPalette.mono)
                    .foregroundStyle(isPreviewFailed ? LoftPalette.danger : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(height: 190)
            .background(LoftPalette.inset.opacity(0.85), in: .rect(cornerRadius: 11, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                if isExternalRunning {
                    Toggle("Stop and take over running external process", isOn: $takeover)
                        .toggleStyle(LoftToggleStyle())
                }
                Toggle("Write plist without starting immediately", isOn: $noStart)
                    .toggleStyle(LoftToggleStyle())
            }
            .font(LoftPalette.label)
            .padding(12)
            .loftSurface()
        }
    }

    private var demoteBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            let labelText = service.launchd.label.isEmpty ? service.id : service.launchd.label
            Text("LaunchAgent '\(labelText)' will be stopped if running and returned to Loft process supervision.")
                .font(LoftPalette.caption)
                .foregroundStyle(LoftPalette.detail)
                .fixedSize(horizontal: false, vertical: true)
            if service.launchd.ownedByLoft, let plistPath = service.launchd.plistPath {
                Divider()
                Toggle("Delete generated plist (\(plistPath))", isOn: $deletePlist)
                    .toggleStyle(LoftToggleStyle())
                    .font(LoftPalette.label)
            }
        }
        .padding(14)
        .loftSurface()
    }

    private var footerButtons: some View {
        HStack {
            Button("Cancel") { dismiss() }
                .buttonStyle(LoftButtonStyle(role: .secondary))
                .keyboardShortcut(.cancelAction)
                .disabled(isSubmitting)
            Spacer()
            let title = isSubmitting
                ? "Applying…"
                : (kind == .promote ? "Confirm Promote" : "Confirm Demote")
            Button(title) { submit() }
                .buttonStyle(LoftButtonStyle(role: kind == .promote ? .primary : .caution))
                .keyboardShortcut(.defaultAction)
                .disabled(isSubmitting || (kind == .promote && !isPreviewReady))
        }
    }

    private func submit() {
        localError = nil
        isSubmitting = true
        Task {
            if kind == .promote {
                await viewModel.promoteService(id: service.id, takeover: takeover, noStart: noStart)
            } else {
                await viewModel.demoteService(id: service.id, deletePlist: deletePlist)
            }
            isSubmitting = false
            if let err = viewModel.actionError {
                localError = err
            } else {
                dismiss()
            }
        }
    }
}
