import AppKit
import LoftCore
import SwiftUI

struct AboutPageView: View {
    private static let repoURL = URL(string: "https://github.com/nocoo/loft")
    private static let licenseURL = URL(string: "https://github.com/nocoo/loft/blob/main/LICENSE")
    private static let issuesURL = URL(string: "https://github.com/nocoo/loft/issues")

    @State private var copiedRepo = false
    @State private var copiedSkill = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader("About") {
                Text("v\(LoftCoreInfo.version)")
                    .font(LoftPalette.label.monospacedDigit())
                    .foregroundStyle(LoftPalette.detail)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(LoftPalette.inset.opacity(0.75), in: Capsule())
            }
            heroCard
            linksGroup
            specsGroup
        }
    }

    private var heroCard: some View {
        HStack(spacing: 24) {
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [LoftPalette.accent.opacity(0.32), .clear],
                            center: .center,
                            startRadius: 8,
                            endRadius: 68
                        )
                    )
                    .frame(width: 128, height: 128)
                BrandLogoView(size: 92)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Loft")
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                Text("Ultra-low-overhead macOS port, heterogeneous process-tree, and dual-mode service instrument.")
                    .font(.system(size: 14))
                    .foregroundStyle(LoftPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        badge("Swift 6 · SwiftPM", symbol: "swift")
                        badge("Zero 3rd-Party Deps", symbol: "shippingbox")
                        badge("arm64 Native", symbol: "cpu")
                        badge("macOS 14+", symbol: "macbook")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            badge("Swift 6 · SwiftPM", symbol: "swift")
                            badge("Zero 3rd-Party Deps", symbol: "shippingbox")
                        }
                        HStack(spacing: 8) {
                            badge("arm64 Native", symbol: "cpu")
                            badge("macOS 14+", symbol: "macbook")
                        }
                    }
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 24)
        .loftSurface()
    }

    private func badge(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(LoftPalette.micro)
            .foregroundStyle(LoftPalette.accent)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 10)
            .frame(height: 27)
            .background(LoftPalette.accent.opacity(0.11), in: Capsule())
    }

    private var linksGroup: some View {
        PreferenceGroup("Project & CLI") {
            PreferenceRow(
                "GitHub Repository",
                detail: "github.com/nocoo/loft",
                symbol: "chevron.left.forwardslash.chevron.right"
            ) {
                Button(copiedRepo ? "Copied" : "Copy URL") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("https://github.com/nocoo/loft", forType: .string)
                    copiedRepo = true
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                Button("Open GitHub") {
                    if let url = Self.repoURL { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
            }
            Divider()
            PreferenceRow(
                "Agent Skill Protocol",
                detail: "Self-contained CLI & JSON Schema manual via `loft --skill`.",
                symbol: "terminal"
            ) {
                Button(copiedSkill ? "Copied" : "Copy `loft --skill`") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("loft --skill", forType: .string)
                    copiedSkill = true
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
            }
            Divider()
            PreferenceRow("Open Source License", detail: "MIT License · © 2026 Zheng Li", symbol: "doc.text") {
                Button("View License") {
                    if let url = Self.licenseURL { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                Button("Report Issue") {
                    if let url = Self.issuesURL { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
            }
        }
    }

    private var specsGroup: some View {
        PreferenceGroup("Core Architecture") {
            PreferenceRow(
                "Darwin Process & Socket Cohort",
                detail: "Direct libproc socket discovery with on-demand target tree enrichment.",
                symbol: "waveform.path.ecg"
            ) {
                Text("libproc + rusage_v4")
                    .font(LoftPalette.label)
                    .foregroundStyle(LoftPalette.detail)
            }
            Divider()
            PreferenceRow(
                "Dual-Mode Service Lifecycle",
                detail: "Mode A detached posix_spawn runner & transactional Mode B LaunchAgent transitions.",
                symbol: "square.stack.3d.up"
            ) {
                Text("Mode A + Mode B")
                    .font(LoftPalette.label)
                    .foregroundStyle(LoftPalette.detail)
            }
            Divider()
            PreferenceRow(
                "Local Privacy Boundary",
                detail: "Read-only localhost Caddy inspection; optional hexly.ai icon fetch on register.",
                symbol: "lock.shield"
            ) {
                Text("Local-First")
                    .font(LoftPalette.label)
                    .foregroundStyle(LoftPalette.detail)
            }
        }
    }
}
