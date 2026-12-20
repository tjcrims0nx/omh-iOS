import Foundation

/// A read-only native view of a small subset of the real OpenUI Lang grammar.
/// Unsupported constructs are left to the presentation layer's literal-text
/// fallback. There is no evaluator for host actions, forms, URLs or code.
struct NativeOpenUICard: Equatable, Sendable {
    struct Line: Equatable, Sendable {
        enum Style: Equatable, Sendable { case heading, body, caption }
        let text: String
        let style: Style
    }
    struct Table: Equatable, Sendable {
        let headers: [String]
        let rows: [[String]]
    }
    enum Block: Equatable, Sendable {
        case line(Line)
        case table(Table)
    }
    let blocks: [Block]
    var lines: [Line] {
        blocks.compactMap { if case .line(let line) = $0 { return line }; return nil }
    }

    static func read(_ original: String) -> Self? {
        guard original.utf8.count <= 16_384 else { return nil }
        var source = original.trimmingCharacters(in: .whitespacesAndNewlines)
        if source.hasPrefix("\u{60}\u{60}\u{60}") {
            var lines = source.split(separator: "\n", omittingEmptySubsequences: false)
            guard lines.count >= 3,
                  ["\u{60}\u{60}\u{60}", "\u{60}\u{60}\u{60}openui", "\u{60}\u{60}\u{60}openui-lang"].contains(String(lines.removeFirst()).lowercased()),
                  lines.removeLast() == "\u{60}\u{60}\u{60}" else { return nil }
            source = lines.joined(separator: "\n")
        }
        guard source.hasPrefix("root"), let tokens = tokenize(Array(source.utf8)) else { return nil }
        var parser = Parser(tokens: tokens)
        guard let plan = parser.program(), let root = plan["root"], case .container = root else { return nil }
        var collector = Collector(plan: plan)
        guard collector.append(root, active: ["root"], depth: 0) == .complete,
              !collector.blocks.isEmpty, collector.used.union(["root"]) == Set(plan.keys) else { return nil }
        return NativeOpenUICard(blocks: collector.blocks)
    }

    struct Progress: Equatable, Sendable {
        let card: NativeOpenUICard
        let literalTail: String
    }

    /// Read only completed, root-reachable assignments from the real OpenUI
    /// stream. A missing forward reference leaves an explicit hole, not a
    /// fabricated component. Nothing after the first hole can reorder the card.
    static func progressive(_ original: String) -> Progress? {
        guard original.utf8.count <= 16_384 else { return nil }
        if let complete = read(original) { return Progress(card: complete, literalTail: "") }
        let source = original.drop(while: { $0.isWhitespace })
        var lines = source.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" })
        if let first = lines.first, first.hasPrefix("\u{60}\u{60}\u{60}") {
            guard ["\u{60}\u{60}\u{60}openui", "\u{60}\u{60}\u{60}openui-lang"].contains(first.lowercased()) else { return nil }
            lines.removeFirst()
        }
        guard (2...33).contains(lines.count), let tail = lines.popLast() else { return nil }

        var plan = [String: Node]()
        var totalTokens = 0
        for line in lines where !line.allSatisfy(\.isWhitespace) {
            guard let tokens = tokenize(Array(line.utf8)), totalTokens + tokens.count <= 512 else { return nil }
            totalTokens += tokens.count
            var parser = Parser(tokens: tokens)
            guard let assignments = parser.program(), assignments.count == 1,
                  let (name, node) = assignments.first, plan[name] == nil,
                  !plan.isEmpty || name == "root" else { return nil }
            plan[name] = node
        }
        guard let root = plan["root"], case .container = root else { return nil }
        var collector = Collector(plan: plan)
        guard collector.append(root, active: ["root"], depth: 0, allowingMissing: true) != .invalid,
              collector.used.union(["root"]) == Set(plan.keys) else { return nil }
        var literalTail = String(tail)

        // The last line is displayed verbatim while incomplete. Reject an
        // unsupported component or impossible syntax as soon as it is known,
        // rather than leaving a previous preview on screen.
        if !tail.allSatisfy(\.isWhitespace) {
            let fence = "\u{60}\u{60}\u{60}"
            // A full closing fence on an invalid program is final enough
            // to fall back. Only one or two arriving backticks are pending.
            if source.hasPrefix(fence) && tail == fence { return nil }
            let isClosingFencePrefix = source.hasPrefix(fence) && fence.hasPrefix(String(tail))
            if !isClosingFencePrefix {
                guard plan.count < 32, let tokens = tokenize(Array(tail.utf8), allowingIncompleteString: true),
                      totalTokens + tokens.count <= 512 else { return nil }
                var parser = Parser(tokens: tokens)
                if let statement = parser.assignment(), parser.cursor == tokens.count {
                    guard plan[statement.0] == nil else { return nil }
                    plan[statement.0] = statement.1
                    // Include a fully closed assignment even if its newline
                    // has not arrived. Its AST is checked just like prior lines.
                    var validation = Collector(plan: plan)
                    guard validation.append(root, active: ["root"], depth: 0, allowingMissing: true) != .invalid,
                          validation.used.union(["root"]) == Set(plan.keys) else { return nil }
                    if validation.blocks != collector.blocks { literalTail = "" }
                    collector = validation
                } else {
                    guard parser.needsMore else { return nil }
                    if case .identifier(let name)? = tokens.first, tokens.count > 1, plan[name] != nil { return nil }
                }
            }
        }
        guard !collector.blocks.isEmpty else { return nil }
        return Progress(card: NativeOpenUICard(blocks: collector.blocks), literalTail: literalTail)
    }

