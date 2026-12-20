import Foundation
import SwiftUI

/// The native text fallback is deliberately safe-by-default: no page, remote
/// images, executable content, or rendering of raw HTML. A caller may place a
/// validated rich view alongside this text without changing chat transport.
struct NativeChatMessageBody: View, Equatable {
    let text: String
    let inProgress: Bool
    let interrupted: Bool
    let rendersOpenUI: Bool
    let identifier: String

    var body: some View {
        // Keep the message's AX container concrete. A transparent Group
        // can apply the outer identifier to its single visible descendant.
        VStack(alignment: .leading, spacing: 0) {
            if inProgress {
                if rendersOpenUI, let progress = NativeOpenUICard.progressive(text) {
                    VStack(alignment: .leading, spacing: 9) {
                        openUICard(progress.card, isPreview: true)
                        if !progress.literalTail.isEmpty {
                            Text(verbatim: progress.literalTail)
                                .font(.footnote.monospaced())
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("native-chat-openui-pending-text")
                        }
                    }
                } else {
                    Text(verbatim: text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if interrupted {
                Text(verbatim: text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if rendersOpenUI, let card = NativeOpenUICard.read(text) {
                openUICard(card)
            } else if rendersOpenUI && looksLikeOpenUI {
                // Unsupported structures (including actions and forms) stay
                // literal rather than becoming native or web interaction.
                Text(verbatim: text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(NativeChatMarkdown.blocks(text).enumerated()), id: \.offset) { _, block in
                        switch block {
                        case .prose(let prose):
                            proseText(prose)
                                .fixedSize(horizontal: false, vertical: true)
                        case .code(let language, let code):
                            codeBlock(language: language, code: code)
                        }
                    }
                }
                .textSelection(.enabled)
            }
        }
        .font(.body)
        .foregroundStyle(NativeChatPalette.primary)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme?.lowercased() == "https", url.host != nil,
                  url.user == nil, url.password == nil else { return .discarded }
            return .systemAction
        })
    }

    private var looksLikeOpenUI: Bool {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return source.lowercased().hasPrefix("```openui")
            || source.range(of: #"^root\s*="#, options: .regularExpression) != nil
    }

    private func openUICard(_ card: NativeOpenUICard, isPreview: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(card.blocks.enumerated()), id: \.offset) { index, block in
                switch block {
                case .line(let line):
                    switch line.style {
                    case .heading:
                        let heading = Text(verbatim: line.text)
                            .font(.headline)
                            .accessibilityAddTraits(.isHeader)
                        if index == 0 {
                            // Label the visible heading itself in either phase.
                            // A card layout wrapper may be flattened by AX.
                            heading.accessibilityIdentifier(isPreview
                                ? "native-chat-openui-preview-heading"
                                : "native-chat-openui-settled-heading")
                        } else {
                            heading
                        }
                    case .body:
                        Text(verbatim: line.text)
                            .font(.body)
                    case .caption:
                        Text(verbatim: line.text)
                            .font(.footnote)
                            .foregroundStyle(NativeChatPalette.muted)
                    }
                case .table(let table):
                    openUITable(table)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .textSelection(.enabled)
        .background(NativeChatPalette.elevated, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(NativeChatPalette.divider, lineWidth: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(isPreview ? "native-chat-openui-preview" : "native-chat-openui-card")
    }

    private func openUITable(_ table: NativeOpenUICard.Table) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(table.headers.enumerated()), id: \.offset) { _, name in
                        tableCell(name, isHeader: true)
                    }
                }
                .background(NativeChatPalette.selection)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { column, value in
                            tableCell(value)
                                .accessibilityHint(table.headers.indices.contains(column) ? table.headers[column] : "")
                        }
                    }
                    .background(index.isMultiple(of: 2) ? NativeChatPalette.surface : NativeChatPalette.composer)
                }
            }
            .padding(.trailing, 3)
        }
        .scrollIndicators(.automatic)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Data table")
        .accessibilityIdentifier("native-chat-openui-table")
    }

    private func tableCell(_ text: String, isHeader: Bool = false) -> some View {
        Text(verbatim: text)
            .font(.footnote.weight(isHeader ? .semibold : .regular))
            .frame(maxWidth: 250, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .accessibilityAddTraits(isHeader ? .isHeader : [])
    }

    private func proseText(_ text: String) -> Text {
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace
        if let parsed = try? AttributedString(markdown: text, options: options) { return Text(parsed) }
        return Text(verbatim: text)
    }

    private func codeBlock(language: String?, code: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(language ?? "Code")
                .font(.caption.weight(.semibold))
                .foregroundStyle(NativeChatPalette.muted)
                .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal) {
                Text(verbatim: code)
                    .font(.system(.footnote, design: .monospaced))
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minHeight: 28, alignment: .topLeading)
                    .padding(.trailing, 4)
            }
            .scrollIndicators(.automatic)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NativeChatPalette.ink, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(NativeChatPalette.divider, lineWidth: 1) }
    }
}

enum NativeChatMarkdown {
    enum Block: Equatable {
        case prose(String)
        case code(language: String?, body: String)
    }

    private struct Fence {
        let marker: Character
        let size: Int
        let info: Substring

        init?(_ line: Substring) {
            let start = line.drop(while: { $0 == " " })
            guard line.count - start.count <= 3, let first = start.first, first == "`" || first == "~" else { return nil }
            let run = start.prefix(while: { $0 == first }).count
            guard run >= 3 else { return nil }
            marker = first
            size = run
            info = start.dropFirst(run)
        }

        var language: String? {
            guard let first = info.split(whereSeparator: { $0.isWhitespace }).first else { return nil }
            let acceptable = first.utf8.allSatisfy { char in
                (48...57).contains(char) || (65...90).contains(char) || (97...122).contains(char)
                    || char == 43 || char == 45 || char == 46 || char == 95 || char == 35
            }
            return acceptable && first.utf8.count <= 32 ? String(first) : nil
        }
    }

    static func blocks(_ text: String) -> [Block] {
        var output: [Block] = []
        var prose: [Substring] = []
        var code: [Substring] = []
        var opening: (fence: Fence, source: Substring)?

        func flushProse() {
            let content = prose.joined(separator: "\n")
            if !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { output.append(.prose(content)) }
            prose.removeAll(keepingCapacity: true)
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if let active = opening {
                if let candidate = Fence(line), candidate.marker == active.fence.marker,
                   candidate.size >= active.fence.size, candidate.info.allSatisfy(\.isWhitespace) {
                    output.append(.code(language: active.fence.language, body: code.joined(separator: "\n")))
                    code.removeAll(keepingCapacity: true)
                    opening = nil
                } else {
                    code.append(line)
                }
            } else if let fence = Fence(line), fence.marker != "`" || !fence.info.contains("`") {
                flushProse()
                opening = (fence, line)
            } else {
                prose.append(line)
            }
        }

        // Never drop the tail of an incomplete or malformed fenced reply.
        if let active = opening {
            prose.append(active.source)
            prose.append(contentsOf: code)
        }
        flushProse()
        return output
    }
}
