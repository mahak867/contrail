import UIKit
import XCTest

/// Shared set-up for the UI tests: launches Contrail with the DEBUG launch arguments in
/// Contrail/App/ScreenshotScenario.swift, so every run starts from a clean install with the same demo flights and
/// nothing goes to a real server.
class ContrailUITestCase: XCTestCase {
    var app: XCUIApplication!

    /// CI simulators are slow, the first launch most of all.
    let launchTimeout: TimeInterval = 90
    let timeout: TimeInterval = 30

    var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func setUpWithError() throws {
        try super.setUpWithError()
        continueAfterFailure = false
        app = XCUIApplication()
        // A permission alert should never appear in these flows; if one does, answer it the safe way and go on.
        addUIInterruptionMonitor(withDescription: "System alert") { alert in
            for label in ["Don’t Allow", "Don't Allow", "Not Now", "Cancel", "OK"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
    }

    /// Set once a failure has printed the screen, so a test prints it at most once.
    private var printedTree = false

    /// On the first failure, prints the app's accessibility tree into the log (CI shows it; see tools/run_ui_tests.sh).
    override func record(_ issue: XCTIssue) {
        if !printedTree, let app, app.state == .runningForeground {
            printedTree = true
            print("---- UI tree at failure: \(name) ----\n\(app.debugDescription)\n---- end UI tree ----")
        }
        super.record(issue)
    }

    override func tearDownWithError() throws {
        if let app, app.state != .notRunning, app.state != .unknown { app.terminate() }
        app = nil
        try super.tearDownWithError()
    }

    // MARK: Launching

    /// A clean install (no flights, default settings, welcome not seen), in English.
    private var baseArguments: [String] {
        ["-contrail.uitest", "1", "-contrail.uitest.reset", "YES",
         "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
         // The flat map draws far less than satellite 3D, which keeps a CI simulator responsive.
         "-map.style", "standard"]
    }

    /// A clean install that goes straight to the app with the demo flights (the screenshot mode).
    func launchWithDemoFlights(_ extra: [String] = []) {
        app.launchArguments = baseArguments + ["-contrail.shot", "1", "-onboarding.done", "YES"] + extra
        app.launch()
    }

    /// A clean install exactly as someone new sees it: the welcome first.
    func launchAsNewUser(_ extra: [String] = []) {
        app.launchArguments = baseArguments + extra
        app.launch()
    }

    // MARK: Finding things

    /// The element with this accessibility identifier, whatever its type.
    func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func card(_ kind: String) -> XCUIElement { element("card.\(kind)") }

    func button(_ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label ==[c] %@", label)).firstMatch
    }

    /// Any element whose label is exactly `text`, ignoring case (headers show in capitals on some screens).
    func text(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label ==[c] %@", text)).firstMatch
    }

    /// A flight on My Flights: its row, or the next-up card when it is the flight coming up. Within 12 hours of leaving
    /// (or once it has left) the flight is shown as the large next-up card, and its row sits below that card, often off
    /// screen, where the lazy list hasn't made it yet.
    func flightOnList(_ number: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR (identifier == %@ AND label CONTAINS %@)", "flight.\(number)", "nextUp", number)).firstMatch
    }

    func navigationBar(_ title: String) -> XCUIElement {
        app.navigationBars.matching(NSPredicate(format: "identifier ==[c] %@", title)).firstMatch
    }

    @discardableResult
    func waitFor(_ e: XCUIElement, _ what: String, timeout: TimeInterval? = nil,
                 file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        if !e.waitForExistence(timeout: timeout ?? self.timeout) {
            XCTFail("Never appeared: \(what)", file: file, line: line)
        }
        return e
    }

    func waitGone(_ e: XCUIElement, _ what: String, timeout: TimeInterval? = nil,
                  file: StaticString = #filePath, line: UInt = #line) {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: e)
        if XCTWaiter().wait(for: [gone], timeout: timeout ?? self.timeout) != .completed {
            XCTFail("Never went away: \(what)", file: file, line: line)
        }
    }

    /// Taps `e` once it exists and can be hit.
    func tap(_ e: XCUIElement, _ what: String, timeout: TimeInterval? = nil,
             file: StaticString = #filePath, line: UInt = #line) {
        waitFor(e, what, timeout: timeout, file: file, line: line)
        let deadline = Date().addingTimeInterval(10)
        while !isOnScreen(e) && Date() < deadline { usleep(250_000) }
        waitUntilSettled(e)
        if isOnScreen(e) && !isUnderKeyboard(e) {
            // Tap the middle of its frame: the frame is known good, while e.tap() asks for hittability again and can
            // fail the same way.
            e.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        } else {
            e.tap()
        }
    }

    /// Waits until `e` stops moving (a list still gliding after a drag, a sheet still sliding in), up to 3 seconds. A
    /// tap on a row that is still moving can land after the row has left the screen, which XCTest reports as an
    /// invalid activation point.
    func waitUntilSettled(_ e: XCUIElement) {
        guard e.exists else { return }
        var last: CGRect = e.frame
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            usleep(300_000)
            guard e.exists else { return }
            let now: CGRect = e.frame
            if now == last { return }
            last = now
        }
    }

    // MARK: Scrolling

    /// Drags the screen from one height to another (fractions of the window), like a finger scrolling a list.
    func drag(from: CGFloat, to: CGFloat, x: CGFloat = 0.5) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: from))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: to))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    /// Scrolls until `e` is on screen and clear of the floating tab bar (when `clearOfTabBar`). True when it is.
    @discardableResult
    func reveal(_ e: XCUIElement, from: CGFloat = 0.72, to: CGFloat = 0.42, x: CGFloat = 0.5,
                maxDrags: Int = 14, clearOfTabBar: Bool = false) -> Bool {
        for _ in 0...maxDrags {
            if isOnScreen(e) && (!clearOfTabBar || isClearOfTabBar(e)) {
                // The list may still be gliding from the last drag; let it stop so a tap right after lands on `e`.
                waitUntilSettled(e)
                if isOnScreen(e) && (!clearOfTabBar || isClearOfTabBar(e)) { return true }
            }
            drag(from: from, to: to, x: x)
        }
        waitUntilSettled(e)
        return isOnScreen(e)
    }

    /// True when `e` is laid out inside the window and can be hit. A list keeps rows it has scrolled past (or not yet
    /// reached) in its accessibility tree with an empty or off-window frame, and asking such a row `isHittable` fails
    /// the test ("Failed to determine hittability"), so look at the frame first.
    func isOnScreen(_ e: XCUIElement) -> Bool {
        guard e.exists else { return false }
        let frame: CGRect = e.frame
        if frame.isEmpty || frame.width < 1 || frame.height < 1 { return false }
        let window: CGRect = app.windows.firstMatch.frame
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        if !window.isEmpty && !window.contains(centre) { return false }
        // A row that slid under the navigation bar is laid out in the window but covered.
        let nav = app.navigationBars.firstMatch
        if nav.exists {
            let bar: CGRect = nav.frame
            if !bar.isEmpty && centre.y < bar.maxY && !bar.contains(frame) { return false }
        }
        // No isHittable here: for a row whose activation point XCTest can't work out yet, asking fails the test
        // ("Failed to determine hittability") instead of answering false.
        return true
    }

    /// True when the keyboard is up over the middle of `e`; a tap there would type, so `e.tap()` handles it instead.
    private func isUnderKeyboard(_ e: XCUIElement) -> Bool {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return false }
        let kb: CGRect = keyboard.frame
        let frame: CGRect = e.frame
        return !kb.isEmpty && kb.contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    private func isClearOfTabBar(_ e: XCUIElement) -> Bool {
        let bar = element("tab.flights")
        guard bar.exists else { return true }
        return e.frame.maxY < bar.frame.minY - 8
    }

    /// Back to the previous screen of a navigation stack.
    func goBack(file: StaticString = #filePath, line: UInt = #line) {
        let back = app.buttons.matching(identifier: "BackButton").firstMatch
        if back.exists && back.isHittable {
            back.tap()
            return
        }
        let first = app.navigationBars.firstMatch.buttons.element(boundBy: 0)
        XCTAssertTrue(first.waitForExistence(timeout: 5), "No back button", file: file, line: line)
        first.tap()
    }

    /// Answers a system alert that is up right now (the interruption monitor only runs on the next interaction).
    func dismissSystemAlertIfAny() {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.firstMatch
        guard alert.exists else { return }
        for label in ["Don’t Allow", "Don't Allow", "Not Now", "Cancel", "OK"] where alert.buttons[label].exists {
            alert.buttons[label].tap()
            return
        }
    }

    /// Keeps a picture of the screen with the test result, which helps when a run fails on CI.
    func attachScreenshot(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
