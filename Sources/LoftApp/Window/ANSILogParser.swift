import AppKit
import SwiftUI

enum ANSILogParser {
    fileprivate struct SGRState {
        var foreground: Color?
        var bold = false
        var dim = false
        var italic = false
        var underline = false

        mutating func reset() {
            foreground = nil
            bold = false
            dim = false
            italic = false
            underline = false
        }
    }

    static func containsANSI(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value == 0x1B }
    }

    static func stripANSI(_ text: String) -> String {
        guard containsANSI(text) else { return text }
        var out = ""
        out.reserveCapacity(text.count)
        let scalars = Array(text.unicodeScalars)
        var idx = 0
        while idx < scalars.count {
            if scalars[idx].value == 0x1B, let next = skipEscapeSequence(scalars, from: idx) {
                idx = next
                continue
            }
            out.unicodeScalars.append(scalars[idx])
            idx += 1
        }
        return out
    }

    static func render(_ text: String, defaultColor: Color) -> AttributedString {
        guard containsANSI(text) else {
            var attr = AttributedString(text)
            attr.foregroundColor = defaultColor
            return attr
        }
        var result = AttributedString()
        var state = SGRState()
        let scalars = Array(text.unicodeScalars)
        var idx = 0
        var chunkStart = 0

        while idx < scalars.count {
            if scalars[idx].value == 0x1B {
                appendChunk(scalars[chunkStart..<idx], state: state, defaultColor: defaultColor, into: &result)
                if let parsed = parseEscapeSequence(scalars, from: idx) {
                    if let codes = parsed.sgrCodes {
                        applySGR(codes, to: &state)
                    }
                    idx = parsed.nextIndex
                } else {
                    idx += 1
                }
                chunkStart = idx
            } else {
                idx += 1
            }
        }
        appendChunk(scalars[chunkStart..<scalars.count], state: state, defaultColor: defaultColor, into: &result)
        return result
    }
}

private extension ANSILogParser {
    struct EscapeMatch {
        let nextIndex: Int
        let sgrCodes: [Int]?
    }

    static func skipEscapeSequence(_ scalars: [UnicodeScalar], from start: Int) -> Int? {
        parseEscapeSequence(scalars, from: start)?.nextIndex
    }

    static func parseEscapeSequence(_ scalars: [UnicodeScalar], from start: Int) -> EscapeMatch? {
        guard start + 1 < scalars.count else { return nil }
        let second = scalars[start + 1].value
        if second == 0x5B { // '[' CSI sequence
            var cursor = start + 2
            while cursor < scalars.count {
                let val = scalars[cursor].value
                if val >= 0x40 && val <= 0x7E {
                    if val == 0x6D { // 'm' SGR
                        let params = String(String.UnicodeScalarView(scalars[(start + 2)..<cursor]))
                        let codes = params.isEmpty
                            ? [0]
                            : params.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
                        return EscapeMatch(nextIndex: cursor + 1, sgrCodes: codes)
                    }
                    return EscapeMatch(nextIndex: cursor + 1, sgrCodes: nil)
                }
                cursor += 1
            }
            return EscapeMatch(nextIndex: scalars.count, sgrCodes: nil)
        }
        if second == 0x5D { // ']' OSC sequence terminated by BEL or ST
            var cursor = start + 2
            while cursor < scalars.count {
                if scalars[cursor].value == 0x07 {
                    return EscapeMatch(nextIndex: cursor + 1, sgrCodes: nil)
                }
                if scalars[cursor].value == 0x1B, cursor + 1 < scalars.count, scalars[cursor + 1].value == 0x5C {
                    return EscapeMatch(nextIndex: cursor + 2, sgrCodes: nil)
                }
                cursor += 1
            }
            return EscapeMatch(nextIndex: scalars.count, sgrCodes: nil)
        }
        return nil
    }

