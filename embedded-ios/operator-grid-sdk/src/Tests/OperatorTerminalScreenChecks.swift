@main
enum OperatorTerminalScreenChecks {
    static func require(_ condition: @autoclosure () -> Bool, _ name: String) {
        precondition(condition(), name)
    }

    static func expectRows(_ screen: OperatorTerminalScreen, _ rows: [String], _ context: String) {
        require(screen.snapshot.activeLines.map(\.text) == rows, context)
    }

    static func feed(_ text: String, to screen: inout OperatorTerminalScreen) {
        screen.feed(Array(text.utf8))
    }

    static func main() {
        let esc = "\u{1b}"
        var screen = OperatorTerminalScreen(columns: 8, rows: 3)
        feed("first\r\n# ", to: &screen)
        expectRows(screen, ["first", "# ", ""], "CR/LF and explicit prompt spaces")
        require(screen.snapshot.transcript == "first\n# ", "plain evidence keeps prompt separator")
        require(screen.snapshot.cursorColumn == 2 && screen.snapshot.cursorRow == 1, "cursor origin and offsets")
        feed("\rX", to: &screen)
        expectRows(screen, ["first", "X ", ""], "CR overwrites without erasing cells")
        feed("\u{8}Y", to: &screen)
        expectRows(screen, ["first", "Y ", ""], "non-destructive backspace")
        feed("\r\n\tZ", to: &screen)
        expectRows(screen, ["first", "Y ", "       Z"], "tab clamps at right margin")
        print("PASS CR, LF, backspace, tab, prompt and cursor")

        screen = OperatorTerminalScreen(columns: 8, rows: 3)
        feed("12345678", to: &screen)
        require(screen.snapshot.cursorColumn == 7 && screen.snapshot.cursorRow == 0, "right margin defers wrap")
        feed("90", to: &screen)
        expectRows(screen, ["12345678", "90", ""], "logical wrap")
        feed(esc + "[", to: &screen)
        feed("1;3H__", to: &screen)
        expectRows(screen, ["12__5678", "90", ""], "split CUP overwrites exact cells")
        feed(esc + "[1;6H" + esc + "[K", to: &screen)
        expectRows(screen, ["12__5", "90", ""], "EL from cursor")
        feed(esc + "[2;1H" + esc + "[1J", to: &screen)
        expectRows(screen, ["", " 0", ""], "ED before cursor")
        feed(esc + "[2J", to: &screen)
        expectRows(screen, ["", "", ""], "ED clears without homing cursor")
        require(screen.snapshot.cursorRow == 1 && screen.snapshot.cursorColumn == 0, "ED is not CUP")
        print("PASS deferred wrap, split CUP, EL and ED")

        screen = OperatorTerminalScreen(columns: 12, rows: 2)
        feed(esc + "[31;1;4;7mA", to: &screen)
        feed(esc + "[38;5;200;48;2;1;2;3mB", to: &screen)
        feed(esc + "[22;24;27;39;49mC", to: &screen)
        let inks = screen.snapshot.lines[0].runs
        require(inks.count == 3 && inks.map(\.text) == ["A", "B", "C"], "style runs")
        require(inks[0].style.foreground == .indexed(1) && inks[0].style.bold &&
                inks[0].style.underline && inks[0].style.reverse, "basic ANSI and emphasis")
        require(inks[1].style.foreground == .indexed(200) && inks[1].style.background == .rgb(1, 2, 3),
                "256 and truecolor")
        require(inks[2].style == OperatorTerminalScreen.Style(), "individual SGR reset")
        feed(esc + "[0m" + esc + "[38;2;99;44mD", to: &screen)
        require(screen.snapshot.lines[0].runs.last?.style == OperatorTerminalScreen.Style(),
                "incomplete extended color not reinterpreted as background")
        print("PASS ANSI, attributes, 256-color, RGB and incomplete SGR")

        screen = OperatorTerminalScreen(columns: 10, rows: 3, scrollbackLimit: 2)
        for i in 1...9 { feed("\(i)\r\n", to: &screen) }
        require(screen.snapshot.lines.map(\.text) == ["6", "7", "8", "9", ""], "bounded scrollback")
        require(screen.snapshot.cursorRow == 4, "cursor indexes history plus active rows")
        feed(esc + "[3J", to: &screen)
        require(screen.snapshot.lines.map(\.text) == ["8", "9", ""], "ED 3 clears history only")
        screen = OperatorTerminalScreen(columns: 6, rows: 4, scrollbackLimit: 2)
        feed("A\r\nB\r\nC\r\nD", to: &screen)
        feed(esc + "[2;3r" + esc + "[3;1H\nX", to: &screen)
        expectRows(screen, ["A", "C", "X", "D"], "partial scroll region")
        require(screen.snapshot.lines.count == 4, "partial region never leaks to scrollback")
        feed(esc + "[2;1H" + esc + "M", to: &screen)
        expectRows(screen, ["A", "", "C", "D"], "reverse index at region boundary")
        print("PASS bounded history, ED 3, scroll margins and reverse index")

        screen = OperatorTerminalScreen(columns: 10, rows: 3, scrollbackLimit: 2)
        feed("primary\r\n# " + esc + "[?25l", to: &screen)
        let primary = screen.snapshot
        feed(esc + "[?10", to: &screen)
        feed("49h" + esc + "[2J" + esc + "[2;3HALT", to: &screen)
        require(screen.snapshot.isAlternateScreen && screen.snapshot.cursorVisible, "fresh alternate")
        expectRows(screen, ["", "  ALT", ""], "alternate CUP")
        feed(esc + "[?1049h", to: &screen)
        expectRows(screen, ["", "  ALT", ""], "idempotent alternate set")
        for _ in 0..<9 { feed("\r\nonly alt", to: &screen) }
        require(screen.snapshot.lines.count == 3, "alternate has no history")
        feed(esc + "[?1049l" + esc + "[?1049l", to: &screen)
        require(screen.snapshot == primary, "alternate restores primary cursor, visibility and bytes")
        feed(esc + "[?25h" + esc + "7" + esc + "[1;1H" + esc + "8", to: &screen)
        require(screen.snapshot.cursorVisible && screen.snapshot.cursorRow == 1 &&
                screen.snapshot.cursorColumn == 2, "cursor visibility and DECSC/DECRC")
        print("PASS alternate isolation and primary restore")

        screen = OperatorTerminalScreen(columns: 14, rows: 2)
        feed("A", to: &screen)
        screen.feed([0xc3])
        require(screen.snapshot.transcript == "A", "partial UTF-8 not rendered early")
        screen.feed([0xa9])
        screen.feed([0xf0, 0x9f])
        screen.feed([0x99, 0x82])
        feed("B\u{202e}C\u{0301}D", to: &screen)
        require(screen.snapshot.transcript == "Aé?BCD", "Latin UTF-8; predictable wide fallback; inert formatting")
        screen.feed([0xe2])
        feed(esc + "[31mR", to: &screen)
        require(screen.snapshot.lines[0].runs.last?.text == "R", "invalid UTF-8 does not eat ESC")
        print("PASS segmented and malformed UTF-8")

        screen = OperatorTerminalScreen(columns: 48, rows: 3)
        feed("A" + esc + "]plain discarded decoration", to: &screen)
        feed("\u{7}B" + esc + "P", to: &screen)
        feed("discarded" + esc + "[31m" + esc, to: &screen)
        feed("\\C" + esc + "_", to: &screen)
        screen.feed([0xc5, 0x9c])
        feed("still discarded" + esc + "\\D", to: &screen)
        feed(esc + "[?999hE", to: &screen)
        require(screen.snapshot.transcript == "ABCDE" && screen.snapshot.lines[0].runs.count == 1,
                "split strings with inner ESC remain discarded")
        feed(esc + "[" + String(repeating: "1;", count: 2000) + "mF", to: &screen)
        require(screen.snapshot.transcript == "ABCDEF" && screen.snapshot.lines[0].runs.count == 1,
                "overlong CSI recovers without taking styles")
        feed(esc + "]" + String(repeating: "discard", count: 10000), to: &screen)
        require(screen.snapshot.transcript == "ABCDEF", "unclosed strings remain invisible without accumulating text")
        feed(esc + "\\G", to: &screen)
        require(screen.snapshot.transcript == "ABCDEFG", "string terminator recovers")
        print("PASS unsupported string and control quarantine")

        screen = OperatorTerminalScreen(columns: 4, rows: 3)
        feed("A\r\nBCDE\r\nF", to: &screen)
        screen.resize(columns: 3, rows: 2)
        expectRows(screen, ["A", "BCD"], "resize crops without sending guest input")
        require(screen.snapshot.columns == 3 && screen.snapshot.rows == 2, "reported local size")
        screen.resize(columns: 16000, rows: 900)
        require(screen.snapshot.columns == 160 && screen.snapshot.rows == 64, "hard max bounds")
        screen.resize(columns: -1, rows: -1)
        require(screen.snapshot.columns == 1 && screen.snapshot.rows == 1, "hard min bounds")
        print("PASS bounded local crop/extend")

        let sample = "Boot\r\n# é " + esc + "[31mRED" + esc + "]discard" + esc + "\\" +
            esc + "[?1049h" + esc + "[2;3HALT" + esc + "[?1049l" + esc + "[0m!"
        let bytes = Array(sample.utf8)
        var unsegmented = OperatorTerminalScreen(columns: 24, rows: 5)
        unsegmented.accept(bytes)
        for split in 0...bytes.count {
            var segmented = OperatorTerminalScreen(columns: 24, rows: 5)
            segmented.accept(Array(bytes.prefix(split)))
            segmented.accept(Array(bytes.dropFirst(split)))
            require(segmented.snapshot == unsegmented.snapshot, "stream chunk boundary \(split)")
        }
        print("PASS all \(bytes.count + 1) split points")
        screen = OperatorTerminalScreen(columns: 10, rows: 2)
        feed("┌─┐", to: &screen)
        require(screen.snapshot.transcript == "┌─┐" && screen.snapshot.cursorColumn == 3,
                "box drawing survives in accessibility text and occupies a single cell")
        let get = TernTerminalBoxDrawing.rectangles
        require(get("─", 16, 32, 1) == [.init(x: 0, y: 15, width: 16, height: 2)], "horizontal seam")
        require(get("│", 16, 32, 1) == [.init(x: 7, y: 0, width: 2, height: 32)], "vertical seam")
        require(get("═", 16, 32, 1) == [
            .init(x: 0, y: 13, width: 16, height: 2), .init(x: 0, y: 17, width: 16, height: 2)
        ], "double band and empty hollow")
        let cross = get("┼", 16, 32, 1)
        require(cross.reduce(0.0) { $0 + $1.width * $1.height } == 92, "cross paints its junction once")
        let dashed = get("┄", 12, 20, 2)
        require(dashed.map(\.x) == [1, 5, 9] && dashed.map(\.width) == [2, 2, 2], "three centred dashes")
        require(get("╭", 16, 32, 1).isEmpty && get("╳", 16, 32, 1).isEmpty, "explicit native font fallback")
        require(get("n", 16, 32, 1).isEmpty && get("─", .infinity, 32, 1).isEmpty &&
                get("─", 16, 32, 0).isEmpty, "non-glyph and invalid geometry don't paint")
        var drawn = 0
        for cp in 0x2500...0x257f {
            guard let scalar = Unicode.Scalar(cp) else { preconditionFailure("fixed scalar range") }
            let strokes = get(scalar, 16, 32, 1)
            if !strokes.isEmpty { drawn += 1 }
            for (i, a) in strokes.enumerated() {
                require(a.width > 0 && a.height > 0 && a.x >= 0 && a.y >= 0 &&
                        a.right <= 16 && a.bottom <= 32, "bounded rect for scalar \(cp)")
                for b in strokes.prefix(i) {
                    require(a.right <= b.x || b.right <= a.x || a.bottom <= b.y || b.bottom <= a.y,
                            "nonoverlapping ink for scalar \(cp)")
                }
            }
        }
        require(drawn == 121, "121 orthogonal glyphs available")
        print("PASS pinned Tern geometry, single-cell input and native fallback")
        print("10/10 native console check groups passed")
    }
}
