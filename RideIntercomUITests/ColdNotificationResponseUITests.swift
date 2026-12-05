#if targetEnvironment(simulator)
import XCTest

@MainActor
final class ColdNotificationResponseUITests: XCTestCase {
    func testSavedRecipientStartsCallAndSendsNotification() throws {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "RIDEINTERCOM_LOCAL_TESTING": "1",
            "RIDEINTERCOM_ACCOUNT_FIXTURE": "signed-in",
            "RIDEINTERCOM_NOTIFICATION_RESPONSE_FIXTURE": "1",
            "RIDEINTERCOM_NOTIFICATION_SEND_FIXTURE": "1",
            "RIDEINTERCOM_INTERFACE_FIXTURE": "standard"
        ]
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "許可"])).firstMatch
        if allow.waitForExistence(timeout: 8) { allow.tap() }
        let users = app.tabBars.buttons.matching(NSPredicate(format: "label IN %@", ["Users", "ユーザー"])).firstMatch
        XCTAssertTrue(users.waitForExistence(timeout: 10))
        users.tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@",
                                                   "standardUser-", "Local Notification Recipient")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.buttons["standardEndCallButton"].firstMatch.waitForExistence(timeout: 12))
        let hero = app.descendants(matching: .any)["standardCallHero"].firstMatch
        XCTAssertTrue(hero.waitForExistence(timeout: 5))
        XCTAssertTrue(hero.label.contains("Local Notification Recipient"))
        keepMediaActive(in: app)
    }

    func testColdNotificationStartsSavedCaller() {
        openSavedCallerFromNotification(usingConnect: false)
    }

    func testColdNotificationConnectActionStartsSavedCaller() {
        openSavedCallerFromNotification(usingConnect: true)
    }

    private func openSavedCallerFromNotification(usingConnect: Bool) {
        let app = XCUIApplication()
        app.launchEnvironment = [
            "RIDEINTERCOM_LOCAL_TESTING": "1",
            "RIDEINTERCOM_ACCOUNT_FIXTURE": "signed-in",
            "RIDEINTERCOM_NOTIFICATION_RESPONSE_FIXTURE": "1"
        ]
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = springboard.buttons.matching(NSPredicate(format: "label IN %@", ["Allow", "許可"])).firstMatch
        if allow.waitForExistence(timeout: 10) { allow.tap() }
        let tabs = app.tabBars.buttons.matching(NSPredicate(format: "label IN %@", ["Users", "ユーザー"]))
        XCTAssertTrue(tabs.firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.alerts.firstMatch.exists)
        app.terminate()
        guard app.wait(for: .notRunning, timeout: 5) else {
            XCTFail("RideCom did not terminate before the local call notification")
            return
        }
        XCUIDevice.shared.press(.home)
        XCTContext.runActivity(named: "Ready for local call notification") { _ in }
        let banner = springboard.staticTexts["RideCom cold call fixture"].firstMatch
        guard banner.waitForExistence(timeout: 90) else {
            XCTFail("The local call notification did not appear")
            return
        }
        XCTAssertEqual(app.state, .notRunning)
        if usingConnect {
            banner.press(forDuration: 1.2)
            let labels = ["Connect", "接続"]
            let connect = springboard.buttons.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
            guard connect.waitForExistence(timeout: 8) else {
                XCTFail("The notification did not offer Connect")
                return
            }
            connect.tap()
        } else {
            banner.tap()
        }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(app.buttons["standardEndCallButton"].firstMatch.waitForExistence(timeout: 12))
        let hero = app.descendants(matching: .any)["standardCallHero"].firstMatch
        XCTAssertTrue(hero.waitForExistence(timeout: 5))
        XCTAssertTrue(hero.label.contains("Local Notification Sender"))
        XCTContext.runActivity(named: "The selected sender's call screen") {
            let attachment = XCTAttachment(string: hero.label + " | " + String(describing: hero.value))
            attachment.lifetime = .keepAlways
            $0.add(attachment)
        }
        XCTAssertFalse(app.alerts.firstMatch.exists)
        keepMediaActive(in: app)
    }

    private func keepMediaActive(in app: XCUIApplication) {
        guard ProcessInfo.processInfo.environment["RIDEINTERCOM_NOTIFICATION_MEDIA_UI"] == "1" else { return }
        let mute = app.buttons["standardMuteButton"].firstMatch
        XCTAssertTrue(mute.waitForExistence(timeout: 5))
        if mute.isSelected { mute.tap() }
        XCTAssertFalse(mute.isSelected)
        let end = app.buttons["standardEndCallButton"].firstMatch
        let interval: TimeInterval = ProcessInfo.processInfo.environment["RIDEINTERCOM_NOTIFICATION_MEDIA_SENDER"]
            == "1" ? 35 : 15
        XCTAssertFalse(end.waitForNonExistence(timeout: interval))
    }
}
#endif
