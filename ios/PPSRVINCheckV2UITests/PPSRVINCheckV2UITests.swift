//
//  PPSRVINCheckV2UITests.swift
//  PPSRVINCheckV2UITests
//
//  Created by Rork on February 21, 2026.
//

import XCTest

final class PPSRVINCheckV2UITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it's important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    /// Launch helpers for a deterministic UI library.
    ///
    /// Pass `-uitesting` so the app can recognise a UI-test session, and
    /// `-seedCards` when the suite needs a non-empty card library. Seeding is
    /// opt-in: without it, tests that need cards must `XCTSkip` rather than
    /// return early and look green.
    private func launchApp(seedCards: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        var arguments = ["-uitesting"]
        if seedCards {
            arguments.append("-seedCards")
        }
        app.launchArguments = arguments
        app.launch()
        return app
    }

    /// Prefer `accessibilityIdentifier` when one exists; fall back to label.
    private func element(
        in app: XCUIApplication,
        identifier: String?,
        label: String,
        type: XCUIElement.ElementType = .any
    ) -> XCUIElement {
        if let identifier {
            let byID = app.descendants(matching: type)[identifier]
            if byID.exists { return byID }
            let query = app.descendants(matching: type).matching(identifier: identifier)
            if query.firstMatch.exists { return query.firstMatch }
        }
        return app.descendants(matching: type)[label]
    }

    /// Cover screen VIN field — identified, not label-matched.
    private func gatekeeperVINField(in app: XCUIApplication) -> XCUIElement {
        app.textFields["gatekeeper.vin.field"]
    }

    /// Unlocks past the register cover when DEBUG phrase unlock is available.
    ///
    /// Production builds require biometrics; those environments should skip.
    @discardableResult
    private func unlockPastGatekeeperIfNeeded(_ app: XCUIApplication) throws -> Bool {
        let field = gatekeeperVINField(in: app)
        guard field.waitForExistence(timeout: 5) else {
            // Already past the cover (or cover not shown in this configuration).
            return false
        }
        field.tap()
        field.typeText("sitch")
        // Prefer identifier when present; fall back to the visible label.
        let search = element(in: app, identifier: nil, label: "Search Register", type: .button)
        if search.exists {
            search.tap()
        } else {
            field.typeText("\n")
        }
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(
            tabBar.waitForExistence(timeout: 8),
            "DEBUG unlock via gatekeeper.vin.field did not reveal the tab bar"
        )
        return true
    }

    /// Gatekeeper VIN field is addressable by accessibilityIdentifier.
    @MainActor
    func testGatekeeperVINFieldUsesAccessibilityIdentifier() throws {
        let app = launchApp()
        let field = gatekeeperVINField(in: app)
        // Either the cover is up (field exists) or the session is already unlocked.
        if field.waitForExistence(timeout: 5) {
            XCTAssertEqual(field.identifier, "gatekeeper.vin.field")
            XCTAssertTrue(field.isHittable || field.exists)
        } else {
            XCTAssertTrue(
                app.tabBars.firstMatch.waitForExistence(timeout: 5),
                "Neither gatekeeper.vin.field nor the tab bar appeared"
            )
        }
    }

    /// Every tab must actually be reachable.
    ///
    /// The activity log was once fully built but linked from nowhere, so the app's own
    /// diagnostics were invisible. This fails if a destination is dropped again.
    @MainActor
    func testEveryTabIsReachable() throws {
        let app = launchApp()
        _ = try unlockPastGatekeeperIfNeeded(app)

        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 10), "The tab bar never appeared")

        for label in ["Dashboard", "Cards", "Working", "Sessions", "Activity", "Settings"] {
            let tab = tabBar.buttons[label]
            XCTAssertTrue(tab.exists, "The \(label) tab is missing")
            tab.tap()
            XCTAssertTrue(tab.isSelected, "Tapping \(label) did not open it")
        }
    }

    /// Selecting cards must offer a way to launch a run on exactly those cards.
    @MainActor
    func testSelectingCardsOffersALaunchAction() throws {
        // Prefer `-seedCards` once the app honours it; until then skip an empty
        // library instead of returning early (which was a false green).
        let app = launchApp(seedCards: true)
        _ = try unlockPastGatekeeperIfNeeded(app)

        app.tabBars.firstMatch.buttons["Cards"].tap()

        let select = app.buttons["Select"]
        guard select.waitForExistence(timeout: 5) else {
            XCTFail("The Cards tab never offered Select")
            return
        }
        select.tap()

        // With nothing selected the bar stays hidden, which is the point of the check:
        // it must appear only once a card is picked.
        XCTAssertFalse(app.buttons["Nothing left to launch"].exists)

        let firstCard = app.cells.firstMatch
        guard firstCard.waitForExistence(timeout: 2) else {
            // Empty library: skip rather than pass. Seed with `-seedCards` when
            // the app supports it so this path exercises a real selection.
            throw XCTSkip("No cards in the library — launch with -seedCards to exercise selection")
        }
        firstCard.tap()

        let launch = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Launch test on'")).firstMatch
        XCTAssertTrue(launch.waitForExistence(timeout: 2), "Selecting a card offered no way to test it")
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            let app = XCUIApplication()
            app.launchArguments = ["-uitesting"]
            app.launch()
        }
    }
}
