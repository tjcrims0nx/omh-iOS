import UIKit
import XCTest

@MainActor
enum NativeOrbEvidence {
    // Inspect rendered, visible central pixels; labels select geometry only, not a pass result.
    static func check(_ app: XCUIApplication, id: String, name: String, reduced: Bool, in test: XCTestCase) async throws {
        let element = app.descendants(matching: .any).matching(identifier: id).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 10), "Missing actual rendered orb: " + id)
        let bounds = element.frame
        XCTAssertTrue((13...30).contains(bounds.width) && (13...30).contains(bounds.height))
        XCTAssertTrue(app.frame.contains(bounds))
        var samples: [[UInt8]] = []
        for index in 0..<3 {
            if index > 0 { try await Task.sleep(nanoseconds: index == 1 ? 370_000_000 : 590_000_000) }
            let shot = element.screenshot()
            let attached = XCTAttachment(screenshot: shot)
            attached.name = name + "-orb-frame-" + String(index)
            attached.lifetime = .keepAlways
            test.add(attached)
            samples.append(try rgba(shot.image))
        }
        let baseline = samples[0]
        var chromatic = 0, counted = 0
        var minimum = 255, maximum = 0
        var maxChanged = 0
        for sample in samples {
            var changed = 0
            for y in 3..<13 {
                for x in 3..<13 {
                    let dx = Double(x) - 7.5, dy = Double(y) - 7.5
                    guard dx*dx + dy*dy < 22 else { continue }
                    let i = (16*y + x)*4
                    let (r,g,b) = (Int(sample[i]), Int(sample[i+1]), Int(sample[i+2]))
                    if r-g > 14 && b-g > 25 { chromatic += 1 }
                    counted += 1
                    minimum = min(minimum, r); maximum = max(maximum, r)
                    if (0..<3).contains(where: { abs(Int(sample[i+$0])-Int(baseline[i+$0])) > (reduced ? 2 : 6) }) {
                        changed += 1
                    }
                }
            }
            maxChanged = max(maxChanged, changed)
        }
        XCTAssertGreaterThan(maximum - minimum, 18, "A blank or transparent image is not a chrome orb")
        if id == "native-orb-silver" { XCTAssertLessThan(chromatic, counted / 5, "Composer should be neutral silver") }
        else { XCTAssertGreaterThan(chromatic, counted / 4, "Waiting and answer orbs should be purple") }
        if reduced { XCTAssertEqual(maxChanged, 0, "Reduced Motion must draw a stable face") }
        else { XCTAssertGreaterThanOrEqual(maxChanged, 5, "No meaningful visible animation across independent samples") }
    }

    private static func rgba(_ source: UIImage) throws -> [UInt8] {
        let cg = try XCTUnwrap(source.cgImage)
        var pixels = [UInt8](repeating: 0, count: 16*16*4)
        try pixels.withUnsafeMutableBytes { buffer in
            let flags = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 16, height: 16,
                bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: flags))
            context.interpolationQuality = .medium
            context.draw(cg, in: CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        return pixels
    }
}
