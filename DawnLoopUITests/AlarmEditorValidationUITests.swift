import XCTest

/// UI Tests for Alarm Editor validation
/// Exercises the committed alarm list/editor flow with seeded Home data.
@MainActor
final class AlarmEditorValidationUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launchConfiguredApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--reset-onboarding", "--reset-home-selection", "--reset-alarms", "--seed-test-home"]
        app.launch()
        completeOnboardingAndHomeSetup(app)
        return app
    }

    private func completeOnboardingAndHomeSetup(_ app: XCUIApplication) {
        if app.buttons["Get Started"].waitForExistence(timeout: 5) {
            app.buttons["Get Started"].tap()
        }
        if app.buttons["Continue"].waitForExistence(timeout: 2) {
            app.buttons["Continue"].tap()
        }
        if app.buttons["Connect to Home"].waitForExistence(timeout: 2) {
            app.buttons["Connect to Home"].tap()
        }
        XCTAssertTrue(app.staticTexts["Choose Your Home"].waitForExistence(timeout: 10))

        let homeButton = app.buttons.containing(.staticText, identifier: "Test Home").firstMatch
        XCTAssertTrue(homeButton.waitForExistence(timeout: 5))
        homeButton.tap()

        XCTAssertTrue(app.staticTexts["Select Your Lights"].waitForExistence(timeout: 10))
        let lightButton = app.buttons.containing(.staticText, identifier: "Living Room Light").firstMatch
        XCTAssertTrue(lightButton.waitForExistence(timeout: 5))
        lightButton.tap()

        let continueButton = app.buttons["Continue"]
        XCTAssertTrue(continueButton.waitForExistence(timeout: 5))
        continueButton.tap()

        XCTAssertTrue(app.staticTexts["No Alarms Yet"].waitForExistence(timeout: 10))
    }

    private func createAlarm(named name: String, in app: XCUIApplication) {
        let createButton = app.buttons["Create Your First Alarm"]
        XCTAssertTrue(createButton.waitForExistence(timeout: 5))
        createButton.tap()

        let nameField = app.textFields["Alarm Name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        nameField.typeText(name)

        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 5))
    }

    private func clearText(in element: XCUIElement) {
        guard let existing = element.value as? String else {
            return
        }
        element.tap()
        let deleteString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count)
        element.typeText(deleteString)
    }

    func testAlarmListEmptyStateAfterOnboarding() throws {
        let app = launchConfiguredApp()
        XCTAssertTrue(app.staticTexts["No Alarms Yet"].exists)
        XCTAssertTrue(app.buttons["Create Your First Alarm"].exists)
    }

    func testCreateAlarmFlow() throws {
        let app = launchConfiguredApp()
        createAlarm(named: "Morning Glow", in: app)
        XCTAssertTrue(app.staticTexts["Morning Glow"].exists)
    }

    func testTimeAndLightSheetsKeepTheEditedAlarm() throws {
        let app = launchConfiguredApp()
        app.buttons["Create Your First Alarm"].tap()
        let name = app.textFields["Alarm Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Morning Light\n")

        app.buttons["Sunrise"].tap()
        let clock = app.buttons["changeWakeTime"]
        XCTAssertFalse(clock.exists)
        app.buttons["Clock"].tap()
        clock.tap()
        let minuteWheel = app.pickerWheels.element(boundBy: 1)
        XCTAssertTrue(minuteWheel.waitForExistence(timeout: 5))
        minuteWheel.adjust(toPickerWheelValue: "15")
        app.buttons["Done"].tap()
        XCTAssertTrue(clock.waitForExistence(timeout: 5))
        XCTAssertTrue(clock.label.contains("15"))

        let lights = app.buttons["chooseAlarmLights"]
        lights.tap()
        let bedroom = app.buttons.containing(.staticText, identifier: "Bedroom Light").firstMatch
        XCTAssertTrue(bedroom.waitForExistence(timeout: 5))
        bedroom.tap()
        app.buttons["Done"].tap()
        app.buttons["Save"].tap()
        let saved = app.staticTexts["Morning Light"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        saved.tap()
        XCTAssertTrue(clock.waitForExistence(timeout: 5))
        XCTAssertTrue(clock.label.contains("15"))
        lights.tap()
        XCTAssertTrue(bedroom.waitForExistence(timeout: 5))
        XCTAssertEqual(bedroom.value as? String, "Selected")
    }

    func testCreateAlarmWithCustomRepeatFlow() throws {
        let app = launchConfiguredApp()

        let createButton = app.buttons["Create Your First Alarm"]
        XCTAssertTrue(createButton.waitForExistence(timeout: 5))
        createButton.tap()

        let nameField = app.textFields["Alarm Name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        nameField.typeText("Custom Repeat")

        let customPreset = app.buttons["Custom"]
        if !customPreset.waitForExistence(timeout: 2) {
            app.swipeUp()
        }
        XCTAssertTrue(customPreset.waitForExistence(timeout: 5))
        customPreset.tap()

        let mondayButton = app.buttons["Monday"]
        let wednesdayButton = app.buttons["Wednesday"]
        XCTAssertTrue(mondayButton.waitForExistence(timeout: 5))
        XCTAssertTrue(wednesdayButton.waitForExistence(timeout: 5))
        mondayButton.tap()
        wednesdayButton.tap()
        XCTAssertEqual(mondayButton.value as? String, "Selected")
        XCTAssertEqual(wednesdayButton.value as? String, "Selected")
        XCTAssertEqual(app.buttons["Tuesday"].value as? String, "Not selected")

        app.buttons["Save"].tap()

        XCTAssertTrue(app.staticTexts["Custom Repeat"].waitForExistence(timeout: 5))

        app.staticTexts["Custom Repeat"].tap()
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))

        if !customPreset.waitForExistence(timeout: 2) {
            app.swipeUp()
        }
        XCTAssertTrue(customPreset.waitForExistence(timeout: 5))
        XCTAssertEqual(mondayButton.value as? String, "Selected")
        XCTAssertEqual(wednesdayButton.value as? String, "Selected")
        XCTAssertEqual(app.buttons["Tuesday"].value as? String, "Not selected")
    }

    func testAdaptiveLightingPersistsWhenReopeningAlarm() throws {
        let app = launchConfiguredApp()
        createAlarm(named: "Daybreak", in: app)
        let alarm = app.staticTexts["Daybreak"]
        alarm.tap()
        let picker = app.buttons["alarmColorMode"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        app.swipeUp()
        picker.tap()
        app.buttons["Adaptive Lighting"].tap()
        app.swipeUp()
        let guidance = app.staticTexts["Follow Apple Home"]
        XCTAssertTrue(guidance.waitForExistence(timeout: 5))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Adaptive Lighting"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["Save"].tap()
        XCTAssertTrue(alarm.waitForExistence(timeout: 5))
        alarm.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        app.swipeUp()
        XCTAssertTrue(guidance.waitForExistence(timeout: 5))
    }

    func testEditAlarmFlow() throws {
        let app = launchConfiguredApp()
        createAlarm(named: "Morning Glow", in: app)

        app.staticTexts["Morning Glow"].tap()
        let nameField = app.textFields["Alarm Name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        clearText(in: nameField)
        nameField.typeText("Early Rise")
        app.buttons["Save"].tap()

        XCTAssertTrue(app.staticTexts["Early Rise"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Morning Glow"].exists)
    }
}
