import SwiftUI
import UIKit
import XCTest
@testable import OpenMind

@MainActor
final class NativeVioletFieldTests: XCTestCase {
    func testAccessibilityAndScenePolicy() {
        for active in [false, true] {
            for motion in [false, true] {
                for transparency in [false, true] {
                    for contrast in [false, true] {
                        let expected: NativeVioletFieldMode = transparency || contrast ? .solid :
                            (active && !motion ? .entrance : .still)
                        XCTAssertEqual(NativeVioletFieldMode.resolve(active: active, reduceMotion: motion,
                            reduceTransparency: transparency, increasedContrast: contrast), expected)
                    }
                }
            }
        }
    }

    func testDecorativeEntranceHasOneBoundedPass() {
        XCTAssertEqual(NativeVioletField.progress(elapsed: -2), 0)
        XCTAssertEqual(NativeVioletField.progress(elapsed: 0), 0)
        XCTAssertEqual(NativeVioletField.progress(elapsed: 2), 0.5)
        XCTAssertEqual(NativeVioletField.progress(elapsed: 4), 1)
        XCTAssertEqual(NativeVioletField.progress(elapsed: 48), 1)
        XCTAssertEqual(NativeVioletFieldTouchGlow.phase(elapsed: -2), 0)
        XCTAssertEqual(NativeVioletFieldTouchGlow.phase(elapsed: 0.4), 0.5, accuracy: 0.001)
        XCTAssertEqual(NativeVioletFieldTouchGlow.phase(elapsed: 0.8), 1)
        XCTAssertEqual(NativeVioletFieldTouchGlow.phase(elapsed: 48), 1)
        let size = CGSize(width: 320, height: 450)
        XCTAssertEqual(NativeVioletFieldTouchGlow.center(CGPoint(x: 80, y: 225), in: size),
                       UnitPoint(x: 0.25, y: 0.5))
        XCTAssertEqual(NativeVioletFieldTouchGlow.center(CGPoint(x: -5, y: 700), in: size),
                       UnitPoint(x: 0, y: 1))
    }

    func testVioletWashRendersOnCompactAndWideSurfaces() throws {
        for size in [CGSize(width: 320, height: 450), CGSize(width: 744, height: 410)] {
            func sample(_ progress: CGFloat, touch: CGPoint? = nil, elapsed: TimeInterval = 0) throws -> [UInt8] {
                let content = NativeVioletFieldWash(progress: progress)
                    .overlay {
                        if let touch { NativeVioletFieldTouchGlow(location: touch, elapsed: elapsed) }
                    }
                    .frame(width: size.width, height: size.height)
                    .background(NativeVioletFieldTokens.ink)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 1
                let image = try XCTUnwrap(renderer.cgImage)
                XCTAssertEqual(image.width, Int(size.width))
                XCTAssertEqual(image.height, Int(size.height))
                var bytes = [UInt8](repeating: 0, count: 16 * 16 * 4)
                try bytes.withUnsafeMutableBytes { raw in
                    let info = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
                    let rgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
                    let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: 16, height: 16,
                        bitsPerComponent: 8, bytesPerRow: 64, space: rgb, bitmapInfo: info))
                    context.interpolationQuality = .medium
                    context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 16))
                }
                return bytes
            }
            let start = try sample(0), settled = try sample(1)
            let pixels = stride(from: 0, to: settled.count, by: 4)
            let violet = pixels.filter { i in
                Int(settled[i+2]) > Int(settled[i+1]) + 9 && settled[i+2] > settled[i]
            }
            XCTAssertGreaterThan(violet.count, 80, "No visible violet field")
            let changed = pixels.filter { abs(Int(start[$0+2]) - Int(settled[$0+2])) > 2 }
            XCTAssertGreaterThan(changed.count, 24, "Decorative surface was blank or flat")
            let repeated = try sample(1)
            XCTAssertEqual(repeated, settled, "The settled field must stay static")
            let left = CGPoint(x: size.width * 0.25, y: size.height * 0.5)
            let right = CGPoint(x: size.width * 0.75, y: size.height * 0.5)
            let pulseLeft = try sample(1, touch: left)
            let pulseRight = try sample(1, touch: right)
            let centerLeft = (8 * 16 + 4) * 4 + 2
            let centerRight = (8 * 16 + 12) * 4 + 2
            XCTAssertGreaterThan(Int(pulseLeft[centerLeft]), Int(pulseRight[centerLeft]) + 8)
            XCTAssertGreaterThan(Int(pulseRight[centerRight]), Int(pulseLeft[centerRight]) + 8)
            XCTAssertEqual(try sample(1, touch: left, elapsed: NativeVioletFieldTokens.touchSeconds), settled)
        }
    }
}
