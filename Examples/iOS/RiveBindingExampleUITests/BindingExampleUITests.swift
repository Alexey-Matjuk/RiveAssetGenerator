import XCTest

final class BindingExampleUITests: XCTestCase {
    @MainActor
    func testSwiftUIBinding() throws {
        let app = try startExample()
        exerciseBinding(in: app, prefix: "swiftui")
    }

    @MainActor
    func testSwiftUIObservationBinding() throws {
        let app = try startExample()
        app.tabBars.buttons["Observation"].tap()
        exerciseBinding(in: app, prefix: "observation")
    }

    @MainActor
    func testUIKitObservationBinding() throws {
        let app = try startExample()
        app.tabBars.buttons["UIKit"].tap()
        exerciseBinding(in: app, prefix: "uikit")
    }

    @MainActor
    private func startExample() throws -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        // Skip only this explicit SDK error, never a binding or rendering failure.
        if !app.staticTexts["swiftui.rating"].waitForExistence(timeout: 20),
           app.descendants(matching: .any)["rive.worker.missingDevice"].firstMatch.exists {
            throw XCTSkip("Rive SDK reported that this simulator has no Metal device")
        }
        return app
    }

    @MainActor
    func testImageLikeSizingWithoutMetal() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--layout-probes"]
        app.launch()
        for (name, width, height) in [("plain", 120.0, 60.0), ("natural", 400.0, 200.0),
                                      ("width", 120.0, 60.0), ("height", 120.0, 60.0),
                                      ("both", 120.0, 90.0), ("fill", 120.0, 90.0)] {
            let measurement = app.staticTexts["layout.\(name)"]
            if !measurement.exists { app.swipeUp() }
            XCTAssertTrue(measurement.waitForExistence(timeout: 10))
            let expected = "\(Int(width))x\(Int(height))"
            let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", expected),
                                                         object: measurement)
            let result = XCTWaiter.wait(for: [expectation], timeout: 10)
            let viewport = app.descendants(matching: .any)["layout.\(name).view"].firstMatch
            let hasViewport = viewport.waitForExistence(timeout: 5)
            if result != .completed || !hasViewport ||
                abs(viewport.frame.width - width) > 1 || abs(viewport.frame.height - height) > 1 {
                let attachment = XCTAttachment(screenshot: app.screenshot())
                attachment.name = "Layout \(name) failure"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            XCTAssertEqual(result, .completed, "Expected \(name) layout \(expected), got \(measurement.label)")
            XCTAssertTrue(hasViewport, "Missing \(name) viewport")
            if hasViewport {
                XCTAssertEqual(viewport.frame.width, width, accuracy: 1, "\(name) viewport width")
                XCTAssertEqual(viewport.frame.height, height, accuracy: 1, "\(name) viewport height")
                print("Layout \(name): geometry \(measurement.label), viewport \(viewport.frame.size)")
            }
        }
    }

    @MainActor
    private func exerciseBinding(in app: XCUIApplication, prefix: String) {
        let label = app.staticTexts["\(prefix).rating"]
        let slider = app.sliders["\(prefix).slider"]
        let animation = app.descendants(matching: .any)
            .matching(identifier: "\(prefix).rive").firstMatch

        expectRating(2, label: label)
        XCTAssertTrue(slider.waitForExistence(timeout: 10))
        XCTAssertTrue(animation.waitForExistence(timeout: 10))

        // The Simple 400x200 artboard's first star responds at (120, 100).
        // The label change proves that an authored pointer action reaches
        // external app state, not just an SDK value set from application code.
        tapFirstStar(animation, label: label)
        let oneStarImage = settledImage(of: animation)

        // Native control updates the app model; the Rive graphic itself must
        // also visibly change, not just the native label.
        dragSliderFromOneToMaximum(slider, label: label, app: app)
        let fiveStarSliderValue = String(describing: slider.value)
        let fiveStarImage = settledImage(of: animation)
        XCTAssertNotEqual(oneStarImage, fiveStarImage, "Rive graphic must change after native slider edit")

        tapFirstStar(animation, label: label)
        XCTAssertNotEqual(String(describing: slider.value), fiveStarSliderValue,
                          "Rive-originated edits must also update the native slider")

        // A direct application-state assignment (neither slider nor Rive)
        // must travel through the same two-way binding.
        if prefix == "observation" {
            let oneStarAfterTap = settledImage(of: animation)
            let oneStarSliderValue = String(describing: slider.value)
            app.buttons["Reset to 2"].tap()
            expectRating(2, label: label)
            XCTAssertNotEqual(String(describing: slider.value), oneStarSliderValue,
                              "Programmatic model edits must refresh the native slider")
            XCTAssertNotEqual(settledImage(of: animation), oneStarAfterTap,
                              "Programmatic model edits must update the Rive graphic")
        }
    }

    @MainActor
    private func dragSliderFromOneToMaximum(
        _ slider: XCUIElement, label: XCUIElement, app: XCUIApplication
    ) {
        // Exercise every native slider step independently. A single fast
        // synthesized drag may lose intermediate touch events on a busy
        // simulator. Each step must reach its exact value, without retrying.
        func position(_ rating: Int) -> CGVector {
            CGVector(dx: 0.03 + 0.95 * CGFloat(rating) / 5, dy: 0.5)
        }
        for rating in 2...5 {
            let thumb = slider.coordinate(withNormalizedOffset: position(rating - 1))
            let next = slider.coordinate(withNormalizedOffset: position(rating))
            thumb.press(forDuration: 0.15, thenDragTo: next,
                        withVelocity: .slow, thenHoldForDuration: 0.5)
            guard waitForRating(rating, label: label, timeout: 20) else {
                let attachment = XCTAttachment(screenshot: app.screenshot())
                attachment.name = "Slider did not reach \(rating)"
                attachment.lifetime = .keepAlways
                add(attachment)
                XCTFail("Expected rating \(rating) after dragging the native slider, got \(label.label); slider: \(String(describing: slider.value))")
                return
            }
        }
    }

    @MainActor
    private func tapFirstStar(_ animation: XCUIElement, label: XCUIElement) {
        // Loading is asynchronous. A bounded retry lets the first tap arrive
        // before the native view is ready without masking a missing binding.
        for _ in 0..<3 {
            animation.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.50)).tap()
            if waitForRating(1, label: label, timeout: 5) { return }
        }
        XCTFail("An authored Rive tap did not update the native rating")
    }

    @MainActor
    private func expectRating(_ rating: Int, label: XCUIElement) {
        XCTAssertTrue(label.waitForExistence(timeout: 20))
        XCTAssertTrue(waitForRating(rating, label: label, timeout: 20),
                      "Expected rating \(rating), got \(label.label)")
    }

    @MainActor
    private func waitForRating(_ rating: Int, label: XCUIElement, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Rating: \(rating) / 5"),
            object: label
        )
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    /// Require consecutive matching graphic snapshots, not just a changed
    /// intermediate frame. Screenshot RPCs can take tens of seconds on a
    /// hosted simulator, so allow the minimum comparisons even on slow hosts.
    @MainActor
    private func settledImage(of element: XCUIElement) -> Data {
        var previous = element.screenshot()
        var previousData = previous.pngRepresentation
        let deadline = Date().addingTimeInterval(90)
        var stableObservations = 0
        var comparisons = 0

        // At least four genuine captures (the initial image and three
        // comparisons) are necessary. Cap extra comparisons and elapsed time.
        while comparisons < 12 {
            if comparisons >= 3 && Date() >= deadline { break }
            Thread.sleep(forTimeInterval: 0.25)
            let current = element.screenshot()
            let currentData = current.pngRepresentation
            comparisons += 1
            if currentData == previousData {
                stableObservations += 1
                if stableObservations >= 3 { return currentData }
            } else {
                stableObservations = 0
            }
            previous = current
            previousData = currentData
        }
        let attachment = XCTAttachment(screenshot: previous)
        attachment.name = "Rating graphic did not settle"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTFail("The rating graphic did not settle after \(comparisons + 1) screenshots")
        return previousData
    }
}
