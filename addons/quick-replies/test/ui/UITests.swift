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

    private var plain: XCUIApplication { XCUIApplication(bundleIdentifier: "com.jombazi.quickreplies.plain") }

    private func openPicker(in app: XCUIApplication, _ arguments: String...) throws {
        continueAfterFailure = false
        app.terminate()
        _ = try get("reset")
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(app.buttons["Files"].waitForExistence(timeout: 25))
        Thread.sleep(forTimeInterval: 3) // the file is saved and the sign-in is done
        app.buttons["Files"].tap()
    }

    private func report(_ start: String, seconds: Double = 25) throws -> String {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if let found = try server().reports.first(where: { $0.hasPrefix(start) }) { return found }
            Thread.sleep(forTimeInterval: 0.3)
        }
        shot("failed")
        return "no report: \(try server().reports)"
    }

    func testPickerAsksForACopyAndTheFileArrives() throws {
        try openPicker(in: app, "-deliver")
        XCTAssertEqual(try report("mode"), "mode copy")
        XCTAssertEqual(try report("pick"), "picked copy delivered.txt hello")
    }

    func testWithoutTheAddOnThePickerAsksForTheOriginal() throws {
        try openPicker(in: plain)
        XCTAssertEqual(try report("mode"), "mode original")
    }

    /// Picks sample.txt with real touches. Skipped when the simulator's picker ignores them.
    private func touchPick(in app: XCUIApplication, folder: String) throws -> String {
        try openPicker(in: app)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let file = app.cells.matching(NSPredicate(format: "label CONTAINS 'sample' OR identifier CONTAINS 'sample'")).firstMatch
        let place = app.cells["\(folder), Container"]
        let ways: [(String, (XCUIElement) -> Void)] = [
            ("tap", { $0.tap() }),
            ("label", { $0.staticTexts.firstMatch.tap() }),
            ("press", { $0.press(forDuration: 0.15) }),
            ("springboard", { element in
                let frame = element.frame
                springboard.coordinate(withNormalizedOffset: .zero)
                    .withOffset(CGVector(dx: frame.midX, dy: frame.minY + 50)).tap()
            }),
        ]
        _ = place.waitForExistence(timeout: 20)
        Thread.sleep(forTimeInterval: 2)
        for (name, touch) in ways {
            if !file.exists, place.exists { touch(place) }
            guard file.waitForExistence(timeout: 6) else { continue }
            print("TOUCH: folder opened by", name)
            touch(file)
            let open = app.buttons["Open"]
            guard open.waitForExistence(timeout: 6) else { break }
            shot("7-picker")
            open.tap()
            let result = try report("pick")
            XCTAssertTrue(open.waitForNonExistence(timeout: 5), "the picker should close")
            shot("8-picked")
            return result
        }
        shot("7-ignored")
        throw XCTSkip("TOUCH: the simulator's picker ignored every touch")
    }

    func testTouchPickedFileArrivesAsACopy() throws {
        XCTAssertEqual(try touchPick(in: app, folder: "Host"), "picked copy sample.txt hello")
    }

    func testTouchPickWithoutTheAddOnReturnsTheOriginal() throws {
        XCTAssertEqual(try touchPick(in: plain, folder: "Plain"), "picked original sample.txt hello")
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
