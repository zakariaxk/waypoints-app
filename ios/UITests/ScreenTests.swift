import XCTest

/// Every debug screen (README, `waypoints://debug/<name>`) opens on preview data, keeps the
/// app in the foreground, and leaves a screenshot in the result bundle (`make test-ui`
/// exports them to .build/ui-shots).
final class ScreenTests: XCTestCase {
    static let screens = [
        "map", "search", "route", "nav", "report", "report-detail", "convoy", "help", "spot", "activity",
        "meet", "meet-start", "feed", "post", "comments", "showdown", "rankings", "market", "listing",
        "teams", "team", "channel", "voice", "thread", "garage", "profile", "car", "picker", "modsim",
        "strip", "slip", "settings", "settings-privacy", "settings-notifications", "settings-blocked",
        "settings-account", "settings-about", "settings-home-zone", "onboarding-car", "onboarding-location",
        "report-sheet", "terms", "stops", "meet-capacity", "convoy-regroup", "gearing", "modsim-builds",
        "standings", "loop", "loop-edit", "car-of-week", "shop",
    ]

    override func setUp() { continueAfterFailure = true }

    func testEveryScreenOpens() {
        let app = XCUIApplication()
        for name in Self.screens {
            XCTContext.runActivity(named: name) { _ in
                app.launchArguments = ["-wp-preview", "-wp-open", "waypoints://debug/\(name)"]
                app.launch()
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "\(name): not in the foreground")
                sleep(3)
                XCTAssertTrue(app.state == .runningForeground, "\(name): crashed after opening")
                XCTAssertGreaterThan(app.descendants(matching: .any).count, 3, "\(name): empty view")
                let shot = XCTAttachment(screenshot: app.screenshot())
                shot.name = name
                shot.lifetime = .keepAlways
                add(shot)
                app.terminate()
            }
        }
    }
}
