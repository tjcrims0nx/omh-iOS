#if OMH_EMBEDDED_GUEST && OMH_NATIVE_TERMINAL_GRID
import SwiftUI
import UIKit

/// UIKit/SwiftUI presentation for the bounded local terminal screen. This is not Tern's Rust renderer.
/// Neither the Canvas nor its accessibility view has any route back to the guest or host.
@MainActor
struct OperatorTerminalGridView: View {
    let screen: OperatorTerminalScreen.Snapshot
    let height: CGFloat
    let running: Bool
    @ScaledMetric(relativeTo: .caption) private var pointSize: CGFloat = 12
    @Environment(\.displayScale) private var scale
    @State private var showingText = false
    @State private var lastAlternate = false

    private let paper = NativeChatPalette.ink
    private let ink = NativeChatPalette.primary
    private let accent = NativeChatPalette.accent
    private var mono: UIFont { .monospacedSystemFont(ofSize: pointSize, weight: .regular) }
    private var cellWidth: CGFloat {
        let width = ("M" as NSString).size(withAttributes: [.font: mono]).width
        return ceil(width * max(scale, 1)) / max(scale, 1)
    }
    private var cellHeight: CGFloat { ceil(mono.lineHeight + 2) }
    private var width: CGFloat { CGFloat(screen.columns) * cellWidth }
    private var readableText: String {
        screen.transcript.isEmpty ? "Console output appears here." : screen.transcript
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(NativeChatPalette.divider).frame(height: 1).accessibilityHidden(true)
            ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(screen.lines.indices, id: \.self) { row in
                            gridRow(screen.lines[row], index: row).id(row)
                        }
                    }
                    .frame(width: width, alignment: .leading)
                    .background(paper)
                    .accessibilityRepresentation {
                        Text(verbatim: readableText).accessibilityIdentifier("operator-transcript")
                    }
                    .padding(10)
                }
                .accessibilityIdentifier("operator-transcript-window")
                .overlay(alignment: .topLeading) {
                    if !running && screen.transcript.isEmpty {
                        Text("Console output appears here.").font(.system(.caption, design: .monospaced))
                            .foregroundStyle(ink).padding(10).accessibilityHidden(true).allowsHitTesting(false)
                    }
                }
                .onChange(of: screen) { layout in
                    guard running, !UIAccessibility.isVoiceOverRunning else { return }
                    if layout.isAlternateScreen {
                        // Start at the actual first row on entry; do not yank the viewport
                        // while an alternate-screen program repaints in place.
                        if lastAlternate != layout.isAlternateScreen { proxy.scrollTo(0, anchor: .topLeading) }
                    } else {
                        proxy.scrollTo(layout.cursorRow, anchor: .bottomLeading)
                    }
                    lastAlternate = layout.isAlternateScreen
                }
            }
            .frame(height: height, alignment: .topLeading)
        }
        .background(paper, in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(accent.opacity(0.8))
            .allowsHitTesting(false).accessibilityHidden(true))
        .sheet(isPresented: $showingText) {
            NavigationStack {
                ScrollView {
                    Text(verbatim: readableText).font(.system(.body, design: .monospaced))
                        .foregroundStyle(ink).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .background(paper)
                .tint(accent)
                .navigationTitle("Screen text").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingText = false } } }
            }
        }
    }

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            HStack { mode.fixedSize(); Spacer(minLength: 8); textButton }
            VStack(alignment: .leading, spacing: 0) { mode; textButton }
        }
        .font(.system(.caption, design: .monospaced)).foregroundStyle(ink)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativeChatPalette.elevated)
    }

    private var mode: some View {
        let title = screen.isAlternateScreen ? "Alternate screen" : "Primary screen"
        return Label(title, systemImage: "terminal")
            .accessibilityIdentifier("operator-grid-screen")
    }

    private var textButton: some View {
        Button("Screen text") { showingText = true }
            .tint(accent)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityIdentifier("operator-grid-text")
    }

    private func gridRow(_ line: OperatorTerminalScreen.Line, index: Int) -> some View {
        Canvas { context, _ in
            var column = 0
            for run in line.runs {
                let length = min(run.text.count, screen.columns - column)
                guard length > 0 else { break }
                let text = String(run.text.prefix(length))
                let start = CGFloat(column) * cellWidth
                let end = CGFloat(column + length) * cellWidth
                let fg = palette(run.style.foreground, default: ink, foreground: true)
                let bg = palette(run.style.background, default: paper, foreground: false)
                let front = run.style.reverse ? bg : fg
                let back = run.style.reverse ? fg : bg
                if run.style.reverse || run.style.background != nil {
                    context.fill(Path(CGRect(x: start, y: 0, width: end - start, height: cellHeight)), with: .color(back))
                }
                let font = Font.system(size: pointSize, weight: run.style.bold ? .bold : .regular, design: .monospaced)
                // The model emits one supported glyph per column. Pin glyphs individually
                // to preserve alignment regardless of font advances, ligature handling or bold.
                if text.contains(where: { $0 != " " }) {
                    for (offset, character) in text.enumerated() where character != " " {
                        let left = start + CGFloat(offset) * cellWidth
                        let scalars = character.unicodeScalars
                        if scalars.count == 1, let scalar = scalars.first,
                           (0x2500...0x257F).contains(scalar.value) {
                            // The pure geometry fragment is translated from pinned
                            // Tern boxdraw.rs; no upstream I/O layer or host renderer.
                            let strokes = TernTerminalBoxDrawing.rectangles(
                                for: scalar, width: Double(cellWidth),
                                height: Double(cellHeight), scale: Double(max(scale, 1)))
                            if !strokes.isEmpty {
                                for stroke in strokes {
                                    let rect = CGRect(x: left + CGFloat(stroke.x), y: CGFloat(stroke.y),
                                                      width: CGFloat(stroke.width), height: CGFloat(stroke.height))
                                    context.fill(Path(rect), with: .color(front))
                                }
                                continue
                            }
                        }
                        let mid = left + cellWidth / 2
                        let glyph = Text(String(character)).font(font).foregroundColor(front)
                        context.draw(glyph, at: CGPoint(x: mid, y: cellHeight / 2), anchor: .center)
                    }
                }
                if run.style.underline {
                    context.fill(Path(CGRect(x: start, y: cellHeight - 2, width: end - start, height: 1)), with: .color(front))
                }
                column += length
            }
            if running, screen.cursorVisible, screen.cursorRow == index,
               (0..<screen.columns).contains(screen.cursorColumn) {
                let x = CGFloat(screen.cursorColumn) * cellWidth
                let rect = CGRect(x: x + 0.5, y: 0.5, width: max(cellWidth - 1, 1), height: max(cellHeight - 1, 1))
                context.stroke(Path(rect), with: .color(accent), lineWidth: 1)
            }
        }
        .frame(width: width, height: cellHeight)
        .accessibilityHidden(true)  // Screen text, not hundreds of individual cells, serves assistive tech.
    }

    private func palette(_ token: OperatorTerminalScreen.ColorToken?, default fallback: Color,
                         foreground: Bool) -> Color {
        func rgb(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Color {
            Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255, opacity: 1)
        }
        guard let token = token else { return fallback }
        switch token {
        case let .rgb(r, g, b): return rgb(r, g, b)
        case let .indexed(value):
            let i = Int(value)
            if i < 16 {
                // Keep ANSI hue/status meaning, separate from the app's chrome.
                // Lift ANSI black only when used as text so it reads on OMH's dark paper.
                if i == 0 { return foreground ? Color(red: 0.56, green: 0.51, blue: 0.63) : paper }
                let table: [UInt32] = [0x100d17, 0xff7478, 0x52d89c, 0xffca68, 0x8eaaff, 0xd29cff, 0x63d9ee, 0xd2ccd9,
                                       0xa99cb5, 0xff9ba4, 0x8be8ba, 0xffdb91, 0xabc1ff, 0xe4c4ff, 0xa1edf4, 0xf3eff8]
                let hex = table[i]
                return rgb(UInt8((hex >> 16) & 255), UInt8((hex >> 8) & 255), UInt8(hex & 255))
            }
            if i >= 232 {
                let value = UInt8(8 + 10 * (i - 232))
                return rgb(value, value, value)
            }
            let levels: [UInt8] = [0, 95, 135, 175, 215, 255]
            let cube = i - 16
            return rgb(levels[cube / 36], levels[(cube / 6) % 6], levels[cube % 6])
        }
    }
}
#endif
