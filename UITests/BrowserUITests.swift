import XCTest
import UIKit

final class BrowserUITests: XCTestCase {
    private var app: XCUIApplication!
    private static var launchFailure = false
    private var playbackRequestsBeforeLaunch = 0

    override func setUpWithError() throws {
        continueAfterFailure = false
        if Self.launchFailure { throw XCTSkip("Initial controls or the external-URL fixture failed; see the first failure before spending more runner time") }
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        if name.contains("testConcurrentAudioPreferenceAndRealPlayersAcrossTabs") || name.contains("testStandardFullscreenEntersAndExitsWithoutLosingPage") {
            // Diagnose fixture availability separately from WebKit/AX startup.
            // Real page navigation and media playback are still required below.
            let path = name.contains("testConcurrentAudio") ? "concurrent-audio-a" : "standard-fullscreen"
            let response = expectation(description: "Loopback playback fixture is reachable")
            URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:18765/" + path)!) { data, result, error in
                XCTAssertNil(error)
                XCTAssertEqual((result as? HTTPURLResponse)?.statusCode, 200)
                XCTAssertFalse(data?.isEmpty ?? true)
                response.fulfill()
            }.resume()
            wait(for: [response], timeout: 15)
            if name.contains("testConcurrentAudio") {
                let countReady = expectation(description: "Read the real WK request baseline")
                fetchPlaybackRequestCount { count in
                    XCTAssertNotNil(count)
                    self.playbackRequestsBeforeLaunch = count ?? 0
                    countReady.fulfill()
                }
                wait(for: [countReady], timeout: 15)
            }
        }
        if name.contains("testBackgroundVideoAudioContinuesAcrossHomeAndRespectsPause") { app.launchArguments += ["--ui-no-fixture", "--ui-background-audio-fixture"] }
        if name.contains("testConcurrentAudioPreferenceAndRealPlayersAcrossTabs") { app.launchArguments += ["--ui-no-fixture", "--ui-concurrent-audio-fixture", "--ui-playback-audio-fixture"] }
        if name.contains("testStandardFullscreenEntersAndExitsWithoutLosingPage") { app.launchArguments += ["--ui-no-fixture", "--ui-standard-fullscreen-fixture"] }
        if name.contains("testCheckoutContextAndResidentPagesSurviveAuxiliaryWindows") { app.launchArguments += ["--ui-no-fixture", "--ui-session-fixture"] }
        if name.contains("testSavingWebsitePhotoDoesNotTerminateBrowser") { app.launchArguments += ["--ui-no-fixture", "--ui-photo-fixture"] }
        if name.contains("testOverviewKeepsLiveVideoAndMorphsCurrentTabIntoGrid") { app.launchArguments += ["--ui-no-fixture", "--ui-overview-media-fixture", "--ui-overview-motion-fixture"] }
        if name.contains("testVideoFullscreenFollowsAspectAndRespectsPauseAndToggle") {
            app.launchArguments += ["--ui-no-fixture", "--ui-video-orientation-fixture"]
        }
        if name.contains("testPasswordVaultImportsLocksAndFillsOnlyOnRequest") {
            app.launchArguments += ["--ui-no-fixture", "--ui-password-fixture"]
        }
        if name.contains("testPerSourceVolumeAndMuteUseIndependentRealPlayers") {
            app.launchArguments += ["--ui-no-fixture", "--ui-volume-fixture"]
        }
        if name.contains("testLockedViewportChromeAndBoundedRecovery") || name.contains("testAppPromotionSuppressionPreservesLoginAndCanBeDisabled") || name.contains("testPortraitForwardScrollHidesBarsAndBottomBounceDoesNotReveal") {
            app.launchArguments += ["--ui-no-fixture", "--ui-resilience-fixture"]
            if name.contains("testAppPromotion") { app.launchArguments += ["--ui-promotion-page"] }
            if name.contains("testPortraitForwardScroll") { app.launchArguments += ["--ui-normal-scroll-fixture"] }
        }
        app.launch()
        let ready = app.textFields["addressField"].waitForExistence(timeout: 15)
        if !ready { Self.launchFailure = true }
        XCTAssertTrue(ready, "The initial browser address field must be accessible")
    }

    override func tearDownWithError() throws {
        if let run = testRun, run.failureCount > 0 {
            print("UI failure accessibility tree:\n\(app.debugDescription)")
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
    }

    func testCheckoutContextAndResidentPagesSurviveAuxiliaryWindows() {
        XCTAssertTrue(app.buttons["Log into fixture"].waitForExistence(timeout: 15))
        app.buttons["Log into fixture"].tap()
        XCTAssertTrue(app.staticTexts["Fixture logged in"].waitForExistence(timeout: 10))
        app.buttons["Set memory marker"].tap()
        app.links["Continue to checkout"].tap()
        XCTAssertTrue(app.staticTexts["Checkout context preserved"].waitForExistence(timeout: 12), "Cookie, opener, inherited sessionStorage and named target must survive")
        // Related WebViews can have a valid visible frame but no AX hit point.
        // Use a real centre touch and require the server-side POST result.
        tapMenuControl("Submit test checkout")
        XCTAssertTrue(app.staticTexts["Checkout POST and cookie preserved"].waitForExistence(timeout: 10))
        tapMenuControl("Close checkout window")
        XCTAssertTrue(app.staticTexts["Memory marker retained"].waitForExistence(timeout: 10))
        app.buttons["openCachedPagesFixtureButton"].tap()
        XCTAssertTrue(app.staticTexts["Memory marker retained"].waitForExistence(timeout: 15), "Returning after eight actual live pages must preserve DOM state")
        tapMenuControl("tabsButton")
        XCTAssertTrue(app.navigationBars["タブ 9"].waitForExistence(timeout: 8))
        let origin = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Checkout origin")).firstMatch
        XCTAssertTrue(origin.waitForExistence(timeout: 5)); origin.tap()
        XCTAssertTrue(app.staticTexts["Memory marker retained"].waitForExistence(timeout: 8))
    }

    func testSavingWebsitePhotoDoesNotTerminateBrowser() {
        XCTAssertTrue(app.staticTexts["Photo ready"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.images["Fixture photo"].waitForExistence(timeout: 15))
        // The same Simulator also failed native image menus in a minimal WK
        // control. Exercise the actual TCC-protected OS writer, not a fake save.
        tapMenuControl("saveWebsitePhotoFixtureButton")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let permission = springboard.alerts.buttons.matching(NSPredicate(format: "(label CONTAINS[c] 'Allow' OR label CONTAINS '許可' OR label == 'OK') AND NOT (label CONTAINS[c] 'Don' OR label CONTAINS 'しない')")).firstMatch
        if permission.waitForExistence(timeout: 8) { permission.tap() }
        XCTAssertTrue(app.staticTexts["Photo saved"].waitForExistence(timeout: 20), "The OS must report a successful photo write with real authorization")
        XCTAssertEqual(app.state, .runningForeground)
        tapMenuControl("Check photo page")
        XCTAssertTrue(app.staticTexts["Photo page still responds"].waitForExistence(timeout: 5))
    }

    func testOverviewKeepsLiveVideoAndMorphsCurrentTabIntoGrid() {
        XCTAssertTrue(app.buttons["Play overview video"].waitForExistence(timeout: 15))
        app.buttons["Play overview video"].tap(); settlePresentation()
        app.buttons["Check overview playback"].tap()
        XCTAssertTrue(app.staticTexts["Playback advanced; page retained"].waitForExistence(timeout: 12))
        tapMenuControl("tabsButton")
        XCTAssertTrue(app.navigationBars["タブ 1"].waitForExistence(timeout: 8)); settlePresentation()
        let tile = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tabPreview-' AND label CONTAINS %@", "Live media fixture")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        let rect = tile.frame
        XCTAssertLessThan(rect.width, app.frame.width * 0.7, "The current page must become one grid card")
        func pixels() -> Data? {
            let image = app.screenshot().image
            guard let cg = image.cgImage else { return nil }
            let scale = CGFloat(cg.width) / app.frame.width
            let crop = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale).integral
            guard let piece = cg.cropping(to: crop), let data = piece.dataProvider?.data else { return nil }
            return data as Data
        }
        let before = pixels(); settlePresentation(); let after = pixels()
        XCTAssertNotNil(before); XCTAssertNotNil(after)
        XCTAssertNotEqual(before, after, "Live video/time pixels must change inside the card; a cached snapshot is insufficient")
        assertSelectedOutlineAbovePage(rect)
        tile.tap()
        XCTAssertTrue(app.buttons["Check overview playback"].waitForExistence(timeout: 8)); app.buttons["Check overview playback"].tap()
        XCTAssertTrue(app.staticTexts["Playback advanced; page retained"].waitForExistence(timeout: 12))
        // Leave another real playing page behind the native Home tab. Only the
        // selected Home card may move while the live video card stays fixed.
        tapMenuControl("menuButton"); tapMenuControl("新しいタブ")
        tapMenuControl("tabsButton")
        XCTAssertTrue(app.navigationBars["タブ 2"].waitForExistence(timeout: 8)); settlePresentation()
        XCTAssertTrue(tile.waitForExistence(timeout: 5)); tile.tap()
        XCTAssertTrue(app.buttons["Check overview playback"].waitForExistence(timeout: 8))
        app.buttons["Check overview playback"].tap()
        XCTAssertTrue(app.staticTexts["Playback advanced; page retained"].waitForExistence(timeout: 12))
        let result = app.staticTexts["overviewMotionResult"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        let status = result.label
        for required in ["open2 close2", "frozentrue", "peerstrue", "monotonetrue", "outlinetrue", "observedtrue"] {
            XCTAssertTrue(status.contains(required), "Actual presentation layers and the original document must remain continuous: \(status)")
        }
        XCTAssertFalse(status.contains("samples0"), "Must observe actual animation frames")
    }

    private func assertSelectedOutlineAbovePage(_ rect: CGRect) {
        let image = app.screenshot().image
        guard let cg = image.cgImage else { XCTFail("Missing screenshot"); return }
        let scale = CGFloat(cg.width) / app.frame.width
        // Sample the straight body edges over the live WebView, away from the
        // header/corners and any test-only status overlay.
        for x in [rect.minX + 1.5, rect.maxX - 1.5] {
            var blue = 0
            for fraction in [0.25, 0.4, 0.55] {
                let sample = CGRect(x: x * scale, y: (rect.minY + rect.height * fraction) * scale, width: 1, height: 1).integral
                guard let pixel = cg.cropping(to: sample) else { XCTFail("Missing edge pixel"); return }
                var rgba = [UInt8](repeating: 0, count: 4)
                let drawn = rgba.withUnsafeMutableBytes { bytes -> Bool in
                    guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
                    context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1)); return true
                }
                XCTAssertTrue(drawn)
                if rgba[2] > 170 && Int(rgba[2]) > Int(rgba[0]) + 60 && Int(rgba[2]) > Int(rgba[1]) + 35 { blue += 1 }
            }
            XCTAssertEqual(blue, 3, "The selected blue stroke must be visible above both sides of the live page")
        }
    }

    func testVideoFullscreenFollowsAspectAndRespectsPauseAndToggle() {
        func waitForShape(landscape: Bool) {
            let predicate = NSPredicate { _, _ in
                landscape ? self.app.frame.width > self.app.frame.height : self.app.frame.height > self.app.frame.width
            }
            expectation(for: predicate, evaluatedWith: app)
            waitForExpectations(timeout: 10)
        }
        func fullscreenCloseButton() -> XCUIElement {
            let close = app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "完了", "Close", "閉じる"])).firstMatch
            if !close.waitForExistence(timeout: 3) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
            XCTAssertTrue(close.waitForExistence(timeout: 5), "Must be actual native video fullscreen")
            return close
        }
        func closeFullscreen() {
            let close = fullscreenCloseButton()
            settlePresentation(); close.tap()
            XCTAssertTrue(app.buttons["Check video state"].waitForExistence(timeout: 8))
        }
        XCTAssertTrue(app.buttons["Play wide"].waitForExistence(timeout: 10))
        app.buttons["Play wide"].tap()
        app.buttons["videoTiltHorizontal"].tap()
        settlePresentation()
        app.buttons["Check video state"].tap()
        XCTAssertTrue(app.staticTexts["Fullscreen count 0; continued false; wide paused false"].exists)
        app.buttons["videoOn"].tap()
        settlePresentation()
        app.buttons["videoTiltHorizontal"].tap()
        waitForShape(landscape: true)
        closeFullscreen()
        waitForShape(landscape: false)
        app.buttons["Check video state"].tap()
        // Closing the native player may pause on iOS; do not override that
        // user action. Progress while fullscreen is asserted independently.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Fullscreen count 1; continued true;")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["Play wide"].tap(); settlePresentation()
        app.buttons["Pause wide"].tap()
        app.buttons["videoTiltPortrait"].tap(); settlePresentation()
        app.buttons["videoTiltHorizontal"].tap(); settlePresentation()
        app.buttons["Check video state"].tap()
        XCTAssertTrue(app.staticTexts["Fullscreen count 1; continued true; wide paused true"].exists)
        // Return the physical-tilt policy to portrait while preparing the
        // manual-fullscreen case, so playing the tall clip does not auto-enter.
        app.buttons["videoTiltPortrait"].tap()
        app.buttons["Show tall"].tap()
        XCTAssertTrue(app.staticTexts["Tall ready"].waitForExistence(timeout: 10), "A hidden paused player may defer metadata loading until play on iOS")
        app.buttons["Tall fullscreen"].tap()
        _ = fullscreenCloseButton()
        waitForShape(landscape: false)
        XCUIDevice.shared.orientation = .landscapeLeft
        settlePresentation()
        let status = app.staticTexts["videoOrientationStatus"]
        if status.exists { print("Video orientation after physical rotation: " + status.label) }
        waitForShape(landscape: false)
        settlePresentation()
        XCTAssertGreaterThan(app.frame.height, app.frame.width, "Portrait video must stay portrait in real fullscreen")
        closeFullscreen()
        XCUIDevice.shared.orientation = .portrait; settlePresentation()
        app.buttons["videoOff"].tap()
        app.buttons["Check video state"].tap()
        XCTAssertTrue(app.staticTexts["Fullscreen count 2; continued true; wide paused true"].exists)
    }

    func testStandardFullscreenEntersAndExitsWithoutLosingPage() {
        XCTAssertTrue(app.buttons["Play standard video"].waitForExistence(timeout: 30))
        for embedded in [false, true] {
            if embedded { tapMenuControl("Show embedded player") }
            tapMenuControl("Play standard video")
            let playing = embedded ? "Embedded Standard video playing" : "Standard video playing"
            XCTAssertTrue(app.staticTexts[playing].waitForExistence(timeout: 15))
            for count in 1...2 {
                if count > 1 { tapMenuControl("Play standard video") }
                tapMenuControl("Enter standard fullscreen")
                let exit = app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "完了", "Close", "閉じる"])).firstMatch
                if !exit.waitForExistence(timeout: 5) { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
                XCTAssertTrue(exit.waitForExistence(timeout: 8), "Page requests must enter the actual native video player without Element Fullscreen's warning")
                XCUIDevice.shared.orientation = count == 1 ? .landscapeLeft : .portrait
                settlePresentation()
                XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'Swipe down to exit' OR label CONTAINS '下にスワイプして'")).firstMatch.exists)
                exit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                let ended = (embedded ? "Embedded " : "") + "Standard fullscreen ended \(count); advanced true; retained true"
                XCTAssertTrue(app.staticTexts[ended].waitForExistence(timeout: 10), "Exit must restore the same playing document after a real orientation/layout change")
            }
            XCUIDevice.shared.orientation = .portrait; settlePresentation()
        }
        tapMenuControl("tabsButton")
        let overviewBar = app.navigationBars.firstMatch
        XCTAssertTrue(overviewBar.waitForExistence(timeout: 8))
        XCTAssertEqual(overviewBar.identifier, "タブ 1")
        tapMenuControl("完了")
        XCTAssertTrue(app.buttons["Enter standard fullscreen"].waitForExistence(timeout: 8), "Normal browser controls must still work after returning from both fullscreen players")
    }

    func testPasswordVaultImportsLocksAndFillsOnlyOnRequest() {
        func reveal(_ button: XCUIElement, upward: Bool) {
            for _ in 0..<4 {
                // SwiftUI may call a partly clipped row hittable even when its
                // actual tap point is under the home indicator. Require the
                // whole button inside the content area before interacting.
                if button.exists {
                    let rect = button.frame, window = app.frame
                    if button.isHittable && rect.minY > window.minY + 110 && rect.maxY < window.maxY - 110 { return }
                }
                if upward { app.swipeUp() } else { app.swipeDown() }
            }
            XCTFail("The requested vault control must be fully visible")
        }
        XCTAssertTrue(app.staticTexts["Password fixture"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["unlockAndFillPasswordButton"].exists, "Candidates appear only for a focused login field")
        app.buttons["passwordVaultFixtureButton"].tap()
        app.buttons["unlockPasswordVaultButton"].tap()
        let importButton = app.buttons["importPasswordFixtureButton"]
        reveal(importButton, upward: true); importButton.tap()
        let confirm = app.buttons["confirmPasswordImportButton"]
        reveal(confirm, upward: true); confirm.tap()
        let record = app.buttons["passwordRecord-127.0.0.1"]
        reveal(record, upward: false)
        XCTAssertEqual(app.buttons.matching(identifier: "passwordRecord-127.0.0.1").count, 1, "The import must actually be committed")
        // Duplicate import goes through the same parser/merge path.
        reveal(importButton, upward: false); importButton.tap()
        reveal(confirm, upward: true); confirm.tap()
        reveal(record, upward: false)
        XCTAssertEqual(app.buttons.matching(identifier: "passwordRecord-127.0.0.1").count, 1)
        let lock = app.buttons["lockPasswordVaultButton"]
        reveal(lock, upward: true); lock.tap()
        XCTAssertTrue(app.buttons["unlockPasswordVaultButton"].waitForExistence(timeout: 5))
        app.buttons["unlockPasswordVaultButton"].tap()
        let fill = app.buttons["fillSavedPasswordButton"]
        XCTAssertTrue(fill.waitForExistence(timeout: 5), "The encrypted vault must retain its record after locking and reopening")
        fill.tap()
        XCTAssertTrue(app.buttons["Check password fill"].waitForExistence(timeout: 5))
        app.buttons["Check password fill"].tap()
        XCTAssertTrue(app.staticTexts["Fields filled; not submitted"].waitForExistence(timeout: 5))
        app.buttons["passwordVaultFixtureButton"].tap()
        XCTAssertTrue(app.buttons["unlockPasswordVaultButton"].waitForExistence(timeout: 5))
        app.buttons["unlockPasswordVaultButton"].tap()
        app.navigationBars["パスワード"].buttons["閉じる"].tap()
        settlePresentation()
        tapMenuControl("Reset login form")
        XCTAssertTrue(app.staticTexts["Fields empty"].waitForExistence(timeout: 5))
        let loginUser = app.textFields["Fixture username"]
        loginUser.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        let inline = app.buttons["inlineSavedPasswordButton"]
        XCTAssertTrue(inline.waitForExistence(timeout: 5))
        // Keyboard AX covers the letter keys, excluding WebKit's previous/
        // next/Done accessory and the system Passwords QuickType row.
        let accessory = app.toolbars["Toolbar"]
        let keyboardTop = accessory.exists ? min(accessory.frame.minY, app.keyboards.firstMatch.frame.minY) : app.keyboards.firstMatch.frame.minY
        XCTAssertEqual(app.buttons["passwordKeyboardDismissButton"].frame.maxY, keyboardTop, accuracy: 2)
        XCTAssertLessThanOrEqual(inline.frame.maxY, keyboardTop)
        XCTAssertGreaterThan(inline.frame.maxY, keyboardTop - 44)
        XCTAssertTrue(app.staticTexts["keyboardSiteLabel"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["addressField"].exists)
        XCTAssertTrue(app.buttons["menuButton"].exists)
        XCTAssertLessThanOrEqual(app.buttons["menuButton"].frame.maxY, app.buttons["passwordKeyboardDismissButton"].frame.minY + 1)
        XCTAssertTrue(app.staticTexts["System field focused; hints ready"].waitForExistence(timeout: 8))
        inline.tap()
        XCTAssertTrue(app.staticTexts["Fields filled; not submitted"].waitForExistence(timeout: 5))
        app.buttons["passwordKeyboardDismissButton"].tap()
        app.buttons["Reset login form"].tap()
        XCTAssertTrue(app.staticTexts["Fields empty"].waitForExistence(timeout: 5))
        app.buttons["enableAutomaticPasswordFixtureButton"].tap()
        XCTAssertTrue(app.staticTexts["Fields filled; not submitted"].waitForExistence(timeout: 8), "Unlocked opt-in mode must fill without another selection and must not submit")
        app.buttons["Reset login form"].tap()
        XCTAssertTrue(app.staticTexts["Fields empty"].waitForExistence(timeout: 5))
        let username = app.textFields["Fixture username"]
        username.tap()
        username.typeText("my-edit")
        app.buttons["passwordKeyboardDismissButton"].tap()
        XCTAssertTrue(app.staticTexts["User edit retained"].waitForExistence(timeout: 5))
        app.buttons["Username-only step"].tap()
        XCTAssertTrue(app.staticTexts["Username step filled; not submitted"].waitForExistence(timeout: 8))
        // A new signup is offered at real user submit, with no manager visit.
        app.buttons["lockPasswordFixtureButton"].tap()
        app.buttons["Registration form"].tap()
        app.textFields["Fixture username"].tap()
        app.textFields["Fixture username"].typeText("new-account")
        app.secureTextFields["New password"].tap()
        app.secureTextFields["New password"].typeText("registered-fixture")
        app.secureTextFields["Confirm password"].tap()
        app.secureTextFields["Confirm password"].typeText("registered-fixture")
        app.buttons["Submit credentials"].tap()
        let unlockSave = app.buttons["unlockPasswordSaveButton"]
        XCTAssertTrue(unlockSave.waitForExistence(timeout: 5)); unlockSave.tap()
        let save = app.buttons["confirmPasswordSaveButton"]
        XCTAssertTrue(save.waitForExistence(timeout: 5)); XCTAssertEqual(save.label, "保存"); save.tap()
        XCTAssertFalse(app.navigationBars["パスワード"].exists)
        app.buttons["Login form"].tap()
        app.textFields["Fixture username"].tap()
        let newAccount = app.buttons.matching(identifier: "inlineSavedPasswordButton").matching(NSPredicate(format: "label CONTAINS %@", "new-account")).firstMatch
        XCTAssertTrue(newAccount.waitForExistence(timeout: 5)); newAccount.tap()
        XCTAssertTrue(app.staticTexts["New account filled; not submitted"].waitForExistence(timeout: 5))
        app.buttons["passwordKeyboardDismissButton"].tap()
        app.buttons["Change password form"].tap()
        app.textFields["Fixture username"].tap(); app.textFields["Fixture username"].typeText("new-account")
        app.secureTextFields["New password"].tap(); app.secureTextFields["New password"].typeText("updated-fixture")
        app.secureTextFields["Confirm password"].tap(); app.secureTextFields["Confirm password"].typeText("updated-fixture")
        app.buttons["Submit credentials"].tap()
        XCTAssertTrue(save.waitForExistence(timeout: 5)); XCTAssertEqual(save.label, "更新"); save.tap()
        app.buttons["Login form"].tap(); app.textFields["Fixture username"].tap()
        XCTAssertTrue(newAccount.waitForExistence(timeout: 5)); newAccount.tap()
        XCTAssertTrue(app.staticTexts["Updated account filled; not submitted"].waitForExistence(timeout: 5))
        app.buttons["passwordKeyboardDismissButton"].tap()
        app.buttons["Login form"].tap() // Clear DOM values before testing encrypted lock/read/fill.
        app.buttons["lockPasswordFixtureButton"].tap()
        app.textFields["Fixture username"].tap()
        let unlockFill = app.buttons["unlockAndFillPasswordButton"]
        XCTAssertTrue(unlockFill.waitForExistence(timeout: 5)); unlockFill.tap()
        XCTAssertTrue(newAccount.waitForExistence(timeout: 5)); newAccount.tap()
        XCTAssertTrue(app.staticTexts["Updated account filled; not submitted"].waitForExistence(timeout: 5), "Encrypted records must survive lock/unlock and remain directly fillable")

        app.buttons["passwordKeyboardDismissButton"].tap()
        app.buttons["Login form"].tap()
        app.buttons["Move focus after fill"].tap()
        app.textFields["Fixture username"].tap()
        XCTAssertTrue(newAccount.waitForExistence(timeout: 5)); newAccount.tap()
        XCTAssertTrue(app.staticTexts["Updated account filled; not submitted"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts["入力できませんでした"].exists, "Successful fill must survive a site's synchronous focus change")
    }

    func testLockedViewportChromeAndBoundedRecovery() {
        XCTAssertTrue(app.staticTexts["Locked viewport"].waitForExistence(timeout: 20))
        let field = app.textFields["addressField"]
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            for upward in [true, false] {
                if field.exists { app.buttons["hideChromeButton"].tap() }
                XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !field.exists }, object: nil)], timeout: 5), .completed)
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: upward ? 0.65 : 0.3))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: upward ? 0.3 : 0.65))
                start.press(forDuration: 0.03, thenDragTo: end)
                XCTAssertTrue(field.waitForExistence(timeout: 8), "Actual finger input must restore bars even when touchmove is cancelled and the viewport cannot move")
            }
        }
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        app.buttons["hideChromeButton"].tap()
        app.buttons["simulatePageTerminationButton"].tap()
        let count = app.staticTexts["automaticPageRecoveryCount"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in count.label == "1" }, object: nil)], timeout: 10), .completed)
        XCTAssertTrue(app.staticTexts["Locked viewport"].waitForExistence(timeout: 10))
        XCTAssertTrue(field.exists, "Recovery must keep browser controls visible")
        app.buttons["loadUnavailablePageButton"].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in count.label == "2" }, object: nil)], timeout: 15), .completed)
        let tabs = app.buttons["failedPageTabsButton"]
        XCTAssertTrue(tabs.waitForExistence(timeout: 10))
        XCTAssertTrue(field.exists)
        app.buttons["hideChromeButton"].tap(); XCTAssertTrue(field.exists, "A failed page must keep its escape controls")
        tabs.tap()
        XCTAssertTrue(app.navigationBars["タブ 1"].waitForExistence(timeout: 5))
    }

    func testAppPromotionSuppressionPreservesLoginAndCanBeDisabled() {
        XCTAssertTrue(app.staticTexts["Browser choice used"].waitForExistence(timeout: 20))
        app.buttons["Check compatibility"].tap()
        XCTAssertTrue(app.staticTexts["Promotion removed; content usable"].waitForExistence(timeout: 8))
        app.buttons["Underlying action"].tap()
        XCTAssertTrue(app.staticTexts["Underlying action worked"].exists)
        app.buttons["Show login"].tap()
        XCTAssertTrue(app.staticTexts["Login remains"].waitForExistence(timeout: 5))
        app.buttons["Close login"].tap()
        app.buttons["toggleAppPromotionFixtureButton"].tap()
        app.buttons["reloadResilienceFixtureButton"].tap()
        XCTAssertTrue(app.staticTexts["Use the Reddit app"].waitForExistence(timeout: 10), "Disabling the feature must preserve the original app prompt after reload")
        app.buttons["toggleAppPromotionFixtureButton"].tap()
        XCTAssertTrue(app.staticTexts["Browser choice used"].waitForExistence(timeout: 10))
        app.buttons["Check compatibility"].tap()
        XCTAssertTrue(app.staticTexts["Promotion removed; content usable"].waitForExistence(timeout: 8))
    }

    func testPerSourceVolumeAndMuteUseIndependentRealPlayers() {
        let openMixer = app.buttons["audioMixerFixtureButton"]
        XCTAssertTrue(app.buttons["Play first"].waitForExistence(timeout: 20))
        app.buttons["Play first"].tap(); app.buttons["Play second"].tap()
        openMixer.tap()
        let firstMute = app.switches["audioMute-1"], secondMute = app.switches["audioMute-2"]
        XCTAssertTrue(firstMute.waitForExistence(timeout: 8)); XCTAssertTrue(secondMute.exists)
        firstMute.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in firstMute.value as? String == "1" }, object: nil)], timeout: 5), .completed)
        XCTAssertEqual(secondMute.value as? String, "0", "Muting one DOM player must not mute its sibling")
        firstMute.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        var firstAppliedValue: String?
        for id in ["1", "2"] {
            let enable = app.buttons["enableAudioGain-" + id]
            if !enable.isHittable { app.swipeUp() }
            enable.tap()
            let confirm = app.buttons["読み直して再生して有効化"]
            XCTAssertTrue(confirm.waitForExistence(timeout: 5)); confirm.tap()
            openMixer.tap()
            let slider = app.sliders["audioGain-" + id]
            XCTAssertTrue(slider.waitForExistence(timeout: 18), "Only successful CORS reloads may expose a gain slider")
            if !slider.isHittable { app.swipeUp() }
            slider.adjust(toNormalizedSliderPosition: id == "1" ? 0.25 : 0.75)
            let expected = id == "1" ? 25 : 75
            let applied = NSPredicate { _, _ in
                let text = slider.value as? String ?? ""
                let value = Int(text.replacingOccurrences(of: "%", with: "")) ?? -100
                return abs(value - expected) <= 3
            }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: applied, object: nil)], timeout: 6), .completed,
                           "Read back the actual GainNode parameter, not just the slider's requested value")
            if id == "1" { firstAppliedValue = slider.value as? String }
        }
        let firstGain = app.sliders["audioGain-1"]
        XCTAssertEqual(firstGain.value as? String, firstAppliedValue, "Changing the second source must preserve the first gain")
        app.navigationBars["音声ミキサー"].buttons["閉じる"].tap()
        app.buttons["Play third"].tap()
        openMixer.tap()
        app.swipeUp()
        XCTAssertTrue(app.buttons["enableAudioGain-3"].waitForExistence(timeout: 10), "Explicitly load the third player's metadata before enabling its CORS check")
        app.buttons["enableAudioGain-3"].tap()
        let confirm = app.buttons["読み直して再生して有効化"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5)); confirm.tap()
        openMixer.tap()
        app.swipeUp()
        let failure = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "CORS・サイト側の制御などで有効化できませんでした。")).firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 18), "An actual CORS-denied media load must restore the old loader without routing to Web Audio")
        XCTAssertFalse(app.sliders["audioGain-3"].exists)
        app.buttons["resetAudioRouteButton"].tap()
        app.buttons["再読込して制御を解除"].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !self.app.sliders["audioGain-1"].exists && !self.app.sliders["audioGain-2"].exists }, object: nil)], timeout: 10), .completed)
        app.navigationBars["音声ミキサー"].buttons["閉じる"].tap()
        XCTAssertTrue(app.buttons["Play first"].waitForExistence(timeout: 8))
    }

    func testBackgroundVideoAudioContinuesAcrossHomeAndRespectsPause() {
        func audioSettings() {
            tapMenuControl("menuButton"); tapMenuControl("設定"); tapMenuControl("audioMixingSettingsLink")
        }
        func closeAudioSettings() {
            app.navigationBars["音声・バックグラウンド再生"].buttons["設定"].tap()
            tapMenuControl("閉じる")
        }
        func pressVideoControl(play: Bool) {
            let label = play ? "Play background video" : "Pause background video"
            if app.buttons[label].exists { tapMenuControl(label); return }
            // Cross-origin frame AX can omit descendants. Send an actual touch
            // to the fixed fixture's button: 32pt status +180pt video +32pt
            // button centre. Success still requires real frame media state.
            let host = app.otherElements["webContent"]
            XCTAssertGreaterThan(host.frame.height, 300)
            host.coordinate(withNormalizedOffset: CGVector(dx: play ? 0.25 : 0.75, dy: 0))
                .withOffset(CGVector(dx: 0, dy: 244)).tap()
        }
        func visitHome(seconds: TimeInterval) {
            XCUIDevice.shared.press(.home)
            Thread.sleep(forTimeInterval: seconds)
            let home = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            home.name = "OS screen after Home"; home.lifetime = .keepAlways; add(home)
            print("Home state: app=\(app.state.rawValue); springboard=\(XCUIApplication(bundleIdentifier: "com.apple.springboard").state.rawValue)")
            app.activate()
        }
        audioSettings()
        let toggle = app.switches["backgroundAudioToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        if toggle.value as? String != "1" { toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap() }
        XCTAssertEqual(toggle.value as? String, "1")
        closeAudioSettings()
        // The controlled page loads through the normal store at startup with
        // unrelated filter compilation disabled by BOTH Debug fixture flags.
        XCTAssertTrue(app.staticTexts["Embedded video ready"].waitForExistence(timeout: 60))
        pressVideoControl(play: true)
        XCTAssertTrue(app.staticTexts["Embedded video playing"].waitForExistence(timeout: 15))
        // Allow one real metadata sample, then use the actual OS Home action.
        // Compare the original player's media clock with time spent hidden,
        // not just foreground progress after activation or a synthetic flag.
        settlePresentation()
        visitHome(seconds: 12)
        XCTAssertTrue(app.staticTexts["Embedded Background video advanced without PiP"].waitForExistence(timeout: 10))
        pressVideoControl(play: false)
        XCTAssertTrue(app.staticTexts["Embedded video paused"].waitForExistence(timeout: 5))
        // UIKit/WebKit can deliver hidden a few seconds after the Home touch.
        // Keep the mandatory >=6s trusted hidden interval for paused playback
        // too, rather than failing it solely on a late visibility notification.
        visitHome(seconds: 12)
        XCTAssertTrue(app.staticTexts["Embedded Background video remained paused"].waitForExistence(timeout: 8))
        audioSettings()
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "0")
        closeAudioSettings()
        relaunchPreservingData()
        audioSettings(); XCTAssertEqual(toggle.value as? String, "0")
    }

    func testConcurrentAudioPreferenceAndRealPlayersAcrossTabs() {
        tapMenuControl("preparePlaybackFixture")
        // Cold Simulator WK startup took 88s in run112. Repeated AX requests
        // preceded the actual GET; wait for real network delivery without AX
        // traffic first. This grants no autoplay or artificial page readiness.
        let received = expectation(description: "WebKit requested the actual audio fixture")
        let deadline = Date().addingTimeInterval(120)
        func poll() {
            fetchPlaybackRequestCount { count in
                DispatchQueue.main.async {
                    guard Date() < deadline else { return }
                    if let count, count > self.playbackRequestsBeforeLaunch { received.fulfill() }
                    else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { poll() } }
                }
            }
        }
        poll()
        wait(for: [received], timeout: 120)
        XCTAssertTrue(app.staticTexts["Concurrent A"].firstMatch.waitForExistence(timeout: 60))
        func settings() {
            tapMenuControl("menuButton"); tapMenuControl("設定")
            tapMenuControl("audioMixingSettingsLink")
        }
        func progress() -> (Double, Double, Bool, Bool) {
            let value = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9.]+,[0-9.]+,(true|false),(true|false)")).firstMatch.label
            let p = value.split(separator: ",").map(String.init)
            guard p.count == 4 else { return (0,0,false,false) }
            return (Double(p[0]) ?? 0,Double(p[1]) ?? 0,p[2] == "true",p[3] == "true")
        }
        func advance(first: Bool, second: Bool) {
            let start = progress()
            let condition = NSPredicate { _, _ in
                let p = progress()
                return p.2 == first && p.3 == second && (!first || p.0 > start.0 + 0.3) && (!second || p.1 > start.1 + 0.3)
            }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: condition, object: nil)], timeout: 8), .completed)
        }
        func closeSettings() {
            app.navigationBars["音声・バックグラウンド再生"].buttons["設定"].tap(); tapMenuControl("閉じる")
        }
        func setAudioToggle(_ id: String, _ on: Bool) {
            let row = app.switches[id], expected = on ? "1" : "0"
            XCTAssertTrue(row.waitForExistence(timeout: 8))
            if row.value as? String == expected { return }
            let inner = row.switches.firstMatch
            let control = inner.exists ? inner : row
            XCTAssertTrue(control.isEnabled)
            XCTAssertTrue(app.windows.firstMatch.frame.contains(control.frame))
            // SwiftUI exposes both a full-width row and a native UISwitch.
            // Drive the actual thumb, avoiding a stale outer-row hit point.
            let from = control.coordinate(withNormalizedOffset: CGVector(dx: on ? 0.25 : 0.75, dy: 0.5))
            let to = control.coordinate(withNormalizedOffset: CGVector(dx: on ? 0.75 : 0.25, dy: 0.5))
            from.press(forDuration: 0.1, thenDragTo: to)
            let applied = NSPredicate { _, _ in row.value as? String == expected }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: applied, object: nil)], timeout: 10), .completed,
                "The requested setting must actually be applied before testing playback")
        }
        func checkPlaybackPolicyAfterControlCenter(mixing: Bool) {
            let status = app.staticTexts["playbackAudioStatus"]
            XCTAssertTrue(status.waitForExistence(timeout: 5))
            let before = Int(status.label.components(separatedBy: "return").last ?? "") ?? -1
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.01))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.65))
            start.press(forDuration: 0.1, thenDragTo: end)
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let volume = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'volume' OR label CONTAINS '音量'")).firstMatch
            XCTAssertTrue(volume.waitForExistence(timeout: 10), "Must open the actual OS Control Center")
            let bottom = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
            bottom.press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
            let returned = NSPredicate { _, _ in
                guard status.exists else { return false }
                let label = status.label
                let count = Int(label.components(separatedBy: "return").last ?? "") ?? -1
                let type = mixing ? "ambient" : "auto"
                return count > before && label.contains("Native playback; Web \(type); mixtrue")
            }
            XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: returned, object: nil)], timeout: 10), .completed,
                "Native and Web sessions must retain playback after an actual inactive/active transition")
            advance(first: true, second: true)
        }
        settings()
        let toggle = app.switches["concurrentAudioToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        setAudioToggle("concurrentAudioToggle", true)
        XCTAssertEqual(toggle.value as? String, "1")
        app.navigationBars["音声・バックグラウンド再生"].buttons["設定"].tap()
        tapMenuControl("閉じる")
        let first = app.buttons["Play first"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10)); first.tap()
        advance(first: true, second: false)
        app.buttons["Play second"].firstMatch.tap(); advance(first: true, second: true)
        for (master, nonExclusive) in [(true, true), (true, false), (false, true), (false, false)] {
            settings()
            setAudioToggle("concurrentAudioToggle", true)
            setAudioToggle("nonExclusiveWebAudioToggle", nonExclusive)
            if !master { setAudioToggle("concurrentAudioToggle", false) }
            closeSettings(); checkPlaybackPolicyAfterControlCenter(mixing: master && nonExclusive)
        }
        settings()
        setAudioToggle("concurrentAudioToggle", true)
        setAudioToggle("nonExclusiveWebAudioToggle", true)
        closeSettings()
        tapMenuControl("menuButton"); tapMenuControl("新しいタブ")
        navigate("http://127.0.0.1:18765/concurrent-audio-b")
        XCTAssertTrue(app.staticTexts["Concurrent B"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(first.waitForExistence(timeout: 10)); first.tap(); advance(first: true, second: false)
        app.buttons["tabsButton"].tap(); app.buttons["Concurrent A"].tap()
        XCTAssertTrue(app.staticTexts["Concurrent A"].firstMatch.waitForExistence(timeout: 10))
        advance(first: true, second: true)
        app.buttons["Pause first"].firstMatch.tap(); advance(first: false, second: true)
        app.buttons["Pause both"].firstMatch.tap()
        app.buttons["tabsButton"].tap(); app.buttons["Concurrent B"].tap()
        XCTAssertTrue(app.staticTexts["Concurrent B"].firstMatch.waitForExistence(timeout: 10))
        advance(first: true, second: false)
        app.buttons["Pause both"].firstMatch.tap()
        XCUIDevice.shared.press(.home); relaunchPreservingData()
        settings(); XCTAssertEqual(toggle.value as? String, "1")
        setAudioToggle("concurrentAudioToggle", false); XCTAssertEqual(toggle.value as? String, "0")
    }

    func testSelectedTextSearchOpensAnAdjacentNewTab() {
        navigate("http://127.0.0.1:18765/selection-fixture")
        let select = app.webViews.buttons["Select sample text"]
        XCTAssertTrue(select.waitForExistence(timeout: 10)); select.tap()
        let search = app.buttons["selectedTextSearchButton"]
        XCTAssertTrue(search.waitForExistence(timeout: 5), "Selection must reach the public fallback UI")
        search.tap()
        let field = app.textFields["addressField"]
        let expected = "日本語 C++ & # %2B"
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in field.value as? String == expected }, object: nil)], timeout: 5), .completed)
        app.buttons["tabsButton"].tap()
        XCTAssertTrue(app.navigationBars["タブ 2"].waitForExistence(timeout: 5))
        let original = app.buttons["Selection fixture"]
        XCTAssertTrue(original.exists, "Searching must retain the original tab")
    }

    func testOrdinaryLinkAndFormStayInBrowserWithoutFrameInterruption() {
        navigate("http://127.0.0.1:18765/navigation-fixture")
        let page = app.webViews.firstMatch
        XCTAssertTrue(page.links["Browser link"].waitForExistence(timeout: 10))
        page.links["Browser link"].tap()
        XCTAssertTrue(page.staticTexts["Local connection /linked"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'フレームの読み込み' OR label CONTAINS 'Frame load interrupted'")).firstMatch.exists)
        navigate("http://127.0.0.1:18765/navigation-fixture")
        XCTAssertTrue(page.buttons["Submit POST"].waitForExistence(timeout: 10)); page.buttons["Submit POST"].tap()
        XCTAssertTrue(page.staticTexts["POST kept: value=one"].waitForExistence(timeout: 10))
    }

    private func openExternalFixture(_ name: String) {
        // XCUIApplication.open can launch without delivering its URL on this
        // SDK and always relaunches. simctl uses the real OS URL dispatch path.
        let finished = expectation(description: "System delivered external URL")
        URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:18765/test-open-" + name)!) { _, response, error in
            XCTAssertNil(error)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
            finished.fulfill()
        }.resume()
        wait(for: [finished], timeout: 20)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let open = springboard.alerts.buttons.matching(NSPredicate(format: "label == 'Open' OR label == '開く'")).firstMatch
        let deadline = Date().addingTimeInterval(150)
        while Date() < deadline {
            if open.exists {
                open.tap()
                // Wait for the OS to finish launching with its URL context.
                // activate/launch can start a new process without that URL.
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 90))
            }
            if app.state == .runningForeground {
                if name == "invalid", app.alerts["お知らせ"].exists { return }
                let label = name == "cold" ? "Local connection /external-cold?a=1&b=2" : "Local connection /external-warm"
                if name != "invalid", app.webViews.staticTexts[label].exists { return }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        print("External dispatch failed; target state: \(app.state.rawValue); system UI: \(springboard.debugDescription)")
        XCTFail("The OS URL dispatch must display the requested destination or invalid-input alert")
    }
    func test00ExternalURLColdLaunchBackgroundAndInvalidInput() {
        // Run the OS-delivery prerequisite first and stop cascading UI work if
        // it leaves a system prompt or unavailable fixture behind.
        Self.launchFailure = true
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        openExternalFixture("cold")
        XCTAssertTrue(app.webViews.staticTexts["Local connection /external-cold?a=1&b=2"].waitForExistence(timeout: 15))
        XCUIDevice.shared.press(.home)
        openExternalFixture("warm")
        XCTAssertTrue(app.webViews.staticTexts["Local connection /external-warm"].waitForExistence(timeout: 15))
        app.buttons["tabsButton"].tap()
        XCTAssertTrue(app.navigationBars["タブ 3"].waitForExistence(timeout: 5))
        tapMenuControl("閉じる")
        openExternalFixture("invalid")
        XCTAssertTrue(app.alerts["お知らせ"].waitForExistence(timeout: 5))
        app.alerts.buttons["OK"].tap()
        app.buttons["tabsButton"].tap()
        XCTAssertTrue(app.navigationBars["タブ 3"].waitForExistence(timeout: 5))
        Self.launchFailure = false
    }

    func testFavoriteDragReordersAndSettingsEditsLatestDataAfterRestart() {
        app.terminate(); app.launchArguments = ["--ui-testing", "--ui-no-fixture", "--ui-home-background"]; app.launch()
        let favorites = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'favorite-'"))
        XCTAssertTrue(favorites.element(boundBy: 2).waitForExistence(timeout: 10))
        let first = favorites.element(boundBy: 0), third = favorites.element(boundBy: 2)
        let firstID = first.identifier, thirdID = third.identifier
        first.press(forDuration: 0.7, thenDragTo: third, withVelocity: .slow, thenHoldForDuration: 0.5)
        let moved = app.buttons[firstID], target = app.buttons[thirdID]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in moved.frame.minX > target.frame.minX }, object: nil)], timeout: 5), .completed)
        tapMenuControl("menuButton"); app.buttons["設定"].tap(); tapMenuControl("favoritesSettingsLink")
        let row = app.buttons["favoriteEditor-" + firstID.replacingOccurrences(of: "favorite-", with: "")]
        XCTAssertTrue(row.waitForExistence(timeout: 5)); row.tap()
        let title = app.textFields["タイトル"]; XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap(); title.press(forDuration: 1.1)
        if app.menuItems["Select All"].exists { app.menuItems["Select All"].tap() }
        else if app.menuItems["すべてを選択"].exists { app.menuItems["すべてを選択"].tap() }
        else { title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: (title.value as? String ?? "").count)) }
        title.typeText("Edited favorite")
        app.buttons["保存"].tap()
        XCUIDevice.shared.press(.home); app.terminate()
        app.launchArguments = ["--ui-testing", "--ui-keep-data", "--ui-no-fixture"]; app.launch()
        XCTAssertTrue(app.buttons[firstID].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons[firstID].label.contains("Edited favorite"))
        XCTAssertGreaterThan(app.buttons[firstID].frame.minX, app.buttons[thirdID].frame.minX)
    }

    func testHomeSearchSuggestionsCanBeEnabledAndDisabled() {
        app.terminate(); app.launchArguments = ["--ui-testing", "--ui-no-fixture", "--ui-suggestion-fixture"]; app.launch()
        tapMenuControl("menuButton"); app.buttons["設定"].tap()
        let toggle = app.switches["searchSuggestionsToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5)); XCTAssertEqual(toggle.value as? String, "0")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        app.navigationBars["設定"].buttons["閉じる"].tap()
        let field = app.textFields["addressField"]; field.tap(); field.typeText("browser")
        XCTAssertTrue(app.buttons["searchCandidate-browser one"].waitForExistence(timeout: 5))
        app.buttons["searchCandidate-browser one"].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in (field.value as? String) == "browser one" }, object: nil)], timeout: 5), .completed)
        tapMenuControl("menuButton"); app.buttons["設定"].tap()
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        app.navigationBars["設定"].buttons["閉じる"].tap()
        tapMenuControl("menuButton"); app.buttons["ホーム"].tap()
        field.tap(); field.typeText("hidden")
        XCTAssertFalse(app.otherElements["homeSearchSuggestions"].exists)
    }

    // Runs in Release: no Debug launch fixture, auth bypass or reserved inset.
    func testReleaseBrowsingLayoutAndPageInteraction() {
        let field = app.textFields["addressField"]
        let menu = app.buttons["menuButton"]
        func checkControls() {
            XCTAssertTrue(field.isHittable)
            for control in [field, menu] {
                XCTAssertGreaterThan(control.frame.minY, app.frame.minY)
                XCTAssertLessThanOrEqual(control.frame.maxY, app.frame.maxY - 15)
            }
            // Menu wrappers have no AX hit point on this simulator; verify a
            // physical tap opens Settings and returns to the same page instead.
            tapMenuControl("menuButton")
            app.buttons["設定"].tap()
            XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 5))
            app.navigationBars["設定"].buttons["閉じる"].tap()
        }
        checkControls()
        navigate("http://127.0.0.1:18765/layout-fixture")
        let surface = app.otherElements["webContent"]
        // WKWebView has nested AX wrappers; query the unique fixture button globally.
        let button = app.buttons["Check visible page"]
        XCTAssertTrue(button.waitForExistence(timeout: 20))
        XCTAssertTrue(button.isHittable)
        XCTAssertGreaterThan(surface.frame.height, 250)
        XCTAssertLessThanOrEqual(surface.frame.maxY, field.frame.minY)
        button.tap()
        XCTAssertTrue(app.staticTexts["Visible page responded"].waitForExistence(timeout: 5))
        let input = app.textFields["Layout username"]
        input.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8))
        input.typeText("layout-fixture-user")
        let site = app.staticTexts["keyboardSiteLabel"]
        XCTAssertTrue(site.waitForExistence(timeout: 5))
        XCTAssertEqual(site.label, "http://127.0.0.1:18765")
        XCTAssertFalse(field.exists)
        XCTAssertTrue(menu.exists)
        XCTAssertTrue(app.buttons["bookmarksButton"].exists)
        XCTAssertLessThanOrEqual(site.frame.maxY, menu.frame.minY + 1)
        XCTAssertGreaterThan(surface.frame.height, 80)
        XCTAssertLessThanOrEqual(surface.frame.maxY, app.keyboards.firstMatch.frame.minY)
        button.tap()
        settlePresentation()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(site.exists)
        checkControls()
        XCUIDevice.shared.orientation = .landscapeLeft
        settlePresentation()
        // Landscape begins with hidden chrome; the page must remain visible.
        XCTAssertTrue(button.isHittable)
        XCTAssertGreaterThan(surface.frame.width, surface.frame.height)
        button.tap()
        XCUIDevice.shared.orientation = .portrait
        settlePresentation()
        app.swipeDown()
        checkControls()
    }

    func testWebKitRendersAndExecutesOfflinePage() {
        let page = app.webViews.firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 15))
        let button = page.buttons["ページ内ボタン"]
        XCTAssertTrue(button.waitForExistence(timeout: 15))
        button.tap()
        XCTAssertTrue(page.staticTexts["操作成功"].waitForExistence(timeout: 5))
    }

    func testNewTabAndPrivateMode() {
        tapMenuControl("menuButton")
        app.buttons["新しいプライベートタブ"].tap()
        XCTAssertTrue(app.staticTexts["プライベートブラウズ"].waitForExistence(timeout: 5))
        app.buttons["tabsButton"].tap()
        XCTAssertTrue(app.navigationBars["タブ 2"].waitForExistence(timeout: 5))
    }

    func testSettingsCanBeReachedAndToolbarPositionChanged() {
        tapMenuControl("menuButton")
        app.buttons["設定"].tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 5))
        tapMenuControl("toolbarPositionPicker")
        app.buttons["上"].tap()
        app.navigationBars["設定"].buttons["閉じる"].tap()
        XCTAssertTrue(app.buttons["menuButton"].exists)
        XCTAssertLessThan(app.textFields["addressField"].frame.maxY, app.webViews.firstMatch.frame.minY)
    }

    func testAddressBarRejectsExecutableScheme() {
        let field = app.textFields["addressField"]
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        settlePresentation()
        app.buttons["入力を消去"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(["", "URLまたは検索語"].contains(field.value as? String ?? ""))
        field.typeText("javascript:alert(1)\n")
        XCTAssertTrue(app.alerts["お知らせ"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.alerts.staticTexts["アドレス欄ではHTTP・HTTPSのURLを開けます。"].exists)
    }

    private func tapMenuControl(_ identifier: String) {
        let control = app.buttons[identifier]
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        // On Xcode 16.4 / iOS 18.5, SwiftUI Menu's accessibility wrappers
        // report no hit point, including their UIKit descendants. Screenshots
        // confirm the control is visible. Send a physical touch at its centre
        // and verify the resulting menu/action in the calling test.
        XCTAssertTrue(control.isEnabled)
        let frame = control.frame
        XCTAssertGreaterThan(frame.width, 0)
        XCTAssertGreaterThan(frame.height, 0)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(frame), "Menu must be inside the visible window")
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    func testUpdateNotificationPreferenceCanBeTurnedOnAndOff() {
        tapMenuControl("menuButton")
        app.buttons["設定"].tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 5))
        tapMenuControl("updateSettingsLink")
        XCTAssertTrue(app.navigationBars["アプリの更新"].waitForExistence(timeout: 5))
        let toggle = app.switches["updateNotificationsToggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "0")
    }
    func testShareSheetContainsActionsRatherThanBlankContent() {
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 10))
        tapMenuControl("menuButton")
        app.buttons["共有"].tap()
        let copy = app.cells.matching(NSPredicate(format: "label == 'Copy' OR label == 'コピー'")).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 10), "Share sheet must contain a copy action for the current page URL")
        copy.tap()
        tapMenuControl("menuButton"); app.buttons["共有"].tap()
        XCTAssertTrue(copy.waitForExistence(timeout: 10), "Sharing must work a second time")
    }

    func testFavoriteHomeAndBookmarkFolders() {
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["オフラインのテストページ"].waitForExistence(timeout: 10))
        tapMenuControl("menuButton"); app.buttons["ブックマークに追加"].tap()
        tapMenuControl("menuButton"); app.buttons["お気に入りに追加"].tap()
        tapMenuControl("menuButton"); app.buttons["ホーム"].tap()
        XCTAssertTrue(app.staticTexts["お気に入り"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["テストページ"].exists)
        app.buttons["bookmarksButton"].tap()
        XCTAssertTrue(app.navigationBars["ブックマーク"].waitForExistence(timeout: 5))
        tapMenuControl("createFolderButton")
        let alert = app.alerts["新しいフォルダ"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.textFields.firstMatch.tap(); alert.textFields.firstMatch.typeText("Saved")
        alert.buttons["作成"].tap()
        XCTAssertTrue(app.staticTexts["Saved"].waitForExistence(timeout: 5))
        app.staticTexts["Saved"].tap()
        XCTAssertTrue(app.navigationBars["Saved"].waitForExistence(timeout: 5))
        let tabs = app.segmentedControls["libraryTabs"]
        tabs.buttons["履歴"].tap()
        XCTAssertTrue(app.navigationBars["履歴"].waitForExistence(timeout: 5))
        tabs.buttons["ブックマーク"].tap()
        XCTAssertTrue(app.navigationBars["Saved"].waitForExistence(timeout: 5))
    }

    func testAdBlockingCanBeConfigured() {
        app.terminate(); app.launchArguments = ["--ui-testing", "--ui-adblock-fixture"]; app.launch()
        let page = app.webViews.firstMatch
        XCTAssertTrue(page.staticTexts["Blocking fixture ready"].waitForExistence(timeout: 90))
        let check = page.buttons["Check filtering"]
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in check.isEnabled }, object: nil)], timeout: 15), .completed, "An allowed control image must load before checking filtering")
        check.tap()
        XCTAssertTrue(page.staticTexts["Blocked and hidden"].waitForExistence(timeout: 5), "The bundled filters must block a real request and hide its ad slot")
        tapMenuControl("menuButton"); app.buttons["設定"].tap()
        tapMenuControl("featureSettingsLink")
        XCTAssertTrue(app.staticTexts["標準フィルターを適用できます"].waitForExistence(timeout: 15))
        tapMenuControl("blockingStrengthPicker")
        app.buttons["強力"].tap()
        XCTAssertTrue(app.staticTexts["強力フィルターを適用できます"].waitForExistence(timeout: 90), "Both profiles must compile in actual WebKit")
        let cosmetic = app.switches["cosmeticBlockingToggle"]
        XCTAssertTrue(cosmetic.exists); XCTAssertEqual(cosmetic.value as? String, "1")
        let toggle = app.switches["adBlockingToggle"]
        XCTAssertEqual(toggle.value as? String, "1")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "0")
    }

    func testNewTabPlacementAndViewedTabBackForward() {
        app.terminate(); app.launchArguments = ["--ui-testing", "--ui-tab-navigation-fixture"]; app.launch()
        XCTAssertTrue(app.webViews.staticTexts["Tab A fixture"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["addressLeft-previousViewedTab"].exists)
        XCTAssertTrue(app.buttons["addressRight-nextViewedTab"].exists)
        XCTAssertFalse(app.buttons["previousViewedTabButton"].isEnabled)
        tapMenuControl("menuButton")
        let menuNewTab = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != 'newTabButton'", "新しいタブ")).firstMatch
        XCTAssertTrue(menuNewTab.waitForExistence(timeout: 5)); menuNewTab.tap()
        app.buttons["tabsButton"].tap()
        let selectedBlank = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tabPreview-' AND label == %@", "新しいタブ、選択中")).firstMatch
        XCTAssertTrue(selectedBlank.waitForExistence(timeout: 5))
        let tabA = app.buttons["Tab A"]
        XCTAssertEqual(tabA.frame.minY, selectedBlank.frame.minY, accuracy: 2, "Menu-created tab must be next to A, not last after C")
        tabA.tap()
        app.webViews.links["Open child tab"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Tab child ready"].waitForExistence(timeout: 15))
        app.buttons["tabsButton"].tap()
        let child = app.buttons["Tab child、選択中"]
        XCTAssertTrue(child.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["Tab A"].frame.minY, child.frame.minY, accuracy: 2)
        XCTAssertGreaterThan(app.buttons["Tab B"].frame.minY, child.frame.minY)
        app.buttons["Tab B"].tap()
        app.buttons["previousViewedTabButton"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Tab child ready"].waitForExistence(timeout: 5))
        app.buttons["previousViewedTabButton"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Tab A fixture"].waitForExistence(timeout: 5))
        app.buttons["nextViewedTabButton"].tap()
        XCTAssertTrue(app.webViews.staticTexts["Tab child ready"].waitForExistence(timeout: 5))
        app.buttons["nextViewedTabButton"].tap()
        XCTAssertTrue(app.staticTexts["お気に入り"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["nextViewedTabButton"].isEnabled)
        // B has C to its right; the toolbar + must append after C.
        app.buttons["newTabButton"].tap(); app.buttons["tabsButton"].tap()
        XCTAssertTrue(selectedBlank.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["Tab C"].frame.minY, selectedBlank.frame.minY, accuracy: 2)
        XCTAssertGreaterThan(selectedBlank.frame.minX, app.buttons["Tab C"].frame.minX)
        app.buttons["Tab C"].tap(); app.buttons["tabsButton"].tap()
        app.buttons["overviewNewTabButton"].tap(); app.buttons["tabsButton"].tap()
        XCTAssertTrue(selectedBlank.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(selectedBlank.frame.minY, app.buttons["Tab C"].frame.minY, "Overview + must append even when C is not last")
        app.buttons["完了"].tap()
        XCTAssertTrue(app.buttons["addressLeft-previousViewedTab"].exists)
        XCTAssertTrue(app.buttons["addressRight-nextViewedTab"].exists)
        XCUIDevice.shared.press(.home)
        relaunchPreservingData()
        XCTAssertTrue(app.buttons["previousViewedTabButton"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["previousViewedTabButton"].isEnabled, "Visit order is memory-only, not a restored private browsing trace")
        XCTAssertTrue(app.buttons["addressRight-nextViewedTab"].exists, "New toolbar choices must persist separately")
    }

    func testAddressSwipeReturnsToPreviousTab() {
        tapMenuControl("menuButton"); app.buttons["新しいタブ"].tap()
        XCTAssertTrue(app.staticTexts["お気に入り"].waitForExistence(timeout: 5))
        app.textFields["addressField"].swipeRight()
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["オフラインのテストページ"].waitForExistence(timeout: 5))
    }
    func testTabTileCanBeSwipedClosed() {
        tapMenuControl("menuButton"); app.buttons["新しいプライベートタブ"].tap()
        app.buttons["tabsButton"].tap()
        XCTAssertTrue(app.navigationBars["タブ 2"].waitForExistence(timeout: 5))
        let tile = app.buttons["新しいタブ、選択中"]
        XCTAssertTrue(tile.waitForExistence(timeout: 5)); tile.swipeLeft()
        XCTAssertTrue(app.navigationBars["タブ 1"].waitForExistence(timeout: 5))
        tapMenuControl("閉じる")
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["オフラインのテストページ"].waitForExistence(timeout: 5), "The remaining tab must still be selected after a swipe close")
    }

    private func navigate(_ address: String) {
        if !app.textFields["addressField"].exists { app.swipeDown() }
        let field = app.textFields["addressField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
        // Keyboard animation moves bottom chrome. Tapping Clear before it
        // settles can hit the toolbar underneath on a slow hosted simulator.
        settlePresentation()
        let clear = app.buttons["入力を消去"]
        if clear.exists { clear.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText(address + "\n")
    }
    private func relaunchPreservingData(extra: [String] = []) {
        app.terminate(); app.launchArguments = ["--ui-testing", "--ui-keep-data", "--ui-no-fixture"] + extra; app.launch()
    }
    func testLandscapeChromeIsHiddenCompactAndRevealsOnReverseScroll() {
        XCUIDevice.shared.orientation = .landscapeRight
        settlePresentation()
        XCTAssertFalse(app.buttons["showChromeButton"].exists)
        XCTAssertFalse(app.textFields["addressField"].exists)
        app.swipeDown()
        XCTAssertTrue(app.textFields["addressField"].waitForExistence(timeout: 5))
        XCTAssertLessThanOrEqual(app.buttons["hideChromeButton"].frame.height, 44)
        app.webViews.firstMatch.swipeUp()
        XCTAssertFalse(app.buttons["showChromeButton"].exists)
        app.webViews.firstMatch.swipeDown()
        XCTAssertTrue(app.textFields["addressField"].waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .portrait
    }
    func testBarsCanBeHiddenAndRestoredInPortrait() {
        tapMenuControl("hideChromeButton")
        XCTAssertFalse(app.buttons["showChromeButton"].exists)
        XCTAssertFalse(app.textFields["addressField"].exists)
        app.swipeDown()
        XCTAssertTrue(app.textFields["addressField"].waitForExistence(timeout: 5))
    }
    func testNextSwipeAtEndCreatesTabAndOverviewPlusIsAtBottom() {
        app.textFields["addressField"].swipeLeft()
        XCTAssertTrue(app.staticTexts["お気に入り"].waitForExistence(timeout: 5))
        tapMenuControl("tabsButton")
        XCTAssertTrue(app.navigationBars["タブ 2"].waitForExistence(timeout: 5))
        let add = app.buttons["overviewNewTabButton"]
        XCTAssertTrue(add.waitForExistence(timeout: 5)); XCTAssertGreaterThan(add.frame.midY, app.windows.firstMatch.frame.midY)
        add.tap(); XCTAssertTrue(app.buttons["tabsButton"].waitForExistence(timeout: 5)); tapMenuControl("tabsButton")
        XCTAssertTrue(app.navigationBars["タブ 3"].waitForExistence(timeout: 5))
    }
    func testOverviewOpensAtLastActiveTab() {
        app.terminate(); app.launchArguments = ["--ui-testing", "--ui-many-tabs"]; app.launch()
        XCTAssertTrue(app.buttons["tabsButton"].waitForExistence(timeout: 10)); tapMenuControl("tabsButton")
        XCTAssertTrue(app.navigationBars["タブ 19"].waitForExistence(timeout: 5))
        let active = app.buttons["新しいタブ、選択中"]
        XCTAssertTrue(active.waitForExistence(timeout: 5)); XCTAssertTrue(active.isHittable)
        XCTAssertLessThanOrEqual(active.frame.maxY, app.buttons["overviewNewTabButton"].frame.minY + 0.5)
    }
    func testNormalPreviewSurvivesProcessRestartWithoutLoadingThePage() {
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["オフラインのテストページ"].waitForExistence(timeout: 10))
        tapMenuControl("menuButton"); app.buttons["新しいタブ"].tap(); tapMenuControl("tabsButton")
        let preview = app.buttons.matching(NSPredicate(format: "value == 'プレビューあり'")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        relaunchPreservingData()
        XCTAssertTrue(app.buttons["tabsButton"].waitForExistence(timeout: 10)); tapMenuControl("tabsButton")
        XCTAssertTrue(preview.waitForExistence(timeout: 8))
        XCTAssertEqual(app.webViews.count, 0, "Cached previews must not instantiate background WebViews")
    }
    func testRememberedCertificateIsReusedAfterRestart() {
        navigate("https://127.0.0.1:18766/tls-remember")
        XCTAssertTrue(app.navigationBars["接続の確認"].waitForExistence(timeout: 15))
        let toggle = app.switches["rememberConnectionToggle"]
        XCTAssertEqual(toggle.value as? String, "0"); toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        tapMenuControl("allowConnectionButton")
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Local connection /tls-remember"].waitForExistence(timeout: 10))
        relaunchPreservingData()
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Local connection /tls-remember"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.navigationBars["接続の確認"].exists)
    }
    func testUncheckedCertificateIsAskedAgainAfterRestart() {
        navigate("https://127.0.0.1:18766/tls-once")
        XCTAssertTrue(app.navigationBars["接続の確認"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.switches["rememberConnectionToggle"].value as? String, "0")
        tapMenuControl("allowConnectionButton")
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Local connection /tls-once"].waitForExistence(timeout: 10))
        relaunchPreservingData()
        XCTAssertTrue(app.navigationBars["接続の確認"].waitForExistence(timeout: 15))
        app.buttons["キャンセル"].tap()
    }
    func testPlainLocalHTTPServerIsOfferedAfterTLSFailure() {
        navigate("https://127.0.0.1:18765/plain")
        XCTAssertTrue(app.navigationBars["接続の確認"].waitForExistence(timeout: 15))
        let toggle = app.switches["rememberConnectionToggle"]
        XCTAssertEqual(toggle.value as? String, "0"); toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        tapMenuControl("allowConnectionButton")
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Local connection /plain"].waitForExistence(timeout: 10))
        navigate("127.0.0.1:18765/remembered-http")
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Local connection /remembered-http"].waitForExistence(timeout: 10))
        XCTAssertTrue((app.textFields["addressField"].value as? String)?.hasPrefix("http://") == true)
    }
    func testAddressSideActionsAndTabSizeCanBeConfigured() {
        tapMenuControl("menuButton"); app.buttons["設定"].tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 5)); tapMenuControl("presentationSettingsLink")
        XCTAssertTrue(app.navigationBars["表示・操作"].waitForExistence(timeout: 5))
        let stepper = app.steppers["tabColumnsStepper"]
        XCTAssertTrue(stepper.waitForExistence(timeout: 5))
        stepper.buttons["tabColumnsStepper-Increment"].tap()
        XCTAssertTrue(stepper.label.contains("3列") || app.staticTexts["タブ一覧：3列"].waitForExistence(timeout: 5))
        let add = app.buttons["addAddressLeftButton"]
        for _ in 0..<4 { if add.exists && add.isHittable { break }; app.swipeUp() }
        tapMenuControl("addAddressLeftButton")
        XCTAssertTrue(app.buttons["ページ内を検索"].waitForExistence(timeout: 5))
        app.buttons["ページ内を検索"].tap()
        app.navigationBars["表示・操作"].buttons["設定"].tap()
        app.navigationBars["設定"].buttons["閉じる"].tap()
        XCTAssertTrue(app.buttons["addressLeft-find"].waitForExistence(timeout: 5))
    }

    func testLandscapeSwipeKeepsControlsWorkingAndTilesStayInsideWindow() {
        XCUIDevice.shared.orientation = .landscapeRight
        settlePresentation()
        app.webViews.firstMatch.swipeDown()
        XCTAssertTrue(app.textFields["addressField"].waitForExistence(timeout: 5))
        app.textFields["addressField"].swipeLeft()
        XCTAssertTrue(app.staticTexts["お気に入り"].waitForExistence(timeout: 5))
        tapMenuControl("menuButton")
        app.buttons.matching(NSPredicate(format: "label == 'タブ一覧' AND identifier != 'addressRight-tabs' AND identifier != 'addressLeft-tabs' AND identifier != 'tabsButton'")).firstMatch.tap()
        XCTAssertTrue(app.navigationBars["タブ 2"].waitForExistence(timeout: 5))
        for orientation in [UIDeviceOrientation.landscapeRight, .portrait] {
            XCUIDevice.shared.orientation = orientation
            settlePresentation()
            let tiles = app.buttons.matching(NSPredicate(format: "value == 'プレビューあり' OR value == 'プレビューなし'"))
            XCTAssertGreaterThanOrEqual(tiles.count, 2)
            let window = app.windows.firstMatch.frame
            for tile in tiles.allElementsBoundByIndex {
                XCTAssertGreaterThanOrEqual(tile.frame.minX, window.minX)
                XCTAssertLessThanOrEqual(tile.frame.maxX, window.maxX)
            }
        }
    }

    func testLandscapeHomeWithCroppedBackgroundKeepsEveryChromeControlTappable() {
        app.terminate(); app.launchArguments = ["--ui-testing", "--ui-no-fixture", "--ui-home-background"]; app.launch()
        XCUIDevice.shared.orientation = .landscapeRight; settlePresentation()
        app.swipeDown()
        XCTAssertTrue(app.textFields["addressField"].waitForExistence(timeout: 5))
        tapMenuControl("menuButton")
        for _ in 0..<4 where !app.buttons["設定"].exists { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(app.buttons["設定"].waitForExistence(timeout: 5))
        XCTAssertLessThan(app.buttons["ダウンロード"].frame.minY, app.buttons["設定"].frame.minY)
        app.buttons["設定"].tap()
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 5))
        app.navigationBars["設定"].buttons["閉じる"].tap()
        let field = app.textFields["addressField"]
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        field.typeText("http://127.0.0.1:18765/home-controls\n")
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Local connection /home-controls"].waitForExistence(timeout: 10))
    }

    func testHistoryFoldersSupportSingleAndHalfDayDeletionAndAddressSuggestions() {
        app.terminate(); app.launchArguments = ["--ui-testing", "--ui-no-fixture", "--ui-library-fixture"]; app.launch()
        let field = app.textFields["addressField"]; field.tap(); field.typeText("alpha")
        let prediction = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'addressSuggestion-'")).firstMatch
        XCTAssertTrue(prediction.waitForExistence(timeout: 5))
        XCTAssertTrue(prediction.label.contains("https://example.com/alpha"))
        tapMenuControl("menuButton"); app.buttons["履歴"].tap()
        let groups = app.buttons.matching(identifier: "historyPeriod")
        XCTAssertEqual(groups.count, 2)
        let morning = groups.matching(NSPredicate(format: "label CONTAINS '午前'")).firstMatch
        morning.tap()
        let tabs = app.segmentedControls["libraryTabs"]
        XCTAssertTrue(tabs.buttons["履歴"].isSelected)
        tabs.buttons["ブックマーク"].tap()
        XCTAssertTrue(app.navigationBars["ブックマーク"].waitForExistence(timeout: 5))
        tabs.buttons["履歴"].tap()
        XCTAssertTrue(morning.waitForExistence(timeout: 5))
        let entries = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyEntry-'")).allElementsBoundByIndex
        XCTAssertEqual(entries.count, 2)
        entries[0].swipeLeft(); app.buttons["削除"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyEntry-'")).count, 1)
        morning.swipeLeft(); app.buttons["まとめて削除"].tap()
        XCTAssertEqual(groups.count, 1)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'historyEntry-'")).firstMatch.exists)
    }

    func testZoomToolbarButtonsChangeByFivePercentAndPersist() {
        app.terminate(); app.launchArguments = ["--ui-testing", "--ui-no-fixture", "--ui-library-fixture"]; app.launch()
        app.buttons["zoomInButton"].tap(); app.buttons["zoomInButton"].tap(); app.buttons["zoomOutButton"].tap()
        tapMenuControl("menuButton"); app.buttons["設定"].tap(); tapMenuControl("presentationSettingsLink")
        XCTAssertTrue(app.staticTexts["ページの文字・表示倍率：105％"].waitForExistence(timeout: 5))
        app.navigationBars["表示・操作"].buttons["設定"].tap(); app.navigationBars["設定"].buttons["閉じる"].tap()
        relaunchPreservingData()
        XCTAssertTrue(app.buttons["zoomInButton"].waitForExistence(timeout: 5))
        tapMenuControl("menuButton"); app.buttons["設定"].tap(); tapMenuControl("presentationSettingsLink")
        XCTAssertTrue(app.staticTexts["ページの文字・表示倍率：105％"].waitForExistence(timeout: 5))
    }

    func testPortraitForwardScrollHidesBarsAndBottomBounceDoesNotReveal() {
        navigate("http://127.0.0.1:18765/scroll-fixture")
        let page = app.webViews.firstMatch
        XCTAssertTrue(page.staticTexts["Scroll fixture"].waitForExistence(timeout: 10))
        for _ in 0..<4 { page.swipeUp() }
        XCTAssertFalse(app.textFields["addressField"].exists)
        settlePresentation()
        XCTAssertFalse(app.textFields["addressField"].exists, "Bottom bounce must not count as deliberate reverse scrolling")
        page.swipeDown()
        XCTAssertTrue(app.textFields["addressField"].waitForExistence(timeout: 5))
    }

    func testSwipeClosingGridReflowsAndRemainsUsableAfterRepeatedDeletions() {
        app.terminate(); app.launchArguments = ["--ui-testing", "--ui-many-tabs"]; app.launch()
        tapMenuControl("tabsButton")
        for remaining in stride(from: 18, through: 16, by: -1) {
            let tile = app.buttons.matching(NSPredicate(format: "value == 'プレビューなし' AND label CONTAINS '選択中'")).firstMatch
            XCTAssertTrue(tile.waitForExistence(timeout: 5)); tile.swipeLeft()
            XCTAssertTrue(app.navigationBars["タブ \(remaining)"].waitForExistence(timeout: 5))
        }
        // A two-column overview must keep two distinct cards on each row
        // after repeated width changes, even when no diffable IDs change.
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .portrait] {
            XCUIDevice.shared.orientation = orientation; settlePresentation()
            let viewport = app.collectionViews.firstMatch.frame.intersection(app.windows.firstMatch.frame)
            // XCTest can throw for activation points of clipped cells. Inspect
            // actual visible card frames; gesture actions are checked above.
            let frames = app.buttons.matching(NSPredicate(format: "value == 'プレビューなし'")).allElementsBoundByIndex.map(\.frame).filter {
                let visible = $0.intersection(viewport)
                return !visible.isNull && visible.width > 30 && visible.height > 40
            }
            XCTAssertGreaterThanOrEqual(frames.count, 2)
            let pair = frames.enumerated().contains { index, first in
                frames.dropFirst(index + 1).contains { second in
                    abs(first.minY - second.minY) < 2 && abs(first.minX - second.minX) > 20
                }
            }
            XCTAssertTrue(pair, "Rotation must not leave a one-card-per-row layout")
        }
        tapMenuControl("overviewNewTabButton")
        XCTAssertTrue(app.textFields["addressField"].waitForExistence(timeout: 5))
        tapMenuControl("tabsButton")
        XCTAssertTrue(app.navigationBars["タブ 17"].waitForExistence(timeout: 5))
    }

    private func fetchPlaybackRequestCount(_ completion: @escaping (Int?) -> Void) {
        URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:18765/concurrent-audio-request-count")!) { data, response, error in
            guard error == nil, (response as? HTTPURLResponse)?.statusCode == 200,
                  let data, let value = String(data: data, encoding: .utf8) else { completion(nil); return }
            completion(Int(value))
        }.resume()
    }

    private func settlePresentation() {
        let ready = expectation(description: "Keyboard or rotation presentation has settled")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { ready.fulfill() }
        wait(for: [ready], timeout: 3)
    }

}
