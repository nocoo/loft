import LoftCore
import SwiftUI

struct AddServiceSheetView: View {
    @Bindable var viewModel: LoftViewModel
    @Binding var selectedServiceID: String?
    @Environment(\.dismiss) private var dismiss

    @State private var serviceID = ""
    @State private var displayName = ""
    @State private var workingDirectory = ""
    @State private var commandLine = "bun run start"
    @State private var portsText = ""
    @State private var mode: ServiceMode = .loft
    @State private var localError: String?
    @State private var isSaving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                LoftGroupIconView(descriptor: .runtimeBadge(.generic), size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Register Managed Service")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(LoftTheme.inkPrimary)
                    Text("Configure a dual-mode Loft or LaunchAgent background service.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(LoftTheme.inkSecondary)
                }
            }

            LoftBentoCard(padding: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    labeledField("Service ID (slug)", placeholder: "e.g. raven", text: $serviceID)
                    labeledField("Display Name", placeholder: "Optional", text: $displayName)
                    labeledField("Working Directory", placeholder: "/Users/...", text: $workingDirectory)
                    labeledField("Command", placeholder: "bun run start", text: $commandLine)
                    labeledField("Expected Ports", placeholder: "3000, 3001", text: $portsText)
                    Picker("Execution Mode", selection: $mode) {
                        Text("Loft Managed (Mode A)").tag(ServiceMode.loft)
                        Text("LaunchAgent (Mode B)").tag(ServiceMode.launchd)
                    }
                    .pickerStyle(.segmented)
                }
            }

            if let err = localError ?? viewModel.actionError {
                Text(err)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(LoftTheme.coral)
            }

            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button(isSaving ? "Saving…" : "Register Service") { submit() }
                    .buttonStyle(.borderedProminent)
                    .tint(LoftTheme.cobalt)
                    .disabled(isSaving)
            }
        }
        .padding(18)
        .frame(width: 440)
    }

    private func labeledField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(LoftTheme.inkSecondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func submit() {
        let trimmedID = serviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ServiceStore.isValidServiceID(trimmedID) else {
            localError = "Service ID must match ^[a-z0-9][a-z0-9-]*$"
            return
        }
        let args = CommandTokenizer.parse(commandLine)
        let cwd = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cwd.isEmpty, !args.isEmpty else {
            localError = "Working directory and command are required."
            return
        }
        let ports = portsText.split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { (1...65535).contains($0) }
        localError = nil
        isSaving = true
        let svc = ServiceDefinition(
            id: trimmedID,
            name: displayName.isEmpty ? trimmedID.capitalized : displayName,
            mode: mode,
            cwd: ServiceMatcher.canonicalPath(cwd),
            command: args,
            expectedPorts: ports
        )
        Task {
            let ok = await viewModel.createService(svc)
            isSaving = false
            if ok {
                selectedServiceID = svc.id
                dismiss()
            }
        }
    }
}
