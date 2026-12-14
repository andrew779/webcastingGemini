import XCTest

final class PlaybackSampleTests: XCTestCase {
    @MainActor
    func testSamplePlayback() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        let sample = app.buttons["Sample video"]
        XCTAssertTrue(sample.waitForExistence(timeout: 12))
        capture("Home")
        sample.tap()
        let cast = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Cast, video count 1")).firstMatch
        XCTAssertTrue(cast.waitForExistence(timeout: 30))
        cast.tap()
        let play = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Play on ")).firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        sleep(2)
        capture("Cast")
        play.tap()
        let pause = app.buttons["Pause"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 20))
        sleep(3)
        capture("Remote")
        app.buttons["Stop playback"].tap()
    }
}
