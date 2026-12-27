import XCTest

final class NottsUITests: XCTestCase {
    @MainActor func testSwipePreservesDraftAndOpensReadableLibrary() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests"]
        app.launch()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText("Travel notes\nBring a map")
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.43)).press(forDuration: 0.03, thenDragTo: editor.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.43)))
        XCTAssertTrue(app.navigationBars["Notes"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Travel notes"].exists)
        app.navigationBars["Notes"].buttons["Done"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText("!")
        XCTAssertTrue((editor.value as? String ?? "").contains("Bring a map!"))
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.43)).press(forDuration: 0.03, thenDragTo: editor.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.43)))
        XCTAssertFalse(app.navigationBars["Notes"].exists)
        XCTAssertTrue(editor.exists)
    }
    @MainActor func testTopBarUndoRedoRestoresTypedText() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests"]
        app.launch()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap()
        editor.typeText("Hello")
        let undo = app.buttons["editor.undo"], redo = app.buttons["editor.redo"]
        XCTAssertTrue(undo.isEnabled)
        undo.tap()
        XCTAssertNotEqual(editor.value as? String, "Hello")
        XCTAssertTrue(redo.isEnabled)
        redo.tap()
        XCTAssertEqual(editor.value as? String, "Hello")
    }
    /// The recording's sequence: slow swipe with the keyboard open, swipe back, short swipe that is abandoned, tap a note.
    @MainActor func testPanelsFollowTheFinger() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests"]
        app.launch()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText("Travel notes")
        func drag(_ from: CGFloat, _ to: CGFloat, _ speed: XCUIGestureVelocity) {
            let y = 0.32
            app.coordinate(withNormalizedOffset: CGVector(dx: from, dy: y)).press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: to, dy: y)), withVelocity: speed, thenHoldForDuration: 0)
        }
        let library = app.navigationBars["Notes"]
        drag(0.2, 0.27, 60); sleep(1)
        XCTAssertFalse(library.exists)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        drag(0.2, 0.85, 160)
        XCTAssertTrue(library.waitForExistence(timeout: 3))
        sleep(1); shot("library")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        drag(0.85, 0.2, 400); sleep(1)
        XCTAssertFalse(library.exists)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertEqual(editor.value as? String, "Travel notes")
        drag(0.2, 0.85, 1200)
        XCTAssertTrue(library.waitForExistence(timeout: 3))
        app.buttons["Travel notes"].firstMatch.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(library.exists)
    }
    /// Writes to the Mac's /tmp so CI can upload what the simulator actually drew.
    @MainActor private func shot(_ name: String) {
        let folder = URL(fileURLWithPath: "/tmp/notts-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: folder.appendingPathComponent(name + ".png"))
    }
    @MainActor func testFormattingScreens() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests"]
        app.launch()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.typeText("# Plan for **today**\nPlain **bold** and *italic* and snake_case_name\n> A quote\n\n- First\nSecond\n\n1. One\nTwo\n\n`code` ~~gone~~ ***both***\nEnd")
        let value = editor.value as? String ?? ""
        XCTAssertTrue(value.contains("- First\n- Second\n"), value)
        XCTAssertTrue(value.contains("1. One\n2. Two\n"), value)
        sleep(1); shot("formatting")
    }
    /// Settings must show the card and colour circles, like LivePin, and never a list of names.
    @MainActor func testLiveCardSettings() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests", "-demoSettings"]
        app.launch()
        let link = app.buttons["Live card"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 8))
        link.tap()
        XCTAssertTrue(app.buttons["Larger text"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.segmentedControls.buttons["Center"].exists)
        XCTAssertFalse(app.staticTexts["Theme"].exists)
        sleep(1); shot("live-card")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }
    /// Settings opened while typing: the keyboard goes away, then comes back with the text and caret.
    @MainActor func testSettingsFromMenuHidesTheKeyboard() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests"]
        app.launch()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText("Travel notes")
        // Real touches at the buttons' positions: XCTest calls this toolbar menu "not hittable" and refuses element taps.
        func touch(_ element: XCUIElement) { element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        touch(app.buttons["More"].firstMatch)
        XCTAssertTrue(app.buttons["Settings"].firstMatch.waitForExistence(timeout: 5))
        sleep(1); shot("menu")
        touch(app.buttons["Settings"].firstMatch)
        let link = app.buttons["Live card"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        sleep(2)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        link.tap()
        XCTAssertTrue(app.buttons["Larger text"].waitForExistence(timeout: 5))
        sleep(2); shot("live-card-from-menu")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        app.navigationBars["Live card"].buttons.firstMatch.tap()
        let settings = app.navigationBars["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        sleep(1)
        // Swiped away rather than Done, which also saves to the keychain and needs a signed app.
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("!")
        XCTAssertEqual(editor.value as? String, "Travel notes!")
    }
    @MainActor func testCheckboxTapChangesTheNote() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests"]
        app.launch()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.typeText("- [ ] milk")
        // First line: 12 pt below the bar, checkbox after "- ".
        let bar = app.navigationBars.firstMatch.frame
        let box = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 42, dy: bar.maxY + 24))
        box.tap(); sleep(1)
        XCTAssertEqual(editor.value as? String, "- [x] milk")
        shot("checkbox")
        box.tap(); sleep(1)
        XCTAssertEqual(editor.value as? String, "- [ ] milk")
    }
    @MainActor func testStripTapClosesTheLibrary() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests"]
        app.launch()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.typeText("Travel notes")
        app.buttons["library.open"].tap()
        let library = app.navigationBars["Notes"]
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.975, dy: 0.5)).tap()
        sleep(1)
        XCTAssertFalse(library.exists)
        XCTAssertEqual(editor.value as? String, "Travel notes")
    }
}
