// Original OMH implementation. No upstream code, fonts, or linked dependency.
//
// A display-only VT subset for the existing isolated Linux serial console.
// This type cannot emit host actions, write input, open URLs, touch files,
// access a clipboard, or make a network request.
struct OperatorTerminalScreen: Sendable {
    enum ColorToken: Equatable, Sendable {
        case indexed(UInt8)
        case rgb(UInt8, UInt8, UInt8)
    }

    struct Style: Equatable, Sendable {
        var foreground: ColorToken?
        var background: ColorToken?
        var bold = false
        var underline = false
        var reverse = false
    }

    struct Run: Equatable, Sendable {
        let text: String
        let style: Style
    }

    struct Line: Equatable, Sendable {
        let runs: [Run]
        var text: String { runs.map(\.text).joined() }
    }

    struct Snapshot: Equatable, Sendable {
        // Includes any retained scrollback followed by the whole active grid.
        let lines: [Line]
        let transcript: String
        let cursorRow: Int
        let cursorColumn: Int
        let cursorVisible: Bool
        let isAlternateScreen: Bool
        let columns: Int
        let rows: Int

        var activeLines: ArraySlice<Line> { lines.suffix(rows) }
    }

    private struct Cell: Equatable, Sendable {
        var scalar: Unicode.Scalar = " "
        var style = Style()
        // Distinguishes an explicitly printed prompt separator from an
        // untouched blank cell. The accessibility transcript keeps the former.
        var printed = false
        var isInertBlank: Bool { !printed && style == Style() }
    }

    private struct Position: Sendable {
        var row = 0
        var column = 0
        var style = Style()
    }

    private struct Buffer: Sendable {
        var columns: Int
        var rows: Int
        let historyLimit: Int
        var cells: [[Cell]]
        var history: [[Cell]] = []
        var row = 0
        var column = 0
        var style = Style()
        var visibleCursor = true
        var pendingWrap = false
        var saved = Position()
        var top = 0
        var bottom: Int

        init(columns: Int, rows: Int, historyLimit: Int) {
            self.columns = columns
            self.rows = rows
            self.historyLimit = historyLimit
            self.cells = Array(repeating: Array(repeating: Cell(), count: columns), count: rows)
            self.bottom = rows - 1
        }

        // Erasing retains only presentation of spaces; it never retains the
        // replaced glyph. Bold and underline on erased spaces are not kept.
        var blank: Cell {
            var result = Cell()
            result.style.foreground = style.reverse ? style.foreground : nil
            result.style.background = style.background
            result.style.reverse = style.reverse
            return result
        }

        mutating func printScalar(_ value: Unicode.Scalar) {
            if pendingWrap {
                column = 0
                index()
            }
            cells[row][column] = Cell(scalar: value, style: style, printed: true)
            if column == columns - 1 { pendingWrap = true } else { column += 1 }
        }

        mutating func move(row: Int, column: Int) {
            self.row = min(max(row, 0), rows - 1)
            self.column = min(max(column, 0), columns - 1)
            pendingWrap = false
        }

        mutating func index() {
            pendingWrap = false
            if row == bottom { scrollUp(1, storeHistory: true) }
            else if row < rows - 1 { row += 1 }
        }

        mutating func reverseIndex() {
            pendingWrap = false
            if row == top { scrollDown(1) }
            else if row > 0 { row -= 1 }
        }

        mutating func scrollUp(_ rawCount: Int, storeHistory: Bool) {
            let count = min(rawCount, bottom - top + 1)
            guard count > 0 else { return }
            let keepsHistory = storeHistory && top == 0 && bottom == rows - 1 && historyLimit > 0
            let empty = Array(repeating: blank, count: columns)
            for _ in 0..<count {
                let old = cells.remove(at: top)
                cells.insert(empty, at: bottom)
                if keepsHistory {
                    if history.count == historyLimit { history.removeFirst() }
                    history.append(old)
                }
            }
        }

        mutating func scrollDown(_ rawCount: Int) {
            let count = min(rawCount, bottom - top + 1)
            guard count > 0 else { return }
            let empty = Array(repeating: blank, count: columns)
            for _ in 0..<count {
                cells.remove(at: bottom)
                cells.insert(empty, at: top)
            }
        }

        mutating func erase(row: Int, from: Int, through: Int) {
            let replacement = blank
            for index in from...through { cells[row][index] = replacement }
        }

        mutating func eraseLine(_ mode: Int) {
            switch mode {
            case 0: erase(row: row, from: column, through: columns - 1)
            case 1: erase(row: row, from: 0, through: column)
            case 2: erase(row: row, from: 0, through: columns - 1)
            default: return
            }
            pendingWrap = false
        }

