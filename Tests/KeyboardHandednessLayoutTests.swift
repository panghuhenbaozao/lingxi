import CoreGraphics
import Foundation
import XCTest

final class KeyboardHandednessLayoutTests: XCTestCase {
    func testNarrowWidthsUseTheWholeCanvasForEverySavedHandPreference() {
        for width in [CGFloat(280), 319, 319.9, 320, 375, 393, 399.9] {
            for hand in HandednessMode.allCases {
                for rail in [CGFloat(46), 48] {
                    let layout = KeyboardHandednessLayout(width: width, handedness: hand, sideRailWidth: rail)
                    XCTAssertFalse(layout.isOneHanded)
                    XCTAssertEqual(layout.gridX, 0)
                    XCTAssertEqual(layout.gridWidth, width)
                    XCTAssertEqual(layout.gridX + layout.gridWidth, width)
                    XCTAssertEqual(layout.railWidth, 0)
                }
            }
        }
    }

    func testFullWidthPreferenceNeverReservesASideRail() {
        for width in [CGFloat(320), 375, 393, 430, 768] {
            for rail in [CGFloat(46), 48] {
                let layout = KeyboardHandednessLayout(width: width, handedness: .full, sideRailWidth: rail)
                XCTAssertFalse(layout.isOneHanded)
                XCTAssertEqual(layout.gridX, 0)
                XCTAssertEqual(layout.gridWidth, width)
            }
        }
    }

    func testOneHandedLayoutsFitAndMirrorAtAndAboveTheThreshold() {
        for width in [CGFloat(400), 430, 768] {
            for rail in [CGFloat(46), 48] {
                let left = KeyboardHandednessLayout(width: width, handedness: .left, sideRailWidth: rail)
                let right = KeyboardHandednessLayout(width: width, handedness: .right, sideRailWidth: rail)
                XCTAssertTrue(left.isOneHanded)
                XCTAssertTrue(right.isOneHanded)
                XCTAssertEqual(left.railWidth, rail)
                XCTAssertEqual(right.railWidth, rail)
                XCTAssertEqual(left.gridWidth, right.gridWidth)
                XCTAssertGreaterThan(left.gridWidth, 0)
                XCTAssertEqual(left.gridX, 0)
                XCTAssertEqual(right.gridX + right.gridWidth, width)
                XCTAssertEqual(left.railX - (left.gridX + left.gridWidth), 4)
                XCTAssertEqual(right.gridX - (right.railX + right.railWidth), 4)
                XCTAssertEqual(width - (left.railX + left.railWidth), 4)
                XCTAssertEqual(right.railX, 4)
            }
        }
        XCTAssertEqual(KeyboardHandednessLayout(width: 400, handedness: .right, sideRailWidth: 48).gridWidth, 344)
        XCTAssertEqual(KeyboardHandednessLayout(width: 400, handedness: .right, sideRailWidth: 46).gridWidth, 346)
    }

    func testNarrowFallbackDoesNotEraseTheSavedRightHandPreference() {
        var settings = LingxiSettings()
        settings.handedness = .right
        for rail in [CGFloat(46), 48] {
            let wide = KeyboardHandednessLayout(width: 430, handedness: settings.handedness, sideRailWidth: rail)
            let narrow = KeyboardHandednessLayout(width: 319, handedness: settings.handedness, sideRailWidth: rail)
            let restored = KeyboardHandednessLayout(width: 430, handedness: settings.handedness, sideRailWidth: rail)
            XCTAssertTrue(wide.isOneHanded)
            XCTAssertFalse(narrow.isOneHanded)
            XCTAssertEqual(narrow.gridX, 0)
            XCTAssertEqual(narrow.gridWidth, 319)
            XCTAssertEqual(restored.gridX, wide.gridX)
            XCTAssertEqual(restored.gridWidth, wide.gridWidth)
            XCTAssertEqual(settings.handedness, .right)
        }
    }

    func testOneHandedModeDoesNotCompressKeysAtTheOld320PointBoundary() {
        func firstQWERTYKeyWidth(gridWidth: CGFloat) -> CGFloat {
            let horizontalPadding: CGFloat = 3.5
            let columnSpacing: CGFloat = gridWidth < 340 ? 4.5 : 5.5
            return (gridWidth - horizontalPadding * 2 - columnSpacing * 9) / 10
        }

        for rail in [CGFloat(46), 48] {
            let justBelow = KeyboardHandednessLayout(width: 399.9, handedness: .right, sideRailWidth: rail)
            let atBoundary = KeyboardHandednessLayout(width: 400, handedness: .right, sideRailWidth: rail)
            XCTAssertFalse(justBelow.isOneHanded)
            XCTAssertTrue(atBoundary.isOneHanded)
            XCTAssertGreaterThanOrEqual(atBoundary.gridWidth, 340)
            XCTAssertGreaterThanOrEqual(firstQWERTYKeyWidth(gridWidth: atBoundary.gridWidth), 28)

            for width in [CGFloat(320), 375, 393, 399.9] {
                let narrow = KeyboardHandednessLayout(width: width, handedness: .right, sideRailWidth: rail)
                XCTAssertFalse(narrow.isOneHanded)
                XCTAssertGreaterThanOrEqual(firstQWERTYKeyWidth(gridWidth: narrow.gridWidth), 27)
            }
        }
    }
}
