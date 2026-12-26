import AppKit
import SwiftUI
import XCTest
@testable import AgentDashboard

final class ThemeTests: XCTestCase {
    private func luminance(_ color: Color) throws -> Double {
        let rgb = try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB))
        func linear(_ value: CGFloat) -> Double {
            let v = Double(value)
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }

    func testStatusAndBodyContrastOnDarkSurfaces() throws {
        let text: [Color] = [.ink, .quiet, .ember, .sand] + Activity.allCases.map(\.color)
        for background in [Color.canvas, .rail, .panel] {
            let base = try luminance(background)
            for label in text {
                let ratio = try (luminance(label) + 0.05) / (base + 0.05)
                XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(label) on \(background)")
            }
            XCTAssertGreaterThanOrEqual(try (luminance(.copper) + 0.05) / (base + 0.05), 3)
        }
    }

    func testSignalMarkRespectsProposedFrame() {
        let frame = CGRect(x: 8, y: 12, width: 28, height: 26)
        let bounds = SignalMark().path(in: frame).boundingRect
        XCTAssertEqual(bounds.minX, frame.minX, accuracy: 0.001)
        XCTAssertEqual(bounds.maxX, frame.maxX, accuracy: 0.001)
        XCTAssertEqual(bounds.minY, frame.minY, accuracy: 0.001)
        XCTAssertEqual(bounds.maxY, frame.maxY, accuracy: 0.001)
    }
}