        mutating func eraseDisplay(_ mode: Int) {
            switch mode {
            case 0:
                erase(row: row, from: column, through: columns - 1)
                for r in (row + 1)..<rows { erase(row: r, from: 0, through: columns - 1) }
            case 1:
                for r in 0..<row { erase(row: r, from: 0, through: columns - 1) }
                erase(row: row, from: 0, through: column)
            case 2:
                for r in 0..<rows { erase(row: r, from: 0, through: columns - 1) }
            case 3: history.removeAll(keepingCapacity: true)
            default: return
            }
            pendingWrap = false
        }

        mutating func saveCursor() { saved = Position(row: row, column: column, style: style) }

        mutating func restoreCursor() {
            style = saved.style
            move(row: saved.row, column: saved.column)
        }

        // Local snapshot crop/extend only; not a guest resize or reflow.
        mutating func resize(columns: Int, rows: Int) {
            if self.columns != columns {
                func resized(_ line: [Cell]) -> [Cell] {
                    let clipped = Array(line.prefix(columns))
                    return clipped + Array(repeating: Cell(), count: columns - clipped.count)
                }
                cells = cells.map(resized)
                history = history.map(resized)
            }
            cells = Array(cells.prefix(rows))
            if cells.count < rows {
                let line = Array(repeating: Cell(), count: columns)
                cells.append(contentsOf: Array(repeating: line, count: rows - cells.count))
            }
            self.columns = columns
            self.rows = rows
            top = 0
            bottom = rows - 1
            move(row: row, column: column)
        }

        static func line(_ cells: [Cell]) -> Line {
            guard let end = cells.lastIndex(where: { !$0.isInertBlank }) else { return Line(runs: []) }
            var runs: [Run] = []
            var text = ""
            var style = cells[0].style
            for cell in cells[0...end] {
                if style != cell.style {
                    runs.append(Run(text: text, style: style))
                    text = ""
                    style = cell.style
                }
                text.unicodeScalars.append(cell.scalar)
            }
            runs.append(Run(text: text, style: style))
            return Line(runs: runs)
        }
    }

    private enum Parser: Sendable {
        case ground
        case escape
        case escapeIntermediate
        case csi
        case discardCSI
        case ignoreString(acceptBell: Bool)
        case stringEscape(acceptBell: Bool)
    }

    private var active: Buffer
    private var savedPrimary: Buffer?
    private var parser = Parser.ground
    private var sequence: [UInt8] = []
    private var utf8: [UInt8] = []
    private var utf8Expected = 0

    init(columns: Int = 80, rows: Int = 24, scrollbackLimit: Int = 120) {
        active = Buffer(
            columns: min(max(columns, 1), 160),
            rows: min(max(rows, 1), 64),
            historyLimit: min(max(scrollbackLimit, 0), 240)
        )
    }

    var snapshot: Snapshot {
        let lines = (active.history + active.cells).map(Buffer.line)
        let visible = lines.lastIndex(where: { !$0.runs.isEmpty }).map { lines.prefix($0 + 1) }
        let transcript = visible?.map(\.text).joined(separator: "\n") ?? ""
        return Snapshot(
            lines: lines, transcript: transcript,
            cursorRow: active.history.count + active.row, cursorColumn: active.column,
            cursorVisible: active.visibleCursor, isAlternateScreen: savedPrimary != nil,
            columns: active.columns, rows: active.rows
        )
    }

    mutating func resize(columns: Int, rows: Int) {
        let columns = min(max(columns, 1), 160)
        let rows = min(max(rows, 1), 64)
        guard columns != active.columns || rows != active.rows else { return }
        active.resize(columns: columns, rows: rows)
        savedPrimary?.resize(columns: columns, rows: rows)
    }

    mutating func feed(_ bytes: [UInt8]) { accept(bytes) }

    mutating func accept(_ bytes: [UInt8]) {
        for byte in bytes { consume(byte) }
    }

