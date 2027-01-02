import XCTest
import UIKit

final class NottsUITests: XCTestCase {
    @MainActor func testNotesListHasNoHeader() throws {
        let (app, _) = try launchOnServer([
            "Maple.md": "Maple\nCheck the watering schedule",
            "Cedar.md": "Cedar\nPick up a planter",
            ".notts/bookmarks.json": "{\"version\": 1, \"bookmarks\": [\"Maple.md\", \"Cedar.md\"]}"
        ])
        app.buttons["library.open"].tap()
        let search = app.textFields["Search"]

        func check(_ layout: String) {
            XCTAssertTrue(search.waitForExistence(timeout: 5))
            XCTAssertTrue(row(app, "Maple").waitForExistence(timeout: 10))
            XCTAssertFalse(app.navigationBars["Notes"].exists)
            XCTAssertFalse(app.buttons["Edit"].exists)
            XCTAssertFalse(app.buttons["Done"].exists)
            let evidence = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            evidence.name = layout + "-without-header"
            evidence.lifetime = .keepAlways
            add(evidence)
        }

        check("tiles")
        touch(app.buttons["Settings"].firstMatch)
        let notesSettings = app.buttons["settings.Notes list"], layout = app.buttons["settings.layout"].firstMatch
        XCTAssertTrue(notesSettings.waitForExistence(timeout: 5)); notesSettings.tap()
        XCTAssertTrue(layout.waitForExistence(timeout: 5)); layout.tap()
        let bar = app.buttons["Bar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5)); bar.tap()
        app.navigationBars["Notes list"].buttons["Done"].tap()
        XCTAssertTrue(app.buttons["All notes"].waitForNonExistence(timeout: 5))
        check("bar")

        app.buttons["Bookmarks"].tap()
        row(app, "Maple").press(forDuration: 1.2)
        let reorder = app.buttons["Reorder bookmarks"].firstMatch
        XCTAssertTrue(reorder.waitForExistence(timeout: 5)); touch(reorder)
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5)); touch(done)
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(search.exists)

