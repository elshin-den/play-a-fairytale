import XCTest

final class PlayFairytaleUITests: XCTestCase {
    func testPortfolioStoryPreviewWithoutAPI() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchEnvironment["FAIRYTALE_STORY_PREVIEW"] = "1"
        app.launch()
        let title = app.staticTexts["Звёздочка для лесного маяка"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        app.swipeUp()
        let paragraph = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Вечером лисёнок заметил")).firstMatch
        XCTAssertTrue(paragraph.waitForExistence(timeout: 5))
        XCTAssertTrue(paragraph.isHittable)
        XCTAssertFalse(app.buttons["Отменить генерацию"].exists)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "portfolio-story"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.terminate()
        #else
        throw XCTSkip("Portfolio preview only runs on Simulator")
        #endif
    }

    func testWaitingActivitiesCanChangeWithoutAPI() throws {
        #if targetEnvironment(simulator)
        let app = XCUIApplication()
        app.launchEnvironment["LIS_WAITING_PREVIEW"] = "1"
        app.launch()
        let instruction = app.staticTexts["waitingActivityInstruction"]
        XCTAssertTrue(instruction.waitForExistence(timeout: 10))
        let first = instruction.label
        let next = app.buttons["nextWaitingActivity"]
        for _ in 0..<3 where !next.isHittable { app.swipeUp() }
        XCTAssertTrue(next.isHittable)
        next.tap()
        XCTAssertNotEqual(instruction.label, first)
        XCTAssertTrue(app.buttons["Послушать"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let cancel = app.buttons["Отменить генерацию"]
        for _ in 0..<3 where !cancel.isHittable { app.swipeUp() }
        cancel.tap()
        XCTAssertFalse(instruction.exists)
        app.terminate()
        #else
        throw XCTSkip("Offline waiting preview is available only on Simulator")
        #endif
    }

    /// Opt in only through the dedicated live .xctestrun file. This uses the
    /// existing app's Keychain and saved draft; credentials never leave the app.
    func testLiveStoryAndImageAfterBackground() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIS_LIVE_GENERATION_TEST"] == "1", "Live API check requires explicit opt-in")
        let app = XCUIApplication(bundleIdentifier: "com.example.playfairytale")
        // The app is started with devicectl. activate() attaches to that process;
        // launch() asks Xcode to install its product even in destination mode.
        app.activate()
        let start = app.buttons["newStory"]
        for _ in 0..<8 {
            if start.exists { break }
            app.swipeDown()
            let back = app.buttons["Назад к предыдущему этапу"]
            guard back.waitForExistence(timeout: 3) else { break }
            back.tap()
        }
        XCTAssertTrue(start.waitForExistence(timeout: 15), "The app must be on the saved draft; this test never resets stories")
        guard start.exists else { return }
        for _ in 0..<6 {
            if start.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(start.isHittable)
        start.tap()
        let accepted = app.staticTexts.matching(NSPredicate(format: "label == %@ OR label == %@", "OpenAI принял задание. Ожидаем начало…", "OpenAI пишет сказку…")).firstMatch
        let picture = app.images.matching(NSPredicate(format: "label BEGINSWITH %@", "Иллюстрация к истории ")).firstMatch
        let retry = app.buttons.matching(NSPredicate(format: "label == %@ OR label == %@", "Повторить", "Проверить готовую сказку")).firstMatch
        let acknowledged = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in accepted.exists || picture.exists || retry.exists }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [acknowledged], timeout: 150), .completed, "The creation request must acknowledge or report a bounded error")
        XCTAssertTrue(accepted.exists, "Background the app after acknowledgement, before its result arrives")
        guard accepted.exists else { return }
        let backgroundSeconds = Double(ProcessInfo.processInfo.environment["LIS_LIVE_BACKGROUND_SECONDS"] ?? "90") ?? 90
        // On this device the automation Home command can leave the target
        // foreground. Explicitly activate a different installed system app.
        XCUIApplication(bundleIdentifier: "com.apple.Preferences").activate()
        let backgrounded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.state == .runningBackground || app.state == .runningBackgroundSuspended
        }, object: nil)
        let leftForeground = XCTWaiter.wait(for: [backgrounded], timeout: 15)
        XCTAssertEqual(leftForeground, .completed, "iOS must actually finish backgrounding the app before the long wait")
        guard leftForeground == .completed else { return }
        // Deliberately let iOS suspend the app while OpenAI finishes. The live
        // run can opt into 660s to exceed the former ~10 minute retention window.
        let elapsed = XCTestExpectation(description: "The app remains in the background")
        DispatchQueue.global().asyncAfter(deadline: .now() + backgroundSeconds) { elapsed.fulfill() }
        XCTAssertEqual(XCTWaiter.wait(for: [elapsed], timeout: backgroundSeconds + 10), .completed)
        app.activate()
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in picture.exists || retry.exists }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 490), .completed, "The same story must finish or show an explicit error within its deadlines")
        let note = XCTAttachment(string: "Live API path. Backgrounded after server acknowledgement for \(backgroundSeconds)s. First illustration received: \(picture.exists). Error action visible: \(retry.exists).")
        note.lifetime = .keepAlways
        add(note)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.lifetime = .keepAlways
        add(screenshot)
        XCTAssertTrue(picture.exists, "The real API must produce and persist both the story and its first illustration")
        XCTAssertFalse(retry.exists, "No failed text or image request may remain at completion")
    }

    func testVoiceFirstStartAndDraftSurviveRelaunch() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["newStory"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Герой: Зайчонок"].exists)
        let answer = app.textViews.firstMatch
        XCTAssertTrue(answer.exists)
        answer.tap()
        answer.typeText("Elsa and a caterpillar want to save a dragon")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue((app.textViews.firstMatch.value as? String ?? "").contains("save a dragon"))
    }

    func testHomeCanOpenSavedStories() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["newStory"].waitForExistence(timeout: 10))
        let library = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Наши истории")).firstMatch
        XCTAssertTrue(library.exists)
        library.tap()
        XCTAssertTrue(app.navigationBars["Наши истории"].waitForExistence(timeout: 5))
    }
}
