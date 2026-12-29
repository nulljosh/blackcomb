import XCTest

/// Walks through the app and keeps a picture of every step. `scripts/gifs.py` turns them into GIFs.
final class Shots: XCTestCase {
    private var app = XCUIApplication()
    private var frame = 0

    private func shot(_ hold: Double = 0.5) {
        #if os(macOS)
        let picture = app.windows.firstMatch.screenshot()
        #else
        let picture = XCUIScreen.main.screenshot()
        #endif
        let attachment = XCTAttachment(screenshot: picture)
        frame += 1
        attachment.name = String(format: "f%03d-%04d", frame, Int(hold * 1000))
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func type(_ text: String) {
        for character in text {
            app.typeText(String(character))
            shot(0.15)
        }
    }

    func testWalk() {
        app.launchArguments = ["-hasSeenWelcome", "YES", "-homepage", "https://en.wikipedia.org/wiki/Blackcomb_Peak"]
        app.launch()
        XCTAssert(app.webViews.firstMatch.waitForExistence(timeout: 60))
        sleep(10)
        shot(1.5)
        for _ in 0..<4 {
            #if os(macOS)
            app.webViews.firstMatch.scroll(byDeltaX: 0, deltaY: -260)
            #else
            app.webViews.firstMatch.swipeUp(velocity: .slow)
            #endif
            sleep(1)
            shot(0.6)
        }
        // A new tab, then a sum in the address bar: the answer shows before Return.
        #if os(macOS)
        app.typeKey("t", modifierFlags: .command)
        #else
        app.webViews.firstMatch.swipeDown(velocity: .fast)
        sleep(1)
        #endif
        sleep(2)
        shot(1)
        // By its placeholder: a web page has text fields of its own.
        var field = app.textFields.matching(NSPredicate(format: "placeholderValue CONTAINS 'enter address'")).firstMatch
        if !field.waitForExistence(timeout: 20) { field = app.textFields.firstMatch }
        XCTAssert(field.waitForExistence(timeout: 5))
        #if os(macOS)
        field.click()
        app.typeKey("a", modifierFlags: .command)
        #else
        field.tap()
        if let old = field.value as? String, !old.isEmpty { app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count)) }
        #endif
        sleep(1)
        shot()
        type("1234*5678")
        sleep(1)
        shot(2)
    }
}