        dismissNotes(app)
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["library.open"].exists)
    }

    /// The folder is at the right of each note, except in the list of one folder.
    @MainActor func testFolderNamesInTheLists() throws {
        let long = "Receipts and warranties of the kitchen appliances"
        let files = [
            "Maple.md": "Maple\nCheck the watering schedule",
            "Home/Networking/Router.md": "Router\nGuest network, DNS settings and the address of the printer upstairs",
            "Home/Lamp.md": "Lamp",
            "\(long)/Oven.md": "Oven\nThe warranty ends in the spring of the year after next",
            "سفر/رحلة.md": "رحلة\nالخروج الساعة 7 صباحا ثم الاتصال بالفندق قبل الوصول",
            ".notts/bookmarks.json": "{\"version\": 1, \"bookmarks\": [\"Home/Networking/Router.md\", \"Maple.md\"]}"
        ]
        let places = ["Maple": "Notes", "Router": "Networking", "Lamp": "Home", "Oven": long, "رحلة": "سفر"]
        for layout in ["tiles", "bar"] {
            for lines in ["1", "0", "3"] {
                let name = "folder-names-\(layout)-\(lines)"
                let (app, _) = try launchOnServer(files, ["-listLayout", layout, "-listPreviewLines", "<integer>\(lines)</integer>"])
                app.buttons["library.open"].tap()
                func check(_ titles: [String]) {
                    for title in titles {
                        XCTAssertTrue(row(app, title).waitForExistence(timeout: 10), "\(name) \(title)")
                        XCTAssertTrue(row(app, title).label.hasSuffix(", Folder " + places[title]!), "\(name) \(row(app, title).label)")
                    }
                }
                check(places.keys.sorted())
                sleep(1); shot(name + "-all")
                let marks = app.buttons["Bookmarks"].firstMatch, home = app.buttons["Home"].firstMatch
                touch(marks)
                XCTAssertTrue(row(app, "Lamp").waitForNonExistence(timeout: 5), name)
                check(["Maple", "Router"])
                sleep(1); shot(name + "-bookmarks")
                if layout == "tiles" { touch(app.buttons["Folders"].firstMatch) } else { touch(marks) }
                check(["Lamp"])
                touch(home)
                XCTAssertTrue(row(app, "Maple").waitForNonExistence(timeout: 5), name)
                XCTAssertTrue(row(app, "Lamp").exists, name)
                XCTAssertFalse(row(app, "Lamp").label.contains("Folder"), name)
                sleep(1); shot(name + "-one-folder")
                app.textFields["Search"].tap()
                app.textFields["Search"].typeText("Router")
                check(["Router"])
                app.terminate()
            }
        }
    }

    @MainActor func testSwipePreservesDraftAndOpensReadableLibrary() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests"]
        app.launch()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText("Travel notes\nBring a map")
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: 0.43)).press(forDuration: 0.03, thenDragTo: editor.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.43)))
        XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout: 5))
        XCTAssertTrue(row(app, "Travel notes").exists)
        dismissNotes(app)
        XCTAssertFalse(app.keyboards.firstMatch.waitForExistence(timeout: 2))
        tapBelowText(editor)
        editor.typeText("!")
        XCTAssertEqual(editor.value as? String, "Travel notes\nBring a map!")
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.43)).press(forDuration: 0.03, thenDragTo: editor.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.43)))
        XCTAssertFalse(app.textFields["Search"].exists)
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
        let library = app.textFields["Search"]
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
        XCTAssertTrue(library.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.waitForExistence(timeout: 2))
        tapBelowText(editor)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
    }
    /// Leaves the app for the Home Screen and comes back.
    @MainActor private func reopen(_ app: XCUIApplication) {
        XCUIDevice.shared.press(.home)
        sleep(1) // Let the app receive the real background transition before reopening it.
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
    }
    /// Before "New note after" has passed, the list is still there and has no keyboard.
    @MainActor func testNotesListDoesNotShowEditorKeyboardAfterResume() {
        let (app, editor) = launch(typing: "Keyboard check")
        let notes = app.textFields["Search"], keyboard = app.keyboards.firstMatch
        app.buttons["library.open"].tap()
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertTrue(row(app, "Keyboard check").waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        reopen(app)
        XCTAssertFalse(keyboard.waitForExistence(timeout: 2))
        XCTAssertTrue(notes.exists)
        shot("notes-resumed-without-keyboard")
        row(app, "Keyboard check").tap()
        XCTAssertTrue(notes.waitForNonExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "Keyboard check")
        XCTAssertFalse(keyboard.waitForExistence(timeout: 2))
    }
    /// Once "New note after" has passed, the app opens on a new note, also when it was left in the list.
    @MainActor func testReopeningFromTheNotesListStartsANewNote() {
        let (app, editor) = launch(["-nottsImmediateIdle"], typing: "Idle check")
        let notes = app.textFields["Search"], keyboard = app.keyboards.firstMatch
        app.buttons["library.open"].tap()
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertTrue(row(app, "Idle check").waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        reopen(app)
        XCTAssertTrue(notes.waitForNonExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String ?? "", "")
        shot("notes-reopened-on-a-new-note")
        editor.typeText("Second")
        XCTAssertEqual(editor.value as? String, "Second")
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Idle check").waitForExistence(timeout: 5))
        XCTAssertTrue(row(app, "Second").waitForExistence(timeout: 5))
    }
    @MainActor func testNotesListRenameKeepsItsOwnKeyboard() {
        let (app, _) = launch(typing: "Rename check")
        let notes = app.textFields["Search"], keyboard = app.keyboards.firstMatch
        app.buttons["library.open"].tap()
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        let note = row(app, "Rename check")
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        note.press(forDuration: 1.2)
        let fileName = app.buttons["File name"].firstMatch
        XCTAssertTrue(fileName.waitForExistence(timeout: 5))
        touch(fileName)
        let rename = app.alerts["File name"], field = rename.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        shot("notes-rename-with-keyboard")
        rename.buttons["Cancel"].tap()
        XCTAssertTrue(rename.waitForNonExistence(timeout: 5))
        XCTAssertTrue(note.exists)
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        XCTAssertFalse(keyboard.waitForExistence(timeout: 2))
        shot("notes-rename-dismissed")
    }
    /// Writes to the Mac's /tmp so CI can upload what the simulator actually drew.
    @MainActor private func shot(_ name: String) {
        let folder = URL(fileURLWithPath: "/tmp/notts-shots", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let screenshot = XCUIScreen.main.screenshot()
        try? screenshot.pngRepresentation.write(to: folder.appendingPathComponent(name + ".png"))
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name; attachment.lifetime = .keepAlways
        add(attachment)
    }
    @MainActor func testFormattingScreens() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests"]
        app.launch()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.typeText("# Plan for **today**\nPlain **bold** and *italic* and snake_case_name\n> A quote\n\n- First\nSecond\n\n1. One\nTwo\n\n`code` ~~gone~~ ***both***\nEnd")
        // On screen there is only text; the file still gets Markdown.
        XCTAssertEqual(editor.value as? String, "\(drawn)Plan for today\nPlain bold and italic and snake_case_name\n\(drawn)A quote\n\(drawn)First\n\(drawn)Second\n1. One\n2. Two\ncode gone both\nEnd")
        sleep(1); shot("formatting")
        XCTAssertEqual(markdown(app, editor), "# Plan for **today**\nPlain **bold** and *italic* and snake_case_name\n> A quote\n- First\n- Second\n1. One\n2. Two\n`code` ~~gone~~ ***both***\nEnd")
    }
    /// The Format buttons format the words: no symbols appear and nothing fails.
    @MainActor func testFormatButtonsFormatTheSelection() throws {
        let (app, editor) = launch(typing: "milk")
        func pick(_ name: String) {
            touch(app.buttons["Format"].firstMatch)
            XCTAssertTrue(app.buttons[name].firstMatch.waitForExistence(timeout: 5))
            sleep(1); touch(app.buttons[name].firstMatch); sleep(1)
            XCTAssertFalse(app.alerts.firstMatch.exists)
            XCTAssertEqual(editor.value as? String, "milk")
        }
        let bar = app.navigationBars.firstMatch.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 38, dy: bar.maxY + 24)).doubleTap(); sleep(1)
        XCTAssertFalse(app.buttons["Bold"].exists)
        pick("Bold")
        pick("Italic")
        pick("Strikethrough")
        shot("format-buttons")
        pick("Italic")
        let result = markdown(app, editor)
        XCTAssertTrue(["**~~milk~~**", "~~**milk**~~"].contains(result), result)
        XCTAssertEqual(editor.value as? String, "milk")
    }
    /// A box, bullet or other drawn thing, as the text view reports it.
    private let drawn = "\u{FFFC}"
    /// What the note's file contains, read through the Source view.
    @MainActor private func markdown(_ app: XCUIApplication, _ editor: XCUIElement) -> String {
        func pick(_ name: String) {
            touch(app.buttons["More"].firstMatch)
            XCTAssertTrue(app.buttons[name].firstMatch.waitForExistence(timeout: 5))
            sleep(1); touch(app.buttons[name].firstMatch); sleep(1)
        }
        pick("Source")
        let value = editor.value as? String ?? ""
        pick("Live Preview")
        return value
    }
    /// Row labels also carry the date and preview.
    @MainActor private func rows(_ app: XCUIApplication, _ title: String) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title + ","))
    }
    @MainActor private func row(_ app: XCUIApplication, _ title: String) -> XCUIElement { rows(app, title).firstMatch }
    /// The empty space under a short note, where a tap must put the caret after the last word.
    @MainActor private func tapBelowText(_ editor: XCUIElement) { editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap() }
    /// A real touch at the button's position: XCTest calls some toolbar items "not hittable" and refuses element taps.
    @MainActor private func touch(_ element: XCUIElement) { element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }

    @MainActor private func backToSettings(_ app: XCUIApplication, from page: String, line: UInt = #line) {
        // iOS 27.1 can put Back in a floating toolbar, outside the navigation bar.
        let toolbarBack = app.descendants(matching: .any).matching(identifier: "BackButton").firstMatch
        let navigationBack = app.navigationBars[page].buttons.matching(NSPredicate(format: "label != %@", "Done")).firstMatch
        let back = toolbarBack.exists && !toolbarBack.frame.isEmpty ? toolbarBack : navigationBack
        guard back.exists && !back.frame.isEmpty else { return XCTFail("No Back control on \(page)", line: line) }
        touch(back)
        XCTAssertTrue(app.buttons["settings.Editor"].waitForExistence(timeout: 5), page, line: line)
    }
    @MainActor private func dismissNotes(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.975, dy: 0.5)).tap()
    }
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
    /// Every page of Settings opens, holds its controls and leads back; the note is untouched afterwards.
    @MainActor func testSettingsFromLibrary() throws {
        let (app, editor) = launch(typing: "Travel notes\nBring a map")
        app.buttons["library.open"].tap()
        let library = app.textFields["Search"]
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertFalse(app.buttons["Live pins"].isEnabled)
        touch(app.buttons["Settings"].firstMatch)
        let settings = app.navigationBars["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        sleep(1); shot("settings")
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        func page(_ name: String, _ controls: [XCUIElement]) {
            app.buttons["settings." + name].tap()
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 5), name)
            sleep(1); shot("settings-" + name)
            for control in controls {
                for _ in 0..<5 where !control.exists { app.swipeUp() }
                XCTAssertTrue(control.exists, name + ": " + control.description)
            }
            backToSettings(app, from: name)
            XCTAssertTrue(settings.waitForExistence(timeout: 5), name)
        }
        page("Vault", [app.textFields["Address"], app.switches["Pull down to sync"], app.switches["Use mobile data"], app.buttons["Sync now"]])
        page("Editor", [app.sliders["Text size"], app.switches["Pictures"], app.switches["Strike through completed items"], app.switches["Keep screen on"]])
        page("Typing", [app.switches["Auto-correction"], app.switches["Predictive text"], app.switches["Hide keyboard when scrolling"]])
        page("Keyboard bar", [app.buttons["Add Italic"], app.buttons["Add Hide keyboard"]])
        page("New notes", [app.switches["Keyboard on new notes"]])
        page("Notes list", [app.switches["Bookmarks at the top"], app.switches["Reverse order"], app.switches["Confirm before deleting"]])
        page("Live card", [app.buttons["Larger text"], app.segmentedControls.buttons["Center"]])
        XCTAssertFalse(app.staticTexts["Theme"].exists)
        let version = app.staticTexts["settings.version"]
        for _ in 0..<3 where !version.isHittable { app.swipeUp() }
        XCTAssertTrue(version.isHittable)
        XCTAssertNotNil(version.label.range(of: #"^Version [0-9]+\.[0-9]+(\.[0-9]+)?$"#, options: .regularExpression))
        XCTAssertFalse(app.buttons["Reset settings"].exists)
        shot("settings-version")
        settings.buttons["Done"].tap()
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        dismissNotes(app)
        XCTAssertFalse(app.keyboards.firstMatch.waitForExistence(timeout: 2))
        tapBelowText(editor)
        editor.typeText("!")
        XCTAssertEqual(editor.value as? String, "Travel notes\nBring a map!")
    }
    /// Choices reach the editor at once and survive reopening Settings.
    @MainActor func testSettingsTakeEffect() throws {
        let (app, editor) = launch(typing: "Travel notes\nBring a map")
        func settings() {
            app.buttons["library.open"].tap()
            XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout: 5))
            sleep(1); touch(app.buttons["Settings"].firstMatch)
            XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        }
        func type() {
            XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout: 5))
            dismissNotes(app)
            XCTAssertTrue(app.textFields["Search"].waitForNonExistence(timeout: 5))
            tapBelowText(editor)
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        }
        let italic = app.buttons["notts.editor.italic"]
        XCTAssertFalse(italic.exists)
        settings()
        app.buttons["settings.Keyboard bar"].tap()
        // Top to bottom: on a short screen the last ones are only there after scrolling.
        for name in ["Add Italic", "Add Quote", "Add Hide keyboard"] {
            for _ in 0..<3 where !(app.buttons[name].waitForExistence(timeout: 2) && app.buttons[name].isHittable) { app.swipeUp() }
            XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 5))
            app.buttons[name].tap()
            XCTAssertTrue(app.buttons[name].waitForNonExistence(timeout: 5), name)
        }
        backToSettings(app, from: "Keyboard bar")
        app.buttons["settings.Editor"].tap()
        XCTAssertTrue(app.sliders["Text size"].waitForExistence(timeout: 5))
        app.sliders["Text size"].adjust(toNormalizedSliderPosition: 0.7)
        sleep(1); shot("settings-larger-text")
        app.navigationBars["Editor"].buttons["Done"].tap()
        type()
        XCTAssertTrue(italic.exists)
        sleep(1); shot("larger-text-and-bar")
        touch(app.buttons["notts.editor.hide"])
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        settings()
        app.navigationBars["Settings"].buttons["Done"].tap()
        type()
        XCTAssertTrue(italic.exists)
        XCTAssertEqual(editor.value as? String, "Travel notes\nBring a map")
    }
    /// Notes from Obsidian and Joplin: the title is the first line, and no Markdown or properties show anywhere.
    @MainActor func testNotesFromElsewhereHaveTheirTitleAsFirstLine() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests", "-nottsSamples"]
        app.launch()
        let editor = app.textViews.firstMatch, library = app.textFields["Search"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        func open(_ title: String) {
            app.buttons["library.open"].tap()
            XCTAssertTrue(row(app, title).waitForExistence(timeout: 8), title)
            sleep(1); shot("samples-" + title)
            row(app, title).tap()
            XCTAssertTrue(library.waitForNonExistence(timeout: 5))
        }
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Router").waitForExistence(timeout: 8))
        let label = row(app, "Router").label
        XCTAssertTrue(label.contains("Hallway shelf Old password"), label)
        sleep(1); row(app, "Router").tap()
        XCTAssertTrue(library.waitForNonExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "Router\nHallway shelf\n\(drawn)Old password")
        sleep(1); shot("title-from-file-name")
        XCTAssertEqual(markdown(app, editor), "Router\nHallway **shelf**\n- [ ] ~~Old~~ password")
        // A longer title is typed right on the first line.
        let bar = app.navigationBars.firstMatch.frame
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: bar.maxX - 30, dy: bar.maxY + 28)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText("s"); sleep(1)
        XCTAssertEqual(editor.value as? String, "Routers\nHallway shelf\n\(drawn)Old password")
        shot("title-edited")
        open("Door"); sleep(2)
        XCTAssertEqual(editor.value as? String, "Door\n\(drawn)\nFront door")
        shot("picture")
        open("Empty")
        XCTAssertEqual(editor.value as? String, "Empty")
        open("Routers")
        XCTAssertEqual(editor.value as? String, "Routers\nHallway shelf\n\(drawn)Old password")
    }
    /// An opened file always has a way out, from the note and from its list of attachments.
    @MainActor func testOpenedPDFCloses() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests", "-nottsSamples"]
        app.launch()
        let editor = app.textViews.firstMatch, library = app.textFields["Search"], file = app.navigationBars["Manual.pdf"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Heating").waitForExistence(timeout: 8))
        sleep(1); row(app, "Heating").tap()
        XCTAssertTrue(library.waitForNonExistence(timeout: 5)); sleep(1)
        // The file is on the second line, under the title.
        let bar = app.navigationBars.firstMatch.frame
        for y in [66, 78, 54] as [CGFloat] where !file.exists {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 60, dy: bar.maxY + y)).tap()
            _ = file.waitForExistence(timeout: 4)
        }
        XCTAssertTrue(file.exists)
        sleep(2); shot("pdf")
        // Still there after scrolling through the pages.
        app.swipeUp(); sleep(1); shot("pdf-scrolled")
        // The share menu opens for the file, and closing it leads back to the file.
        XCTAssertTrue(file.buttons["Share"].isHittable)
        file.buttons["Share"].tap()
        let menu = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'ActivityListView' OR label == 'Save to Files'")).firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        sleep(2); shot("pdf-share")
        let close = app.buttons.matching(NSPredicate(format: "identifier == 'header.closeButton' OR label == 'Close'")).firstMatch
        if close.exists { close.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap() }
        XCTAssertTrue(menu.waitForNonExistence(timeout: 5)); sleep(1)
        XCTAssertTrue(file.buttons["Done"].isHittable)
        file.buttons["Done"].tap()
        XCTAssertTrue(file.waitForNonExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "Heating\n\(drawn)\nBoiler")

        touch(app.buttons["More"].firstMatch)
        XCTAssertTrue(app.buttons["Attachments"].firstMatch.waitForExistence(timeout: 5))
        sleep(1); touch(app.buttons["Attachments"].firstMatch)
        let list = app.navigationBars["Attachments"]
        XCTAssertTrue(list.waitForExistence(timeout: 5)); sleep(1)
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Manual.pdf'")).firstMatch.tap()
        XCTAssertTrue(file.waitForExistence(timeout: 5)); sleep(1)
        file.buttons["Done"].tap()
        XCTAssertTrue(file.waitForNonExistence(timeout: 5))
        XCTAssertTrue(list.exists)
    }
    /// While reading, a tap on inline code copies its words. While typing, the same tap only places the caret.
    @MainActor func testTapOnInlineCodeCopiesIt() throws {
        let (app, editor) = launch(typing: "Router\n`abc 12345`\nEnd")
        let shown = "Router\nabc 12345\nEnd", copied = app.staticTexts["Copied"]
        XCTAssertEqual(editor.value as? String, shown)
        let bar = app.navigationBars.firstMatch.frame
        let code = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 60, dy: bar.maxY + 58))
        code.tap()
        XCTAssertFalse(copied.waitForExistence(timeout: 1))
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        app.buttons["library.open"].tap()
        let library = app.textFields["Search"]
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        sleep(1); dismissNotes(app)
        XCTAssertTrue(library.waitForNonExistence(timeout: 5)); sleep(1)
        code.tap()
        XCTAssertTrue(copied.waitForExistence(timeout: 2))
        shot("code-copied")
        XCTAssertTrue(copied.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        XCTAssertEqual(editor.value as? String, shown)
        // The clipboard holds the words without backticks.
        tapBelowText(editor)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        sleep(1); touch(app.buttons["Paste"].firstMatch); sleep(1)
        XCTAssertEqual(markdown(app, editor), "Router\n`abc 12345`\nEndabc 12345")
    }
    /// The copy button at the end of the line works while typing and while reading, and never touches the note or the keyboard.
    @MainActor func testCopyButtonAtTheEndOfTheLine() throws {
        let (app, editor) = launch(typing: "Router\n`abc 12345`\nEnd")
        let shown = "Router\nabc 12345\nEnd", copied = app.staticTexts["Copied"], bar = app.navigationBars.firstMatch.frame
        let button = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: bar.maxX - 35, dy: bar.maxY + 58))
        sleep(1); button.tap()
        XCTAssertTrue(copied.waitForExistence(timeout: 2))
        shot("copy-button-typing")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        XCTAssertEqual(editor.value as? String, shown)
        // The caret is still where it was.
        touch(app.buttons["Paste"].firstMatch); sleep(1)
        XCTAssertEqual(markdown(app, editor), "Router\n`abc 12345`\nEndabc 12345")
        app.buttons["library.open"].tap()
        let library = app.textFields["Search"]
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        sleep(1); dismissNotes(app)
        XCTAssertTrue(library.waitForNonExistence(timeout: 5)); sleep(1)
        XCTAssertFalse(copied.exists)
        button.tap()
        XCTAssertTrue(copied.waitForExistence(timeout: 2))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }
    /// A block is copied whole, and a line with two pieces of code asks which one.
    @MainActor func testCopyButtonsOnBlocksAndSharedLines() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests", "-nottsCode"]
        app.launch()
        let editor = app.textViews.firstMatch, library = app.textFields["Search"], note = row(app, "Commands"), copied = app.staticTexts["Copied"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        app.buttons["library.open"].tap()
        XCTAssertTrue(note.waitForExistence(timeout: 8))
        sleep(1); note.tap()
        XCTAssertTrue(library.waitForNonExistence(timeout: 5)); sleep(1); shot("copy-buttons")
        let bar = app.navigationBars.firstMatch.frame, corner = app.coordinate(withNormalizedOffset: .zero)
        corner.withOffset(CGVector(dx: bar.maxX - 35, dy: bar.maxY + 58)).tap()
        XCTAssertTrue(copied.waitForExistence(timeout: 2))
        tapBelowText(editor)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        sleep(1); touch(app.buttons["Paste"].firstMatch); sleep(1)
        corner.withOffset(CGVector(dx: bar.maxX - 35, dy: bar.maxY + 103)).tap()
        let push = app.buttons["git push"].firstMatch
        XCTAssertTrue(push.waitForExistence(timeout: 5))
        sleep(1); shot("copy-choices"); touch(push); sleep(1)
        touch(app.buttons["Paste"].firstMatch); sleep(1)
        let text = markdown(app, editor)
        XCTAssertTrue(text.hasPrefix("Commands\n```sh\nls -la\ncd /opt\n```\nUse `git pull` then `git push`\n"), text)
        XCTAssertTrue(text.hasSuffix("\nEndls -la\ncd /optgit push"), text)
    }
    /// Starts the app on a server that is a folder on the Mac. Its interval is 15 minutes, so only the app's own triggers sync in time.
    @MainActor private func launchOnServer(_ files: [String: String], _ arguments: [String] = [], pull: Bool = true, hold: Bool = false) throws -> (XCUIApplication, URL) {
        let server = URL(fileURLWithPath: "/tmp/notts-server-" + UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: server) }
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        for (path, text) in files {
            let file = server.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests"] + arguments
        app.launchEnvironment = ["NOTTS_SERVER": server.path, "NOTTS_PULL": pull ? "YES" : "NO", "NOTTS_HOLD": hold ? "YES" : "NO"]
        app.launch()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 8))
        return (app, server)
    }
    private func files(_ server: URL) -> [String: String] {
        var found: [String: String] = [:]
        for case let path as String in FileManager.default.enumerator(atPath: server.path) ?? FileManager.DirectoryEnumerator() {
            if let data = try? Data(contentsOf: server.appendingPathComponent(path)) { found[path] = String(decoding: data, as: UTF8.self) }
        }
        return found
    }
    private func waitForFiles(_ server: URL, _ wanted: [String: String], line: UInt = #line) {
        let end = Date().addingTimeInterval(20)
        while files(server) != wanted, Date() < end { usleep(200_000) }
        XCTAssertEqual(files(server), wanted, line: line)
    }
    @MainActor private func pullDown(_ app: XCUIApplication) {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.45)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.95)))
    }
    /// Deleting, moving and renaming reach the server without waiting for the interval, and pulling down fetches.
    @MainActor func testChangesInTheListSync() throws {
        let (app, server) = try launchOnServer(["Milk.md": "Milk", "Old.md": "Old", "Work/Budget.md": "Budget"])
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Old").waitForExistence(timeout: 15))
        try Data("Fresh".utf8).write(to: server.appendingPathComponent("Fresh.md"))
        XCTAssertFalse(row(app, "Fresh").waitForExistence(timeout: 5))
        pullDown(app)
        XCTAssertTrue(row(app, "Fresh").waitForExistence(timeout: 15))
        sleep(1); shot("pulled")
        func pick(_ note: String, _ action: String) {
            row(app, note).press(forDuration: 1.2)
            XCTAssertTrue(app.buttons[action].firstMatch.waitForExistence(timeout: 5))
            sleep(1); touch(app.buttons[action].firstMatch)
        }
        pick("Old", "Delete")
        XCTAssertTrue(app.alerts["Delete note?"].waitForExistence(timeout: 5))
        app.alerts["Delete note?"].buttons["Delete"].tap()
        waitForFiles(server, ["Milk.md": "Milk", "Fresh.md": "Fresh", "Work/Budget.md": "Budget"])
        pick("Milk", "Move")
        XCTAssertTrue(app.buttons["folder.Work"].waitForExistence(timeout: 5))
        sleep(1); touch(app.buttons["folder.Work"])
        waitForFiles(server, ["Work/Milk.md": "Milk", "Fresh.md": "Fresh", "Work/Budget.md": "Budget"])
        pick("Fresh", "File name")
        let name = app.alerts["File name"].textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        sleep(1); name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "Bread.md")
        app.alerts["File name"].buttons["Save"].tap()
        waitForFiles(server, ["Work/Milk.md": "Milk", "Bread.md": "Fresh", "Work/Budget.md": "Budget"])
        XCTAssertFalse(app.alerts["Error"].exists)
    }
    /// The first bookmark starts the list that the Windows app shares.
    @MainActor func testFirstBookmarkStartsTheSharedList() throws {
        let (app, server) = try launchOnServer(["Milk.md": "Milk", "Old.md": "Old"])
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Milk").waitForExistence(timeout: 15))
        row(app, "Milk").press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Add bookmark"].firstMatch.waitForExistence(timeout: 5))
        sleep(1); touch(app.buttons["Add bookmark"].firstMatch)
        waitForFiles(server, ["Milk.md": "Milk", "Old.md": "Old", ".notts/bookmarks.json": "{\n  \"bookmarks\" : [\n    \"Milk.md\"\n  ],\n  \"version\" : 1\n}"])
        sleep(1); shot("bookmark-first")
        XCTAssertFalse(app.alerts["Error"].exists)
    }
    /// Bookmarks go both ways between this app and the Windows app.
    @MainActor func testBookmarksAreSharedWithWindows() throws {
        let path = ".notts/bookmarks.json", trip = "Work/رحلة.md", door = "_attachments/Door.png"
        func list(_ paths: [String]) throws -> Data { try JSONSerialization.data(withJSONObject: ["version": 1, "bookmarks": paths]) }
        let (app, server) = try launchOnServer(["Milk.md": "Milk", "Old.md": "Old", trip: "رحلة", door: "no picture", path: String(decoding: list(["Milk.md", door, trip]), as: UTF8.self)])
        let shared = server.appendingPathComponent(path)
        func bookmarks() -> [String]? {
            guard let data = try? Data(contentsOf: shared), let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any], all["version"] as? Int == 1 else { return nil }
            return all["bookmarks"] as? [String]
        }
        func wait(_ wanted: [String], line: UInt = #line) {
            let end = Date().addingTimeInterval(20)
            while bookmarks() != wanted, Date() < end { usleep(200_000) }
            XCTAssertEqual(bookmarks(), wanted, line: line)
        }
        func windowsSets(_ paths: [String]) throws { try list(paths).write(to: shared) }
        func waitForRows(_ note: String, _ count: Int, line: UInt = #line) {
            let end = Date().addingTimeInterval(15)
            while rows(app, note).count != count, Date() < end { usleep(200_000) }
            XCTAssertEqual(rows(app, note).count, count, note, line: line)
        }
        func pick(_ note: String, _ action: String) {
            row(app, note).press(forDuration: 1.2)
            XCTAssertTrue(app.buttons[action].firstMatch.waitForExistence(timeout: 5), action)
            sleep(1); touch(app.buttons[action].firstMatch); sleep(1)
        }
        app.buttons["library.open"].tap()
        XCTAssertTrue(app.buttons["Bookmarks"].waitForExistence(timeout: 15))
        waitForRows("Milk", 1); waitForRows("رحلة", 1); waitForRows("Old", 1)
        sleep(1); app.buttons["Bookmarks"].tap()
        waitForRows("Old", 0); waitForRows("Milk", 1); waitForRows("رحلة", 1)
        sleep(1); shot("bookmarks-from-windows")
        // Added here. The picture stays in the list although it is no note.
        app.buttons["Folders"].tap(); waitForRows("Old", 1); sleep(1)
        pick("Old", "Add bookmark")
        wait(["Milk.md", door, trip, "Old.md"])
        app.buttons["Bookmarks"].tap(); waitForRows("Old", 1); sleep(1)
        // A renamed note keeps its bookmark, a deleted one loses it.
        pick("Old", "File name")
        let name = app.alerts["File name"].textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        sleep(1); name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "Bread.md")
        app.alerts["File name"].buttons["Save"].tap()
        wait(["Milk.md", door, trip, "Bread.md"])
        // Sorted here through the bookmarked row's menu.
        pick("Bread", "Reorder bookmarks"); shot("bookmarks-edit")
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        // The panel leaves the right edge of the screen free; the grips are inside it.
        func grip(_ note: String, _ dy: CGFloat) -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.width - 62, dy: row(app, note).frame.midY + dy))
        }
        grip("Bread", 0).press(forDuration: 0.8, thenDragTo: grip("Milk", -12))
        sleep(1); touch(done)
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.textFields["Search"].exists)
        wait(["Bread.md", door, "Milk.md", trip])
        pick("Milk", "Delete")
        XCTAssertTrue(app.alerts["Delete note?"].waitForExistence(timeout: 5))
        app.alerts["Delete note?"].buttons["Delete"].tap()
        wait(["Bread.md", door, trip])
        // Changed on Windows: another order, then one less.
        try windowsSets([trip, door, "Bread.md"])
        pullDown(app)
        let end = Date().addingTimeInterval(15)
        while row(app, "رحلة").frame.minY > row(app, "Bread").frame.minY, Date() < end { usleep(200_000) }
        XCTAssertLessThan(row(app, "رحلة").frame.minY, row(app, "Bread").frame.minY)
        try windowsSets([door, "Bread.md"])
        sleep(1); pullDown(app)
        waitForRows("رحلة", 0); waitForRows("Bread", 1)
        XCTAssertEqual(bookmarks(), [door, "Bread.md"])
        pick("Bread", "Remove bookmark")
        wait([door])
        waitForRows("Bread", 0)
        XCTAssertTrue(app.staticTexts["No notes"].waitForExistence(timeout: 5))
        app.buttons["Folders"].tap(); waitForRows("Bread", 1); waitForRows("رحلة", 1)
        XCTAssertFalse(app.alerts["Error"].exists)
    }
    /// Holding a folder renames, moves and deletes it with everything in it.
    @MainActor func testFolderMenu() throws {
        let (app, server) = try launchOnServer(["Milk.md": "Milk", "Work/Budget.md": "Budget", "Work/رحلة.md": "رحلة", "Work/_attachments/Door.png": "no picture", "Home/Plan.md": "Plan"])
        // The bookmark goes along with its folder, on the server too.
        func marked(_ list: String) -> String { "{\n  \"bookmarks\" : [\n\(list)\n  ],\n  \"version\" : 1\n}" }
        func hold(_ folder: String, _ action: String) {
            XCTAssertTrue(app.buttons[folder].firstMatch.waitForExistence(timeout: 10), folder)
            app.buttons[folder].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
            XCTAssertTrue(app.buttons[action].firstMatch.waitForExistence(timeout: 5), action)
            sleep(1); if action == "Rename" { shot("folder-menu") }
            touch(app.buttons[action].firstMatch); sleep(1)
        }
        func rename(_ folder: String, _ new: String) {
            hold(folder, "Rename")
            let name = app.alerts["Folder name"].textFields.firstMatch
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            XCTAssertEqual(name.value as? String, folder)
            sleep(1); name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + new)
            app.alerts["Folder name"].buttons["Save"].tap()
        }
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Budget").waitForExistence(timeout: 15))
        row(app, "Budget").press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Add bookmark"].firstMatch.waitForExistence(timeout: 5))
        sleep(1); touch(app.buttons["Add bookmark"].firstMatch); sleep(1)
        // A tap shows only that folder's notes, another one all of them.
        touch(app.buttons["Home"].firstMatch)
        XCTAssertTrue(row(app, "Budget").waitForNonExistence(timeout: 5))
        XCTAssertTrue(row(app, "Plan").exists)
        touch(app.buttons["Home"].firstMatch)
        XCTAssertTrue(row(app, "Budget").waitForExistence(timeout: 5))
        rename("Work", "Projects")
        var wanted = ["Milk.md": "Milk", "Projects/Budget.md": "Budget", "Projects/رحلة.md": "رحلة", "Projects/_attachments/Door.png": "no picture", "Home/Plan.md": "Plan", ".notts/bookmarks.json": marked("    \"Projects/Budget.md\"")]
        waitForFiles(server, wanted)
        XCTAssertTrue(app.buttons["Projects"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Work"].exists)
        XCTAssertEqual(rows(app, "Budget").count, 1)
        // The name of another folder is refused.
        rename("Projects", "Home")
        XCTAssertTrue(app.alerts["Error"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.alerts["Error"].staticTexts["A folder with this name already exists there."].exists)
        app.alerts["Error"].buttons["OK"].tap()
        waitForFiles(server, wanted)
        hold("Projects", "Move")
        XCTAssertTrue(app.buttons["folder.Home"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["folder.Projects"].exists)
        sleep(1); shot("folder-move"); touch(app.buttons["folder.Home"])
        wanted = ["Milk.md": "Milk", "Home/Projects/Budget.md": "Budget", "Home/Projects/رحلة.md": "رحلة", "Home/Projects/_attachments/Door.png": "no picture", "Home/Plan.md": "Plan", ".notts/bookmarks.json": marked("    \"Home/Projects/Budget.md\"")]
        waitForFiles(server, wanted)
        XCTAssertTrue(app.buttons["Home/Projects"].waitForExistence(timeout: 10))
        XCTAssertEqual(rows(app, "Budget").count, 1)
        let question = app.alerts["Delete folder?"]
        hold("Home", "Delete")
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        XCTAssertTrue(question.staticTexts["Home\n3 notes, 1 other file"].exists)
        shot("folder-delete"); question.buttons["Cancel"].tap()
        sleep(3); waitForFiles(server, wanted)
        hold("Home", "Delete")
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        question.buttons["Delete"].tap()
        waitForFiles(server, ["Milk.md": "Milk", ".notts/bookmarks.json": marked("")])
        XCTAssertFalse(FileManager.default.fileExists(atPath: server.appendingPathComponent("Home").path))
        XCTAssertTrue(row(app, "Budget").waitForNonExistence(timeout: 10))
        XCTAssertTrue(row(app, "Milk").exists)
        XCTAssertFalse(app.alerts["Error"].exists)
    }
    /// With the setting off, pulling the list does nothing.
    @MainActor func testPullDownCanBeTurnedOff() throws {
        let (app, server) = try launchOnServer(["Milk.md": "Milk"], pull: false)
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Milk").waitForExistence(timeout: 15))
        try Data("Fresh".utf8).write(to: server.appendingPathComponent("Fresh.md"))
        pullDown(app)
        XCTAssertFalse(row(app, "Fresh").waitForExistence(timeout: 6))
    }
    /// What is unsent is uploaded when the app is closed. The server takes no uploads before that, so nothing else can send it.
    @MainActor func testLeavingUploadsTheLastEdit() throws {
        let (app, server) = try launchOnServer(["Milk.md": "Milk"], hold: true)
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Milk").waitForExistence(timeout: 15))
        sleep(1); row(app, "Milk").tap()
        XCTAssertTrue(app.textFields["Search"].waitForNonExistence(timeout: 5))
        let editor = app.textViews.firstMatch
        tapBelowText(editor)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText(" and bread")
        // The sync after typing has come and failed by then.
        sleep(6)
        XCTAssertEqual(files(server), ["Milk.md": "Milk"])
        XCUIDevice.shared.press(.home)
        waitForFiles(server, ["Milk.md": "Milk and bread"])
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertEqual(editor.value as? String, "Milk and bread")
        // A new note closed right after its last word.
        sleep(1); touch(app.navigationBars.firstMatch.buttons["New note"]); sleep(1)
        editor.typeText("Eggs")
        XCUIDevice.shared.press(.home)
        waitForFiles(server, ["Milk.md": "Milk and bread", "Eggs.md": "Eggs"])
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
        XCTAssertFalse(app.alerts["Error"].exists)
    }
    /// Going on in a note that was just uploaded is no conflict with the app's own upload.
    @MainActor func testEditingAfterAnUploadMakesNoConflict() throws {
        let (app, server) = try launchOnServer(["Milk.md": "Milk"])
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Milk").waitForExistence(timeout: 15))
        sleep(1); row(app, "Milk").tap()
        XCTAssertTrue(app.textFields["Search"].waitForNonExistence(timeout: 5))
        let editor = app.textViews.firstMatch
        tapBelowText(editor)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        var text = "Milk"
        for more in [" and bread", " and eggs", " and tea"] {
            editor.typeText(more); text += more
            waitForFiles(server, ["Milk.md": text])
        }
        // The sync after the last upload changes nothing either.
        sleep(5)
        XCTAssertEqual(files(server), ["Milk.md": text])
        XCTAssertEqual(editor.value as? String, text)
        XCTAssertFalse(app.alerts["Error"].exists)
    }
    /// Return after the title goes on in ordinary text, and joining the lines makes it title again.
    @MainActor func testTitleLineWhileTyping() throws {
        let (app, editor) = launch(typing: "Weekend")
        editor.typeText("\nPack bags\nCall hotel")
        sleep(1); shot("title")
        editor.typeText("\n- [ ] Passport\nCharger")
        XCTAssertEqual(editor.value as? String, "Weekend\nPack bags\nCall hotel\n\(drawn)Passport\n\(drawn)Charger")
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Weekend").waitForExistence(timeout: 5))
        XCTAssertTrue(row(app, "Weekend").label.contains("Pack bags Call hotel Passport Charger"), row(app, "Weekend").label)
    }
    /// Swiping Settings away must keep what was typed, like Done.
    @MainActor func testSwipingSettingsAwaySavesTheAddress() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demoSettings"]
        app.launch()
        let settings = app.navigationBars["Settings"], vault = app.navigationBars["Vault"], address = app.textFields["Address"]
        func open() {
            XCTAssertTrue(settings.waitForExistence(timeout: 8))
            app.buttons["settings.Vault"].tap()
            XCTAssertTrue(address.waitForExistence(timeout: 8))
        }
        open()
        address.tap(); address.typeText("notes.invalid")
        vault.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        XCTAssertTrue(vault.waitForNonExistence(timeout: 5))
        app.terminate(); app.launch()
        open()
        XCTAssertTrue((address.value as? String ?? "").contains("notes.invalid"))
    }
    /// The menu holds only this note's actions. Cancelling File name gives the keyboard back; Delete asks first.
    @MainActor func testNoteMenu() throws {
        let (app, editor) = launch(typing: "Travel notes\nBring a map")
        touch(app.buttons["More"].firstMatch)
        XCTAssertTrue(app.buttons["File name"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Settings"].exists)
        sleep(1); shot("menu")
        touch(app.buttons["File name"].firstMatch)
        XCTAssertTrue(app.alerts["File name"].waitForExistence(timeout: 5))
        app.alerts["File name"].buttons["Cancel"].tap()
        XCTAssertTrue(app.alerts["File name"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("!")
        XCTAssertEqual(editor.value as? String, "Travel notes\nBring a map!")
        touch(app.buttons["More"].firstMatch)
        XCTAssertTrue(app.buttons["Add bookmark"].firstMatch.waitForExistence(timeout: 5))
        sleep(1); touch(app.buttons["Add bookmark"].firstMatch); sleep(1)
        app.buttons["library.open"].tap()
        XCTAssertTrue(app.buttons["Bookmarks"].waitForExistence(timeout: 5))
        // Under Bookmarks and still in the whole list.
        XCTAssertEqual(rows(app, "Travel notes").count, 1)
        sleep(1); app.buttons["Bookmarks"].tap(); sleep(1)
        XCTAssertEqual(rows(app, "Travel notes").count, 1)
        sleep(1); shot("bookmark")
        dismissNotes(app)
        XCTAssertTrue(app.textFields["Search"].waitForNonExistence(timeout: 5))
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
        XCTAssertEqual(editor.value as? String, "\(drawn)Milk")
        touch(app.navigationBars.firstMatch.buttons["New note"]); sleep(1)
        XCTAssertEqual(editor.value as? String ?? "", "")
        editor.typeText("Router\nHallway")
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Router").waitForExistence(timeout: 5))
        XCTAssertTrue(row(app, "Milk").exists)
        sleep(1); shot("notes")
        XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        app.textFields["Search"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("hall"); sleep(1)
        XCTAssertTrue(row(app, "Router").exists)
        XCTAssertFalse(row(app, "Milk").exists)
        shot("search")
        row(app, "Router").tap()
        XCTAssertTrue(app.textFields["Search"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "Router\nHallway")
    }
    /// Pinning from the list, without opening the note. The Lock Screen card itself can't be checked here.
    @MainActor func testPinAndUnpinFromTheList() throws {
        let (app, _) = launch(typing: "Travel notes")
        app.buttons["library.open"].tap()
        let travel = row(app, "Travel notes"), livePins = app.buttons["Live pins"].firstMatch
        XCTAssertTrue(travel.waitForExistence(timeout: 5))
        sleep(1); travel.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Pin"].firstMatch.waitForExistence(timeout: 5))
        sleep(1); shot("note-actions")
        touch(app.buttons["Pin"].firstMatch); sleep(3)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertTrue(livePins.isEnabled)
        touch(livePins)
        let pins = app.navigationBars["Live pins"], unpin = app.buttons["Unpin"].firstMatch
        XCTAssertTrue(pins.waitForExistence(timeout: 5))
        XCTAssertTrue(unpin.waitForExistence(timeout: 5))
        sleep(1); shot("pins")
        unpin.tap()
        XCTAssertTrue(unpin.waitForNonExistence(timeout: 5))
        pins.buttons["Done"].tap()
        XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout: 5))
        XCTAssertFalse(livePins.isEnabled)
    }
    /// A note dictated on the Watch appears once in the list and leaves the open note alone.
    @MainActor func testDictatedNoteJoinsTheList() throws {
        let (app, editor) = launch(["-nottsDictated"], typing: "Milk")
        sleep(4)
        XCTAssertEqual(editor.value as? String, "Milk")
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Buy bread").waitForExistence(timeout: 8))
        XCTAssertEqual(rows(app, "Buy bread").count, 1)
        XCTAssertTrue(row(app, "Milk").exists)
        shot("dictated")
    }
    /// The share sheet opens `notts://save`: the note and its picture are saved and nothing goes to the Lock Screen. `pin` still pins.
    @MainActor func testSharingSavesWithoutPinning() throws {
        let (app, editor) = launch(typing: "Milk")
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).pngData { context in
            UIColor.systemTeal.setFill(); context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        }
        func open(_ action: String, _ text: String) {
            var link = URLComponents(); link.scheme = "notts"; link.host = action
            link.queryItems = [URLQueryItem(name: "text", value: text), URLQueryItem(name: "img", value: picture.base64EncodedString())]
            app.open(link.url!)
            let shown = expectation(for: NSPredicate(format: "value CONTAINS %@", text), evaluatedWith: editor)
            wait(for: [shown], timeout: 15)
            sleep(2)
            XCTAssertFalse(app.alerts.firstMatch.exists)
            app.buttons["library.open"].tap()
            XCTAssertTrue(row(app, text).waitForExistence(timeout: 5))
            sleep(1); shot("shared-" + action)
        }
        let livePins = app.buttons["Live pins"].firstMatch
        open("save", "Shared words")
        XCTAssertFalse(livePins.isEnabled)
        dismissNotes(app); sleep(1)
        open("pin", "Pinned words")
        XCTAssertTrue(livePins.isEnabled)
        touch(livePins)
        let unpin = app.buttons["Unpin"].firstMatch
        XCTAssertTrue(unpin.waitForExistence(timeout: 5))
        unpin.tap()
        XCTAssertTrue(unpin.waitForNonExistence(timeout: 5))
    }
    /// Opening a note never takes it out of its folder. A new note starts in the chosen folder, and any note can move.
    @MainActor func testFoldersKeepTheirNotesAndTakeNewOnes() throws {
        let (app, editor) = launch(["-newNoteFolder", "Work"], typing: "Budget")
        let folder = app.buttons["editor.folder"], picker = app.navigationBars["Folder"], library = app.textFields["Search"]
        XCTAssertEqual(folder.value as? String, "Work")
        touch(app.navigationBars.firstMatch.buttons["New note"]); sleep(1)
        touch(folder)
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["folder.Work"].waitForExistence(timeout: 5))
        sleep(1); shot("folders")
        touch(app.buttons["folder."])
        XCTAssertTrue(picker.waitForNonExistence(timeout: 5))
        XCTAssertEqual(folder.value as? String, "Notes")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        editor.typeText("Milk")
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Budget").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Work"].exists && app.buttons["Notes"].exists)
        sleep(1); row(app, "Budget").tap()
        XCTAssertTrue(library.waitForNonExistence(timeout: 5))
        XCTAssertEqual(editor.value as? String, "Budget")
        XCTAssertEqual(folder.value as? String, "Work")
        XCTAssertFalse(app.keyboards.firstMatch.waitForExistence(timeout: 2))
        app.buttons["library.open"].tap()
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Recents"].exists)
        XCTAssertTrue(app.buttons["Work"].exists && app.buttons["Notes"].exists)
        XCTAssertEqual(rows(app, "Budget").count, 1)
        sleep(1); shot("folders-list")
        row(app, "Milk").press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Move"].firstMatch.waitForExistence(timeout: 5))
        sleep(1); touch(app.buttons["Move"].firstMatch)
        XCTAssertTrue(app.buttons["folder.Work"].waitForExistence(timeout: 5))
        sleep(1); touch(app.buttons["folder.Work"])
        XCTAssertTrue(app.buttons["Notes"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Work"].exists)
        XCTAssertEqual(rows(app, "Budget").count, 1)
        XCTAssertEqual(rows(app, "Milk").count, 1)
        sleep(1); shot("moved")
    }
    /// Slows the slide down so the recording shows what is on the panel halfway and that a tap slides it.
    @MainActor func testSlowSlideForTheRecording() throws {
        let (app, _) = launch(["-slowPanels"], typing: "Travel notes\nBring a map")
        app.buttons["library.open"].tap()
        let library = app.textFields["Search"]
        XCTAssertTrue(library.waitForExistence(timeout: 15))
        sleep(2)
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        dismissNotes(app)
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
        XCTAssertEqual(editor.value as? String, "\(drawn)milk")
        // First line: 12 pt below the bar, the box at the left margin.
        let bar = app.navigationBars.firstMatch.frame
        let box = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 34, dy: bar.maxY + 24))
        sleep(1); shot("checkbox-open")
        box.tap(); sleep(1)
        shot("checkbox")
        XCTAssertEqual(markdown(app, editor), "- [x] milk")
        box.tap(); sleep(1)
        XCTAssertEqual(markdown(app, editor), "- [ ] milk")
        // Ticking a box while only reading must not bring the keyboard up.
        app.buttons["library.open"].tap()
        XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout: 5))
        sleep(1); dismissNotes(app)
        XCTAssertTrue(app.textFields["Search"].waitForNonExistence(timeout: 5))
        box.tap()
        XCTAssertFalse(app.keyboards.firstMatch.waitForExistence(timeout: 2))
        XCTAssertEqual(editor.value as? String, "\(drawn)milk")
        XCTAssertEqual(markdown(app, editor), "- [x] milk")
    }
    /// Typed Arabic starts at the right, with its box there too. English after it starts at the left again.
    @MainActor func testTypedArabicStartsAtTheRight() throws {
        let (app, editor) = launch(typing: "- [ ] حليب")
        XCTAssertEqual(editor.value as? String, "\(drawn)حليب")
        let bar = app.navigationBars.firstMatch.frame, corner = app.coordinate(withNormalizedOffset: .zero)
        sleep(1); shot("arabic-typed")
        corner.withOffset(CGVector(dx: 34, dy: bar.maxY + 24)).tap(); sleep(1)
        XCTAssertEqual(markdown(app, editor), "- [ ] حليب")
        corner.withOffset(CGVector(dx: bar.maxX - 34, dy: bar.maxY + 24)).tap(); sleep(1)
        XCTAssertEqual(markdown(app, editor), "- [x] حليب")
        tapBelowText(editor)
        editor.typeText("\nMilk\nخبز"); sleep(1)
        XCTAssertEqual(editor.value as? String, "\(drawn)حليب\n\(drawn)Milk\n\(drawn)خبز")
        shot("arabic-mixed")
        XCTAssertEqual(markdown(app, editor), "- [x] حليب\n- [ ] Milk\n- [ ] خبز")
    }
    /// For the pictures: a mixed note in the list, in the editor, in Source and on its card.
    @MainActor func testArabicNoteScreens() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests", "-nottsSamples"]
        app.launch()
        let editor = app.textViews.firstMatch, library = app.textFields["Search"], trip = row(app, "رحلة")
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        app.buttons["library.open"].tap()
        XCTAssertTrue(trip.waitForExistence(timeout: 8))
        sleep(1); shot("arabic-library")
        trip.tap()
        XCTAssertTrue(library.waitForNonExistence(timeout: 5)); sleep(1); shot("arabic-note")
        touch(app.buttons["More"].firstMatch)
        XCTAssertTrue(app.buttons["Source"].firstMatch.waitForExistence(timeout: 5))
        sleep(1); touch(app.buttons["Source"].firstMatch); sleep(1); shot("arabic-source")
        touch(app.buttons["More"].firstMatch)
        XCTAssertTrue(app.buttons["Live Preview"].firstMatch.waitForExistence(timeout: 5))
        sleep(1); touch(app.buttons["Live Preview"].firstMatch); sleep(1)
        app.buttons["library.open"].tap()
        XCTAssertTrue(trip.waitForExistence(timeout: 5))
        sleep(1); trip.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Pin"].firstMatch.waitForExistence(timeout: 5))
        sleep(1); touch(app.buttons["Pin"].firstMatch); sleep(3)
        touch(app.buttons["Live pins"].firstMatch)
        XCTAssertTrue(app.buttons["Unpin"].firstMatch.waitForExistence(timeout: 5))
        sleep(1); shot("arabic-card")
        app.buttons["Unpin"].firstMatch.tap()
    }
    @MainActor func testStripTapClosesTheLibrary() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-nottsUITests"]
        app.launch()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.typeText("Travel notes")
        app.buttons["library.open"].tap()
        let library = app.textFields["Search"]
        XCTAssertTrue(library.waitForExistence(timeout: 5))
        sleep(1)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.975, dy: 0.5)).tap()
        sleep(1)
        XCTAssertFalse(library.exists)
        XCTAssertEqual(editor.value as? String, "Travel notes")
    }
    @MainActor func testArabicTitleLinesUpWithEnglish() throws {
        let (app, _) = try launchOnServer(["Travel.md": "Travel", "رحلة.md": "رحلة"])
        app.buttons["library.open"].tap()
        func note(_ title: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@", title, title + ",")).firstMatch
        }
        let english = note("Travel"), arabic = note("رحلة")

        func check(_ layout: String) throws {
            XCTAssertTrue(english.waitForExistence(timeout: 10))
            XCTAssertTrue(arabic.waitForExistence(timeout: 10))
            let screenshot = XCUIScreen.main.screenshot()
            let evidence = XCTAttachment(screenshot: screenshot)
            evidence.name = layout + "-title-alignment"; evidence.lifetime = .keepAlways
            add(evidence)
            let image = try XCTUnwrap(screenshot.image.cgImage)
            let scale = CGFloat(image.width) / app.frame.width

            func titleX(_ row: XCUIElement) throws -> CGFloat {
                // No preview or icons in these rows. Date text is dimmer than the title.
                let frame = row.frame
                let bounds = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: min(30, frame.height))
                let crop = try XCTUnwrap(image.cropping(to: bounds.applying(CGAffineTransform(scaleX: scale, y: scale)).integral))
                let stride = crop.width * 4
                var pixels = [UInt8](repeating: 0, count: stride * crop.height)
                let left = pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Int? in
                    guard let context = CGContext(data: bytes.baseAddress, width: crop.width, height: crop.height,
                                                  bitsPerComponent: 8, bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
                    context.draw(crop, in: CGRect(x: 0, y: 0, width: CGFloat(crop.width), height: CGFloat(crop.height)))
                    for x in 0..<crop.width {
                        for y in 0..<crop.height {
                            let i = y * stride + x * 4
                            if bytes[i] > 210 && bytes[i + 1] > 210 && bytes[i + 2] > 210 { return x }
                        }
                    }
                    return nil
                }
                return frame.minX + CGFloat(try XCTUnwrap(left, "No title pixels in \(layout): \(row.label)")) / scale
            }

            let arabicX = try titleX(arabic), englishX = try titleX(english)
            XCTAssertEqual(arabicX, englishX, accuracy: 8, "\(layout): Arabic and English titles must share the left edge")
        }

        try check("tiles")
        touch(app.buttons["Settings"].firstMatch)
        let notesSettings = app.buttons["settings.Notes list"], layout = app.buttons["settings.layout"].firstMatch
        XCTAssertTrue(notesSettings.waitForExistence(timeout: 5)); notesSettings.tap()
        XCTAssertTrue(layout.waitForExistence(timeout: 5)); layout.tap()
        let bar = app.buttons["Bar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5)); bar.tap()
        app.navigationBars["Notes list"].buttons["Done"].tap()
        XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Folders"].waitForNonExistence(timeout: 5))
        try check("bar")
    }

    /// Both list layouts show the notes with and without an open folder, keep the folders on top, and switch in Settings.
    @MainActor func testTilesAndBarLayouts() throws {
        var files = ["Loose.md": "Loose\nIn no folder", ".notts/bookmarks.json": "{\"version\": 1, \"bookmarks\": [\"Travel/Paris.md\", \"Work/Launch.md\"]}",
                     "Travel/Paris.md": "Paris\nMuseums and dinner", "Work/Launch.md": "Launch\nFreeze on Tuesday", "Work/رحلة.md": "رحلة\nالخروج الساعة 7"]
        // Same date, so the order is by path: these come last and leave the notes above on screen.
        for i in 1...16 { files["Writing/List \(i).md"] = "List \(i)\nMilk, eggs, tomatoes" }
        let (app, _) = try launchOnServer(files)
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Paris").waitForExistence(timeout: 20))
        let travel = app.buttons["Travel"].firstMatch, marks = app.buttons["Bookmarks"].firstMatch
        func check(_ name: String, leaveBookmarks: () -> Void) {
            sleep(1); shot(name + "-all")
            // Pinned notes come first, and their mark is left of the title.
            XCTAssertLessThan(row(app, "Launch").frame.minY, row(app, "Paris").frame.minY, name)
            let place = travel.frame
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.75)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.45)))
            sleep(1); shot(name + "-scrolled")
            XCTAssertEqual(travel.frame, place, name)
            touch(travel)
            XCTAssertTrue(row(app, "Launch").waitForNonExistence(timeout: 5), name)
            XCTAssertTrue(row(app, "Paris").isHittable, name)
            XCTAssertTrue(travel.isSelected, name)
            sleep(1); shot(name + "-folder")
            touch(travel)
            XCTAssertTrue(row(app, "Launch").waitForExistence(timeout: 5), name)
            touch(marks)
            XCTAssertTrue(marks.isSelected, name)
            XCTAssertEqual(rows(app, "Paris").count, 1, name)
            XCTAssertEqual(rows(app, "Launch").count, 1, name)
            XCTAssertFalse(rows(app, "Loose").firstMatch.exists, name)
            sleep(1); shot(name + "-bookmarks")
            leaveBookmarks()
            XCTAssertTrue(row(app, "Launch").waitForExistence(timeout: 5), name)
            XCTAssertFalse(marks.isSelected, name)
        }
        row(app, "Launch").press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Pin"].firstMatch.waitForExistence(timeout: 5))
        sleep(1); touch(app.buttons["Pin"].firstMatch); sleep(3)
        check("tiles") { app.buttons["Folders"].tap() }
        touch(app.buttons["Settings"].firstMatch)
        XCTAssertTrue(app.buttons["settings.Notes list"].waitForExistence(timeout: 5))
        app.buttons["settings.Notes list"].tap()
        let layout = app.buttons["settings.layout"].firstMatch
        XCTAssertTrue(layout.waitForExistence(timeout: 5))
        sleep(1); shot("layout-setting"); layout.tap()
        XCTAssertTrue(app.buttons["Bar"].waitForExistence(timeout: 5))
        sleep(1); app.buttons["Bar"].tap(); sleep(1)
        app.navigationBars["Notes list"].buttons["Done"].tap()
        XCTAssertTrue(app.textFields["Search"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Folders"].waitForNonExistence(timeout: 5))
        check("bar") { touch(marks) }
        touch(app.buttons["Live pins"].firstMatch)
        let unpin = app.buttons["Unpin"].firstMatch
        XCTAssertTrue(unpin.waitForExistence(timeout: 5)); unpin.tap()
        XCTAssertFalse(app.alerts["Error"].exists)
    }
    @MainActor func testBookmarksFirstWithoutHidingFolders() throws {
        let files = ["Work/Alpha.md": "Alpha", "Work/Zulu.md": "Zulu", "Travel/Beta.md": "Beta",
                     ".notts/bookmarks.json": "{\"version\":1,\"bookmarks\":[\"Work/Zulu.md\"]}"]
        let (app, _) = try launchOnServer(files, ["-listFolders", "NO", "-listHidden", "Travel"])
        app.buttons["library.open"].tap()
        let alpha = row(app, "Alpha"), zulu = row(app, "Zulu")
        let work = app.buttons["Work"].firstMatch, travel = app.buttons["Travel"].firstMatch
        let marks = app.buttons["Bookmarks"].firstMatch
        let listSettings = app.navigationBars["Notes list"]
        let bookmarksFirst = app.switches["Bookmarks at the top"]

        func settings() {
            touch(app.buttons["Settings"].firstMatch)
            let page = app.buttons["settings.Notes list"]
            XCTAssertTrue(page.waitForExistence(timeout: 5)); page.tap()
            XCTAssertTrue(bookmarksFirst.waitForExistence(timeout: 5))
            XCTAssertFalse(app.switches["Group by folder"].exists)
            XCTAssertFalse(app.switches["Travel"].exists)
        }
        func leaveSettings() { listSettings.buttons["Done"].tap() }
        func setBookmarksFirst(_ on: Bool) {
            let value = on ? "1" : "0"
            if bookmarksFirst.value as? String != value {
                // XCTest exposes the full row as a switch, but a center tap
                // misses the actual control at the trailing end of the row.
                bookmarksFirst.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5)).tap()
                let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: bookmarksFirst)
                XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed, "Bookmark switch did not turn \(on ? "on" : "off")")
            }
            XCTAssertEqual(bookmarksFirst.value as? String, value)
            shot(on ? "settings-bookmarks-on" : "settings-bookmarks-off")
        }
        func check(_ on: Bool, _ layout: String) {
            XCTAssertTrue(alpha.waitForExistence(timeout: 8), layout)
            // The old row frames can outlive a tab change or a sort animation.
            // Wait for the real, visible order; a wrong order still fails.
            let first = on ? zulu : alpha, second = on ? alpha : zulu
            let order = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                first.isHittable && second.isHittable && first.frame.minY < second.frame.minY
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [order], timeout: 8), .completed, layout + " did not settle into the expected order")
            XCTAssertTrue(zulu.isHittable, layout)
            XCTAssertTrue(work.isHittable && travel.isHittable && marks.isHittable, layout)
            XCTAssertFalse(app.buttons[".notts"].exists, layout)
            XCTAssertEqual(row(app, "Beta").exists, !work.isSelected, layout)
            XCTAssertLessThan(first.frame.minY, second.frame.minY, layout)
            shot(layout + (on ? "-bookmarks-first" : "-normal-sort"))
        }

        XCTAssertTrue(zulu.waitForExistence(timeout: 20))
        // Notes and bookmarks sync separately. Wait for Zulu to appear in the
        // actual Bookmarks view before checking its position among all notes.
        touch(marks)
        XCTAssertTrue(zulu.waitForExistence(timeout: 20))
        XCTAssertFalse(alpha.exists)
        touch(app.buttons["Folders"].firstMatch)
        settings()
        let sort = app.descendants(matching: .any).matching(identifier: "settings.listSort").firstMatch
        XCTAssertTrue(sort.waitForExistence(timeout: 5)); touch(sort)
        let titleOption = app.buttons["Title"].firstMatch
        XCTAssertTrue(titleOption.waitForExistence(timeout: 5)); touch(titleOption)
        setBookmarksFirst(true)
        leaveSettings()
        check(true, "tiles")
        settings(); setBookmarksFirst(false); leaveSettings()
        check(false, "tiles")
        touch(marks)
        XCTAssertTrue(alpha.waitForNonExistence(timeout: 5))
        XCTAssertTrue(zulu.isHittable && work.isHittable && travel.isHittable)
        touch(work)
        check(false, "tiles-folder")

        settings()
        let layout = app.buttons["settings.layout"].firstMatch
        XCTAssertTrue(layout.waitForExistence(timeout: 5)); layout.tap()
        let bar = app.buttons["Bar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5)); bar.tap()
        leaveSettings()
        check(false, "bar-folder")
        settings(); setBookmarksFirst(true); leaveSettings()
        check(true, "bar-folder")
        touch(work)
        check(true, "bar")
    }

    /// More folders than fit in Bar: the row scrolls sideways and the list stays open.
    @MainActor func testManyFoldersInBarScroll() throws {
        var files: [String: String] = [:]
        for i in 1...9 { files["Folder \(i)/Note \(i).md"] = "Note \(i)" }
        let (app, _) = try launchOnServer(files)
        app.buttons["library.open"].tap()
        XCTAssertTrue(row(app, "Note 9").waitForExistence(timeout: 20))
        touch(app.buttons["Settings"].firstMatch)
        XCTAssertTrue(app.buttons["settings.Notes list"].waitForExistence(timeout: 5))
        app.buttons["settings.Notes list"].tap()
        let layout = app.buttons["settings.layout"].firstMatch
        XCTAssertTrue(layout.waitForExistence(timeout: 5)); sleep(1); layout.tap()
        XCTAssertTrue(app.buttons["Bar"].waitForExistence(timeout: 5)); sleep(1); app.buttons["Bar"].tap(); sleep(1)
        app.navigationBars["Notes list"].buttons["Done"].tap()
        let first = app.buttons["Folder 1"].firstMatch, last = app.buttons["Folder 9"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 5)); sleep(1)
        let y = first.frame.midY, origin = app.coordinate(withNormalizedOffset: .zero), before = first.frame.minX
        for _ in 0..<4 {
            origin.withOffset(CGVector(dx: 300, dy: y)).press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: 130, dy: y)))
        }
        sleep(1); shot("bar-many-folders")
        XCTAssertTrue(app.textFields["Search"].exists)
        XCTAssertLessThan(first.exists ? first.frame.minX : -1000, before)
        touch(last)
        XCTAssertTrue(row(app, "Note 1").waitForNonExistence(timeout: 5))
        XCTAssertTrue(row(app, "Note 9").exists)
    }
}
