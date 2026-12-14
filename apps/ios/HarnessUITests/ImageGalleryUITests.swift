import XCTest

@MainActor
final class ImageGalleryUITests: XCTestCase {
    private func launch(single: Bool) -> XCUIApplication {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-phoneSplit", "off", "-route", "chat:chat-tabs", "-appshots"]
        if single { app.launchArguments.append("-single-appshot") }
        app.launch()
        return app
    }

    private func capture(_ app: XCUIApplication, _ name: String) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    func testArrowsAndSwipesStayWithinOneMessageAndResetZoom() {
        let app = launch(single: false)
        let last = app.buttons["appshot-card-2:/demo/appshot-square.png"]
        XCTAssertTrue(last.waitForExistence(timeout: 10))
        last.tap()
        let close = app.buttons["Close image preview"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        let previous = app.buttons["Previous image"]
        let next = app.buttons["Next image"]
        let title = app.staticTexts["image-title"]
        let zoom = app.buttons["image-zoom"]
        let smaller = app.buttons["Zoom out"]
        XCTAssertEqual(title.label, "Finder Appshot.png")
        XCTAssertTrue(previous.isHittable)
        XCTAssertFalse(next.exists)
        let fit = zoom.value as? String
        XCTAssertTrue(fit?.hasSuffix("%") == true)
        app.buttons["Zoom in"].tap()
        XCTAssertTrue(smaller.isEnabled)
        XCTAssertNotEqual(zoom.value as? String, fit)
        zoom.tap()
        XCTAssertEqual(zoom.value as? String, fit)
        app.buttons["Zoom in"].tap()
        previous.tap()
        XCTAssertEqual(title.label, "Notes Appshot.png")
        XCTAssertEqual(app.staticTexts["image-position"].label, "2 of 3")
        XCTAssertFalse(smaller.isEnabled)
        for action in [previous, next, close, app.buttons["image-save"], app.buttons["image-share"]] {
            XCTAssertTrue(action.isHittable)
            XCTAssertGreaterThanOrEqual(action.frame.width, 44)
            XCTAssertGreaterThanOrEqual(action.frame.height, 44)
        }
        capture(app, "gallery-middle")
        previous.tap()
        XCTAssertEqual(title.label, "Safari Appshot.png")
        XCTAssertFalse(previous.exists)
        capture(app, "gallery-first")
        next.tap()
        XCTAssertEqual(title.label, "Notes Appshot.png")
        app.swipeLeft()
        XCTAssertEqual(title.label, "Finder Appshot.png")
        XCTAssertFalse(next.exists)
        capture(app, "gallery-last")
        close.tap()
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertFalse(zoom.exists)
    }

    func testSingleImageKeepsZoomAndOmitsArrows() {
        let app = launch(single: true)
        let first = app.buttons["appshot-card-0:/demo/appshot-wide.png"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.tap()
        XCTAssertTrue(app.buttons["Close image preview"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Next image"].exists)
        XCTAssertFalse(app.buttons["Previous image"].exists)
        XCTAssertFalse(app.staticTexts["image-position"].exists)
        XCTAssertTrue(app.buttons["Zoom in"].isHittable)
        capture(app, "gallery-single")
        app.buttons["Close image preview"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
    }
}
