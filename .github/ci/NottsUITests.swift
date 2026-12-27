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
        XCTAssertTrue(row(app, "Travel notes").exists)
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
        row(app, "Travel notes").tap()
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
    /// Row labels also carry the date and preview.
    @MainActor private func rows(_ app: XCUIApplication, _ title: String) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title + ","))
    }
    @MainActor private func row(_ app: XCUIApplication, _ title: String) -> XCUIElement { rows(app, title).firstMatch }
    /// A real touch at the button's position: XCTest calls some toolbar items "not hittable" and refuses element taps.
    @MainActor private func touch(_ element: XCUIElement) { element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
    @MainActor private func launch(_ arguments: [String] = [], typing text: String) -> (XCUIApplication, XCUIElement) {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests"] + arguments
        app.launch()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText(text)
        return (app, editor)
    }
    /// Settings sits under the list, shows the card and colour circles, and never a list of theme names.
    @MainActor func testSettingsFromLibrary() throws {
        let (app, editor) = launch(typing: "Travel notes\nBring a map")
        app.buttons["library.open"].tap()
        let library = app.navigationBars["Notes"]
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Live pins"].isEnabled)
        touch(app.buttons["Settings"].firstMatch)
        let settings = app.navigationBars["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        sleep(1); shot("settings")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        app.swipeUp()
        XCTAssertTrue(app.buttons["Larger text"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.segmentedControls.buttons["Center"].exists)
        XCTAssertFalse(app.staticTexts["Theme"].exists)
        sleep(1); shot("live-card")
        settings.buttons["Done"].tap()
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        library.buttons["Done"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText("!")
        XCTAssertEqual(editor.value as? String, "Travel notes\nBring a map!")
    }
    /// Swiping Settings away must keep what was typed, like Done.
    @MainActor func testSwipingSettingsAwaySavesTheAddress() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demoSettings"]
        app.launch()
        let settings = app.navigationBars["Settings"], address = app.textFields["Address"]
        XCTAssertTrue(address.waitForExistence(timeout: 8))
        address.tap(); address.typeText("notes.invalid")
        settings.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        XCTAssertTrue(settings.waitForNonExistence(timeout: 5))
        app.terminate(); app.launch()
        XCTAssertTrue(address.waitForExistence(timeout: 8))
        XCTAssertTrue((address.value as? String ?? "").contains("notes.invalid"))
    }
    /// The menu holds only this note's actions. Rename gives the keyboard back; Delete asks first.
    @MainActor func testNoteMenu() throws {
        let (app, editor) = launch(typing: "Travel notes\nBring a map")
        touch(app.buttons["More"].firstMatch)
        XCTAssertTrue(app.buttons["Rename"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Settings"].exists)
        sleep(1); shot("menu")
        touch(app.buttons["Rename"].firstMatch)
        XCTAssertTrue(app.alerts["Rename"].waitForExistence(timeout: 5))
        app.alerts["Rename"].buttons["Cancel"].tap()
        XCTAssertTrue(app.alerts["Rename"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("!")
        XCTAssertEqual(editor.value as? String, "Travel notes\nBring a map!")
        touch(app.buttons["More"].firstMatch)
        XCTAssertTrue(app.buttons["Favorite"].firstMatch.waitForExistence(timeout: 5))
        sleep(1); touch(app.buttons["Favorite"].firstMatch); sleep(1)
        app.buttons["library.open"].tap()
        XCTAssertTrue(app.buttons["Favorites"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Recents"].exists)
        XCTAssertEqual(rows(app, "Travel notes").count, 1)
        sleep(1); shot("favorite")
        app.navigationBars["Notes"].buttons["Done"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        func askToDelete() {
            touch(app.buttons["More"].firstMatch)
            XCTAssertTrue(app.buttons["Delete"].firstMatch.waitForExistence(timeout: 5))
            sleep(1); touch(app.buttons["Delete"].firstMatch)
            XCTAssertTrue(app.alerts["Delete note?"].waitForExistence(timeout: 5))
        }
        askToDelete()
        app.alerts["Delete note?"].buttons["Cancel"].tap(); sleep(1)
        XCTAssertEqual(editor.value as? String, "Travel notes\nBring a map!")
        askToDelete()
        app.alerts["Delete note?"].buttons["Delete"].tap(); sleep(2)
        XCTAssertEqual(editor.value as? String ?? "", "")
    }
    @MainActor func testNewNoteSearchAndKeyboardBar() throws {
        let (app, editor) = launch(typing: "Milk")
        touch(app.buttons["Checklist"].firstMatch)
        XCTAssertEqual(editor.value as? String, "- [ ] Milk")
        touch(app.navigationBars.firstMatch.buttons["New note"]); sleep(1)
        XCTAssertEqual(editor.value as? String ?? "", "")
        editor.typeText("Router\nHallway")
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Router").waitForExistence(timeout: 5))
        XCTAssertTrue(row(app, "Milk").exists)
        sleep(1); shot("notes")
        app.navigationBars["Notes"].buttons["Search"].tap()
        XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("hall"); sleep(1)
        XCTAssertTrue(row(app, "Router").exists)
        XCTAssertFalse(row(app, "Milk").exists)
        shot("search")
        row(app, "Router").tap()
        XCTAssertTrue(app.navigationBars["Notes"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "Router\nHallway")
    }
    /// Pin and Unpin share a row; one tap must press only one of them. This simulator app has no Live Activities, so Pin reports an error.
    @MainActor func testPinButtonsAreSeparate() throws {
        let (app, _) = launch(typing: "Travel notes")
        touch(app.buttons["More"].firstMatch)
        XCTAssertTrue(app.buttons["Pin"].firstMatch.waitForExistence(timeout: 5))
        sleep(1); touch(app.buttons["Pin"].firstMatch); sleep(2)
        app.buttons["library.open"].tap()
        XCTAssertTrue(app.navigationBars["Notes"].waitForExistence(timeout: 5))
        touch(app.buttons["Live pins"].firstMatch)
        let ok = app.alerts.buttons["OK"], pins = app.navigationBars["Live pins"]
        if ok.waitForExistence(timeout: 5) { ok.tap() }
        XCTAssertTrue(pins.waitForExistence(timeout: 5))
        let unpin = app.buttons["Unpin"].firstMatch
        XCTAssertTrue(unpin.waitForExistence(timeout: 5))
        sleep(1); shot("pins")
        if app.buttons["Pin"].firstMatch.exists {
            app.buttons["Pin"].firstMatch.tap()
            if ok.waitForExistence(timeout: 5) { ok.tap() }
            sleep(1)
            XCTAssertTrue(unpin.exists)
        }
        unpin.tap()
        XCTAssertTrue(unpin.waitForNonExistence(timeout: 5))
        pins.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Notes"].waitForExistence(timeout: 5))
    }
    /// Slows the slide down while CI photographs the screen, to show what is on the panel halfway and that a tap slides it.
    @MainActor func testSlideIsPhotographed() throws {
        let (app, _) = launch(["-slowPanels"], typing: "Travel notes\nBring a map")
        let marker = URL(fileURLWithPath: "/tmp/notts-shots/slide.on")
        try Data().write(to: marker)
        defer { try? FileManager.default.removeItem(at: marker) }
        app.buttons["library.open"].tap()
        let library = app.navigationBars["Notes"]
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        sleep(2)
        library.buttons["Done"].tap()
        XCTAssertTrue(library.waitForNonExistence(timeout: 15))
        sleep(2)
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