    private mutating func consume(_ byte: UInt8) {
        switch parser {
        case .ground: consumeText(byte)
        case .escape:
            switch byte {
            case 0x1b: break
            case 0x5b: beginCSI()
            case 0x5d: parser = .ignoreString(acceptBell: true) // OSC
            case 0x50, 0x58, 0x5e, 0x5f: parser = .ignoreString(acceptBell: false) // DCS/SOS/PM/APC
            case 0x20...0x2f: parser = .escapeIntermediate
            default:
                parser = .ground
                switch byte {
                case 0x37: active.saveCursor()
                case 0x38: active.restoreCursor()
                case 0x44: active.index()
                case 0x45:
                    active.move(row: active.row, column: 0)
                    active.index()
                case 0x4d: active.reverseIndex()
                default: break
                }
            }
        case .escapeIntermediate:
            if byte == 0x1b { parser = .escape }
            else if (0x30...0x7e).contains(byte) || byte == 0x18 || byte == 0x1a { parser = .ground }
        case .csi, .discardCSI:
            if byte == 0x1b {
                sequence.removeAll(keepingCapacity: true)
                parser = .escape
            } else if byte == 0x18 || byte == 0x1a {
                sequence.removeAll(keepingCapacity: true)
                parser = .ground
            } else if (0x40...0x7e).contains(byte) {
                let interpreted: Bool
                if case .csi = parser { interpreted = true } else { interpreted = false }
                parser = .ground
                if interpreted { interpretCSI(final: byte) }
                sequence.removeAll(keepingCapacity: true)
            } else if case .csi = parser {
                if (0x20...0x3f).contains(byte), sequence.count < 64 {
                    sequence.append(byte)
                } else {
                    sequence.removeAll(keepingCapacity: true)
                    parser = .discardCSI
                }
            }
        case .ignoreString(let bell):
            // No string control payload is stored or interpreted. Only the
            // seven-bit ESC-backslash terminator is recognized here. A raw
            // 0x9c can be a UTF-8 continuation in arbitrary string content.
            if bell && byte == 0x07 { parser = .ground }
            else if byte == 0x1b { parser = .stringEscape(acceptBell: bell) }
        case .stringEscape(let bell):
            if byte == 0x5c || (bell && byte == 0x07) { parser = .ground }
            else if byte != 0x1b { parser = .ignoreString(acceptBell: bell) }
        }
    }

    private mutating func consumeText(_ byte: UInt8) {
        if utf8Expected != 0 {
            if (0x80...0xbf).contains(byte) {
                utf8.append(byte)
                if utf8.count == utf8Expected {
                    let text = String(decoding: utf8, as: UTF8.self)
                    let scalar = text.unicodeScalars.count == 1 ? text.unicodeScalars.first : nil
                    if let scalar { display(scalar) } else { active.printScalar("?") }
                    utf8.removeAll(keepingCapacity: true)
                    utf8Expected = 0
                }
                return
            }
            // A malformed byte sequence cannot swallow a later real control.
            active.printScalar("?")
            utf8.removeAll(keepingCapacity: true)
            utf8Expected = 0
        }
        switch byte {
        case 0x1b: parser = .escape
        case 0x9b: beginCSI()
        case 0x9d: parser = .ignoreString(acceptBell: true)
        case 0x90, 0x98, 0x9e, 0x9f: parser = .ignoreString(acceptBell: false)
        case 0x08: active.move(row: active.row, column: active.column - 1)
        case 0x09: active.move(row: active.row, column: ((active.column / 8) + 1) * 8)
        case 0x0a, 0x0b, 0x0c: active.index()
        case 0x0d: active.move(row: active.row, column: 0)
        case 0x20...0x7e:
            // The selected range is known Unicode scalar ASCII.
            if let scalar = Unicode.Scalar(Int(byte)) { active.printScalar(scalar) }
        case 0xc2...0xdf: utf8Expected = 2; utf8 = [byte]
        case 0xe0...0xef: utf8Expected = 3; utf8 = [byte]
        case 0xf0...0xf4: utf8Expected = 4; utf8 = [byte]
        case 0xc0, 0xc1, 0xf5...0xff: active.printScalar("?")
        default: break
        }
    }

