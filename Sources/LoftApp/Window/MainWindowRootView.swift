import LoftCore
import SwiftUI

enum WorkspaceTab: String, Hashable, CaseIterable, Identifiable {
    case ports
    case services
    case caddy
    case settings
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ports: "Ports & Activity"
        case .services: "Managed Services"
        case .caddy: "Caddy Routes"
        case .settings: "Settings"
        case .about: "About"
        }
    }

    var symbolName: String {
        switch self {
        case .ports: "dot.radiowaves.left.and.right"
        case .services: "square.stack.3d.up"
        case .caddy: "network"
        case .settings: "gearshape"
        case .about: "info.circle"
        }
    }

    var usesPageScroll: Bool {
        self == .settings || self == .about
    }
}

@MainActor
@Observable
final class WorkspaceRouter {
    var selectedTab: WorkspaceTab = .ports
    var selectedServiceID: String?
    var editingServiceID: String?
    var inspectedGroup: ServiceGroup?
    var showAddServiceSheet = false
    var showDiscoverSheet = false
}

struct MainWindowRootView: View {
    @Bindable var viewModel: LoftViewModel
    @Bindable var router: WorkspaceRouter
    let onSaveGroup: (ServiceGroup) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        HStack(spacing: 0) {
            WorkspaceSidebar(viewModel: viewModel, router: router)
            contentContainer
        }
        .tint(LoftPalette.action)
        .ignoresSafeArea(.container, edges: .top)
        .background(shortcutsLayer)
    }

    private var contentContainer: some View {
        Group {
            if router.selectedTab.usesPageScroll {
                ScrollView {
                    pageContent
                        .padding(.horizontal, 28)
                        .padding(.top, 20)
                        .padding(.bottom, 28)
                        .frame(maxWidth: 940, alignment: .topLeading)
                        .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                pageContent
                    .padding(.horizontal, 24)
                    .padding(.top, 20)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .id(router.selectedTab)
        .transition(.opacity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: router.selectedTab)
        .safeAreaInset(edge: .bottom, spacing: 0) { floatingNoticeToast }
        .background {
            if reduceTransparency {
                LoftPalette.canvas
            } else {
                WindowMaterial(material: .underWindowBackground, alwaysActive: true)
                LoftPalette.canvas.opacity(0.46)
            }
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch router.selectedTab {
        case .ports:
            PortsPageView(
                viewModel: viewModel,
                inspectedGroup: $router.inspectedGroup,
                onOpenServiceLogs: { svc in
                    router.selectedServiceID = svc.id
                    router.selectedTab = .services
                },
                onEditService: { svc in
                    router.selectedServiceID = svc.id
                    router.editingServiceID = svc.id
                    router.selectedTab = .services
                },
                onOpenCaddy: { router.selectedTab = .caddy },
                onOpenAddService: {
                    router.selectedTab = .services
                    router.showAddServiceSheet = true
                },
                onOpenDiscover: {
                    router.selectedTab = .services
                    router.showDiscoverSheet = true
                },
                onSaveGroup: onSaveGroup
            )
        case .services:
            ServicesPageView(
                viewModel: viewModel,
                selectedServiceID: $router.selectedServiceID,
                editingServiceID: $router.editingServiceID,
                showAddSheet: $router.showAddServiceSheet,
                showDiscoverSheet: $router.showDiscoverSheet
            )
        case .caddy:
            CaddyPageView(viewModel: viewModel) {
                router.selectedTab = .settings
            }
        case .settings:
            SettingsPageView(viewModel: viewModel)
        case .about:
            AboutPageView()
        }
    }

    @ViewBuilder
    private var floatingNoticeToast: some View {
        if let actionErr = viewModel.actionError {
            toastBar(message: actionErr, symbol: "exclamationmark.triangle.fill", tint: LoftPalette.danger) {
                viewModel.dismissActionError()
            }
        } else if let actionNotice = viewModel.actionNotice {
            toastBar(message: actionNotice, symbol: "checkmark.circle.fill", tint: LoftPalette.success) {
                viewModel.dismissActionNotice()
            }
        } else if let scanErr = viewModel.scanError, viewModel.telemetryReadiness == .stale {
            let timeText = viewModel.lastSuccessfulScanAt.map {
                DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .medium)
            } ?? "unknown"
            toastBar(
                message: "Scan stale (\(timeText)): \(scanErr)",
                symbol: "clock.badge.exclamationmark",
                tint: LoftPalette.caution
            ) {
                Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) }
            }
        }
    }

    private func toastBar(message: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Label(message, systemImage: symbol)
                .foregroundStyle(tint)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Dismiss", systemImage: "xmark.circle.fill", action: action)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
        }
        .font(LoftPalette.label)
        .padding(13)
        .background(.regularMaterial, in: .rect(cornerRadius: 15, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(LoftPalette.edge, lineWidth: 0.8)
        }
        .padding(.horizontal, 26)
        .padding(.bottom, 14)
    }

    private var shortcutsLayer: some View {
        Group {
            Button { router.selectedTab = .settings } label: { EmptyView() }
                .keyboardShortcut(",", modifiers: .command)
            Button { Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) } } label: {
                EmptyView()
            }
            .keyboardShortcut("r", modifiers: .command)
            Button {
                router.selectedTab = .services
                router.showAddServiceSheet = true
            } label: { EmptyView() }
                .keyboardShortcut("n", modifiers: .command)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }
}

