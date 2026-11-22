import XCTest
@testable import Everly

/// Covers the drawer reveal in `EverlyDrawerTransform`: the page scales down,
/// rotates around its top-leading corner and translates down and right in
/// lockstep with progress, and the inverse transform cancels the page
/// transform so the page artwork stays visually stable.
final class DrawerTransformTests: XCTestCase {
    private let drawerWidth: CGFloat = 300
    private let viewportHeight: CGFloat = 880
    private let openPageOffset = CGSize(width: 270, height: 132)
    private let openPageScale: CGFloat = 0.75
    private let openRotationDegrees: Double = -8

    func testClosedPageKeepsIdentityTransform() {
        let transform = EverlyDrawerTransform(progress: 0, drawerWidth: drawerWidth, viewportHeight: viewportHeight)

        XCTAssertEqual(transform.pageScale, 1, accuracy: 0.0001)
        XCTAssertEqual(transform.pageRotation.degrees, 0, accuracy: 0.0001)
        XCTAssertEqual(transform.pageOffset, .zero)
    }

    func testOpenPageReachesScaleAndRotationTargets() {
        let transform = EverlyDrawerTransform(progress: 1, drawerWidth: drawerWidth, viewportHeight: viewportHeight)

        XCTAssertEqual(transform.pageScale, openPageScale, accuracy: 0.0001)
        XCTAssertEqual(transform.pageRotation.degrees, openRotationDegrees, accuracy: 0.0001)
        XCTAssertEqual(transform.pageOffset.width, openPageOffset.width, accuracy: 0.0001)
        XCTAssertEqual(transform.pageOffset.height, openPageOffset.height, accuracy: 0.0001)
    }

    func testTransformAdvancesLinearlyWithProgress() {
        for progress in [0.25, 0.5, 0.75] as [CGFloat] {
            let transform = EverlyDrawerTransform(progress: progress, drawerWidth: drawerWidth, viewportHeight: viewportHeight)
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
                transform.pageOffset.width,
                openPageOffset.width * progress,
                accuracy: 0.0001
            )
            XCTAssertEqual(
                transform.pageOffset.height,
                openPageOffset.height * progress,
                accuracy: 0.0001
            )
        }
    }

    func testScaleNeverGrowsAndRotationMagnitudeNeverShrinks() {
        var previousScale = EverlyDrawerTransform(progress: 0, drawerWidth: drawerWidth, viewportHeight: viewportHeight).pageScale
        var previousRotation = 0.0
        var progress: CGFloat = 0
        while progress <= 1.0001 {
            let transform = EverlyDrawerTransform(progress: progress, drawerWidth: drawerWidth, viewportHeight: viewportHeight)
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
            let transform = EverlyDrawerTransform(progress: progress, drawerWidth: drawerWidth, viewportHeight: viewportHeight)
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
                transform.inverseOffset.width + transform.pageOffset.width,
                0,
                accuracy: 0.0001
            )
            XCTAssertEqual(
                transform.inverseOffset.height + transform.pageOffset.height,
                0,
                accuracy: 0.0001
            )
            progress += 0.1
        }
    }
}
