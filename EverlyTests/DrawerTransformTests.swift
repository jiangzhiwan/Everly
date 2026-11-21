import XCTest
@testable import Everly

/// Covers the drawer reveal in `EverlyDrawerTransform`: the page scales down,
/// rotates around its leading edge and translates by the drawer width in
/// lockstep with progress, and the inverse transform cancels the page
/// transform so the page artwork stays visually stable.
final class DrawerTransformTests: XCTestCase {
    private let drawerWidth: CGFloat = 300
    private let openPageScale: CGFloat = 0.92
    private let openRotationDegrees: Double = -5

    func testClosedPageKeepsIdentityTransform() {
        let transform = EverlyDrawerTransform(progress: 0, drawerWidth: drawerWidth)

        XCTAssertEqual(transform.pageScale, 1, accuracy: 0.0001)
        XCTAssertEqual(transform.pageRotation.degrees, 0, accuracy: 0.0001)
        XCTAssertEqual(transform.pageOffset, 0, accuracy: 0.0001)
    }

    func testOpenPageReachesScaleAndRotationTargets() {
        let transform = EverlyDrawerTransform(progress: 1, drawerWidth: drawerWidth)

        XCTAssertEqual(transform.pageScale, openPageScale, accuracy: 0.0001)
        XCTAssertEqual(transform.pageRotation.degrees, openRotationDegrees, accuracy: 0.0001)
        XCTAssertEqual(transform.pageOffset, drawerWidth, accuracy: 0.0001)
    }

    func testTransformAdvancesLinearlyWithProgress() {
        for progress in [0.25, 0.5, 0.75] as [CGFloat] {
            let transform = EverlyDrawerTransform(progress: progress, drawerWidth: drawerWidth)
            XCTAssertEqual(
                transform.pageScale,
                1 - (1 - openPageScale) * progress,
                accuracy: 0.0001,
                "scale should track progress linearly at \(progress)"
            )
            XCTAssertEqual(
                transform.pageRotation.degrees,
                openRotationDegrees * Double(progress),
                accuracy: 0.0001,
                "rotation should track progress linearly at \(progress)"
            )
            XCTAssertEqual(
                transform.pageOffset,
                drawerWidth * progress,
                accuracy: 0.0001,
                "offset should track progress linearly at \(progress)"
            )
        }
    }

    func testScaleNeverGrowsAndRotationMagnitudeNeverShrinks() {
        var previousScale = EverlyDrawerTransform(progress: 0, drawerWidth: drawerWidth).pageScale
        var previousRotation = 0.0
        var progress: CGFloat = 0
        while progress <= 1.0001 {
            let transform = EverlyDrawerTransform(progress: progress, drawerWidth: drawerWidth)
            XCTAssertLessThanOrEqual(
                transform.pageScale,
                previousScale + 0.0001,
                "scale must not grow at progress \(progress)"
            )
            XCTAssertLessThanOrEqual(
                transform.pageRotation.degrees,
                previousRotation + 0.0001,
                "rotation magnitude must not shrink at progress \(progress)"
            )
            previousScale = transform.pageScale
            previousRotation = transform.pageRotation.degrees
            progress += 0.05
        }
    }

    func testInverseTransformCancelsPageTransform() {
        var progress: CGFloat = 0
        while progress <= 1.0001 {
            let transform = EverlyDrawerTransform(progress: progress, drawerWidth: drawerWidth)
            XCTAssertEqual(
                transform.inverseScale * transform.pageScale,
                1,
                accuracy: 0.0001,
                "artwork would drift from its static position at progress \(progress)"
            )
            XCTAssertEqual(
                transform.inverseRotation.degrees + transform.pageRotation.degrees,
                0,
                accuracy: 0.0001
            )
            XCTAssertEqual(
                transform.inverseOffset + transform.pageOffset,
                0,
                accuracy: 0.0001
            )
            progress += 0.1
        }
    }
}