    private mutating func display(_ scalar: Unicode.Scalar) {
        // Predictable one-cell baseline: printable Latin-1, excluding NBSP
        // and invisible soft hyphen, and named single-cell box drawing are
        // supported. Don't let bidi, combining,
        // line separators, or wide glyphs alter the geometry of the SwiftUI
        // renderer. Unsupported visible scalars occupy one explicit cell.
        switch scalar.value {
        case 0xa1...0xac, 0xae...0xff, 0x2500...0x257f: active.printScalar(scalar)
        case 0xa0: active.printScalar(" ")
        case 0x7f...0x9f, 0xad: break
        default:
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .nonspacingMark, .enclosingMark:
                break
            default: active.printScalar("?")
            }
        }
    }

    private mutating func beginCSI() {
        sequence.removeAll(keepingCapacity: true)
        parser = .csi
    }

    // Only simple numeric ANSI parameters, one DEC marker, and no
    // intermediates. Limit per-command work and never expose unparsed data.
    private func parameters() -> (isPrivate: Bool, values: [Int])? {
        let isPrivate = sequence.first == 0x3f
        let bytes = sequence.dropFirst(isPrivate ? 1 : 0)
        var values = [0]
        for byte in bytes {
            if byte == 0x3b, values.count < 16 { values.append(0) }
            else if (0x30...0x39).contains(byte) {
                let index = values.count - 1
                values[index] = min(values[index] * 10 + Int(byte - 0x30), 8192)
            } else { return nil }
        }
        return (isPrivate, values)
    }

    private mutating func interpretCSI(final: UInt8) {
        guard let parsed = parameters() else { return }
        let v = parsed.values
        if parsed.isPrivate {
            guard v.count == 1, final == 0x68 || final == 0x6c else { return }
            if v[0] == 25 { active.visibleCursor = final == 0x68 }
            else if v[0] == 1049 { setAlternate(final == 0x68) }
            return
        }
        // Multi-parameter controls other than SGR need at most two args.
        if final != 0x6d && v.count > 2 { return }
        let n = max(v[0], 1)
        let second = v.count > 1 ? max(v[1], 1) : 1
        switch final {
        case 0x41: active.move(row: active.row - n, column: active.column) // CUU
        case 0x42: active.move(row: active.row + n, column: active.column) // CUD
        case 0x43: active.move(row: active.row, column: active.column + n) // CUF
        case 0x44: active.move(row: active.row, column: active.column - n) // CUB
        case 0x45: active.move(row: active.row + n, column: 0) // CNL
        case 0x46: active.move(row: active.row - n, column: 0) // CPL
        case 0x47: active.move(row: active.row, column: n - 1) // CHA
        case 0x48, 0x66: active.move(row: n - 1, column: second - 1) // CUP / HVP
        case 0x4a: active.eraseDisplay(v[0]) // ED
        case 0x4b: active.eraseLine(v[0]) // EL
        case 0x53: active.scrollUp(n, storeHistory: false) // SU
        case 0x54: active.scrollDown(n) // SD
        case 0x58:
            active.erase(row: active.row, from: active.column, through: min(active.column + n - 1, active.columns - 1))
            active.pendingWrap = false
        case 0x64: active.move(row: n - 1, column: active.column) // VPA
        case 0x6d: applySGR(v)
        case 0x72:
            let bottom = v.count == 2 && v[1] != 0 ? v[1] : active.rows
            if n < bottom, bottom <= active.rows {
                active.top = n - 1
                active.bottom = bottom - 1
                active.move(row: 0, column: 0)
            }
        case 0x73: if v == [0] { active.saveCursor() }
        case 0x75: if v == [0] { active.restoreCursor() }
        default: break
        }
    }

    private mutating func setAlternate(_ enabled: Bool) {
        if enabled && savedPrimary == nil {
            savedPrimary = active
            active = Buffer(columns: active.columns, rows: active.rows, historyLimit: 0)
        } else if !enabled, let primary = savedPrimary {
            active = primary
            savedPrimary = nil
        }
    }

    private mutating func applySGR(_ values: [Int]) {
        var i = 0
        while i < values.count {
            let value = values[i]
            switch value {
            case 0: active.style = Style()
            case 1: active.style.bold = true
            case 4: active.style.underline = true
            case 7: active.style.reverse = true
            case 22: active.style.bold = false
            case 24: active.style.underline = false
            case 27: active.style.reverse = false
            case 30...37: active.style.foreground = .indexed(UInt8(value - 30))
            case 39: active.style.foreground = nil
            case 40...47: active.style.background = .indexed(UInt8(value - 40))
            case 49: active.style.background = nil
            case 90...97: active.style.foreground = .indexed(UInt8(value - 90 + 8))
            case 100...107: active.style.background = .indexed(UInt8(value - 100 + 8))
            case 38, 48, 58:
                // Drop incomplete or unrecognized extended-color syntax as an
                // opaque remainder; its numbers cannot become other styles.
                guard i + 1 < values.count else { return }
                let color: ColorToken?
                let components: Int
                switch values[i + 1] {
                case 5:
                    components = 2
                    guard i + components < values.count else { return }
                    color = UInt8(exactly: values[i + 2]).map(ColorToken.indexed)
                case 2:
                    components = 4
                    guard i + components < values.count else { return }
                    if let r = UInt8(exactly: values[i + 2]), let g = UInt8(exactly: values[i + 3]),
                       let b = UInt8(exactly: values[i + 4]) { color = .rgb(r, g, b) }
                    else { color = nil }
                default: return
                }
                if let color {
                    if value == 38 { active.style.foreground = color }
                    if value == 48 { active.style.background = color }
                }
                i += components
            default: break
            }
            i += 1
        }
    }
}
