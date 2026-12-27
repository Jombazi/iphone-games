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
}
