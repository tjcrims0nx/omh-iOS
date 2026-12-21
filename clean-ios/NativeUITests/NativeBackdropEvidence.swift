import UIKit
import XCTest

/// Measure the actual empty transcript below the last suggestion. No clock,
/// color sample, accessibility value, or activity indicator from the app can
/// stand in for changing background pixels.
@MainActor
enum NativeBackdropEvidence {
    private enum Failure: Error { case missingGeometry }

    private static func blankRegion(_ app: XCUIApplication) throws -> (frame: CGRect, region: CGRect) {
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

        return (frame, region)
    }

    static func check(_ app: XCUIApplication, reduced: Bool, in test: XCTestCase) async throws {
        let (frame, region) = try blankRegion(app)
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

    /// Loopback signal for the optional Mac-only recorder. Sends just the
    /// bounds of the blank test area, never app text or a key the user entered.
    private static func video(_ step: String, mode: String, frame: CGRect, region: CGRect) async throws -> Bool {
        var request = URLRequest(url: try XCTUnwrap(URL(string: "https://[::1]:4445/__native/backdrop-capture/" + mode + "/" + step)))
        request.httpMethod = "POST"
        request.setValue("Bearer personal-provider-fixture-key", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 32
        if step == "begin" {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "x": (region.minX - frame.minX) / frame.width,
                "y": (region.minY - frame.minY) / frame.height,
                "width": region.width / frame.width, "height": region.height / frame.height,
                "aspect": frame.width / frame.height,
            ])
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode == 204
    }

    static func checkTouch(_ app: XCUIApplication, reduced: Bool, in test: XCTestCase) async throws {
        let (frame, region) = try blankRegion(app)
        XCTAssertGreaterThan(region.height, 100, "Need room for a direct blank-area drag")
        // Start on the leading side and drag to the trailing current. The
        // measured endpoint is far from the original contact's glow.
        let start = CGPoint(x: region.minX + region.width * 0.24, y: region.midY)
        let point = CGPoint(x: region.minX + region.width * 0.82, y: region.midY)
        let near = CGRect(x: point.x - 18, y: point.y - 18, width: 36, height: 36)
        let far = CGRect(x: start.x - 18, y: start.y - 18, width: 36, height: 36)
        XCTAssertTrue(region.contains(near) && region.contains(far))
        let mode = reduced ? "reduced" : "full"
        func coordinate(_ point: CGPoint) -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: CGVector(dx: (point.x - frame.minX) / frame.width,
                                                          dy: (point.y - frame.minY) / frame.height))
        }
        func sampled(_ name: String) throws -> (near: Double, far: Double) {
            let shot = app.screenshot()
            let evidence = XCTAttachment(screenshot: shot)
            evidence.name = "Native-backdrop-touch-" + mode + "-" + name
            evidence.lifetime = .keepAlways
            test.add(evidence)
            func blue(_ box: CGRect) throws -> Double {
                let pixels = try sample(shot.image, frame: frame, region: box)
                let offsets = stride(from: 2, to: pixels.count, by: 4)
                return Double(offsets.reduce(0) { sum, i in sum + Int(pixels[i]) }) / Double(pixels.count / 4)
            }
            return (try blue(near), try blue(far))
        }
        let hit = coordinate(point)
        let recording = (try? await video("begin", mode: mode, frame: frame, region: region)) ?? false
        if recording { try await Task.sleep(nanoseconds: 1_100_000_000) }
        let before = try XCTContext.runActivity(named: "Fluid " + mode + ": no-touch comparison") { _ in
            try sampled("before")
        }
        XCTContext.runActivity(named: "Fluid " + mode + ": leading hold, traverse, trailing hold") { _ in
            coordinate(start).press(forDuration: 1.25, thenDragTo: hit,
                                    withVelocity: .default, thenHoldForDuration: 1.25)
        }
        try await Task.sleep(nanoseconds: 120_000_000)
        let after = try sampled("contact")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "A blank drag must not focus the composer")
        if reduced {
            XCTAssertEqual(after.near, before.near, accuracy: 1, "Reduce Motion must prevent the touch glow")
            XCTAssertEqual(after.far, before.far, accuracy: 1)
        } else {
            let localGain = after.near - before.near
            let remoteGain = after.far - before.far
            XCTAssertGreaterThanOrEqual(localGain, 4, "The trailing current did not follow the visible drag")
            XCTAssertGreaterThanOrEqual(localGain - remoteGain, 2,
                                        "The visible light must follow the drag, not remain at the initial press")
            try await Task.sleep(nanoseconds: 2_650_000_000)
            let released = try sampled("released")
            XCTAssertGreaterThanOrEqual(after.near - released.near, 3, "The contact light must ease away")
        }
        if recording {
            if UIDevice.current.userInterfaceIdiom == .pad {
                let y = min(region.maxY - 24, max(region.minY + 24, frame.minY + frame.height * 0.78))
                let x = min(region.maxX - 24, max(region.minX + 24, frame.minX + frame.width * 0.80))
                XCTContext.runActivity(named: "Fluid " + mode + ": large-iPad lower-right diagnostic") { _ in
                    coordinate(CGPoint(x: start.x, y: y)).press(forDuration: 1.2,
                        thenDragTo: coordinate(CGPoint(x: x, y: y)), withVelocity: .default,
                        thenHoldForDuration: 1.2)
                }
            }
            try await Task.sleep(nanoseconds: 2_650_000_000)
            let sealed = (try? await video("end", mode: mode, frame: frame, region: region)) ?? false
            XCTContext.runActivity(named: "Fluid " + mode + ": released; optional cropped video " + (sealed ? "saved" : "unavailable")) { _ in }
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