    static func appendChunk(
        _ slice: ArraySlice<UnicodeScalar>,
        state: SGRState,
        defaultColor: Color,
        into target: inout AttributedString
    ) {
        guard !slice.isEmpty else { return }
        var segment = AttributedString(String(String.UnicodeScalarView(slice)))
        let baseColor = state.foreground ?? defaultColor
        segment.foregroundColor = state.dim ? baseColor.opacity(0.55) : baseColor
        if state.bold && state.italic {
            segment.font = .system(size: 11.5, weight: .bold, design: .monospaced).italic()
        } else if state.bold {
            segment.font = .system(size: 11.5, weight: .bold, design: .monospaced)
        } else if state.italic {
            segment.font = .system(size: 11.5, weight: .regular, design: .monospaced).italic()
        }
        if state.underline {
            segment.underlineStyle = .single
        }
        target.append(segment)
    }

    static func applySGR(_ codes: [Int], to state: inout SGRState) {
        var idx = 0
        while idx < codes.count {
            let code = codes[idx]
            if code == 38 {
                idx += parseExtendedForeground(codes, from: idx, into: &state)
            } else if !applyColorCode(code, to: &state) {
                applyStyleCode(code, to: &state)
            }
            idx += 1
        }
    }

    static func applyColorCode(_ code: Int, to state: inout SGRState) -> Bool {
        if (30...37).contains(code) {
            state.foreground = standardColor(code - 30, bright: false)
            return true
        }
        if (90...97).contains(code) {
            state.foreground = standardColor(code - 90, bright: true)
            return true
        }
        if code == 39 {
            state.foreground = nil
            return true
        }
        return false
    }

    static func applyStyleCode(_ code: Int, to state: inout SGRState) {
        switch code {
        case 0: state.reset()
        case 1: state.bold = true
        case 2: state.dim = true
        case 3: state.italic = true
        case 4: state.underline = true
        case 22: state.bold = false; state.dim = false
        case 23: state.italic = false
        case 24: state.underline = false
        default: break
        }
    }

    static func parseExtendedForeground(_ codes: [Int], from idx: Int, into state: inout SGRState) -> Int {
        guard idx + 1 < codes.count else { return 0 }
        let mode = codes[idx + 1]
        if mode == 5, idx + 2 < codes.count {
            state.foreground = xterm256Color(codes[idx + 2])
            return 2
        }
        if mode == 2, idx + 4 < codes.count {
            let red = Double(min(255, max(0, codes[idx + 2]))) / 255.0
            let green = Double(min(255, max(0, codes[idx + 3]))) / 255.0
            let blue = Double(min(255, max(0, codes[idx + 4]))) / 255.0
            state.foreground = Color(red: red, green: green, blue: blue)
            return 4
        }
        return 0
    }

    static let normalPalette: [Color] = [
        Color(white: 0.45),
        Color(red: 0.96, green: 0.44, blue: 0.50),
        Color(red: 0.34, green: 0.85, blue: 0.58),
        Color(red: 0.96, green: 0.78, blue: 0.36),
        Color(red: 0.42, green: 0.68, blue: 0.98),
        Color(red: 0.84, green: 0.56, blue: 0.98),
        Color(red: 0.36, green: 0.86, blue: 0.92),
        Color(white: 0.90)
    ]

    static let brightPalette: [Color] = [
        Color(white: 0.62),
        Color(red: 1.00, green: 0.56, blue: 0.62),
        Color(red: 0.48, green: 0.94, blue: 0.68),
        Color(red: 1.00, green: 0.86, blue: 0.48),
        Color(red: 0.56, green: 0.78, blue: 1.00),
        Color(red: 0.92, green: 0.68, blue: 1.00),
        Color(red: 0.52, green: 0.94, blue: 0.98),
        Color.white
    ]

    static func standardColor(_ index: Int, bright: Bool) -> Color {
        let palette = bright ? brightPalette : normalPalette
        guard palette.indices.contains(index) else { return palette[7] }
        return palette[index]
    }

    static func xterm256Color(_ code: Int) -> Color {
        if code < 8 { return standardColor(code, bright: false) }
        if code < 16 { return standardColor(code - 8, bright: true) }
        if code >= 232 && code <= 255 {
            let level = (Double(code - 232) * 10.0 + 8.0) / 255.0
            return Color(white: max(0.32, level))
        }
        let offset = max(0, min(215, code - 16))
        let red = Double((offset / 36) % 6) / 5.0
        let green = Double((offset / 6) % 6) / 5.0
        let blue = Double(offset % 6) / 5.0
        return Color(red: red, green: green, blue: blue)
    }
}
