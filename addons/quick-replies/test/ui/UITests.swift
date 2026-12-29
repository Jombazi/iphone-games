// Real touches on the patched stand-in app. The fake server in run.py records what it receives.
import XCTest

private struct ServerState: Decodable {
    var sent: [String]
    var dismissed: [Int]
    var reports: [String]
    var refused: Int
    var generated: Int
    var redirected: Int
}

@MainActor final class UITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.jombazi.quickreplies.host")
    private let first = ["Yes, go ahead", "No, leave it", "What would change if you did that, and can it be undone later?"]
    private let second = ["Now test it", "نعم، تابع من فضلك", "Can I switch from Individual to Organization later?"]

    private func get(_ path: String) throws -> Data {
        try Data(contentsOf: URL(string: "http://127.0.0.1:8765/test/" + path)!)
    }

    private func server() throws -> ServerState {
        try JSONDecoder().decode(ServerState.self, from: get("state"))
    }

    private func launch(_ arguments: String...) throws {
        continueAfterFailure = false
        app.terminate()
        _ = try get("reset")
        app.launchArguments = arguments
        app.launch()
    }

    private func wait(_ what: String, seconds: Double = 25, _ test: () throws -> Bool) throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if try test() { return }
            Thread.sleep(forTimeInterval: 0.3)
        }
        shot("failed")
        XCTFail("\(what); server: \(try server()); box: \(boxText); buttons: \(app.buttons.allElementsBoundByIndex.map(\.label))")
    }

    private func shot(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    private func shows(_ replies: [String]) -> Bool { replies.allSatisfy { app.buttons[$0].exists } }
    private var box: XCUIElement { app.textViews["box"] }
    private var boxText: String { box.value as? String ?? "" }

    func testTapSendsOnceAndNewRepliesFollow() throws {
        try launch()
        try wait("three replies appear") { shows(first) }
        XCTAssertEqual(try server().generated, 1)
        try wait("keychain and shared folder work") {
            let reports = try server().reports
            return reports.contains("keychain 0 0 saved") && reports.contains("folder ok")
        }
        Thread.sleep(forTimeInterval: 0.5)
        shot("1-replies")
        app.buttons[first[0]].tap()
        try wait("the reply is sent") { try !server().sent.isEmpty }
        try wait("used replies go away", seconds: 3) { !app.buttons[first[1]].exists }
        XCTAssertTrue(app.staticTexts["answering"].exists, "the row should go away before the answer ends")
        shot("5-answering")
        try wait("new replies follow the next answer") { shows(second) }
        Thread.sleep(forTimeInterval: 0.5)
        shot("2-next")
        let wrapped = app.buttons[second[2]].frame
        XCTAssertGreaterThan(wrapped.height, 44, "this reply should need two lines")
        XCTAssertLessThan(wrapped.width, 280, "a wrapped reply should be no wider than its longest line")
        XCTAssertEqual(try server().sent, [first[0]])
        XCTAssertFalse(try server().dismissed.isEmpty)
        XCTAssertEqual(boxText, "")
        XCTAssertEqual(try server().redirected, 0, "asked for replies at the redirecting address")
    }

    func testSwipeShowsTheLastReplyWithoutSending() throws {
        try launch()
        try wait("replies appear") { shows(first) }
        let last = app.buttons[first[2]], edge = app.frame.maxX
        XCTAssertGreaterThan(last.frame.maxX, edge, "the last reply should start partly off screen")
        let start = app.buttons[first[1]].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -170, dy: 0)))
        try wait("the last reply is fully on screen") { last.frame.maxX <= edge && last.frame.minX >= 0 }
        Thread.sleep(forTimeInterval: 1)
        shot("6-swiped")
        XCTAssertEqual(try server().sent, [])
        XCTAssertEqual(boxText, "")
        last.tap()
        try wait("the full text is sent") { try server().sent == [first[2]] }
    }

    func testHoldPutsTheTextInTheBox() throws {
        try launch()
        try wait("replies appear") { shows(first) }
        app.buttons[first[1]].press(forDuration: 1)
        try wait("the text is in the box") { boxText == first[1] }
        Thread.sleep(forTimeInterval: 2)
        shot("3-hold")
        XCTAssertEqual(try server().sent, [])
    }

    func testTapKeepsAHalfWrittenMessage() throws {
        try launch()
        try wait("replies appear") { shows(first) }
        box.tap()
        box.typeText("my draft")
        try wait("the draft is typed") { boxText.lowercased() == "my draft" }
        let draft = boxText
        shot("4-keyboard")
        app.buttons[first[1]].tap()
        try wait("the reply is sent") { try !server().sent.isEmpty }
        try wait("the draft is back") { boxText == draft }
        XCTAssertEqual(try server().sent, [first[1]])
    }

    /// Picks sample.txt in the Files picker and returns what the app received.
    private func pick(in app: XCUIApplication, folder: String) throws -> String {
        continueAfterFailure = false
        app.terminate()
        _ = try get("reset")
        app.launch()
        XCTAssertTrue(app.buttons["Files"].waitForExistence(timeout: 25))
        Thread.sleep(forTimeInterval: 3) // the file is saved and the sign-in is done
        app.buttons["Files"].tap()
        let file = app.cells.matching(NSPredicate(format: "label CONTAINS 'sample' OR identifier CONTAINS 'sample'")).firstMatch
        let open = app.buttons["Open"]
        let place = app.cells["\(folder), Container"] // the picker opens on the list of app folders
        var found = file.waitForExistence(timeout: 8)
        for _ in 0..<6 where !found { // a tap while the list is still loading is lost
            if place.exists { place.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap() }
            found = file.waitForExistence(timeout: 5)
        }
        shot("7-picker")
        XCTAssertTrue(found, app.debugDescription)
        file.tap()
        XCTAssertTrue(open.waitForExistence(timeout: 10), app.debugDescription)
        open.tap()
        let end = Date().addingTimeInterval(20)
        while Date() < end {
            if let report = try server().reports.first(where: { $0.hasPrefix("pick") }) {
                XCTAssertTrue(open.waitForNonExistence(timeout: 5), "the picker should close")
                shot("8-picked")
                return report
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
        shot("failed")
        XCTFail(app.debugDescription)
        return ""
    }

    func testPickedFileArrivesAsACopy() throws {
        XCTAssertEqual(try pick(in: app, folder: "Host"), "picked copy sample.txt hello")
    }

    func testWithoutTheAddOnThePickerReturnsTheOriginal() throws {
        XCTAssertEqual(try pick(in: XCUIApplication(bundleIdentifier: "com.jombazi.quickreplies.plain"), folder: "Plain"),
                       "picked original sample.txt hello")
    }

    func testWithoutKeyboardSendNothingIsLost() throws {
        try launch("-noKeyboardSend", "-bearer")
        try wait("replies appear") { shows(first) }
        app.buttons[first[1]].tap()
        try wait("sent by the Send button, or left in the box") {
            try server().sent == [first[1]] || boxText == first[1]
        }
        Thread.sleep(forTimeInterval: 4)
        let sent = try server().sent
        XCTAssertTrue(sent == [first[1]] || (sent.isEmpty && boxText == first[1]), "sent \(sent), box \(boxText)")
        print("FALLBACK:", sent.isEmpty ? "text left in the box" : "Send button")
    }
}
