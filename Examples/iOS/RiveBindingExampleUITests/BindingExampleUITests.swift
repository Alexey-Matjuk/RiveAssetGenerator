import Foundation
import Testing
import XCUIAutomation

@MainActor
@Suite(.serialized)
struct BindingExampleUITests {
    @Test
    func testSwiftUIBinding() throws {
        let app = try startExample(prefix: "swiftui")
        defer { app.terminate() }
        try exerciseBinding(in: app, prefix: "swiftui")
    }

    @Test
    func testSwiftUIObservationBinding() throws {
        let app = try startExample(prefix: "observation")
        defer { app.terminate() }
        try exerciseBinding(in: app, prefix: "observation")
    }

    @Test
    func testUIKitObservationBinding() throws {
        let app = try startExample(prefix: "uikit")
        defer { app.terminate() }
        try exerciseBinding(in: app, prefix: "uikit")
    }

    private func startExample(prefix: String) throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--example-screen=\(prefix)"]
        app.launch()

        let loaded = app.staticTexts["\(prefix).rating"].waitForExistence(timeout: 20)
        if !loaded {
            attach(app.screenshot(), named: "\(prefix) example failed to load")
            print(app.debugDescription)
            let missingMetal = app.descendants(matching: .any)["rive.worker.missingDevice"].firstMatch.exists
            try #require(!missingMetal, "Rive SDK reported that this simulator has no Metal device")
            try #require(loaded, "Example did not load the \(prefix) rating")
        }
        return app
    }

    @Test
    func testImageLikeSizingWithoutMetal() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--layout-probes"]
        app.launch()
        defer { app.terminate() }
        let probes: [(name: String, width: Double, height: Double)] = [
            ("plain", 120.0, 60.0), ("natural", 400.0, 200.0),
            ("width", 120.0, 60.0), ("height", 120.0, 60.0),
            ("both", 120.0, 90.0), ("fill", 120.0, 90.0),
        ]
        for (name, width, height) in probes {
            try expectLayoutProbe(in: app, name: name, width: width, height: height)
        }
        let intrinsic = app.staticTexts["layout.uikitIntrinsic"]
        if !intrinsic.exists { app.swipeUp() }
        let correctIntrinsicSize = intrinsic.waitForExistence(timeout: 10)
            && intrinsic.wait(for: \.label, toEqual: "400.0x200.0", timeout: 10)
        if !correctIntrinsicSize { attach(app.screenshot(), named: "UIKit intrinsic size failure") }
        try #require(correctIntrinsicSize, "UIKit intrinsic content size must match the authored artboard")
    }

    private func expectLayoutProbe(
        in app: XCUIApplication, name: String, width: Double, height: Double
    ) throws {
        let measurement = app.staticTexts["layout.\(name)"]
        if !measurement.exists { app.swipeUp() }
        let hasMeasurement = measurement.waitForExistence(timeout: 10)
        if !hasMeasurement { attach(app.screenshot(), named: "Missing layout \(name)") }
        try #require(hasMeasurement, "Missing \(name) measurement")
        let expected = "\(Int(width))x\(Int(height))"
        let matches = measurement.wait(for: \.label, toEqual: expected, timeout: 10)
        let viewport = app.descendants(matching: .any)["layout.\(name).view"].firstMatch
        let hasViewport = viewport.waitForExistence(timeout: 5)
        if !matches || !hasViewport ||
            abs(viewport.frame.width - width) > 1 || abs(viewport.frame.height - height) > 1 {
            attach(app.screenshot(), named: "Layout \(name) failure")
        }
        try #require(matches, "Expected \(name) layout \(expected), got \(measurement.label)")
        try #require(hasViewport, "Missing \(name) viewport")
        #expect(abs(viewport.frame.width - width) <= 1, "\(name) viewport width")
        #expect(abs(viewport.frame.height - height) <= 1, "\(name) viewport height")
        print("Layout \(name): geometry \(measurement.label), viewport \(viewport.frame.size)")
    }

    private func exerciseBinding(in app: XCUIApplication, prefix: String) throws {
        let label = app.staticTexts["\(prefix).rating"]
        let slider = app.sliders["\(prefix).slider"]
        let animation = app.descendants(matching: .any)
            .matching(identifier: "\(prefix).rive").firstMatch

        try expectRating(2, label: label, app: app)
        try #require(slider.waitForExistence(timeout: 10))
        try #require(animation.waitForExistence(timeout: 10))

        // The Simple 400x200 artboard's first star responds at (120, 100).
        // The label change proves an authored pointer action reaches app state.
        try tapFirstStar(animation, label: label, app: app)
        let oneStarImage = try settledImage(of: animation)

        // Native control updates the app model and Rive graphic, not just the label.
        try dragSliderFromOneToMaximum(slider, label: label, app: app)
        let fiveStarSliderValue = String(describing: slider.value)
        let fiveStarImage = try settledImage(of: animation)
        if oneStarImage == fiveStarImage {
            Attachment.record(oneStarImage, named: "One star.png")
            Attachment.record(fiveStarImage, named: "Five stars.png")
        }
        try #require(oneStarImage != fiveStarImage, "Rive graphic must change after native slider edit")

        try tapFirstStar(animation, label: label, app: app)
        try #require(String(describing: slider.value) != fiveStarSliderValue,
                     "Rive-originated edits must also update the native slider")

        // Direct application-state assignment travels through the same binding.
        if prefix == "observation" {
            try expectProgrammaticReset(in: app, animation: animation, label: label, slider: slider)
        }
    }

    private func expectProgrammaticReset(
        in app: XCUIApplication, animation: XCUIElement, label: XCUIElement, slider: XCUIElement
    ) throws {
        let oneStarAfterTap = try settledImage(of: animation)
        let oneStarSliderValue = String(describing: slider.value)
        app.buttons["Reset to 2"].tap()
        try expectRating(2, label: label, app: app)
        try #require(String(describing: slider.value) != oneStarSliderValue,
                     "Programmatic model edits must refresh the native slider")
        let resetImage = try settledImage(of: animation)
        if resetImage == oneStarAfterTap {
            Attachment.record(oneStarAfterTap, named: "Before reset.png")
            Attachment.record(resetImage, named: "After reset.png")
        }
        try #require(resetImage != oneStarAfterTap,
                     "Programmatic model edits must update the Rive graphic")
    }

    private func dragSliderFromOneToMaximum(
        _ slider: XCUIElement, label: XCUIElement, app: XCUIApplication
    ) throws {
        // Exercise every native slider step independently; no retry can mask
        // a missing native-to-Rive update.
        func position(_ rating: Int) -> CGVector {
            CGVector(dx: 0.03 + 0.95 * CGFloat(rating) / 5, dy: 0.5)
        }
        for rating in 2...5 {
            let thumb = slider.coordinate(withNormalizedOffset: position(rating - 1))
            let next = slider.coordinate(withNormalizedOffset: position(rating))
            thumb.press(forDuration: 0.15, thenDragTo: next,
                        withVelocity: .slow, thenHoldForDuration: 0.5)
            let reached = waitForRating(rating, label: label, timeout: 20)
            if !reached { attach(app.screenshot(), named: "Slider did not reach \(rating)") }
            try #require(reached, "Expected rating \(rating) after dragging, got \(label.label); slider: \(String(describing: slider.value))")
        }
    }

    private func tapFirstStar(_ animation: XCUIElement, label: XCUIElement, app: XCUIApplication) throws {
        // Bounded retry for the asynchronous first load, not for missing bindings.
        var reached = false
        for _ in 0..<3 {
            animation.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.50)).tap()
            reached = waitForRating(1, label: label, timeout: 5)
            if reached { break }
        }
        if !reached { attach(app.screenshot(), named: "Rive tap did not update the rating") }
        try #require(reached, "An authored Rive tap did not update the native rating")
    }

    private func expectRating(_ rating: Int, label: XCUIElement, app: XCUIApplication) throws {
        let reached = label.waitForExistence(timeout: 20) && waitForRating(rating, label: label, timeout: 20)
        if !reached { attach(app.screenshot(), named: "Expected rating \(rating)") }
        try #require(reached, "Expected rating \(rating), got \(label.exists ? label.label : "no label")")
    }

    private func waitForRating(_ rating: Int, label: XCUIElement, timeout: TimeInterval) -> Bool {
        label.wait(for: \.label, toEqual: "Rating: \(rating) / 5", timeout: timeout)
    }

    /// Require consecutive matching graphic snapshots, not just a changed
    /// intermediate frame. Allow the minimum comparisons even on slow hosts.
    private func settledImage(of element: XCUIElement) throws -> Data {
        var previous = element.screenshot()
        var previousData = previous.pngRepresentation
        let deadline = Date().addingTimeInterval(90)
        var stableObservations = 0
        var comparisons = 0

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
        attach(previous, named: "Rating graphic did not settle")
        try #require(stableObservations >= 3, "The rating graphic did not settle after \(comparisons + 1) screenshots")
        return previousData
    }

    private func attach(_ screenshot: XCUIScreenshot, named name: String) {
        Attachment.record(screenshot.pngRepresentation, named: "\(name).png")
    }
}
