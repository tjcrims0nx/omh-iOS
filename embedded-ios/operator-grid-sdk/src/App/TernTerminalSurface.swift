#if OMH_EMBEDDED_GUEST && OMH_TERN_THEME_SPIKE
import SwiftUI
import UIKit

// Native SwiftUI adaptation of pinned Stencil Labs Tern termview dark theme.
// See Tern-Terminal-NOTICE.txt. This is not the StencilKit grid renderer.
enum TernTerminalTheme {
    static let background: UInt32 = 0x0b0b0c    // Tern --tv-bg (dark)
    static let foreground: UInt32 = 0xe4e4e7    // Tern --tv-fg (dark)
    static let rail: UInt32 = 0x50525a          // Tern --ansi0 (dark)
    static let green: UInt32 = 0x3ecf8e         // Tern --ansi2 (dark)
    static let purple: UInt32 = 0xb98cff        // Tern --ansi5 (dark)

    // Preserve OMH's established light mint text and its contrast acceptance.
    static let operatorInk = Color(red: 0.76, green: 1.00, blue: 0.86)

    static func color(_ rgb: UInt32) -> Color {
        Color(.sRGB, red: Double((rgb >> 16) & 255) / 255,
              green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255, opacity: 1)
    }
}

@MainActor
struct TernTerminalSurface: View {
    let transcript: String
    let height: CGFloat
    let running: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            titleBar
            Rectangle().fill(TernTerminalTheme.color(TernTerminalTheme.rail)).frame(height: 1)
                .accessibilityHidden(true)
            ScrollViewReader { output in
                ScrollView {
                    Text(verbatim: transcript.isEmpty ? "Console output appears here." : transcript)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(TernTerminalTheme.operatorInk)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .accessibilityIdentifier("operator-transcript")
                    Color.clear.frame(height: 1).id("serial-end").accessibilityHidden(true)
                }
                .accessibilityIdentifier("operator-transcript-window")
                .onChange(of: transcript) { _ in
                    if !UIAccessibility.isVoiceOverRunning { output.scrollTo("serial-end", anchor: .bottom) }
                }
            }
            .padding(10)
            .frame(height: height)
        }
        .background(TernTerminalTheme.color(TernTerminalTheme.background), in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(TernTerminalTheme.color(TernTerminalTheme.green).opacity(0.82), lineWidth: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true))
    }

    private var titleBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { heading; Spacer(minLength: 8); location.fixedSize() }
            VStack(alignment: .leading, spacing: 5) { heading; location }
        }
        .font(.system(.caption, design: .monospaced))
        .foregroundStyle(TernTerminalTheme.color(TernTerminalTheme.foreground))
        .padding(.horizontal, 10).padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("operator-tern-title")
    }

    private var heading: some View {
        Label("Linux serial console", systemImage: "terminal")
            .foregroundStyle(TernTerminalTheme.color(TernTerminalTheme.foreground))
    }

    private var location: some View {
        Label("On-device", systemImage: running ? "circle.fill" : "circle")
            .foregroundStyle(TernTerminalTheme.color(running ? TernTerminalTheme.green : TernTerminalTheme.purple))
    }
}
#endif
