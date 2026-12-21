import UIKit
import XCTest

/// Measure the actual empty transcript below the last suggestion. No clock,
/// color sample, accessibility value, or activity indicator from the app can
/// stand in for changing background pixels.
@MainActor
enum NativeBackdropEvidence {
    private enum Failure: Error { case missingGeometry }

    static func check(_ app: XCUIApplication, reduced: Bool, in test: XCTestCase) async throws {
        let frame = app.frame
        let composer = app.textViews["native-chat-composer"]
        let suggestions = ["plan", "review", "explain"].map { app.buttons["native-chat-suggestion-" + $0] }
        guard composer.exists, frame.contains(composer.frame), !app.keyboards.firstMatch.exists,
              suggestions.allSatisfy({ $0.isHittable && frame.contains($0.frame) }) else {
            XCTFail("Need the real visible empty chat with keyboard closed for background sampling")
            throw Failure.missingGeometry
        }

        // Use the screenshot's actual app frame, not the transcript AX
        // group's frame (which can be the union of its text/button children).
        let toggle = app.buttons["native-chat-sidebar-toggle"]
        var left = frame.minX + 12
        if toggle.isHittable && toggle.label == "Hide sidebar" {
            left = max(left, toggle.frame.minX)
        }
        let top = (suggestions.map { $0.frame.maxY }.max() ?? frame.maxY) + 8
        var bottom = composer.frame.minY - 48
        let status = app.descendants(matching: .any).matching(identifier: "native-chat-status").firstMatch
        if status.exists && frame.contains(status.frame) {
            bottom = min(bottom, status.frame.minY - 8)
        }
        let region = CGRect(x: left, y: top, width: frame.maxX - 12 - left, height: bottom - top)
        guard region.width >= 60, region.height >= 32, bottom > top, frame.contains(region) else {
            XCTFail("Insufficient empty transcript beneath the suggestions and above the composer")
            throw Failure.missingGeometry
        }

        let waits: [UInt64] = reduced ? [0, 400_000_000, 700_000_000] : [0, 2_500_000_000, 4_500_000_000, 3_000_000_000]
        var samples: [[UInt8]] = []
        for (index, delay) in waits.enumerated() {
            if delay > 0 { try await Task.sleep(nanoseconds: delay) }
            let shot = app.screenshot()
            let artifact = XCTAttachment(screenshot: shot)
            artifact.name = "Native-backdrop-" + (reduced ? "reduced" : "full") + "-" + String(index)
            artifact.lifetime = .keepAlways
            test.add(artifact)
            samples.append(try sample(shot.image, frame: frame, region: region))
        }

        let first = try XCTUnwrap(samples.first)
        let points = stride(from: 0, to: first.count, by: 4)
        let purple = points.filter { Int(first[$0 + 2]) > Int(first[$0 + 1]) + 3 && first[$0 + 2] < 128 }
        XCTAssertGreaterThan(purple.count, first.count / 8, "Sample did not cover the original dark purple background")
        var strongest = 0
        for sample in samples.dropFirst() {
            let changed = points.filter { i in
                (0..<3).contains { abs(Int(sample[i + $0]) - Int(first[i + $0])) >= 2 }
            }.count
            strongest = max(strongest, changed)
        }
        if reduced {
            XCTAssertEqual(strongest, 0, "Reduced Motion must keep every sampled background pixel still")
        } else {
            XCTAssertGreaterThanOrEqual(strongest, first.count / 400,
                                        "Visible empty chat stayed static; moving chrome controls do not count")
        }
    }

    private static func sample(_ image: UIImage, frame: CGRect, region: CGRect) throws -> [UInt8] {
        let width = 64, height = 32
        let sx = CGFloat(width) / region.width, sy = CGFloat(height) / region.height
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: width, height: height)
        let downsample = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(x: (frame.minX - region.minX) * sx, y: (frame.minY - region.minY) * sy,
                                  width: frame.width * sx, height: frame.height * sy))
        }
        let cg = try XCTUnwrap(downsample.cgImage)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { raw in
            let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 4 * width, space: color, bitmapInfo: info))
            context.draw(cg, in: CGRect(origin: .zero, size: size))
        }
        return bytes
    }
}
