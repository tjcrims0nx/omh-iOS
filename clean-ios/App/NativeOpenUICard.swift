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
        guard collector.append(root, active: ["root"], depth: 0),
              !collector.blocks.isEmpty, collector.used.union(["root"]) == Set(plan.keys) else { return nil }
        return NativeOpenUICard(blocks: collector.blocks)
    }

    private enum Token: Equatable {
        case identifier(String)
        case string(String)
        case delimiter(UInt8)
    }

    private static func tokenize(_ source: [UInt8]) -> [Token]? {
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

        mutating func program() -> [String: Node]? {
            var program = [String: Node]()
            while cursor < tokens.count {
                guard program.count < 32, case .identifier(let name)? = pop(),
                      program[name] == nil, take(61), let node = expression(depth: 0) else { return nil }
                program[name] = node
            }
            return program
        }

        mutating func pop() -> Token? {
            guard cursor < tokens.count else { return nil }
            defer { cursor += 1 }
            return tokens[cursor]
        }

        mutating func take(_ byte: UInt8) -> Bool {
            guard cursor < tokens.count, tokens[cursor] == .delimiter(byte) else { return false }
            cursor += 1
            return true
        }

        mutating func expression(depth: Int) -> Node? {
            guard depth <= 6, case .identifier(let name)? = pop() else { return nil }
            guard take(40) else { return .reference(name) }
            switch name {
            case "Stack", "Card", "Table":
                guard take(91) else { return nil }
                var children = [Node]()
                if !take(93) {
                    repeat {
                        guard let child = expression(depth: depth + 1), children.count < 32 else { return nil }
                        children.append(child)
                    } while take(44)
                    guard take(93) else { return nil }
                }
                guard take(41) else { return nil }
                return name == "Table" ? .table(children) : .container(children)
            case "Col":
                guard case .string(let header)? = pop(), !header.isEmpty, take(44), take(91) else { return nil }
                var cells = [String]()
                if !take(93) {
                    repeat {
                        guard case .string(let text)? = pop(), cells.count < 40 else { return nil }
                        cells.append(text)
                    } while take(44)
                    guard take(93) else { return nil }
                }
                guard take(41) else { return nil }
                return .column(header, cells)
            case "TextContent", "CardHeader":
                guard case .string(let text)? = pop() else { return nil }
                var second: String?
                if take(44) {
                    guard case .string(let value)? = pop() else { return nil }
                    second = value
                }
                guard take(41) else { return nil }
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
        let plan: [String: Node]
        var blocks = [Block]()
        var used = Set<String>()
        var visits = 0

        private mutating func count(_ depth: Int) -> Bool {
            visits += 1
            return depth <= 8 && visits <= 256
        }

        private mutating func column(_ node: Node, active: Set<String>, depth: Int) -> (String, [String])? {
            guard count(depth) else { return nil }
            switch node {
            case .column(let heading, let cells): return (heading, cells)
            case .reference(let name):
                guard !active.contains(name), let value = plan[name] else { return nil }
                used.insert(name)
                return column(value, active: active.union([name]), depth: depth + 1)
            default: return nil
            }
        }

        mutating func append(_ node: Node, active: Set<String>, depth: Int) -> Bool {
            guard count(depth), blocks.count <= 32 else { return false }
            switch node {
            case .container(let children):
                for child in children {
                    guard append(child, active: active, depth: depth + 1) else { return false }
                }
                return true
            case .table(let nodes):
                guard (1...8).contains(nodes.count), blocks.count < 32 else { return false }
                var columns = [(String, [String])]()
                for entry in nodes {
                    guard let value = column(entry, active: active, depth: depth + 1) else { return false }
                    columns.append(value)
                }
                let count = columns[0].1.count
                guard columns.allSatisfy({ $0.1.count == count }) else { return false }
                let table = Table(headers: columns.map { $0.0 },
                                  rows: (0..<count).map { index in columns.map { $0.1[index] } })
                blocks.append(.table(table))
                return true
            case .column: return false
            case .text(let text):
                guard blocks.count + text.count <= 32 else { return false }
                blocks += text.map(Block.line)
                return true
            case .reference(let name):
                guard !active.contains(name), let value = plan[name] else { return false }
                used.insert(name)
                return append(value, active: active.union([name]), depth: depth + 1)
            }
        }
    }
}
