import XCTest

final class PlaybackSampleTests: XCTestCase {
    @MainActor
    func testSamplePlayback() throws {
        let app = XCUIApplication()
        app.launch()
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        let sample = app.buttons["示例视频"]
        XCTAssertTrue(sample.waitForExistence(timeout: 12))
        capture("Home")
        sample.tap()
        let cast = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "投屏，1")).firstMatch
        XCTAssertTrue(cast.waitForExistence(timeout: 30))
        cast.tap()
        let play = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "播放到")).firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 10))
        sleep(2)
        capture("Cast")
        play.tap()
        let pause = app.buttons["暂停"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 20))
        sleep(3)
        capture("Remote")
        app.buttons["停止播放"].tap()
    }
}
