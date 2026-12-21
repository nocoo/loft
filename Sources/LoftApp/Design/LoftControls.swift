import SwiftUI

enum LoftButtonRole {
    case primary
    case secondary
    case caution
    case destructive
}

struct LoftButtonStyle: ButtonStyle {
    var role: LoftButtonRole = .secondary
    var compact = false
    var horizontalPadding: CGFloat = 14
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        let height: CGFloat = compact ? LoftPalette.compactControlHeight : LoftPalette.controlHeight
        let radius: CGFloat = compact ? 10 : 11
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: height)
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(backgroundFill)
            }
            .overlay {
                if role != .primary || !enabled {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 0.7)
                }
            }
            .brightness(pressed ? -0.08 : (enabled && hovered ? 0.035 : 0))
            .scaleEffect(pressed && !reduceMotion ? 0.975 : 1)
            .contentShape(.rect(cornerRadius: radius, style: .continuous))
            .animation(reduceMotion ? nil : .smooth(duration: 0.14), value: pressed)
            .animation(reduceMotion ? nil : .smooth(duration: 0.14), value: enabled)
            .onHover { hovered = $0 }
    }

    private var foregroundColor: Color {
        guard enabled else { return LoftPalette.detail.opacity(0.55) }
        return switch role {
        case .primary: .white
        case .secondary: .primary
        case .caution: LoftPalette.caution
        case .destructive: LoftPalette.danger
        }
    }

    private var borderColor: Color {
        guard enabled else { return LoftPalette.edge }
        return switch role {
        case .primary, .secondary: LoftPalette.edge
        case .caution: LoftPalette.caution.opacity(0.32)
        case .destructive: LoftPalette.danger.opacity(0.32)
        }
    }

    private var backgroundFill: AnyShapeStyle {
        guard enabled else { return AnyShapeStyle(LoftPalette.inset.opacity(0.68)) }
        return switch role {
        case .primary: AnyShapeStyle(LoftPalette.action.gradient)
        case .secondary: AnyShapeStyle(LoftPalette.inset.opacity(0.84))
        case .caution: AnyShapeStyle(LoftPalette.caution.opacity(0.15))
        case .destructive: AnyShapeStyle(LoftPalette.danger.opacity(0.14))
        }
    }
}

struct LoftToggleStyle: ToggleStyle {
    var showsLabel = true
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            let trackColor = configuration.isOn ? LoftPalette.action : LoftPalette.switchOff
            let pill = ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(trackColor.opacity(enabled ? (hovered ? 0.92 : 1) : 0.45))
                    .frame(width: 46, height: 26)
                Circle()
                    .fill(.white)
                    .frame(width: 20, height: 20)
                    .shadow(color: .black.opacity(0.18), radius: 2.2, y: 1)
                    .padding(3)
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.16), value: configuration.isOn)

            if showsLabel {
                HStack(spacing: 10) {
                    pill
                    configuration.label
                        .fixedSize(horizontal: false, vertical: true)
                }
                .contentShape(Rectangle())
            } else {
                pill
                    .contentShape(Capsule())
            }
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.checkbox)
        }
        .onHover { hovered = $0 }
    }
}

struct LoftSegmentOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var count: Int?

    var id: Value { value }
}

