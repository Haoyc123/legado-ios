import XCTest
import UIKit
import Vision

@MainActor
final class ReaderScrollGestureTests: XCTestCase {
    private func requireOfflineVoice() throws {
        guard ProcessInfo.processInfo.environment["LEGADO_TEST_OFFLINE_TTS"] == "1" else {
            throw XCTSkip("Install the offline voice model in the test app and set TEST_RUNNER_LEGADO_TEST_OFFLINE_TTS=1")
        }
    }

    private func openCastSettings(_ app: XCUIApplication) -> XCUIElement {
        // The listening capsule holds the only entry in the reader.
        let start = app.buttons["reader.listen.start"], voice = app.buttons["reader.listen.voice"]
        if start.waitForExistence(timeout: 5) { start.tap() }
        XCTAssertTrue(voice.waitForExistence(timeout: 10))
        voice.tap()
        let entry = app.buttons["朗读设置"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()

        let toggle = app.switches["cast.enabled"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        return toggle
    }

    func testReaderVoicePickerAndPreviewInNightMode() throws {
        try requireOfflineVoice()
        let app = launchShortChapterReader(chapter: "林秋问：“今晚还去看灯吗？”\n叶青答道：“当然。”", night: true)
        let enabled = openCastSettings(app)
        let wasEnabled = enabled.value as? String == "1"
        func toggle() { enabled.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap() }
        if wasEnabled { toggle() }
        let demo = app.buttons["试听"]
        XCTAssertTrue(demo.waitForExistence(timeout: 5))
        attachScreenshot(app)
        demo.tap()
        // The capsule behind the sheet has a stop button of its own.
        let stop = app.buttons.matching(NSPredicate(format: "label == '停止' AND identifier != 'reader.listen.close'")).firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 4))
        stop.tap()
        toggle()
        let role = app.buttons["cast.edit.林秋"]
        XCTAssertTrue(role.waitForExistence(timeout: 5))
        attachScreenshot(app)
        role.tap()
        let editor = app.navigationBars["角色音色"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        let play = app.buttons["试听当前声音"]
        XCTAssertTrue(play.waitForExistence(timeout: 5))
        play.tap()
        XCTAssertTrue(app.buttons["停止试听"].firstMatch.waitForExistence(timeout: 4))
        app.buttons["停止试听"].firstMatch.tap()
        XCTAssertTrue(app.buttons["试听清朗青年"].waitForExistence(timeout: 5))
        attachScreenshot(app)
        app.buttons["cast.aliases"].tap()
        XCTAssertTrue(app.navigationBars["编辑别名"].waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        editor.buttons.firstMatch.tap()
        XCTAssertTrue(enabled.waitForExistence(timeout: 5))
        if !wasEnabled { toggle() }
        app.navigationBars["朗读设置"].buttons["完成"].tap()
    }

    func testCastPlaysDialogueAndReturnsToCurrentCueForEditing() throws {
        try requireOfflineVoice()
        let app = launchShortChapterReader(chapter: """
        春雨落在乌篷船的顶上，河面泛起细密的涟漪。
        林秋轻声问：“对岸那盏灯，昨晚也亮着吗？”
        叶青说：“亮着。我在这里等了一夜。”
        “那就再等一会儿吧。”
        """)
        let toggle = openCastSettings(app)
        let enabled = toggle.value as? String == "1"
        if !enabled { toggle.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap() }
        XCTAssertTrue(app.buttons["试听林秋"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["试听叶青"].exists)
        attachScreenshot(app)
        let cues = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'cast.cue.'"))
        app.navigationBars["朗读设置"].buttons["完成"].tap()
        let reader = app.textViews["reader.text"]
        XCTAssertTrue(reader.waitForExistence(timeout: 5))
        let voice = app.buttons["reader.listen.voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 5))
        voice.tap()
        let edit = app.buttons["朗读设置"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(cues.firstMatch.waitForExistence(timeout: 5))
        attachScreenshot(app)
        if !enabled { toggle.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap() }
        app.navigationBars["朗读设置"].buttons["完成"].tap()
        XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 5))
        app.buttons["停止"].tap()
        XCTAssertTrue(app.buttons["朗读"].waitForExistence(timeout: 5))
    }

    func testListenCapsuleChangesSpeedAndVoiceFoldsAndCloses() throws {
        try requireOfflineVoice()
        let app = launchShortChapterReader(chapter: String(repeating: "春雨落在乌篷船的顶上，河面泛起细密的涟漪。远处的灯塔亮了一下，又慢慢暗了下去。\n", count: 12))
        let start = app.buttons["reader.listen.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        let pause = app.buttons["暂停朗读"]
        XCTAssertTrue(pause.waitForExistence(timeout: 10))
        attachScreenshot(app)

        // The capsule hides and returns with the reader menu, while the voice reads on.
        let center = app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        center.tap()
        XCTAssertTrue(app.buttons["目录"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(pause.waitForNonExistence(timeout: 5))
        attachScreenshot(app)
        center.tap()
        XCTAssertTrue(app.buttons["目录"].waitForExistence(timeout: 5))
        XCTAssertTrue(pause.waitForExistence(timeout: 5) && pause.isHittable)

        let speed = app.buttons["reader.listen.speed"]
        for value in ["1.2x", "0.8x"] {
            speed.tap()
            let choice = app.buttons[value].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            choice.tap()
            expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: speed)
            waitForExpectations(timeout: 5)
            XCTAssertTrue(pause.waitForExistence(timeout: 10))
        }

        let voice = app.buttons["reader.listen.voice"]
        for name in ["清朗青年", "沉稳霸总"] {
            voice.tap()
            let choice = app.buttons[name].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            choice.tap()
            XCTAssertTrue(pause.waitForExistence(timeout: 10))
        }

        // The cover folds and unfolds the capsule.
        let cover = app.buttons["reader.listen.cover"]
        cover.tap()
        XCTAssertTrue(app.buttons["展开朗读菜单"].waitForExistence(timeout: 5))
        XCTAssertFalse(pause.exists)
        attachScreenshot(app)
        cover.tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        app.buttons["reader.listen.close"].tap()
        let closed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: cover)
        wait(for: [closed], timeout: 5)
        XCTAssertTrue(start.waitForExistence(timeout: 5), "The menu is still open")
    }

    func testListenCapsuleDragsDocksToTheNearerSideAndMirrors() throws {
        try requireOfflineVoice()
        let text = String(repeating: "春雨落在乌篷船的顶上，河面泛起细密的涟漪。远处的灯塔亮了一下，又慢慢暗了下去。\n", count: 12)
        let app = launchShortChapterReader(chapter: text, extra: ["-readerListenSide", "right"])
        app.buttons["reader.listen.start"].tap()
        let pause = app.buttons["暂停朗读"], cover = app.buttons["reader.listen.cover"]
        let speed = app.buttons["reader.listen.speed"], voice = app.buttons["reader.listen.voice"]
        let close = app.buttons["reader.listen.close"], timer = app.buttons["reader.speech.sleepTimer"]
        XCTAssertTrue(pause.waitForExistence(timeout: 10))
        let order = [close, voice, timer, speed, pause, cover]
        XCTAssertEqual(order.map(\.frame.midX), order.map(\.frame.midX).sorted())
        XCTAssertGreaterThan(cover.frame.maxX, app.frame.width - 30)
        attachScreenshot(app)
        app.terminate()

        // Launch arguments override the saved side, so the drag needs a launch without them.
        app.launchArguments.removeLast(2)
        app.launch()
        app.buttons["reader.listen.start"].tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 10))
        // The capsule starts where the last run left it, so every drag also changes its height.
        // A longer press on the speed opens its menu, as everywhere in iOS.
        for (handle, side, height) in [(cover, 0.9, 0.3), (cover, 0.1, 0.45), (speed, 0.9, 0.3), (cover, 0.1, 0.45)] {
            handle.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: side, dy: height)))
            Thread.sleep(forTimeInterval: 1)
            XCTAssertTrue(pause.exists, "A drag must not press the button under the finger")
            let middles = order.map(\.frame.midX)
            XCTAssertEqual(middles, side < 0.5 ? middles.sorted(by: >) : middles.sorted())
            XCTAssertEqual(cover.frame.midY, app.frame.height * height, accuracy: 30)
            attachScreenshot(app)
        }
        cover.tap()
        XCTAssertTrue(app.buttons["展开朗读菜单"].waitForExistence(timeout: 5))
        XCTAssertLessThan(cover.frame.minX, 30)
        attachScreenshot(app)
        cover.tap()
        // The cover has its own frame again once the capsule has unfolded.
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        cover.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.1, dy: 0.97)))
        Thread.sleep(forTimeInterval: 1)
        let low = cover.frame.midY
        XCTAssertLessThan(cover.frame.maxY, app.buttons["目录"].frame.minY)
        attachScreenshot(app)
        let center = app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        center.tap()
        XCTAssertTrue(cover.waitForNonExistence(timeout: 5))
        center.tap()
        XCTAssertTrue(cover.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(cover.frame.midY, low, accuracy: 2)
        cover.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.95, dy: 0.9)))
        close.tap()
    }

    func testVoiceIsFollowedAndSpeakersAreNamedInContinuousReader() throws {
        try requireOfflineVoice()
        _ = try listenToScene(mode: "3", reader: "reader.continuous", textSize: 20)
    }

    func testVoiceTurnsThePageAndSpeakersAreNamedInPagedReader() throws {
        try requireOfflineVoice()
        let app = try listenToScene(mode: "0", reader: "reader.text", textSize: 30)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '1/'")).firstMatch.exists, "The voice has left the first page")
    }

    private func listenToScene(mode: String, reader element: String, textSize: Int) throws -> XCUIApplication {
        let scene = """
        雨是在傍晚落下来的，起初只是几点，后来越下越密，把整条巷子都罩进了一片灰白里。
        林晚收了伞，站在茶馆的屋檐下。
        林晚轻声问：“东西带来了吗？”
        顾沉说：“带来了。不过我得先问你一句，你真的想好了？”
        林晚没有立刻回答。她看着窗外的雨，看了很久，直到檐下的灯一盏一盏亮起来，才慢慢把手里的油纸包推到桌子中间。

        """
        let app = launchShortChapterReader(chapter: String(repeating: scene, count: 4), extra: ["-pageAnim", mode, "-textSize", String(textSize)], reader: element)
        app.buttons["reader.listen.start"].tap()
        let voice = app.buttons["reader.listen.voice"], pause = app.buttons["暂停朗读"]
        XCTAssertTrue(pause.waitForExistence(timeout: 10))
        voice.tap()
        let everyone = app.buttons["多人朗读"].firstMatch
        XCTAssertTrue(everyone.waitForExistence(timeout: 5))
        everyone.tap()
        // The menu stays open, because the capsule tells who speaks.
        var spoken: Set<String> = []
        let end = Date().addingTimeInterval(45)
        while Date() < end {
            if let speaker = pause.value as? String, !speaker.isEmpty, spoken.insert(speaker).inserted { attachScreenshot(app) }
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTAssertTrue(pause.exists)
        XCTAssertTrue(spoken.contains("沉稳霸总(旁白)"), "\(spoken)")
        XCTAssertTrue(spoken.contains { $0.hasSuffix("(顾沉)") }, "\(spoken)")
        XCTAssertFalse(spoken.isDisjoint(with: ["清亮少女(林晚)", "成熟姐姐(林晚)"]), "她 in the narration asks for a woman's voice: \(spoken)")
        app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(pause.waitForNonExistence(timeout: 5))
        attachScreenshot(app)
        return app
    }

    func testScrollingWhileListeningOffersAParagraphAndTheWayBack() throws {
        try requireOfflineVoice()
        let scene = """
        林晚收了伞，站在茶馆的屋檐下。雨水顺着瓦片往下淌，在青石板上砸出一圈一圈的水花，街上已经看不见什么行人了。
        “东西带来了吗？”林晚压低声音，朝街角看了一眼。
        “带来了。”顾沉说，“不过我得先问你一句，你真的想好了？”
        林晚没有立刻回答。她看着窗外的雨，看了很久，才慢慢把手里的油纸包推到桌子中间。

        """
        let app = launchShortChapterReader(chapter: String(repeating: scene, count: 8), night: ProcessInfo.processInfo.environment["LEGADO_TEST_NIGHT"] == "1",
                                           extra: ["-pageAnim", "3"])
        app.buttons["reader.listen.start"].tap()
        let pause = app.buttons["暂停朗读"], page = app.collectionViews["reader.continuous"]
        XCTAssertTrue(pause.waitForExistence(timeout: 10))
        attachScreenshot(app)
        let center = page.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        center.tap()
        XCTAssertTrue(pause.waitForNonExistence(timeout: 5), "The capsule hides with the menu")
        Thread.sleep(forTimeInterval: 12)
        attachScreenshot(app)

        let paragraph = app.buttons["reader.listen.paragraph"], back = app.buttons["reader.listen.return"]
        XCTAssertFalse(paragraph.exists || back.exists)
        // The paragraph being read stays on screen, so there is nothing to offer.
        center.press(forDuration: 0.05, thenDragTo: page.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.47)), withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertFalse(paragraph.waitForExistence(timeout: 1) || back.exists)
        attachScreenshot(app)
        page.swipeUp(velocity: .fast)
        XCTAssertTrue(paragraph.waitForExistence(timeout: 2))
        XCTAssertTrue(back.waitForExistence(timeout: 2))
        attachScreenshot(app)
        XCTAssertTrue(paragraph.waitForNonExistence(timeout: 8))
        XCTAssertTrue(back.exists, "The page stays until the reader returns")
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 3))
        Thread.sleep(forTimeInterval: 1)
        attachScreenshot(app)

        page.swipeUp(velocity: .fast)
        XCTAssertTrue(paragraph.waitForExistence(timeout: 2))
        paragraph.tap()
        XCTAssertTrue(paragraph.waitForNonExistence(timeout: 2))
        Thread.sleep(forTimeInterval: 3)
        XCTAssertFalse(back.exists, "The voice reads on screen again")
        attachScreenshot(app)
        center.tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 5))
        app.buttons["reader.listen.close"].tap()
    }

    func testVoiceScrollsOnIntoTheNextChapterInContinuousReader() throws {
        try requireOfflineVoice()
        let app = launchShortChapterReader(chapter: "短章正文，继续向下可以自然读到下一章。河面上的雾慢慢散开，对岸的灯还亮着，船夫收起了桨。",
                                           extra: ["-pageAnim", "3"])
        app.buttons["reader.listen.start"].tap()
        let pause = app.buttons["暂停朗读"], page = app.collectionViews["reader.continuous"]
        XCTAssertTrue(pause.waitForExistence(timeout: 10))
        page.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        let passed = expectation(for: NSPredicate(format: "value BEGINSWITH 'chapter=22 ' OR value BEGINSWITH 'chapter=23 '"), evaluatedWith: page)
        wait(for: [passed], timeout: 45)
        page.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(pause.waitForExistence(timeout: 5), "Reaching another chapter must not stop the voice")
        attachScreenshot(app)
        app.buttons["reader.listen.close"].tap()
    }

    func testListenCapsuleInEveryReadingMode() throws {
        try requireOfflineVoice()
        let long = String(repeating: "春雨落在乌篷船的顶上，河面泛起细密的涟漪。远处的灯塔亮了一下。\n", count: 20)
        for (name, arguments) in [
            ("night", ["-themeMode", "2", "-linkReadingAppearance", "YES", "-readerTheme", "night"]),
            ("e-ink", ["-themeMode", "3"]),
            ("scroll", ["-pageAnim", "3"])
        ] {
            let app = launchShortChapterReader(chapter: long, extra: arguments)
            app.buttons["reader.listen.start"].tap()
            XCTAssertTrue(app.buttons["暂停朗读"].waitForExistence(timeout: 10), name)
            Thread.sleep(forTimeInterval: 7)
            XCTAssertTrue(app.buttons["暂停朗读"].isHittable, name)
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "Listen capsule " + name
            attachment.lifetime = .keepAlways
            add(attachment)
            app.buttons["reader.listen.close"].tap()
            XCTAssertTrue(app.buttons["reader.listen.start"].waitForExistence(timeout: 5), name)
            app.terminate()
        }
    }

    func testListenSettingsAddRoleAndShowPlaybackTab() throws {
        try requireOfflineVoice()
        let app = launchShortChapterReader(night: ProcessInfo.processInfo.environment["LEGADO_TEST_NIGHT"] == "1")
        let toggle = openCastSettings(app)
        let wasEnabled = toggle.value as? String == "1"
        func changeCast() { toggle.coordinate(withNormalizedOffset: .init(dx: 0.92, dy: 0.5)).tap() }
        if !wasEnabled { changeCast() }
        XCTAssertTrue(app.buttons["试听旁白"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["本章台词"].exists)
        XCTAssertFalse(app.buttons["多人朗读帮助"].exists)

        // Demo books retain their cast across launches, including reruns of this test.
        let sample = app.buttons["试听Mira"]
        if !sample.exists {
            let add = app.buttons["添加角色"]
            for _ in 0..<3 where !add.isHittable { app.swipeUp() }
            XCTAssertTrue(add.isHittable)
            add.tap()
            let field = app.textFields["角色姓名或称呼"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            field.tap()
            field.typeText("Mira")
            app.buttons["添加"].tap()
        }
        XCTAssertTrue(sample.waitForExistence(timeout: 5))
        attachScreenshot(app)

        app.buttons["播放设置"].tap()
        let awake = app.switches["朗读时保持亮屏"]
        for _ in 0..<4 where !awake.exists || !awake.isHittable { app.swipeUp() }
        XCTAssertTrue(awake.exists)
        XCTAssertTrue(app.steppers["pacing.zhLLQuotationPause"].label.hasPrefix("对白停顿"))
        XCTAssertTrue(app.steppers["pacing.zhLLParagraphPause"].label.hasPrefix("段落停顿"))
        XCTAssertLessThan(app.buttons["恢复默认"].frame.maxX, app.buttons["试听"].frame.minX)
        let comma = app.steppers["pacing.zhLLCommaPause"]
        let before = comma.label
        comma.buttons.element(boundBy: 1).tap()
        XCTAssertNotEqual(comma.label, before)
        XCTAssertNotNil(comma.label.range(of: #"：\d\.\d 秒$"#, options: .regularExpression))
        app.buttons["恢复默认"].tap()
        XCTAssertEqual(comma.label, "逗号停顿：0.3 秒")
        for removed in ["按页朗读", "忽略音频焦点", "导航/提示中断后自动续播"] { XCTAssertFalse(app.switches[removed].exists, removed) }
        attachScreenshot(app)
        app.buttons["多人朗读"].firstMatch.tap()
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        if !wasEnabled { changeCast() }
        app.navigationBars["朗读设置"].buttons["完成"].tap()
        XCTAssertTrue(app.textViews["reader.text"].waitForExistence(timeout: 5))
    }

    func testListenMenuSwitchesBetweenCastAndOneVoice() throws {
        try requireOfflineVoice()
        let app = launchShortChapterReader(chapter: String(repeating: "林秋轻声问：“对岸那盏灯，昨晚也亮着吗？”\n叶青说：“亮着。我在这里等了一夜。”\n", count: 8))
        app.buttons["reader.listen.start"].tap()
        let pause = app.buttons["暂停朗读"], voice = app.buttons["reader.listen.voice"]
        XCTAssertTrue(pause.waitForExistence(timeout: 10))
        for name in ["成熟姐姐", "多人朗读"] {
            voice.tap()
            let choice = app.buttons[name].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            choice.tap()
            XCTAssertTrue(pause.waitForExistence(timeout: 10))
            voice.tap()
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            XCTAssertTrue(choice.isSelected, name)
            attachScreenshot(app)
            app.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.2)).tap()
            XCTAssertTrue(pause.waitForExistence(timeout: 5))
        }
        app.buttons["reader.listen.close"].tap()
    }

    func testPausedSpeechCanResumeAndStopFromReaderToolbar() throws {
        try requireOfflineVoice()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-uiDemo", "-uiDemoReader", "-uiDemoReaderMenu", "-uiScrollRegression",
            "-pageAnim", "0", "-clickActionMiddleRight", "13"
        ]
        app.launch()
        let reader = app.textViews["reader.text"]
        let start = app.buttons["朗读"]
        let stop = app.buttons["停止"]
        let resume = app.buttons["继续朗读"]
        XCTAssertTrue(reader.waitForExistence(timeout: 15))
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 5))

        let center = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.tap()
        reader.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        center.tap()
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        XCTAssertTrue(stop.isHittable)
        resume.tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: resume)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(stop.isHittable)
        stop.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
    }

    func testSpeechContinuesAcrossChaptersWhileReaderIsInBackground() async throws {
        try requireOfflineVoice()
        try await exerciseBackgroundSpeech()
    }

    func testSpeechChapterTimerStopsAfterTwoChapters() throws {
        try requireOfflineVoice()
        let app = launchShortChapterReader(chapter: "短章正文，继续向下可以自然读到下一章。河面上的雾慢慢散开，对岸的灯还亮着，船夫收起了桨。")
        let reader = app.textViews["reader.text"]
        let timer = app.buttons["reader.speech.sleepTimer"]
        app.buttons["朗读"].tap()
        XCTAssertTrue(timer.waitForExistence(timeout: 5))
        timer.tap()
        let choice = app.buttons["读完 2 章停止"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.tap()
        let readingSecondChapter = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (reader.value as? String ?? "").contains("第22章") && app.buttons["停止"].exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [readingSecondChapter], timeout: 20), .completed)
        XCTAssertTrue(app.buttons["朗读"].waitForExistence(timeout: 30))
        XCTAssertTrue((reader.value as? String ?? "").contains("第22章"))

        // The timer belongs to one playback.
        app.buttons["朗读"].tap()
        XCTAssertTrue(timer.waitForExistence(timeout: 5))
        XCTAssertEqual(timer.label, "定时停止")
        app.buttons["停止"].tap()
    }

    private func launchShortChapterReader(chapter: String? = nil, night: Bool = false,
                                          extra: [String] = [], reader: String = "reader.continuous") -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-uiDemo", "-uiDemoReader", "-uiDemoReaderMenu", "-uiScrollRegression", "-uiShortChapters",
            "-pageAnim", "0"
        ]
        if night { app.launchArguments += ["-themeMode", "2", "-linkReadingAppearance", "YES", "-readerTheme", "night"] }
        app.launchArguments += extra
        app.launchEnvironment["LEGADO_TEST_CHAPTER"] = chapter
        app.launch()
        guard !extra.contains("-pageAnim") else {
            XCTAssertTrue(app.descendants(matching: .any)[reader].waitForExistence(timeout: 15))
            return app
        }
        let body = app.textViews["reader.text"]
        XCTAssertTrue(body.waitForExistence(timeout: 15))
        XCTAssertTrue((body.value as? String ?? "").contains("第21章"))
        return app
    }

    private func exerciseBackgroundSpeech() async throws {
        let app = launchShortChapterReader()
        let body = app.textViews["reader.text"]
        app.buttons["朗读"].tap()
        XCTAssertTrue(app.buttons["停止"].waitForExistence(timeout: 5))
        XCUIDevice.shared.press(.home)
        // Speech has to initialize the model and synthesize each new chapter.
        try await Task.sleep(nanoseconds: 40_000_000_000)
        app.activate()
        let text = try XCTUnwrap(body.value as? String)
        let chapter = try XCTUnwrap((21...80).first { text.contains("第\($0)章") })
        XCTContext.runActivity(named: "Reader returned at chapter \(chapter)") { _ in
            XCTAssertGreaterThanOrEqual(chapter, 23, "Playback must advance more than once before the reader returns")
        }
        let stop = app.buttons["停止"]
        XCTAssertTrue(stop.waitForExistence(timeout: 3))
        stop.tap()
        XCTAssertTrue(app.buttons["朗读"].waitForExistence(timeout: 3))
    }

    func testLocalLibraryBackupCanExportAndRestoreFromFiles() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoTab", "settings", "-uiDemoOtherSettings"]
        app.launch()
        let entry = app.buttons["本机书库备份"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 10))
        entry.tap()
        app.buttons["导出书库备份"].tap()
        let save = app.buttons.matching(NSPredicate(format: "label IN %@", ["Save", "存储", "保存"])).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        if !save.isEnabled {
            let local = app.staticTexts.matching(NSPredicate(format: "label IN %@", ["我的iPhone", "我的 iPhone", "On My iPhone"])).firstMatch
            XCTAssertTrue(local.waitForExistence(timeout: 5))
            local.tap()
            if !save.isEnabled {
                let folder = app.staticTexts["书源导入测试"].firstMatch
                XCTAssertTrue(folder.waitForExistence(timeout: 5))
                folder.tap()
            }
        }
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(app.staticTexts["备份已导出"].waitForExistence(timeout: 10))
        app.buttons["选择备份文件"].tap()
        openImportFixtureFolder(in: app)
        let file = app.collectionViews["File View"].cells.matching(NSPredicate(format: "label BEGINSWITH %@", "Reader-Library")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 8))
        XCTAssertTrue(file.isEnabled)
        file.tap()
        let confirm = app.buttons["合并到当前书库"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "书籍 1 本")).firstMatch.exists)
        confirm.tap()
        XCTAssertTrue(app.staticTexts["书库已恢复"].waitForExistence(timeout: 10))
    }

    func testShelfCoverPickerOffersLocalAndSourceChoices() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-defaultHomePage", "bookshelf", "-bookshelfLayout", "grid3"]
        app.launch()
        let book = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT label BEGINSWITH %@", "群星沉默时", "继续阅读")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 15))
        book.press(forDuration: 1)
        app.buttons["更换封面"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["更换封面"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["从相册选择"].exists)
        XCTAssertTrue(app.buttons["从文件选择"].exists)
        XCTAssertEqual(app.textFields.firstMatch.value as? String, "群星沉默时")
        XCTAssertTrue(app.buttons["搜索"].exists)
        XCTAssertTrue(app.staticTexts["已有书源"].exists)
        app.buttons["取消"].tap()
        XCTAssertTrue(book.waitForExistence(timeout: 5))
    }

    func testLibrarySearchAndDownloadScreensOpenFromShelf() {
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-defaultHomePage", "bookshelf"]
        app.launch()
        let more = app.buttons["更多"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 15))
        more.tap()
        app.buttons["书架正文搜索"].tap()
        XCTAssertTrue(app.navigationBars["书架正文搜索"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.searchFields.firstMatch.exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        more.tap()
        app.buttons["整书离线"].tap()
        XCTAssertTrue(app.navigationBars["整书离线"].waitForExistence(timeout: 8))
        app.buttons["选择要下载的书"].tap()
        XCTAssertTrue(app.navigationBars["选择书籍"].waitForExistence(timeout: 8))
    }

    func testComicImagesLoadInOrderAndFailedImageCanRetry() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoReader", "-uiComicRegression", "-pageAnim", "3", "-themeMode", "1",
                               "-comicReadingMode", "0"]
        app.launchEnvironment["COMIC_TEST_BASE_URL"] = "http://127.0.0.1:18089"
        app.launch()
        let reader = app.tables["reader.comic"]
        XCTAssertTrue(reader.waitForExistence(timeout: 20))
        XCTAssertTrue(app.images["reader.comic.image.1"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.textViews["reader.text"].exists)
        attachScreenshot(app)
        reader.swipeUp()
        let retry = app.buttons["reader.comic.retry.2"]
        for _ in 0..<4 where !retry.isHittable { reader.swipeUp() }
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertTrue(retry.isHittable)
        retry.tap()
        XCTAssertTrue(app.images["reader.comic.image.2"].waitForExistence(timeout: 15))
        attachScreenshot(app)
        XCTAssertFalse(retry.exists)
        reader.swipeUp()
        XCTAssertTrue(app.images["reader.comic.image.3"].waitForExistence(timeout: 15))
        let third = app.images["reader.comic.image.3"]
        XCTAssertGreaterThan(third.frame.height, third.frame.width * 2)
        attachScreenshot(app)
        app.buttons["下一章"].tap()
        XCTAssertTrue(app.images["reader.comic.image.1"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["上一章"].isEnabled)
        app.buttons["上一章"].tap()
        XCTAssertTrue(app.images["reader.comic.image.1"].waitForExistence(timeout: 15))
        app.terminate()
    }

    func testMangaTapSwipeZoomAndLongPressAutoPaging() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoReader", "-uiComicRegression", "-comicReadingMode", "2",
                               "-comicAutoScrollSpeed", "4", "-themeMode", "1"]
        app.launchEnvironment["COMIC_TEST_BASE_URL"] = "http://127.0.0.1:18089"
        app.launch()
        defer { app.terminate() }
        let reader = app.collectionViews["reader.comic"]
        let first = app.images["reader.comic.image.1"]
        let second = app.images["reader.comic.image.2"]
        let auto = app.buttons["reader.comic.auto"]
        XCTAssertTrue(reader.waitForExistence(timeout: 15))
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        let center = reader.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5))
        center.doubleTap()
        let zoomed = expectation(for: NSPredicate { _, _ in first.frame.width > reader.frame.width * 1.5 },
                                 evaluatedWith: nil)
        wait(for: [zoomed], timeout: 4)
        center.doubleTap()
        reader.coordinate(withNormalizedOffset: .init(dx: 0.15, dy: 0.5)).tap()
        let retry = app.buttons["reader.comic.retry.2"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        retry.tap()
        XCTAssertTrue(second.waitForExistence(timeout: 10))
        reader.swipeLeft()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        center.press(forDuration: 0.7)
        XCTAssertEqual(auto.label, "暂停自动翻页")
        XCTAssertTrue(second.waitForExistence(timeout: 8))
        reader.swipeRight()
        XCTAssertTrue(app.images["reader.comic.image.3"].waitForExistence(timeout: 5))
        XCTAssertEqual(auto.label, "自动翻页")
        center.tap()
        XCTAssertTrue(app.buttons["目录"].waitForExistence(timeout: 5))
    }

    func testHighlightNoteAndQuoteCardInPagedAndContinuousReaders() throws {
        continueAfterFailure = false
        for mode in ["0", "3"] {
            let app = XCUIApplication()
            app.launchArguments = [
                "-uiDemo", "-uiDemoReader", "-uiScrollRegression", "-uiShortChapters", "-pageAnim", mode,
                "-readerTextSelection", "YES", "-readerPageLayoutMode", "single", "-themeMode", "1",
                "-titleMode", "2", "-textSize", "24", "-letterSpacing", "0", "-paragraphIndent", "　",
                "-paddingLeft", "16", "-paddingTop", "0", "-readerFullJustify", "NO",
                "-footerMode", "0", "-tipFooterRight", "4", "-clickActionMiddleRight", "1"
            ]
            app.launchEnvironment["LEGADO_TEST_CHAPTER"] = String(repeating: "春水照山河。\n", count: 120)
            app.launch()
            let continuous = mode == "3"
            let reader = continuous ? app.collectionViews["reader.continuous"] : app.textViews["reader.text"]
            XCTAssertTrue(reader.waitForExistence(timeout: 15))
            let page = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]+/[0-9]+")).firstMatch
            if continuous {
                expectation(for: NSPredicate(format: "value CONTAINS 'chapter=20 '"), evaluatedWith: reader)
            } else {
                expectation(for: NSPredicate(format: "label BEGINSWITH '1/'"), evaluatedWith: page)
            }
            waitForExpectations(timeout: 10)
            let position = continuous ? try value("position", in: reader) : 0
            let pageLabel = continuous ? "" : page.label

            // Hit the first line in the same TextKit coordinates in either mode.
            let word = reader.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 100, dy: 15))
            let amber = app.buttons["reader.highlight.amber"]
            let delete = app.buttons["删除划线"]
            func waitUntilGone(_ control: XCUIElement) {
                expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: control)
                waitForExpectations(timeout: 5)
            }
            word.press(forDuration: 0.6)
            XCTAssertTrue(amber.waitForExistence(timeout: 5))
            XCTAssertFalse(delete.exists)
            amber.tap()
            waitUntilGone(amber)

            word.tap()
            XCTAssertTrue(delete.waitForExistence(timeout: 5))
            app.buttons["批注"].tap()
            let editor = app.textViews["reader.highlight.note"]
            XCTAssertTrue(editor.waitForExistence(timeout: 5))
            editor.tap()
            editor.typeText("2026")
            let note = app.navigationBars["划线批注"]
            note.buttons["保存"].tap()
            waitUntilGone(note)

            word.tap()
            XCTAssertTrue(delete.waitForExistence(timeout: 5))
            app.buttons["金句图"].tap()
            let preview = app.images["reader.quoteCard.preview"]
            XCTAssertTrue(preview.waitForExistence(timeout: 5))
            XCTAssertTrue(preview.label.contains("2026"))
            XCTAssertTrue(app.buttons["保存相册"].exists)
            XCTAssertTrue(app.buttons["分享"].exists)
            attachScreenshot(app)
            let card = app.navigationBars["金句图"]
            card.buttons["关闭"].tap()
            waitUntilGone(card)

            word.tap()
            XCTAssertTrue(delete.waitForExistence(timeout: 5))
            delete.tap()
            waitUntilGone(delete)
            word.press(forDuration: 0.6)
            XCTAssertTrue(amber.waitForExistence(timeout: 5))
            XCTAssertFalse(delete.exists)
            // The blank right margin is normally the next-page tap zone.
            reader.coordinate(withNormalizedOffset: .init(dx: 0.88, dy: 0.5)).tap()
            waitUntilGone(amber)
            XCTAssertFalse(app.buttons["目录"].exists)
            if continuous {
                XCTAssertEqual(try value("chapter", in: reader), 20)
                XCTAssertEqual(try value("position", in: reader), position)
            } else {
                XCTAssertEqual(page.label, pageLabel)
            }
            app.terminate()
        }
    }

    func testResegmentationCanBeToggledInPagedAndContinuousReaders() throws {
        continueAfterFailure = false
        for mode in ["0", "3"] {
            let app = XCUIApplication()
            app.launchArguments = ["-uiDemo", "-uiDemoReader", "-pageAnim", mode, "-themeMode", "1"]
            app.launch()
            let reader = mode == "3" ? app.collectionViews["reader.continuous"] : app.textViews["reader.text"]
            XCTAssertTrue(reader.waitForExistence(timeout: 20))
            reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
            XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 5))
            app.buttons["设置"].tap()
            let toggle = app.switches["readerResegmentToggle"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            let original = toggle.value as? String
            print("[ResegmentToggle] \(toggle.debugDescription)")
            attachScreenshot(app)
            // SwiftUI exposes the complete Form row as a switch. Its center
            // can be empty row space; target the visible switch control.
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            let changed = expectation(for: NSPredicate { _, _ in toggle.value as? String != original }, evaluatedWith: nil)
            wait(for: [changed], timeout: 5)
            XCTAssertNotEqual(toggle.value as? String, original)
            app.buttons["完成"].tap()
            XCTAssertTrue(reader.waitForExistence(timeout: 10))
            reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
            XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 5))
            app.buttons["设置"].tap()
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            XCTAssertNotEqual(toggle.value as? String, original)
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            let restored = expectation(for: NSPredicate { _, _ in toggle.value as? String == original }, evaluatedWith: nil)
            wait(for: [restored], timeout: 5)
            XCTAssertEqual(toggle.value as? String, original)
            app.buttons["完成"].tap()
            app.terminate()
        }
    }

    func testBackgroundSwitchRestoresPresetWithoutDeletingPhoto() throws {
        try exerciseBackgroundSwitch(readingMode: "0")
    }

    func testScrollBackgroundSwitchRestoresPresetWithoutDeletingPhoto() throws {
        try exerciseBackgroundSwitch(readingMode: "3")
    }

    private func exerciseBackgroundSwitch(readingMode: String) throws {
        continueAfterFailure = false
        let app = launchAppearance(readingMode: readingMode)
        let choose = app.buttons["选择背景图片"]
        scrollToAppearanceElement(choose, in: app)
        app.buttons["微信读书"].tap()
        choose.tap()
        let photo = app.images["PXGGridLayout-Info"].firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
        let dismissed = expectation(for: NSPredicate { _, _ in !cancel.exists }, evaluatedWith: nil)
        wait(for: [dismissed], timeout: 15)
        let useBackground = app.switches["使用背景图片"]
        scrollToAppearanceElement(useBackground, in: app)
        XCTAssertEqual(useBackground.value as? String, "1")
        app.buttons["完成"].tap()
        let imageColor = try backgroundRGB(in: app)

        func openAppearance() {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            app.buttons["外观"].tap()
            XCTAssertTrue(app.navigationBars["阅读样式"].waitForExistence(timeout: 5))
            scrollToAppearanceElement(useBackground, in: app)
        }
        openAppearance()
        attachScreenshot(app)
        app.coordinate(withNormalizedOffset: CGVector(
            dx: 0.25, dy: useBackground.frame.midY / app.frame.height
        )).tap()
        XCTAssertEqual(useBackground.value as? String, "0")
        XCTAssertTrue(app.buttons["删除背景图片"].exists)
        app.buttons["完成"].tap()
        XCTAssertEqual(try backgroundRGB(in: app), [192, 237, 198])

        openAppearance()
        useBackground.tap()
        XCTAssertEqual(useBackground.value as? String, "1")
        app.buttons["完成"].tap()
        XCTAssertEqual(try backgroundRGB(in: app), imageColor)

        openAppearance()
        app.buttons["预设2"].tap()
        XCTAssertEqual(useBackground.value as? String, "0")
        app.buttons["完成"].tap()
        XCTAssertEqual(try backgroundRGB(in: app), [221, 192, 144])
    }

    private func backgroundRGB(in app: XCUIApplication) throws -> [Int] {
        let image = try XCTUnwrap(app.screenshot().image.cgImage)
        let pixel = try XCTUnwrap(image.cropping(to: CGRect(
            x: image.width / 50, y: image.height * 28 / 100, width: 1, height: 1
        )))
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ))
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return bytes.prefix(3).map(Int.init)
    }

    func testBackgroundPickerCanBeOpenedRepeatedly() throws {
        continueAfterFailure = false
        let app = launchAppearance()
        for _ in 0..<3 {
            let choose = app.buttons["选择背景图片"]
            scrollToAppearanceElement(choose, in: app)
            choose.tap()
            let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 10))
            cancel.tap()
            XCTAssertTrue(app.navigationBars["阅读样式"].waitForExistence(timeout: 5))
        }
    }

    func testBackgroundPhotoCanBeSelectedAndReplaced() throws {
        try exerciseBackgroundPhotoSelection(usesLegacyUI: false)
    }

    func testLegacyBackgroundPhotoCanBeSelectedAndReplaced() throws {
        try exerciseBackgroundPhotoSelection(usesLegacyUI: true)
    }

    private func exerciseBackgroundPhotoSelection(usesLegacyUI: Bool) throws {
        continueAfterFailure = false
        let app = launchAppearance(usesLegacyUI: usesLegacyUI)
        for _ in 0..<2 {
            let choose = app.buttons["选择背景图片"]
            scrollToAppearanceElement(choose, in: app)
            choose.tap()
            let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 10))
            let photo = app.images["PXGGridLayout-Info"].firstMatch
            XCTAssertTrue(photo.waitForExistence(timeout: 5), "Seed a demo image with simctl addmedia before running this test")
            photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let dismissed = expectation(for: NSPredicate { _, _ in !cancel.exists }, evaluatedWith: nil)
            wait(for: [dismissed], timeout: 15)
            XCTAssertTrue(app.navigationBars["阅读样式"].waitForExistence(timeout: 15))
            let useBackground = app.switches["使用背景图片"]
            scrollToAppearanceElement(useBackground, in: app)
            XCTAssertEqual(useBackground.value as? String, "1")
        }
    }

    func testFontPickerCanBePresentedAboveAppearanceAndReopened() throws {
        continueAfterFailure = false
        let app = launchAppearance()
        for _ in 0..<2 {
            let choose = app.buttons.matching(NSPredicate(format: "label IN %@", ["选择字体文件", "更换字体文件"])).firstMatch
            scrollToAppearanceElement(choose, in: app)
            XCTAssertTrue(app.staticTexts["段落缩进"].exists)
            choose.tap()
            let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
            let pickerAppeared = cancel.waitForExistence(timeout: 10)
            if !pickerAppeared { print(app.debugDescription); attachScreenshot(app) }
            XCTAssertTrue(pickerAppeared)
            cancel.tap()
            XCTAssertTrue(app.navigationBars["阅读样式"].waitForExistence(timeout: 5))
        }
    }

    func testFontPickerInstallsSelectedTrueTypeFile() {
        continueAfterFailure = false
        let app = launchAppearance()
        let choose = app.buttons.matching(NSPredicate(format: "label IN %@", ["选择字体文件", "更换字体文件"])).firstMatch
        scrollToAppearanceElement(choose, in: app)
        if choose.label == "更换字体文件" {
            let reset = app.buttons["恢复默认字体"]
            scrollToAppearanceElement(reset, in: app)
            reset.tap()
        }
        XCTAssertEqual(choose.label, "选择字体文件")
        choose.tap()
        openImportFixtureFolder(in: app)
        let font = app.collectionViews["File View"].cells.matching(
            NSPredicate(format: "label BEGINSWITH %@", "Reader-Test")
        ).firstMatch
        XCTAssertTrue(font.waitForExistence(timeout: 5))
        XCTAssertTrue(font.isEnabled)
        font.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        let open = app.buttons.matching(NSPredicate(format: "label IN %@", ["Open", "打开", "Import", "导入"])).firstMatch
        if open.waitForExistence(timeout: 3) {
            XCTAssertTrue(open.isEnabled)
            open.tap()
        }
        XCTAssertTrue(app.buttons["更换字体文件"].waitForExistence(timeout: 10), app.debugDescription)
        let installed = app.staticTexts["Reader-Test.ttf"]
        scrollToAppearanceElement(installed, in: app)
        XCTAssertTrue(installed.isHittable)

        // Selecting a non-font file must report a clear error without clearing the installed font.
        scrollToAppearanceElement(choose, in: app)
        choose.tap()
        openImportFixtureFolder(in: app)
        let nonFont = app.collectionViews["File View"].cells.matching(
            NSPredicate(format: "label BEGINSWITH %@", "TXT-Book")
        ).firstMatch
        XCTAssertTrue(nonFont.waitForExistence(timeout: 5))
        nonFont.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        if open.waitForExistence(timeout: 3) {
            XCTAssertTrue(open.isEnabled)
            open.tap()
        }
        let errorText = app.staticTexts["所选文件不是有效的字体文件，请选择 .ttf、.otf 或 .ttc 字体文件。"]
        XCTAssertTrue(errorText.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(installed.exists)

        let reset = app.buttons["恢复默认字体"]
        scrollToAppearanceElement(reset, in: app)
        reset.tap()
        XCTAssertEqual(choose.label, "选择字体文件")
    }

    func testBookmarkSelectionSurvivesLeavingAndReenteringReader() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-pageAnim", "0", "-themeMode", "1", "-textSize", "28"]
        app.launch()
        let book = app.staticTexts["山海入梦来"].firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 20))
        book.tap()
        XCTAssertTrue(app.textViews["reader.text"].waitForExistence(timeout: 20))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let bookmark = app.buttons["书签"]
        XCTAssertTrue(bookmark.waitForExistence(timeout: 5))
        XCTAssertEqual(bookmark.value as? String, "添加当前位置")
        bookmark.tap()
        app.buttons["返回"].tap()
        XCTAssertTrue(book.waitForExistence(timeout: 10))
        book.tap()
        XCTAssertTrue(app.textViews["reader.text"].waitForExistence(timeout: 10))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(bookmark.waitForExistence(timeout: 5))
        XCTAssertEqual(bookmark.value as? String, "已添加")
        app.buttons["更多"].tap()
        app.buttons["书签列表"].tap()
        XCTAssertTrue(app.navigationBars["书签"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["第一章 · 雨夜"].firstMatch.exists)
        app.buttons["关闭"].tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        bookmark.tap()
        waitForBookmarkValue("添加当前位置", on: bookmark)
        app.buttons["更多"].tap()
        app.buttons["书签列表"].tap()
        XCTAssertTrue(app.staticTexts["本书还没有书签"].waitForExistence(timeout: 5))
    }

    func testRemovingMultipleBookmarksOnOnePageCanBeCancelled() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoReader", "-uiDemoReaderMenu", "-defaultHomePage", "bookshelf",
                               "-pageAnim", "0", "-textSize", "12", "-lineSpacingExtra", "0", "-paragraphSpacing", "0"]
        app.launch()
        let bookmark = app.buttons["书签"]
        XCTAssertTrue(bookmark.waitForExistence(timeout: 10))
        XCTAssertEqual(bookmark.value as? String, "已添加")
        bookmark.tap()
        let remove = app.buttons["移除这些书签"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        app.buttons["取消"].tap()
        XCTAssertEqual(bookmark.value as? String, "已添加")
        bookmark.tap()
        remove.tap()
        waitForBookmarkValue("添加当前位置", on: bookmark)
    }

    func testBookmarkOpensAtSamePageAndHeightAsBookshelf() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-defaultHomePage", "bookshelf", "-pageAnim", "0",
                               "-tipFooterRight", "4", "-textSize", "20"]
        app.launch()
        app.buttons["更多"].firstMatch.tap()
        app.buttons["本地书"].tap()
        openImportFixtureFolder(in: app)
        let file = app.collectionViews["File View"].cells.matching(NSPredicate(format: "label BEGINSWITH %@", "TXT-Paging")).firstMatch
        file.tap()
        app.buttons.matching(NSPredicate(format: "label IN %@", ["Open", "打开", "Import", "导入"])).firstMatch.tap()
        app.navigationBars["导入本地书"].buttons["导入"].tap()
        let book = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "TXT-Paging")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 10))
        book.tap()
        let body = app.textViews["reader.text"]
        XCTAssertTrue(body.waitForExistence(timeout: 10))
        body.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        let secondPage = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "2/[0-9]+")).firstMatch
        XCTAssertTrue(secondPage.waitForExistence(timeout: 5))
        let shelfTop = body.frame.minY
        let center = CGVector(dx: 0.5, dy: 0.5)
        body.coordinate(withNormalizedOffset: center).tap()
        let bookmark = app.buttons["书签"]
        bookmark.tap()
        app.buttons["返回"].tap()
        app.tabBars.buttons["我的"].tap()
        app.buttons["profile.bookmark"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "通向岸边的小路")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        XCTAssertTrue(secondPage.waitForExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars.firstMatch.exists)
        XCTAssertEqual(body.frame.minY, shelfTop, accuracy: 1)
        body.coordinate(withNormalizedOffset: center).tap()
        XCTAssertEqual(bookmark.value as? String, "已添加")
        bookmark.tap()
        waitForBookmarkValue("添加当前位置", on: bookmark)
        app.buttons["返回"].tap()
        XCTAssertTrue(app.navigationBars["书签"].waitForExistence(timeout: 5))
        XCTAssertFalse(row.exists)
    }

    private func waitForBookmarkValue(_ value: String, on button: XCUIElement) {
        expectation(for: NSPredicate(format: "value == %@", value), evaluatedWith: button)
        waitForExpectations(timeout: 5)
    }

    private func launchAppearance(readingMode: String = "0", usesLegacyUI: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoReader", "-uiDemoReaderStyle", "-pageAnim", readingMode, "-themeMode", "1"]
        if usesLegacyUI { app.launchArguments.append("-uiLegacyCompatibility") }
        app.launch()
        XCTAssertTrue(app.navigationBars["阅读样式"].waitForExistence(timeout: 20))
        return app
    }

    private func scrollToAppearanceElement(_ element: XCUIElement, in app: XCUIApplication) {
        // Partly visible rows can be hittable while their center is inside
        // the home-indicator area, where a tap does not activate the button.
        let safeBottom = app.frame.maxY - 60
        for _ in 0..<12 {
            if element.exists && element.isHittable && element.frame.maxY <= safeBottom { return }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.88))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.72))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(element.exists && element.isHittable && element.frame.maxY <= safeBottom)
    }

    func testFailedChaptersAllowRetryMenuAndSourceSwitchInBothReadingModes() throws {
        try exerciseFailedChapters(partial: false)
    }

    func testPartialChaptersAllowRetryMenuAndSourceSwitchInBothReadingModes() throws {
        try exerciseFailedChapters(partial: true)
    }

    private func exerciseFailedChapters(partial: Bool) throws {
        continueAfterFailure = false
        for mode in ["3", "0"] {
            let app = XCUIApplication()
            app.launchArguments = ["-uiDemo", "-uiDemoReader", "-uiReaderFailure", "-pageAnim", mode, "-themeMode", "0"]
            if partial { app.launchArguments += ["-uiReaderPartialFailure"] }
            app.launch()
            let retry = app.buttons["reader.retryChapter"]
            XCTAssertTrue(retry.waitForExistence(timeout: 20))
            retry.tap()
            XCTAssertTrue(app.buttons["reader.failureChangeSource"].waitForExistence(timeout: 10))
            app.buttons["reader.failureChangeSource"].tap()
            XCTAssertTrue(app.navigationBars["为《长夜里的灯》换源"].waitForExistence(timeout: 10))
            app.buttons["取消"].tap()
            XCTAssertTrue(retry.waitForExistence(timeout: 10))
            if mode == "3" {
                app.collectionViews["reader.continuous"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
            } else {
                app.buttons["reader.failureMenu"].tap()
            }
            let changeSource = app.buttons["reader.changeSource"]
            XCTAssertTrue(changeSource.waitForExistence(timeout: 5))
            changeSource.tap()
            XCTAssertTrue(app.navigationBars["为《长夜里的灯》换源"].waitForExistence(timeout: 10))
            attachScreenshot(app)
            app.terminate()
        }
    }

    func testPagedReadingReportsPageCountAndTurnsWithinTheSameChapter() throws {
        try exercisePagedReading(mode: "4", fontSize: "28")
    }

    func testTabletopControlsStayBelowText() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-uiDemo", "-uiDemoReader", "-uiScrollRegression", "-uiLayoutRegression", "-uiPagingDiagnostics",
            "-uiTabletopRegression", "-pageAnim", "0", "-clickActionMiddleRight", "1", "-themeMode", "1",
            "-headerMode", "2", "-footerMode", "0", "-tipFooterLeft", "0", "-tipFooterMiddle", "0", "-tipFooterRight", "4"
        ]
        app.launch()
        let reader = app.textViews["reader.text"]
        let slider = app.sliders["reader.chapterSlider"]
        XCTAssertTrue(reader.waitForExistence(timeout: 20))
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        XCTAssertTrue(reader.label.contains("columns=1"))
        XCTAssertGreaterThanOrEqual(slider.frame.minY, reader.frame.maxY)
        let controls = slider.frame
        reader.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let second = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "2/[0-9]+")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertTrue(slider.isHittable)
        XCTAssertEqual(slider.frame, controls)
        attachScreenshot(app)
    }

    func testAdaptiveReadingLayoutAndMenu() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-uiDemo", "-uiDemoReader", "-uiScrollRegression", "-uiLayoutRegression", "-uiPagingDiagnostics",
            "-pageAnim", "4", "-themeMode", "1", "-textSize", "22", "-clickActionMiddleRight", "1",
            "-headerMode", "2", "-footerMode", "0", "-tipFooterLeft", "0", "-tipFooterMiddle", "0", "-tipFooterRight", "4"
        ]
        app.launch()
        let reader = app.textViews["reader.text"]
        let slider = app.sliders["reader.chapterSlider"]
        let appearance = app.buttons["外观"]
        let picker = app.segmentedControls["reader.pageLayoutMode"]
        func waitForDismissal(_ element: XCUIElement) {
            let hidden = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element)
            wait(for: [hidden], timeout: 5)
        }
        func tapCenter() {
            reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        func checkColumns(_ count: Int) {
            let ready = expectation(for: NSPredicate(format: "label CONTAINS %@", "columns=\(count)"), evaluatedWith: reader)
            wait(for: [ready], timeout: 5)
        }

        XCTAssertTrue(reader.waitForExistence(timeout: 20))
        let first = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "1/([2-9]|[1-9][0-9]+)")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        reader.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let second = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "2/[0-9]+")).firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        let page = second.label
        let viewport = reader.frame
        let tabletop = slider.exists
        let back = app.buttons["返回"]
        if tabletop { XCTAssertGreaterThanOrEqual(slider.frame.minY, viewport.maxY) }
        attachScreenshot(app)
        tapCenter()
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        XCTAssertTrue(slider.isHittable)
        XCTAssertEqual(reader.frame, viewport)
        attachScreenshot(app)
        tapCenter()
        waitForDismissal(back)
        if tabletop { XCTAssertTrue(slider.isHittable) }
        else { waitForDismissal(slider) }
        XCTAssertEqual(reader.frame, viewport)
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertEqual(second.label, page)

        // Select automatic last so subsequent launches start with the default layout.
        for choice in ["单页", "双页", "自动"] {
            tapCenter()
            XCTAssertTrue(appearance.waitForExistence(timeout: 5))
            appearance.tap()
            let done = app.buttons["完成"]
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            let option = picker.buttons[choice]
            for _ in 0..<3 where !option.exists || !option.isHittable { app.swipeUp() }
            XCTAssertTrue(option.isHittable)
            option.tap()
            XCTAssertTrue(option.isSelected)
            done.tap()
            waitForDismissal(picker)
            XCTAssertTrue(reader.waitForExistence(timeout: 5))
            if tabletop || choice == "单页" || reader.frame.width <= 500 {
                checkColumns(1)
            } else if reader.frame.width >= 800 && reader.frame.height > 500 {
                checkColumns(2)
            }
            attachScreenshot(app)
        }
    }

    func testLargeFontPagedReadingKeepsWholeLinesWhenTurningPages() throws {
        try exercisePagedReading(mode: "0", fontSize: "40")
    }

    func testAnimatedPageDragsCanCancelAndTurnInBothDirections() {
        continueAfterFailure = false
        let app = XCUIApplication()
        for mode in ["0", "1", "2"] {
            app.launchArguments = ["-uiDemo", "-uiDemoReader", "-uiScrollRegression", "-pageAnim", mode,
                                   "-themeMode", "1", "-tipFooterRight", "4", "-textSize", "28"]
            app.launch()
            let body = app.textViews["reader.text"]
            XCTAssertTrue(body.waitForExistence(timeout: 10))
            let page = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]+/[0-9]+")).firstMatch
            func waitForPage(_ number: Int) {
                let predicate = NSPredicate(format: "label BEGINSWITH %@", "\(number)/")
                expectation(for: predicate, evaluatedWith: page)
                waitForExpectations(timeout: 5)
            }
            waitForPage(1)
            let start = body.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.78))
            let short = body.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.76))
            let across = body.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.65))
            start.press(forDuration: 0.12, thenDragTo: short, withVelocity: .slow, thenHoldForDuration: 0.3)
            waitForPage(1)
            start.press(forDuration: 0.12, thenDragTo: across, withVelocity: .slow, thenHoldForDuration: 0.6)
            waitForPage(2)
            body.swipeRight()
            waitForPage(1)
            app.terminate()
        }
    }

    func testCurlDragOpensAdjacentChaptersAtTheirFirstAndLastPages() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoReader", "-uiScrollRegression", "-pageAnim", "2",
                               "-themeMode", "1", "-titleMode", "0", "-tipFooterRight", "4", "-textSize", "28"]
        app.launch()
        let body = app.textViews["reader.text"]
        XCTAssertTrue(body.waitForExistence(timeout: 15))
        let footer = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]+/[0-9]+")).firstMatch
        func waitForPage(_ number: Int) {
            expectation(for: NSPredicate(format: "label BEGINSWITH %@", "\(number)/"), evaluatedWith: footer)
            waitForExpectations(timeout: 5)
        }
        waitForPage(1)
        let initialChapter = try XCTUnwrap(body.value as? String)
        let last = try XCTUnwrap(footer.label.split(separator: "/").last.flatMap { Int($0) })
        XCTAssertGreaterThan(last, 1)
        for number in 2...last {
            body.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
            waitForPage(number)
        }
        body.swipeLeft()
        waitForPage(1)
        XCTAssertNotEqual(body.value as? String, initialChapter)
        body.swipeRight()
        waitForPage(last)
        XCTAssertEqual(body.value as? String, initialChapter)
    }

    func testCoverTapAcrossChapterBoundaryShowsHeadingOnFirstPage() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoTab", "settings", "-uiDemoFiles",
                               "-pageAnim", "0", "-themeMode", "1", "-titleMode", "0", "-tipFooterRight", "4", "-textSize", "20"]
        app.launch()
        app.navigationBars["文件管理"].buttons["更多"].tap()
        app.buttons["导入 TXT / EPUB"].firstMatch.tap()
        let browse = app.tabBars.buttons.matching(NSPredicate(format: "label IN %@", ["Browse", "浏览"])).firstMatch
        if browse.exists && !browse.isSelected { browse.tap() }
        openImportFixtureFolder(in: app)
        let file = app.collectionViews["File View"].cells.matching(NSPredicate(format: "label BEGINSWITH %@", "TXT-Paging")).firstMatch
        file.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        let open = app.buttons.matching(NSPredicate(format: "label IN %@", ["Open", "打开", "Import", "导入"])).firstMatch
        if open.exists { open.tap() }
        let book = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND label CONTAINS %@", "TXT-Paging", "书架："
        )).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 10))
        book.tap()
        let body = app.textViews["reader.text"]
        XCTAssertTrue(body.waitForExistence(timeout: 20))
        let footer = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]+/[0-9]+")).firstMatch
        XCTAssertTrue(footer.waitForExistence(timeout: 5))
        let total = try XCTUnwrap(footer.label.split(separator: "/").last.flatMap { Int($0) })
        XCTAssertGreaterThan(total, 1)
        let next = body.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5))
        func waitForPage(_ number: Int) {
            expectation(for: NSPredicate(format: "label BEGINSWITH %@", "\(number)/"), evaluatedWith: footer)
            waitForExpectations(timeout: 5)
        }
        func checkChapterHeading() throws {
            waitForPage(1)
            let screenshot = try XCTUnwrap(body.screenshot().image.cgImage)
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["zh-Hans"]
            request.regionOfInterest = CGRect(x: 0, y: 0.75, width: 1, height: 0.25)
            try VNImageRequestHandler(cgImage: screenshot).perform([request])
            let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            XCTAssertTrue(lines.joined().filter { !$0.isWhitespace }.contains("第二章灯塔"), lines.description)
        }
        for number in 2...total {
            next.tap()
            waitForPage(number)
        }
        next.tap()
        try checkChapterHeading()
        body.swipeRight()
        waitForPage(total)
        next.tap()
        try checkChapterHeading()
        next.tap()
        waitForPage(2)
        body.swipeRight()
        try checkChapterHeading()
    }

    private func exercisePagedReading(mode: String, fontSize: String) throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoReader", "-uiScrollRegression", "-uiPagingDiagnostics", "-pageAnim", mode, "-themeMode", "1", "-tipFooterRight", "6", "-textSize", fontSize]
        app.launch()
        let body = app.textViews["reader.text"]
        XCTAssertTrue(body.waitForExistence(timeout: 20))
        let page = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[0-9]+/[0-9]+.*")).firstMatch
        let ready = expectation(for: NSPredicate { _, _ in
            print("[PagedReader] \(body.label) footer=\(page.label)")
            let total = page.label.split(separator: "/").last?.split(separator: " ").first.flatMap { Int($0) } ?? 0
            return page.exists && page.label.hasPrefix("1/") && total > 1
        }, evaluatedWith: nil)
        wait(for: [ready], timeout: 10)
        let chapter = body.value as? String
        let viewport = body.frame
        attachScreenshot(app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        let next = expectation(for: NSPredicate { _, _ in page.label.hasPrefix("2/") }, evaluatedWith: nil)
        wait(for: [next], timeout: 5)
        print("[PagedReader second] \(body.label) frame=\(body.frame)")
        XCTAssertEqual(body.frame.minY, viewport.minY, accuracy: 0.5)
        XCTAssertEqual(body.frame.height, viewport.height, accuracy: 0.5)
        XCTAssertEqual(body.value as? String, chapter)
        attachScreenshot(app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        let previous = expectation(for: NSPredicate { _, _ in page.label.hasPrefix("1/") }, evaluatedWith: nil)
        wait(for: [previous], timeout: 5)
        XCTAssertEqual(body.value as? String, chapter)
        attachScreenshot(app)
    }

    func testDirectoryKeepsCurrentPageAndSliderJumpsToLastChapter() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoReader", "-uiScrollRegression", "-pageAnim", "0",
                               "-themeMode", "1", "-tipFooterRight", "6", "-textSize", "24"]
        app.launch()
        let body = app.textViews["reader.text"]
        XCTAssertTrue(body.waitForExistence(timeout: 20))
        let pageTwo = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "2/")).firstMatch
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        XCTAssertTrue(pageTwo.waitForExistence(timeout: 5))
        func showMenu() { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        showMenu()
        app.buttons["目录"].tap()
        let currentRow = app.buttons["reader.toc.20"]
        XCTAssertTrue(currentRow.waitForExistence(timeout: 5))
        XCTAssertTrue(currentRow.isHittable)
        XCTAssertFalse(currentRow.label.contains("本章"))
        XCTAssertLessThan(app.navigationBars["目录"].frame.minY, app.frame.height * 0.12)
        attachScreenshot(app)
        app.buttons["倒序"].tap()
        XCTAssertTrue(currentRow.isHittable)
        currentRow.tap()
        XCTAssertTrue(pageTwo.exists)

        showMenu()
        let slider = app.sliders["reader.chapterSlider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        slider.adjust(toNormalizedSliderPosition: 1)
        let moved = expectation(for: NSPredicate { _, _ in
            (body.value as? String ?? "").contains("第80章")
        }, evaluatedWith: nil)
        wait(for: [moved], timeout: 10)
        XCTAssertTrue(slider.isHittable)
        XCTAssertFalse(app.buttons["reader.returnToPosition"].exists)
        attachScreenshot(app)
    }

    func testDraggingChapterSliderLoadsTheReleasedChapterInBothReadingModes() {
        continueAfterFailure = false
        for mode in ["0", "3"] {
            let app = XCUIApplication()
            app.launchArguments = ["-uiDemo", "-uiDemoReader", "-uiDemoReaderMenu", "-pageAnim", mode, "-themeMode", "1"]
            app.launch()
            let slider = app.sliders["reader.chapterSlider"]
            XCTAssertTrue(slider.waitForExistence(timeout: 15))
            let reader = mode == "3" ? app.collectionViews["reader.continuous"] : app.textViews["reader.text"]
            func drag(from start: CGFloat, to end: CGFloat, chapter: Int, title: String) {
                let thumb = slider.coordinate(withNormalizedOffset: CGVector(dx: start, dy: 0.5))
                let target = slider.coordinate(withNormalizedOffset: CGVector(dx: end, dy: 0.5))
                thumb.press(forDuration: 0.1, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0)
                let expected = mode == "3" ? "chapter=\(chapter - 1) " : title
                let loaded = expectation(for: NSPredicate(format: "value CONTAINS %@", expected), evaluatedWith: reader)
                wait(for: [loaded], timeout: 10)
            }
            drag(from: 0.05, to: 0.5, chapter: 3, title: "第三章 · 潮声")
            drag(from: 0.5, to: 0.05, chapter: 1, title: "第一章 · 雨夜")
            drag(from: 0.75, to: 0.98, chapter: 5, title: "第五章 · 天明")
            app.terminate()
        }
    }

    func testPagedReadingChapterNavigationDirectorySearchAndSettings() throws {
        try exerciseChapterNavigationAndSettings(usesLegacyUI: false)
    }

    func testLegacyReadingChapterNavigationDirectorySearchAndPhotoPicker() throws {
        try exerciseChapterNavigationAndSettings(usesLegacyUI: true)
    }

    private func exerciseChapterNavigationAndSettings(usesLegacyUI: Bool) throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoReader", "-pageAnim", "0", "-themeMode", "1"]
        if usesLegacyUI { app.launchArguments.append("-uiLegacyCompatibility") }
        app.launch()
        let body = app.textViews["reader.text"]
        XCTAssertTrue(body.waitForExistence(timeout: 20))
        func waitForChapter(_ title: String) {
            let ready = expectation(for: NSPredicate { _, _ in
                (body.value as? String ?? "").contains(title)
            }, evaluatedWith: nil)
            wait(for: [ready], timeout: 15)
        }
        func showMenu() {
            if !app.buttons["目录"].exists {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            XCTAssertTrue(app.buttons["目录"].waitForExistence(timeout: 5))
        }
        waitForChapter("第一章 · 雨夜")
        showMenu()
        XCTAssertFalse(app.buttons["上一章"].isEnabled)
        app.buttons["下一章"].tap()
        waitForChapter("第二章 · 灯塔")
        showMenu()
        app.buttons["上一章"].tap()
        waitForChapter("第一章 · 雨夜")

        showMenu()
        app.buttons["目录"].tap()
        XCTAssertTrue(app.navigationBars["目录"].waitForExistence(timeout: 5))
        let chapterSearch = app.searchFields["搜索章节"]
        chapterSearch.tap()
        chapterSearch.typeText("天明")
        app.staticTexts["第五章 · 天明"].tap()
        waitForChapter("第五章 · 天明")
        showMenu()
        XCTAssertFalse(app.buttons["下一章"].isEnabled)

        app.buttons["更多"].tap()
        app.buttons["搜索正文"].tap()
        XCTAssertTrue(app.navigationBars["正文搜索"].waitForExistence(timeout: 5))
        let contentSearch = app.searchFields["搜索本章"]
        contentSearch.tap()
        contentSearch.typeText("灯塔")
        let match = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "林深推开阁楼的窗")).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 5))
        match.tap()
        XCTAssertFalse(app.navigationBars["正文搜索"].exists)

        showMenu()
        app.buttons["书签"].tap()
        app.buttons["更多"].tap()
        app.buttons["书签列表"].tap()
        XCTAssertTrue(app.navigationBars["书签"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["第五章 · 天明"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["关闭"].tap()

        showMenu()
        app.buttons["外观"].tap()
        XCTAssertTrue(app.navigationBars["阅读样式"].waitForExistence(timeout: 5))
        if usesLegacyUI {
            app.buttons["选择背景图片"].tap()
            let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 10))
            cancel.tap()
            XCTAssertTrue(app.navigationBars["阅读样式"].waitForExistence(timeout: 5))
        }
        app.buttons["完成"].tap()
        showMenu()
        app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["阅读设置"].waitForExistence(timeout: 5))
        app.buttons["完成"].tap()
        waitForChapter("第五章 · 天明")
        attachScreenshot(app)
    }

    func testContinuousDirectoryJumpsToSelectedChapter() throws {
        let (app, reader) = launchReader(shortChapters: false)
        let start = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.72))
        let end = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.40))
        start.press(forDuration: 0.15, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        func showMenu() { reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        showMenu()
        let origin = try value("position", in: reader)
        XCTAssertGreaterThan(origin, 0)
        app.buttons["目录"].tap()
        let search = app.searchFields["搜索章节"]
        search.tap()
        search.typeText("70")
        let target = app.buttons["reader.toc.69"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        target.tap()
        let moved = expectation(for: NSPredicate { _, _ in
            (reader.value as? String ?? "").contains("chapter=69 ")
        }, evaluatedWith: nil)
        wait(for: [moved], timeout: 10)
        let back = app.buttons["reader.returnToPosition"]
        if !back.isHittable { showMenu() }
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        back.tap()
        let returned = expectation(for: NSPredicate { _, _ in
            (try? self.value("position", in: reader)) == origin
        }, evaluatedWith: nil)
        wait(for: [returned], timeout: 10)
        XCTAssertFalse(back.exists)
    }

    func testForwardAndReverseFlicksKeepMomentumAcrossChapterInsertion() throws {
        let (app, reader) = launchReader(shortChapters: false)
        let initial = try value("chapter", in: reader)
        for _ in 0..<6 { flick(reader, forward: true) }
        let forward = try value("chapter", in: reader)
        XCTAssertGreaterThan(forward, initial + 2)
        for _ in 0..<6 { flick(reader, forward: false) }
        XCTAssertLessThan(try value("chapter", in: reader), forward)
        XCTAssertGreaterThan(try value("decelInsertions", in: reader), 0)
        XCTAssertGreaterThan(try value("continued", in: reader), 0)
        XCTAssertEqual(try value("interrupted", in: reader), 0)
        attachScreenshot(app)
    }

    func testManyShortChaptersFlowPastTheInitialWindow() throws {
        let (app, reader) = launchReader(shortChapters: true)
        let initial = try value("chapter", in: reader)
        for _ in 0..<4 { flick(reader, forward: true) }
        let forward = try value("chapter", in: reader)
        XCTAssertGreaterThan(forward, initial + 5)
        for _ in 0..<4 { flick(reader, forward: false) }
        XCTAssertLessThan(try value("chapter", in: reader), forward)
        XCTAssertEqual(try value("interrupted", in: reader), 0)
        attachScreenshot(app)
    }

    private func launchReader(shortChapters: Bool) -> (XCUIApplication, XCUIElement) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoReader", "-uiScrollRegression", "-pageAnim", "3", "-themeMode", "0"]
        if shortChapters { app.launchArguments.append("-uiShortChapters") }
        app.launch()
        let reader = app.collectionViews["reader.continuous"]
        XCTAssertTrue(reader.waitForExistence(timeout: 20))
        var lastInitialState = "<not reported>"
        let ready = expectation(for: NSPredicate { _, _ in
            let text = reader.value as? String ?? "<missing>"
            if text != lastInitialState {
                print("[ContinuousReaderInitial] \(text)")
                lastInitialState = text
            }
            return text.contains("chapter=20 ") && !text.contains("chapters=1 ")
        }, evaluatedWith: nil)
        wait(for: [ready], timeout: 20)
        return (app, reader)
    }

    private func flick(_ reader: XCUIElement, forward: Bool) {
        let start = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: forward ? 0.8 : 0.2))
        let end = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: forward ? 0.2 : 0.8))
        start.press(forDuration: 0.01, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
    }

    private func value(_ name: String, in reader: XCUIElement) throws -> Int {
        let fields = (reader.value as? String ?? "").split(separator: " ")
        let field = try XCTUnwrap(fields.first { $0.hasPrefix(name + "=") })
        let value = try XCTUnwrap(Int(field.dropFirst(name.count + 1)))
        print("[ContinuousReader] \(reader.value ?? "")")
        return value
    }

    func testSheetDetentsScrollingAndFastSwipeDown() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoReader", "-uiDemoReaderMenu", "-pageAnim", "0", "-themeMode", "1"]
        app.launch()
        XCTAssertTrue(app.buttons["设置"].waitForExistence(timeout: 15))

        // 1. Issue #42: Settings sheet should scroll inline at medium detent without expanding to large first.
        app.buttons["设置"].tap()
        let settingsBar = app.navigationBars["阅读设置"]
        XCTAssertTrue(settingsBar.waitForExistence(timeout: 5))
        let settingsInitialY = settingsBar.frame.minY
        let settingsStart = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        let settingsEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.60))
        settingsStart.press(forDuration: 0.02, thenDragTo: settingsEnd)
        Thread.sleep(forTimeInterval: 0.4)
        let settingsAfterScrollY = settingsBar.frame.minY
        XCTAssertGreaterThan(settingsInitialY, app.frame.height * 0.35, "Settings should open at medium detent")
        XCTAssertEqual(settingsAfterScrollY, settingsInitialY, accuracy: 20, "Scrolling inside Settings at medium detent should not expand to large first")

        // Expand settings sheet to large, scroll down, and verify fast downward flick from top steps down cleanly (#43).
        let expandStart = settingsBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let expandEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        expandStart.press(forDuration: 0.02, thenDragTo: expandEnd)
        Thread.sleep(forTimeInterval: 0.4)
        let settingsLargeY = settingsBar.frame.minY
        XCTAssertLessThan(settingsLargeY, settingsInitialY - 120)

        for _ in 0..<4 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
                .press(forDuration: 0.01, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)), withVelocity: .fast, thenHoldForDuration: 0)
        }
        Thread.sleep(forTimeInterval: 0.3)

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.09))
            .press(forDuration: 0.005, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)), withVelocity: .fast, thenHoldForDuration: 0)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(settingsBar.exists, "Short flick from large should step down to medium")
        XCTAssertGreaterThan(settingsBar.frame.minY, settingsLargeY + 120, "Fast downward swipe on Settings top bar should step down from large")

        settingsBar.buttons["完成"].tap()
        Thread.sleep(forTimeInterval: 0.4)

        // 2. Issue #43: Appearance sheet expanded to large should also step down cleanly on fast downward flick.
        if !app.buttons["外观"].exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(app.buttons["外观"].waitForExistence(timeout: 5))
        }
        app.buttons["外观"].tap()
        let styleBar = app.navigationBars["阅读样式"]
        XCTAssertTrue(styleBar.waitForExistence(timeout: 5))
        let styleInitialY = styleBar.frame.minY
        styleBar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.02, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)))
        Thread.sleep(forTimeInterval: 0.4)
        let styleLargeY = styleBar.frame.minY
        XCTAssertLessThan(styleLargeY, styleInitialY - 120)
        for _ in 0..<4 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
                .press(forDuration: 0.01, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)), withVelocity: .fast, thenHoldForDuration: 0)
        }
        Thread.sleep(forTimeInterval: 0.3)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.09))
            .press(forDuration: 0.005, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)), withVelocity: .fast, thenHoldForDuration: 0)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(styleBar.exists, "Short flick from large should step down to medium")
        XCTAssertGreaterThan(styleBar.frame.minY, styleLargeY + 120, "Fast downward swipe on Appearance top bar should step down from large")
    }

    func testHorizontalSwipePageTurnCoverSlideCurl() {
        continueAfterFailure = false
        for mode in ["0", "1", "2"] {
            let app = XCUIApplication()
            app.launchArguments = [
                "-uiDemo", "-uiDemoReader", "-uiScrollRegression", "-uiLayoutRegression", "-pageAnim", mode, "-themeMode", "1",
                "-textSize", "24", "-headerMode", "2", "-footerMode", "0",
                "-tipFooterLeft", "0", "-tipFooterMiddle", "0", "-tipFooterRight", "4"
            ]
            app.launch()
            let reader = app.textViews["reader.text"]
            XCTAssertTrue(reader.waitForExistence(timeout: 20), "mode=\(mode)")
            let firstPage = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "1/[0-9]+")).firstMatch
            XCTAssertTrue(firstPage.waitForExistence(timeout: 10), "mode=\(mode)")

            // Swipe left to advance to page 2.
            reader.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
                .press(forDuration: 0.01, thenDragTo: reader.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)), withVelocity: .fast, thenHoldForDuration: 0)
            let secondPage = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "2/[0-9]+")).firstMatch
            XCTAssertTrue(secondPage.waitForExistence(timeout: 5), "Horizontal swipe forward failed in mode=\(mode)")

            // Swipe left again to advance to page 3.
            reader.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
                .press(forDuration: 0.01, thenDragTo: reader.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5)), withVelocity: .fast, thenHoldForDuration: 0)
            let thirdPage = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "3/[0-9]+")).firstMatch
            XCTAssertTrue(thirdPage.waitForExistence(timeout: 5), "Second horizontal swipe forward failed in mode=\(mode)")

            // Swipe right to turn back to page 2.
            reader.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.5))
                .press(forDuration: 0.01, thenDragTo: reader.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)), withVelocity: .fast, thenHoldForDuration: 0)
            XCTAssertTrue(secondPage.waitForExistence(timeout: 5), "Horizontal swipe backward failed in mode=\(mode)")

            app.terminate()
        }
    }

    func testRapidTappingAdvancesMultiplePagesInCurlMode() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-uiDemo", "-uiDemoReader", "-uiScrollRegression", "-uiLayoutRegression", "-pageAnim", "2", "-themeMode", "1",
            "-textSize", "24", "-headerMode", "2", "-footerMode", "0",
            "-tipFooterLeft", "0", "-tipFooterMiddle", "0", "-tipFooterRight", "4"
        ]
        app.launch()
        let reader = app.textViews["reader.text"]
        XCTAssertTrue(reader.waitForExistence(timeout: 20))
        let firstPage = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "1/[0-9]+")).firstMatch
        XCTAssertTrue(firstPage.waitForExistence(timeout: 10))

        // Issue #48: rapid taps on the right tap zone must accelerate and advance multiple pages instead of dropping taps.
        let rightEdge = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.55))
        for _ in 0..<4 {
            rightEdge.tap()
        }
        let advanced = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", "[4-9]/[0-9]+")).firstMatch
        XCTAssertTrue(advanced.waitForExistence(timeout: 5), "Rapid tapping in curl mode should advance at least 3 pages")
    }

    func testSpeechSleepTimerUpdatesLiveWhenConfiguredDuringActiveSpeech() throws {
        try requireOfflineVoice()
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-uiDemo", "-uiDemoReader", "-uiDemoReaderMenu", "-uiScrollRegression",
            "-pageAnim", "0"
        ]
        app.launch()
        let reader = app.textViews["reader.text"]
        XCTAssertTrue(reader.waitForExistence(timeout: 15))
        let start = app.buttons["朗读"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        let stop = app.buttons["停止"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))

        // Issue #49: the capsule holds a sleep timer which starts counting at once.
        let timerPill = app.buttons["reader.speech.sleepTimer"]
        XCTAssertTrue(timerPill.waitForExistence(timeout: 5))
        timerPill.tap()
        let quarter = app.buttons["15 分钟"].firstMatch
        XCTAssertTrue(quarter.waitForExistence(timeout: 5))
        quarter.tap()

        let menuCenter = reader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        if !stop.exists { menuCenter.tap() }
        XCTAssertTrue(timerPill.waitForExistence(timeout: 5))
        let counting = expectation(for: NSPredicate { _, _ in timerPill.label != "定时停止" }, evaluatedWith: nil)
        wait(for: [counting], timeout: 5)

        // Quick sleep-timer menu in reader controls can clear the timer cleanly.
        timerPill.tap()
        let clearOption = app.buttons["关闭定时"].firstMatch
        XCTAssertTrue(clearOption.waitForExistence(timeout: 5))
        clearOption.tap()
        let clearedPill = expectation(for: NSPredicate { _, _ in timerPill.label == "定时停止" }, evaluatedWith: nil)
        wait(for: [clearedPill], timeout: 5)

        // The start button belongs to the reader menu, which settings closed.
        if !app.buttons["目录"].exists { menuCenter.tap() }
        XCTAssertTrue(app.buttons["目录"].waitForExistence(timeout: 5))

        stop.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 5))
    }

    private func attachScreenshot(_ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
