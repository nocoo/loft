import LoftCore
import SwiftUI

struct PopoverGroupExpandedView: View {
    let group: ServiceGroup
    let viewModel: LoftViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(group.trees, id: \.id) { tree in
                ForEach(tree.allNodes, id: \.id) { node in
                    HStack(spacing: 6) {
                        Text(node.pid == tree.root.pid ? "•" : "└")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(LoftTheme.inkTertiary)
                        Text(node.name)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(LoftTheme.inkSecondary)
                            .lineLimit(1)
                        Text("#\(node.pid)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(LoftTheme.inkTertiary)
                        Spacer()
                        Text(CLIJSON.formatBytes(node.footprintBytes))
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(LoftTheme.inkTertiary)
                        if canKillSingleLeaf(node: node, tree: tree) {
                            Button {
                                Task { await viewModel.stopGroup(group, singlePid: node.pid) }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(LoftTheme.coral)
                            }
                            .buttonStyle(.plain)
                            .help("Stop Leaf PID \(node.pid)")
                            .accessibilityLabel("Stop leaf process \(node.name) PID \(node.pid)")
                        }
                    }
                }
            }
        }
        .padding(.leading, 34)
        .padding(.top, 2)
    }

    private func canKillSingleLeaf(node: ProcessNode, tree: ProcessTree) -> Bool {
        group.section == .dev && node.isLeaf && node.pid != tree.root.pid && node.role == .normal
    }
}

struct PopoverGroupForceBannerView: View {
    let group: ServiceGroup
    let token: ForceCloseToken
    let viewModel: LoftViewModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let remaining = max(0, Int(ceil(token.expiresAtEpochSec - context.date.timeIntervalSince1970)))
            let expired = remaining == 0 || viewModel.remainingSeconds(for: token) == nil
            let isStopping = viewModel.stoppingTargets.contains(group.projectKey)
            HStack(spacing: 6) {
                Image(systemName: "bolt.trianglebadge.exclamationmark.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(LoftTheme.coral)
                Text(expired ? "Token expired" : "Timeout · Force Kill (\(remaining)s)")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(LoftTheme.coral)
                    .lineLimit(1)
                Spacer()
                Button("Cancel") { viewModel.dismissForceToken(forGroupKey: group.projectKey) }
                    .buttonStyle(.borderless)
                    .font(.system(size: 10.5))
                    .foregroundStyle(LoftTheme.inkSecondary)
                Button(isStopping ? "Killing…" : "Force Kill") {
                    Task { await viewModel.redeemForceToken(forGroupKey: group.projectKey) }
                }
                .buttonStyle(.borderedProminent)
                .tint(LoftTheme.coral)
                .controlSize(.mini)
                .disabled(isStopping || expired)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(LoftTheme.coral.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .padding(.leading, 34)
        }
    }
}
