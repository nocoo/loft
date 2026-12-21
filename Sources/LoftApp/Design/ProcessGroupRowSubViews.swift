import LoftCore
import SwiftUI

struct ProcessTreeNodesView: View {
    let group: ServiceGroup
    let viewModel: LoftViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(group.trees, id: \.id) { tree in
                ForEach(tree.allNodes, id: \.id) { node in
                    HStack(spacing: 7) {
                        Text(node.pid == tree.root.pid ? "•" : "└")
                            .font(LoftPalette.mono)
                            .foregroundStyle(LoftPalette.muted)
                        Text(node.name)
                            .font(LoftPalette.mono)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: "#\(node.pid)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(LoftPalette.muted)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 4)
                        Text(CLIJSON.formatBytes(node.footprintBytes))
                            .font(LoftPalette.micro.monospacedDigit())
                            .foregroundStyle(LoftPalette.detail)
                            .fixedSize(horizontal: true, vertical: false)
                        if group.section == .dev && node.isLeaf && node.pid != tree.root.pid && node.role == .normal {
                            Button {
                                Task { await viewModel.stopGroup(group, singlePid: node.pid) }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(LoftPalette.danger)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(PressFeedback())
                            .help("Stop Leaf PID \(node.pid)")
                            .accessibilityLabel("Stop leaf process \(node.name) PID \(node.pid)")
                        }
                    }
                }
            }
        }
        .padding(.leading, 36)
        .padding(.top, 3)
    }
}

struct ForceKillCountdownView: View {
    let group: ServiceGroup
    let token: ForceCloseToken
    let viewModel: LoftViewModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let remaining = max(0, Int(ceil(token.expiresAtEpochSec - context.date.timeIntervalSince1970)))
            let expired = remaining == 0 || viewModel.remainingSeconds(for: token) == nil
            let isStopping = viewModel.stoppingTargets.contains(group.projectKey)
            HStack(spacing: 8) {
                Image(systemName: "bolt.trianglebadge.exclamationmark.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(LoftPalette.danger)
                Text(expired ? "Force token expired" : "Graceful timeout · Force Kill (\(remaining)s)")
                    .font(LoftPalette.micro.monospacedDigit())
                    .foregroundStyle(LoftPalette.danger)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Dismiss") { viewModel.dismissForceToken(forGroupKey: group.projectKey) }
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true, horizontalPadding: 10))
                Button(isStopping ? "Killing…" : "Force Kill") {
                    Task { await viewModel.redeemForceToken(forGroupKey: group.projectKey) }
                }
                .buttonStyle(LoftButtonStyle(role: .destructive, compact: true, horizontalPadding: 10))
                .disabled(isStopping || expired)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(LoftPalette.danger.opacity(0.11), in: .rect(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(LoftPalette.danger.opacity(0.26), lineWidth: 0.7)
            }
            .padding(.leading, 36)
        }
    }
}
