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
        // The screenshot-only CI workflow has no video destination. Do not
        // spend network time probing an intentionally disabled optional service.
        // Every native screenshot/pixel assertion and touch action still runs.
        if ProcessInfo.processInfo.environment["OMH_NATIVE_BACKDROP_MODE"] == "screenshots" {
            XCTContext.runActivity(named: "Backdrop recording " + mode + " " + step + ": screenshot-only configuration") { _ in }
            return false
        }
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
        do {
            let (_, response) = try await session.data(for: request)
            let result = response as? HTTPURLResponse
            let status = result?.value(forHTTPHeaderField: "X-OMH-Backdrop-Status") ?? ""
            let safe: Set<String> = [
                "ready", "saved", "recording-disabled", "invalid-mode", "mode-busy-or-used",
                "crop-request-too-large", "invalid-crop", "encoder-tools-unavailable",
                "simctl-exited-early", "simctl-spawn-error", "ready-timeout", "recording-lease-missing",
                "finish-timeout", "probe-failed", "invalid-video-geometry", "invalid-video-duration",
                "crop-encode-failed", "clip-write-failed",
            ]
            let outcome = safe.contains(status) ? status : "no-recorder-status"
            XCTContext.runActivity(named: "Backdrop recording " + mode + " " + step + ": " + outcome) { _ in }
            return result?.statusCode == 204
        } catch {
            XCTContext.runActivity(named: "Backdrop recording " + mode + " " + step + ": loopback-transport-error") { _ in }
            return false
        }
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

    /// New coverage for the lower-right quadrant of large portrait tablets.
    /// Keeps the established landscape and general touch assertions unchanged.
    static func checkLargePortraitCorner(_ app: XCUIApplication, reduced: Bool, in test: XCTestCase) async throws {
        let readyBy = Date().addingTimeInterval(6)
        while app.frame.height <= app.frame.width && Date() < readyBy {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertGreaterThan(app.frame.height, app.frame.width, "Portrait corner proof requires portrait")
        guard app.frame.width >= 760 else {
            XCTFail("Required large-iPad portrait width is 760pt or more")
            throw Failure.missingGeometry
        }
        let (frame, region) = try blankRegion(app)
        let at = CGPoint(x: frame.minX + frame.width * 0.85, y: frame.minY + frame.height * 0.78)
        let box = CGRect(x: at.x - 18, y: at.y - 18, width: 36, height: 36)
        guard region.contains(box) else {
            XCTFail("The near-corner point must be real blank iPad chat, not the composer")
            throw Failure.missingGeometry
        }
        let mode = reduced ? "portrait-reduced" : "portrait-full"
        let recording = (try? await video("begin", mode: mode, frame: frame, region: region)) ?? false
        if recording { try await Task.sleep(nanoseconds: 1_100_000_000) }
        func blue(_ phase: String) throws -> Double {
            let shot = app.screenshot()
            let event = XCTAttachment(screenshot: shot)
            event.name = "Native-backdrop-" + mode + "-" + phase
            event.lifetime = .keepAlways
            test.add(event)
            let pixels = try sample(shot.image, frame: frame, region: box)
            return Double(stride(from: 2, to: pixels.count, by: 4).reduce(0) { $0 + Int(pixels[$1]) }) /
                   Double(pixels.count / 4)
        }
        let baseline = try blue("before")
        let hit = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.78))
        XCTContext.runActivity(named: "Portrait tablet: hold the lower-right contact") { _ in
            hit.press(forDuration: 1.35)
        }
        let after = try blue("contact")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "Blank contact must not focus the composer")
        try await Task.sleep(nanoseconds: 2_650_000_000)
        let rested = try blue("released")
        if recording {
            let sealed = (try? await video("end", mode: mode, frame: frame, region: region)) ?? false
            XCTContext.runActivity(named: "Portrait tablet: optional held-contact clip " + (sealed ? "saved" : "unavailable")) { _ in }
        }
        if reduced {
            XCTAssertEqual(after, baseline, accuracy: 1, "Reduce Motion must prevent portrait touch movement")
            XCTAssertEqual(rested, baseline, accuracy: 1)
        } else {
            XCTAssertGreaterThanOrEqual(after - max(baseline, rested), 4,
                "The original purple must reach the actual lower-right contact above untouched idle levels")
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