    private enum Token: Equatable {
        case identifier(String)
        case string(String)
        case incompleteString
        case delimiter(UInt8)
    }

    private static func tokenize(_ source: [UInt8], allowingIncompleteString: Bool = false) -> [Token]? {
        var cursor = 0
        var output = [Token]()
        func isLetter(_ byte: UInt8) -> Bool { byte == 95 || (65...90).contains(byte) || (97...122).contains(byte) }
        while cursor < source.count {
            let first = source[cursor]
            if [9, 10, 13, 32].contains(first) { cursor += 1; continue }
            guard output.count < 512 else { return nil }
            if [40, 41, 44, 61, 91, 93].contains(first) {
                output.append(.delimiter(first))
                cursor += 1
            } else if isLetter(first) {
                let start = cursor
                cursor += 1
                while cursor < source.count && (isLetter(source[cursor]) || (48...57).contains(source[cursor])) {
                    cursor += 1
                }
                guard cursor - start <= 64 else { return nil }
                output.append(.identifier(String(decoding: source[start..<cursor], as: UTF8.self)))
            } else if first == 34 {
                let start = cursor
                cursor += 1
                var closed = false
                while cursor < source.count {
                    let byte = source[cursor]
                    cursor += 1
                    if byte == 34 { closed = true; break }
                    if byte == 92 { cursor += 1 }
                }
                if !closed && allowingIncompleteString {
                    guard source.count - start <= 12_002 else { return nil }
                    output.append(.incompleteString)
                    return output
                }
                guard closed, let text = try? JSONDecoder().decode(String.self, from: Data(source[start..<cursor])),
                      text.utf16.count <= 3000 else { return nil }
                output.append(.string(text))
            } else {
                // Notably, the @ action/function prefix, objects, numeric
                // expressions and arbitrary operations are never parsed.
                return nil
            }
        }
        return output
    }

    private indirect enum Node {
        case container([Node])
        case table([Node])
        case column(String, [String])
        case text([Line])
        case reference(String)
    }

    private struct Parser {
        let tokens: [Token]
        var cursor = 0
        private(set) var needsMore = false

        mutating func program() -> [String: Node]? {
            var program = [String: Node]()
            while cursor < tokens.count {
                guard program.count < 32, let (name, node) = assignment(),
                      program[name] == nil else { return nil }
                program[name] = node
            }
            return program
        }

        mutating func assignment() -> (String, Node)? {
            guard case .identifier(let name)? = pop(), expect(61), let node = expression(depth: 0) else { return nil }
            return (name, node)
        }

        mutating func pop() -> Token? {
            guard cursor < tokens.count else { needsMore = true; return nil }
            defer { cursor += 1 }
            return tokens[cursor]
        }

        mutating func take(_ byte: UInt8) -> Bool {
            guard cursor < tokens.count, tokens[cursor] == .delimiter(byte) else { return false }
            cursor += 1
            return true
        }

        mutating func expect(_ byte: UInt8) -> Bool {
            if cursor == tokens.count { needsMore = true }
            return take(byte)
        }

        mutating func readString() -> String? {
            switch pop() {
            case .some(.string(let value)): return value
            case .some(.incompleteString): needsMore = true; return nil
            default: return nil
            }
        }

