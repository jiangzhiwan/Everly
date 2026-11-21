import XCTest

/// TEMPORARY verification harness (not a permanent suite): captures per-frame
/// screenshots of the drawer opening animation so the geometry can be measured
/// offline (staging, anchor, smoothness). Delete after verification.
final class DrawerAnimationCaptureTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testCaptureDrawerOpeningFrames() throws {
        let app = XCUIApplication()
        app.launchArguments += [
            "-ui-testing",
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh_CN"
        ]
        app.launch()

        let drawer = app.buttons["navigation.open"]
        XCTAssertTrue(waitForHittable(drawer))

        let outputDirectory = URL(fileURLWithPath: "/tmp/drawer_capture", isDirectory: true)
        try? FileManager.default.removeItem(at: outputDirectory)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let start = Date()
        drawer.tap()

        var index = 0
        while Date().timeIntervalSince(start) < 1.6 {
            let screenshot = XCUIScreen.main.screenshot()
            let data = screenshot.pngRepresentation
            let url = outputDirectory.appendingPathComponent("frame_\(String(format: "%04d", index)).png")
            try data.write(to: url)
            index += 1
            usleep(8000)
        }

        XCTAssertTrue(app.buttons["navigation.relationships"].waitForExistence(timeout: 2))
        print("CAPTURED_FRAMES=\(index)")
    }

    private func waitForHittable(_ element: XCUIElement, timeout: TimeInterval = 3) -> Bool {
        let predicate = NSPredicate(format: "exists == true && hittable == true")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        let result = XCTWaiter.wait(for: [expectation], timeout: timeout)
        return result == .completed
    }
}