struct LoftSegmentedPicker<Value: Hashable>: View {
    let options: [LoftSegmentOption<Value>]
    @Binding var selection: Value
    var minHeight: CGFloat = 30
    @Namespace private var indicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options) { option in
                segment(option)
            }
        }
        .padding(3.5)
        .background(
            LoftPalette.inset.opacity(reduceTransparency ? 1 : 0.78),
            in: Capsule(style: .continuous)
        )
        .overlay {
            Capsule(style: .continuous).strokeBorder(LoftPalette.edge, lineWidth: 0.6)
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.14), value: selection)
    }

    private func segment(_ option: LoftSegmentOption<Value>) -> some View {
        let selected = selection == option.value
        return Button {
            guard !selected else { return }
            selection = option.value
        } label: {
            HStack(spacing: 4) {
                Text(option.title)
                if let count = option.count {
                    Text("\(count)")
                        .monospacedDigit()
                        .foregroundStyle(selected ? LoftPalette.accent.opacity(0.86) : LoftPalette.muted)
                }
            }
            .font(.system(size: 12, weight: selected ? .semibold : .medium))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(selected ? LoftPalette.accent : LoftPalette.detail)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .background {
                if selected {
                    Capsule(style: .continuous)
                        .fill(LoftPalette.surface)
                        .shadow(color: .black.opacity(0.11), radius: 3, y: 1)
                        .matchedGeometryEffect(id: "loftSegment", in: indicator)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(PressFeedback())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct LoftSelectMenu<Value: Hashable>: View {
    let title: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var width: CGFloat?
    var compact = false
    @State private var hovered = false

    private var currentTitle: String {
        options.first { $0.value == selection }?.title ?? String(describing: selection)
    }

    var body: some View {
        let height = compact ? LoftPalette.compactControlHeight : LoftPalette.controlHeight
        Menu {
            ForEach(options, id: \.value) { option in
                Button {
                    selection = option.value
                } label: {
                    if option.value == selection {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 7) {
                Text(currentTitle)
                    .font(.system(size: compact ? 12 : 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LoftPalette.detail)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .frame(maxWidth: width ?? .infinity, minHeight: height)
            .background(
                LoftPalette.inset.opacity(hovered ? 0.95 : 0.78),
                in: .rect(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(LoftPalette.edge, lineWidth: 0.7)
            }
            .contentShape(.rect(cornerRadius: 10, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: width)
        .help(currentTitle)
        .accessibilityLabel(title)
        .accessibilityValue(currentTitle)
        .onHover { hovered = $0 }
    }
}

struct LoftStepper: View {
    let value: Int
    let range: ClosedRange<Int>
    let step: Int
    var suffix: String = ""
    let onChange: (Int) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            stepButton("Decrease \(step)", symbol: "minus", delta: -step)
            Text("\(value)\(suffix)")
                .font(.system(size: 13.5, weight: .semibold, design: .rounded).monospacedDigit())
                .frame(minWidth: 58)
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: value)
            stepButton("Increase \(step)", symbol: "plus", delta: step)
        }
        .padding(3.5)
        .background(LoftPalette.inset.opacity(0.76), in: Capsule(style: .continuous))
        .overlay {
            Capsule(style: .continuous).strokeBorder(LoftPalette.edge, lineWidth: 0.6)
        }
    }

    private func stepButton(_ label: String, symbol: String, delta: Int) -> some View {
        let next = min(range.upperBound, max(range.lowerBound, value + delta))
        let enabled = next != value
        return Button {
            onChange(next)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(enabled ? Color.primary : LoftPalette.detail.opacity(0.42))
                .frame(width: 28, height: 28)
                .background(LoftPalette.surface.opacity(enabled ? 0.92 : 0.4), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressFeedback())
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

struct LoftSearchField: View {
    let placeholder: String
    @Binding var text: String
    var height: CGFloat = 32
    var isFocused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LoftPalette.muted)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused(isFocused)
                .onExitCommand {
                    if !text.isEmpty { text = "" }
                    isFocused.wrappedValue = false
                }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(LoftPalette.muted)
                        .frame(width: 22, height: 22)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Clear (Esc)")
                .accessibilityLabel("Clear Filter")
            }
        }
        .padding(.horizontal, 11)
        .frame(height: height)
        .background(
            LoftPalette.surface.opacity(0.84),
            in: .rect(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isFocused.wrappedValue ? LoftPalette.accent.opacity(0.72) : LoftPalette.edge,
                    lineWidth: isFocused.wrappedValue ? 1.4 : 0.8
                )
        }
    }
}

struct LoftFieldModifier: ViewModifier {
    var height: CGFloat = LoftPalette.controlHeight
    var isFocused = false
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .frame(height: height)
            .background(
                LoftPalette.surface.opacity(enabled ? 0.9 : 0.55),
                in: .rect(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isFocused ? LoftPalette.accent.opacity(0.72) : LoftPalette.edge,
                        lineWidth: isFocused ? 1.4 : 0.8
                    )
            }
    }
}

extension View {
    func loftField(height: CGFloat = LoftPalette.controlHeight, focused: Bool = false) -> some View {
        modifier(LoftFieldModifier(height: height, isFocused: focused))
    }
}

struct SortableColumnHeader: View {
    let title: String
    let active: Bool
    let ascending: Bool
    var alignment: Alignment = .leading
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if alignment == .trailing { Spacer(minLength: 0) }
                Text(title)
                    .font(LoftPalette.micro)
                    .fontWeight(active ? .semibold : .medium)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if active {
                    Image(systemName: ascending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                }
                if alignment == .leading { Spacer(minLength: 0) }
            }
            .foregroundStyle(active ? LoftPalette.accent : LoftPalette.detail)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sort by \(title)")
    }
}

struct SortDirectionButton: View {
    let ascending: Bool
    var height: CGFloat = 30
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: ascending ? "arrow.up" : "arrow.down")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(LoftPalette.detail)
                .frame(width: height, height: height)
                .background(LoftPalette.inset.opacity(0.8), in: .rect(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(LoftPalette.edge, lineWidth: 0.7)
                }
                .contentShape(.rect(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PressFeedback())
        .help(ascending ? "Ascending order (click to reverse)" : "Descending order (click to reverse)")
        .accessibilityLabel(ascending ? "Sort Ascending" : "Sort Descending")
    }
}