private struct WorkspaceSidebar: View {
    let viewModel: LoftViewModel
    @Bindable var router: WorkspaceRouter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Namespace private var navigation
    @State private var hovered: WorkspaceTab?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                BrandLogoView(size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Loft").font(.system(size: 18, weight: .bold))
                    Text("v\(LoftCoreInfo.version)")
                        .font(LoftPalette.caption.monospacedDigit())
                        .foregroundStyle(LoftPalette.detail)
                }
            }
            .padding(.leading, 6)
            .padding(.bottom, 12)

            ForEach(Array(WorkspaceTab.allCases.enumerated()), id: \.element) { offset, tab in
                navigationButton(tab)
                    .keyboardShortcut(KeyEquivalent(Character(String(offset + 1))), modifiers: .command)
            }

            Spacer(minLength: 16)
            telemetryFooterButton
        }
        .padding(.horizontal, 12)
        .padding(.top, 38)
        .padding(.bottom, 18)
        .frame(width: 248)
        .frame(maxHeight: .infinity)
        .background {
            if reduceTransparency {
                LoftPalette.sidebar
            } else {
                WindowMaterial(material: .sidebar, alwaysActive: true)
                LinearGradient(
                    colors: [LoftPalette.sidebar.opacity(0.36), LoftPalette.sidebar.opacity(0.14)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
        .overlay(alignment: .trailing) {
            Rectangle().fill(LoftPalette.edge.opacity(0.55)).frame(width: 0.5)
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.1), value: router.selectedTab)
    }

    private func navigationButton(_ tab: WorkspaceTab) -> some View {
        let selected = tab == router.selectedTab
        let badge = badgeText(for: tab)
        return Button {
            router.selectedTab = tab
        } label: {
            HStack(spacing: 9) {
                Image(systemName: tab.symbolName)
                    .font(.system(size: 14.5, weight: .medium))
                    .frame(width: 20)
                    .foregroundStyle(selected ? Color.white : LoftPalette.detail)
                Text(tab.title)
                    .font(.system(size: 13.5, weight: selected ? .semibold : .medium))
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                if let badge {
                    Text(verbatim: badge)
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(selected ? Color.white.opacity(0.92) : LoftPalette.detail)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(
                            selected ? Color.white.opacity(0.18) : LoftPalette.inset.opacity(0.8),
                            in: Capsule()
                        )
                }
            }
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background {
                if selected {
                    selectionPill.matchedGeometryEffect(id: "currentWorkspaceTab", in: navigation)
                } else if tab == hovered {
                    Capsule().fill(LoftPalette.accent.opacity(0.09))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PressFeedback())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { isInside in
            if isInside { hovered = tab } else if tab == hovered { hovered = nil }
        }
    }

    private var selectionPill: some View {
        Capsule()
            .fill(LoftPalette.action.gradient)
            .overlay {
                #if compiler(>=6.2)
                if #available(macOS 26, *), !reduceTransparency {
                    Color.clear.glassEffect(.regular.tint(LoftPalette.action).interactive(!reduceMotion))
                }
                #endif
            }
            .shadow(color: LoftPalette.action.opacity(0.22), radius: 6, y: 3)
    }

    private var telemetryFooterButton: some View {
        let ready = viewModel.telemetryReadiness == .ready
        return Button {
            Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(ready ? LoftPalette.success : LoftPalette.caution)
                    .frame(width: 7, height: 7)
                Text(verbatim: "Poll \(viewModel.activePollingIntervalSec)s · Gen #\(viewModel.latestGeneration)")
                    .font(LoftPalette.micro.monospacedDigit())
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(LoftPalette.detail)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(LoftPalette.inset.opacity(0.55), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressFeedback())
        .help("Refresh Telemetry Now (⌘R)")
    }

    private func badgeText(for tab: WorkspaceTab) -> String? {
        switch tab {
        case .ports:
            return viewModel.snapshot == nil ? nil : "\(viewModel.visibleGroupCount)"
        case .services:
            return "\(viewModel.managedTotalCount)"
        case .caddy:
            guard let status = viewModel.snapshot?.caddyStatus,
                  viewModel.config.caddy.enabled,
                  status.reachable else { return nil }
            return "\(status.routeCount)"
        case .settings, .about:
            return nil
        }
    }
}