        mutating func expression(depth: Int) -> Node? {
            guard depth <= 6, case .identifier(let name)? = pop() else { return nil }
            guard take(40) else { return .reference(name) }
            switch name {
            case "Stack", "Card", "Table":
                guard expect(91) else { return nil }
                var children = [Node]()
                if !take(93) {
                    repeat {
                        guard let child = expression(depth: depth + 1), children.count < 32 else { return nil }
                        children.append(child)
                    } while take(44)
                    guard expect(93) else { return nil }
                }
                guard expect(41) else { return nil }
                return name == "Table" ? .table(children) : .container(children)
            case "Col":
                guard let header = readString(), !header.isEmpty, expect(44), expect(91) else { return nil }
                var cells = [String]()
                if !take(93) {
                    repeat {
                        guard cells.count < 40, let text = readString() else { return nil }
                        cells.append(text)
                    } while take(44)
                    guard expect(93) else { return nil }
                }
                guard expect(41) else { return nil }
                return .column(header, cells)
            case "TextContent", "CardHeader":
                guard let text = readString() else { return nil }
                var second: String?
                if take(44) {
                    guard let value = readString() else { return nil }
                    second = value
                }
                guard expect(41) else { return nil }
                if name == "CardHeader" {
                    let subtitle = second.map { [Line(text: $0, style: .caption)] } ?? []
                    return .text([Line(text: text, style: .heading)] + subtitle)
                }
                let style: Line.Style
                if let second {
                    switch second {
                    case "large", "large-heavy", "medium-heavy": style = .heading
                    case "small", "extra-small", "small-heavy": style = .caption
                    case "medium", "default": style = .body
                    default: return nil
                    }
                } else {
                    style = .body
                }
                return .text([Line(text: text, style: style)])
            default:
                return nil
            }
        }
    }

    private struct Collector {
        enum Result: Equatable { case complete, pending, invalid }
        private enum Column {
            case resolved(String, [String])
            case pending, invalid
        }

        let plan: [String: Node]
        var blocks = [Block]()
        var used = Set<String>()
        var visits = 0

        private mutating func count(_ depth: Int) -> Bool {
            visits += 1
            return depth <= 8 && visits <= 256
        }

        private mutating func column(_ node: Node, active: Set<String>, depth: Int, allowingMissing: Bool) -> Column {
            guard count(depth) else { return .invalid }
            switch node {
            case .column(let heading, let cells): return .resolved(heading, cells)
            case .reference(let name):
                guard !active.contains(name) else { return .invalid }
                guard let value = plan[name] else { return allowingMissing ? .pending : .invalid }
                used.insert(name)
                return column(value, active: active.union([name]), depth: depth + 1, allowingMissing: allowingMissing)
            default: return .invalid
            }
        }

        mutating func append(_ node: Node, active: Set<String>, depth: Int, allowingMissing: Bool = false,
                             revealing: Bool = true) -> Result {
            guard count(depth), blocks.count <= 32 else { return .invalid }
            switch node {
            case .container(let children):
                var pending = false
                for child in children {
                    switch append(child, active: active, depth: depth + 1, allowingMissing: allowingMissing,
                                  revealing: revealing && !pending) {
                    case .complete: break
                    case .pending: pending = true
                    case .invalid: return .invalid
                    }
                }
                return pending ? .pending : .complete
            case .table(let nodes):
                guard (1...8).contains(nodes.count), blocks.count < 32 else { return .invalid }
                var columns = [(String, [String])]()
                var pending = false
                for entry in nodes {
                    switch column(entry, active: active, depth: depth + 1, allowingMissing: allowingMissing) {
                    case .resolved(let header, let cells): columns.append((header, cells))
                    case .pending: pending = true
                    case .invalid: return .invalid
                    }
                }
                let count = columns.first?.1.count ?? 0
                guard columns.allSatisfy({ $0.1.count == count }) else { return .invalid }
                guard !pending else { return .pending }
                if revealing {
                    let table = Table(headers: columns.map { $0.0 },
                                      rows: (0..<count).map { index in columns.map { $0.1[index] } })
                    blocks.append(.table(table))
                }
                return .complete
            case .column: return .invalid
            case .text(let text):
                guard blocks.count + text.count <= 32 else { return .invalid }
                if revealing { blocks += text.map(Block.line) }
                return .complete
            case .reference(let name):
                guard !active.contains(name) else { return .invalid }
                guard let value = plan[name] else { return allowingMissing ? .pending : .invalid }
                used.insert(name)
                return append(value, active: active.union([name]), depth: depth + 1,
                              allowingMissing: allowingMissing, revealing: revealing)
            }
        }
    }
}
