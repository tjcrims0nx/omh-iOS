/*
MIT License

Copyright (c) 2026 Stencil Labs, Inc.

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
*/

// Port of the inert glyph table and orthogonal cell geometry from:
// https://github.com/stencil-hq/tern/blob/10989ac6cbc49cb32054a20f5d9e9f98ae9a3da5/lib/termview/src/boxdraw.rs
// Git blob ab760f045a11bb10c289963e7824cbfc19a86959.
// No Tern library or process is linked. Rounded and diagonal glyphs are
// identified but deliberately handed back to the native font.
enum TernTerminalBoxDrawing {
    struct Stroke: Equatable, Sendable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        var right: Double { x + width }
        var bottom: Double { y + height }
        var valid: Bool { width > 0 && height > 0 }
    }

    // Fixed ASCII records: L R U D weights (None, Light, Heavy, Double),
    // then Solid, dash count, diagonal family, or rounded.
    private static let table = Array((
        "1100022000001100022011003220030011300223" +
        "1100422004001140022401010020100102002020" +
        "1001020010100202002001100021000120002200" +
        "1010020100102002020001110021100121001120" +
        "0122002210021200222010110201101021010120" +
        "1022020210201202022011010210101201022010" +
        "1102021020120202202011100211001210022100" +
        "1120021200122002220011110211101211022110" +
        "1121011120112202121012210211201212022210" +
        "2212021220122202222011002220020011200222" +
        "3300000330030100103003030300101003030030" +
        "0310001300033003010010300303000311001330" +
        "0333030110103303033033010110303303033100" +
        "1130033300331101133033330010181001810108" +
        "0110800005000060000710000001000100000010" +
        "2000000200020000002012000001202100000210"
    ).utf8)

    // Retains exact upstream classification, including the native fallback
    // families; used by the source conformance checks.
    static func descriptor(for scalar: Unicode.Scalar) -> [UInt8]? {
        guard (0x2500...0x257f).contains(scalar.value) else { return nil }
        let start = Int(scalar.value - 0x2500) * 5
        return table[start..<start + 5].map { $0 - 48 }
    }

    static func rectangles(for scalar: Unicode.Scalar, width: Double, height: Double, scale: Double) -> [Stroke] {
        guard width.isFinite, height.isFinite, scale.isFinite,
              width > 0, height > 0, width <= 512, height <= 512, scale >= 1, scale <= 8,
              let d = descriptor(for: scalar), d[4] <= 4 else { return [] }
        let cell = Cell(width: width, height: height, scale: scale)
        let arms = Array(d.prefix(4))
        if d[4] > 0 {
            let horizontal = arms[0] != 0 && arms[1] != 0 && arms[2] == 0 && arms[3] == 0
            let vertical = arms[2] != 0 && arms[3] != 0 && arms[0] == 0 && arms[1] == 0
            guard horizontal || vertical else { return [] }
            let n = Int(d[4])
            let segment = (horizontal ? width : height) / Double(n)
            let thickness = cell.thick(horizontal ? arms[0] : arms[2])
            return (0..<n).map {
                let start = Double($0) * segment + 0.25 * segment
                let end = start + 0.5 * segment
                return horizontal
                    ? cell.hband(start, end, cell.midY, thickness)
                    : cell.vband(start, end, cell.midX, thickness)
            }.filter(\.valid)
        }
        var ink: [Stroke] = []
        var hollows: [Stroke] = []
        for side in 0..<4 {
            let weight = arms[side]
            guard weight != 0 else { continue }
            let perpendicular = side < 2 ? (arms[2], arms[3]) : (arms[0], arms[1])
            let reach = cell.reach(weight, opposite: arms[side ^ 1], perpendicular: perpendicular)
            if weight == 3 {
                ink.append(cell.arm(side, reach.ink, cell.light * 3))
                hollows.append(cell.arm(side, reach.hollow, cell.light))
            } else {
                ink.append(cell.arm(side, reach.ink, cell.thick(weight)))
            }
        }
        return region(ink.filter(\.valid), minus: hollows.filter(\.valid))
    }

    private struct Cell {
        let width: Double
        let height: Double
        let scale: Double

        func snap(_ x: Double) -> Double { (x * scale).rounded() / scale }
        func pixels(_ x: Double) -> Double { max((x * scale).rounded(), 1) / scale }
        var midX: Double { snap(width / 2) }
        var midY: Double { snap(height / 2) }
        var light: Double { pixels(width / 8) }
        var heavy: Double { pixels(width / 4) }

        func thick(_ weight: UInt8) -> Double { weight == 2 ? heavy : light }

        func hband(_ a: Double, _ b: Double, _ y: Double, _ thickness: Double) -> Stroke {
            let x = snap(min(a, b))
            return Stroke(x: x, y: snap(y - thickness / 2), width: snap(max(a, b)) - x, height: thickness)
        }

        func vband(_ a: Double, _ b: Double, _ x: Double, _ thickness: Double) -> Stroke {
            let y = snap(min(a, b))
            return Stroke(x: snap(x - thickness / 2), y: y, width: thickness, height: snap(max(a, b)) - y)
        }

        func arm(_ side: Int, _ extra: Double, _ thickness: Double) -> Stroke {
            switch side {
            case 0: return hband(0, midX + extra, midY, thickness)
            case 1: return hband(midX - extra, width, midY, thickness)
            case 2: return vband(0, midY + extra, midX, thickness)
            default: return vband(midY - extra, height, midX, thickness)
            }
        }

        func half(_ weight: UInt8) -> Double {
            switch weight {
            case 1: return light / 2
            case 2: return heavy / 2
            case 3: return light * 1.5
            default: return 0
            }
        }

        func reach(_ weight: UInt8, opposite: UInt8, perpendicular: (UInt8, UInt8))
            -> (ink: Double, hollow: Double) {
            let (a, b) = perpendicular
            let p = max(half(a), half(b))
            let doubles = (a == 3 ? 1 : 0) + (b == 3 ? 1 : 0)
            let crossed = a != 0 && b != 0
            if weight == 3 {
                if doubles > 0 { return (light * 1.5, light / 2) }
                if p == 0 || (!crossed && opposite == 3) { return (0, 0) }
                return (p, -p)
            }
            if doubles == 2 { return (-light / 2, 0) }
            if doubles == 1 { return (light * 1.5, 0) }
            return (p, 0)
        }
    }

    // Port of Tern's scanline union-minus-hollows. Disjoint rectangles keep
    // a translucent intersection from being painted twice.
    private struct Span: Equatable {
        let lo: Double
        let hi: Double
    }

    private static func spans(_ rects: [Stroke], _ lo: Double, _ hi: Double) -> [Span] {
        let sorted = rects.filter { $0.y <= lo && $0.bottom >= hi }
            .map { Span(lo: $0.x, hi: $0.right) }.sorted { $0.lo < $1.lo }
        var merged: [Span] = []
        for span in sorted {
            if let last = merged.last, span.lo <= last.hi {
                merged[merged.count - 1] = Span(lo: last.lo, hi: max(last.hi, span.hi))
            } else { merged.append(span) }
        }
        return merged
    }

    private static func subtract(_ ink: [Span], _ hollows: [Span]) -> [Span] {
        var result: [Span] = []
        for span in ink {
            var lo = span.lo
            for cut in hollows where cut.hi > lo && cut.lo < span.hi {
                if cut.lo > lo { result.append(Span(lo: lo, hi: cut.lo)) }
                lo = max(lo, cut.hi)
            }
            if lo < span.hi { result.append(Span(lo: lo, hi: span.hi)) }
        }
        return result
    }

    private static func region(_ ink: [Stroke], minus hollows: [Stroke]) -> [Stroke] {
        let ys = Set((ink + hollows).flatMap { [$0.y, $0.bottom] }).sorted()
        var out: [Stroke] = []
        var above: [Span] = []
        var aboveStart = 0
        for (lo, hi) in zip(ys, ys.dropFirst()) {
            let current = subtract(spans(ink, lo, hi), spans(hollows, lo, hi))
            if !current.isEmpty, current == above, aboveStart < out.count, out[aboveStart].bottom == lo {
                for index in aboveStart..<out.count {
                    let line = out[index]
                    out[index] = Stroke(x: line.x, y: line.y, width: line.width, height: hi - line.y)
                }
            } else {
                aboveStart = out.count
                out.append(contentsOf: current.map {
                    Stroke(x: $0.lo, y: lo, width: $0.hi - $0.lo, height: hi - lo)
                })
                above = current
            }
        }
        return out
    }
}
