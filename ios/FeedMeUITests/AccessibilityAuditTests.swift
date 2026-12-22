import XCTest

/// Walks a fresh install through the screens App Review sees (first-launch picker, add, list, article, podcast
/// episode, player, settings, the Feeds manager and renaming a folder) with local fixture feeds, so nothing depends on
/// the internet, and runs Xcode's accessibility audit (`performAccessibilityAudit`, iOS 17) on each. Driven by
/// `scripts/uitest-sim.sh`, which serves the fixtures and passes their address as `FEEDME_FIXTURES`
/// (TEST_RUNNER_FEEDME_FIXTURES), the text size as `FEEDME_CONTENT_SIZE` and a folder for screenshots as `FEEDME_SHOTS`;
/// `FEEDME_OFFLINE=1` is handed on to the app, which then reaches nothing but loopback (FeedMe/OfflineGuard.swift).
///
/// Every issue the audit finds is logged (`UITEST audit …`). Issues are failures unless `ignored(_:)` explains why
/// they don't apply.
final class AccessibilityAuditTests: XCTestCase {
    private var app: XCUIApplication!
    private var env: [String: String] { ProcessInfo.processInfo.environment }
    private var found: [String] = []
    private var screenHeight: CGFloat = 0 // app.frame.height, read once (tap())

    override func setUp() {
        continueAfterFailure = true // one run reports every screen
        app = XCUIApplication()
        if let size = env["FEEDME_CONTENT_SIZE"], !size.isEmpty {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", size]
        }
        if let fixtures = env["FEEDME_FIXTURES"], !fixtures.isEmpty {
            app.launchArguments += ["-ytWrapper", "\(fixtures)/yt.html"]
        }
        // no internet: the app reaches only loopback addresses (FeedMe/OfflineGuard.swift), FEEDME_OFFLINE=1 from the script
        if let offline = env["FEEDME_OFFLINE"] { app.launchEnvironment["FEEDME_OFFLINE"] = offline }
        app.launch()
    }

    func testScreens() throws {
        let fixtures = try XCTUnwrap(env["FEEDME_FIXTURES"], "run through scripts/uitest-sim.sh (FEEDME_FIXTURES)")
        let web = app.webViews.firstMatch

        // first launch: the topic picker
        XCTAssertTrue(web.staticTexts["Welcome to Feed Me"].waitForExistence(timeout: 30), "first-launch picker")
        try audit("first-launch")

        // add a feed of articles
        tap(web.buttons["Add your own"])
        try audit("add")
        subscribe(web, "\(fixtures)/feed.xml")
        let article = web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'A calm first article'")).firstMatch
        XCTAssertTrue(article.waitForExistence(timeout: 30), "the fixture feed's articles in the list")
        RunLoop.current.run(until: Date().addingTimeInterval(4)) // the "Subscribed" toast goes (mid-audit it can't be named)
        try audit("list")

        // tapping the dimmed backdrop over an article closes the sheet and nothing else: WebKit's click from the same
        // tap must not land on the article the closing sheet uncovers (the phone's list bar opens the Actions sheet)
        let articleFrame = article.frame // (the list is inert, so unqueryable, while the sheet is open)
        tap(web.buttons["More actions"])
        let sheetItem = web.buttons["Refresh feeds"]
        XCTAssertTrue(sheetItem.waitForExistence(timeout: 10), "the Actions sheet")
        let sheetTop = web.staticTexts["Actions"].frame.minY
        // at the accessibility sizes the sheet can reach up to the list's bar, so no list is left above it: tap the
        // bar's empty middle there instead (the sheet still has to close, and nothing under it open)
        let target = articleFrame.maxY < sheetTop - 24 ? articleFrame
            : app.frame.height * 0.2 < sheetTop - 24 ? CGRect(x: 0, y: app.frame.height * 0.2, width: app.frame.width, height: 1)
            : CGRect(x: app.frame.width * 0.45, y: sheetTop - 40, width: 0, height: 0) // ("Actions" sits below the sheet's top edge)
        XCTAssertLessThan(target.midY, sheetTop - 6, "a spot on the backdrop, outside the sheet")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: target.midX, dy: target.midY)).tap()
        XCTAssertTrue(wait(5) { !sheetItem.exists }, "a backdrop tap closes the sheet")
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertFalse(web.buttons["Star"].exists, "the backdrop tap didn't also open the article underneath")

        // an article; the reader's buttons say what they do and what state they're in
        tap(article)
        let star = web.buttons["Star"]
        XCTAssertTrue(star.waitForExistence(timeout: 10), "the reader's Star button")
        // the first article on a phone peeks the next page in and says "Swipe sideways…" (mid-audit, neither can be named)
        RunLoop.current.run(until: Date().addingTimeInterval(4))
        try audit("article")
        tap(star)
        tap(web.buttons["Back"])
        // the list reads the star out (XCUITest doesn't expose the Star button's aria-pressed)
        XCTAssertTrue(web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'A calm first article' AND label CONTAINS 'Starred'")).firstMatch
            .waitForExistence(timeout: 5), "the starred article says Starred in the list")

        // a podcast: the episode and the player
        tap(web.buttons["Show feeds"])
        tap(web.buttons["Add"])
        subscribe(web, "\(fixtures)/podcast.xml")
        let episode = web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Episode one'")).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 30), "the fixture podcast's episodes")
        tap(episode)
        let play = web.buttons.matching(NSPredicate(format: "label CONTAINS 'Play episode'")).firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 10), "Play episode")
        // the "Subscribed to Fixture Podcast · Add another" toast stays 6 s (mid-audit it can't be named)
        RunLoop.current.run(until: Date().addingTimeInterval(5))
        try audit("episode")
        // at Accessibility XXXL the episode's header can push Play below the reader bar, even off the screen, where
        // WebKit still calls it hittable (and a tap there lands on the bar, or nowhere): scroll it fully into view first
        reveal(play, above: web.buttons["Star"].frame.minY)
        tap(play)
        let close = web.buttons["Close player"]
        XCTAssertTrue(close.waitForExistence(timeout: 10), "the full-screen player")
        XCTAssertTrue(web.buttons["Pause"].waitForExistence(timeout: 15), "the play button says Pause while playing")
        XCTAssertTrue(web.sliders["Position"].exists, "the position slider")
        // paused for the audit: the times change every second, and the audit can't name an element that changed
        tap(web.buttons["Pause"])
        XCTAssertTrue(web.buttons["Play"].waitForExistence(timeout: 5), "the play button says Play when paused")
        XCTAssertTrue(web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Next:'")).firstMatch.exists, "the full-screen player offers Next")
        try audit("player")
        tap(close)

        // a video feed: subtle video controls (play/pause, skip ad + undo, next) and YouTube handoff
        tap(web.buttons["Back"])
        tap(web.buttons["Show feeds"])
        tap(web.buttons["Add"])
        subscribe(web, "\(fixtures)/videos.xml")
        let video = web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'First fixture video'")).firstMatch
        XCTAssertTrue(video.waitForExistence(timeout: 30), "the fixture video feed in the list")
        tap(video)
        let ytPlay = web.buttons["Play video"]
        XCTAssertTrue(ytPlay.waitForExistence(timeout: 10), "video Play button")
        let ytAd = web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Skip ad'")).firstMatch
        XCTAssertTrue(ytAd.exists, "video Skip ad button")
        // at Accessibility XXXL the title and 16:9 player push the video bar behind the bottom reader bar; scroll from above the iframe
        let barTop = web.buttons["Star"].frame.minY
        for _ in 0..<6 where !ytAd.isHittable || ytAd.frame.maxY > barTop - 8 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.10)))
        }
        tap(ytAd)
        XCTAssertTrue(web.buttons["Undo skipping"].waitForExistence(timeout: 5), "Undo appears after Skip ad")
        XCTAssertTrue(web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Continue in YouTube'")).firstMatch.exists, "Continue in YouTube shows timestamp")
        XCTAssertTrue(web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Queue 2 '")).firstMatch.exists, "Queue in YouTube shows unread count")
        tap(web.buttons["Undo skipping"])
        XCTAssertTrue(web.buttons["Open in YouTube"].waitForExistence(timeout: 5), "Undo restores the timestamp")
        tap(ytAd)
        // scroll so the full video bar (including Next and Continue in YouTube) sits cleanly above the bottom bar
        let ytOpen = web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Continue in YouTube'")).firstMatch
        for _ in 0..<4 where !ytOpen.isHittable || ytOpen.frame.maxY > barTop - 8 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)))
        }
        // and no line of the article's header left half under the status bar (the audit reads that as text drawn
        // outside the accessibility API); where the scroll stops depends on the header's height (its icon, offline)
        let date = web.staticTexts.matching(NSPredicate(format: "label CONTAINS ' at 8:00'")).firstMatch
        let top: CGFloat = 62 // the status bar (Dynamic Island iPhones)
        for _ in 0..<4 where date.exists && date.frame.maxY > 0 && date.frame.minY < top + 4 && ytOpen.frame.minY > top + 200 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28)))
        }
        try audit("video")
        let ytNext = web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Next video:'")).firstMatch
        for _ in 0..<6 where !ytNext.isHittable || ytNext.frame.maxY > barTop - 8 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.10)))
        }
        tap(ytNext)
        XCTAssertTrue(web.staticTexts["Second fixture video"].waitForExistence(timeout: 10), "Next advances to the second video")

        // settings
        tap(web.buttons["Back"])
        tap(web.buttons["Show feeds"])
        tap(web.buttons["Settings"])
        XCTAssertTrue(web.staticTexts["Theme"].waitForExistence(timeout: 10), "settings")
        try audit("settings")

        // folders: in Manage feeds the podcast's page moves it to a new folder (Return there is Move), then the list
        // groups it under the folder (with the one-time tip) and the folder's menu renames it, the way there that
        // needs no long-press
        tap(web.buttons["Close"])
        if !web.buttons["Manage feeds"].waitForExistence(timeout: 3) || !web.buttons["Manage feeds"].isHittable { tap(web.buttons["Show feeds"]) }
        tap(web.buttons["Manage feeds"])
        tap(web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Fixture Podcast,'")).firstMatch)
        tap(web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Folder, '")).firstMatch)
        let folder = web.textFields["Or create a new folder"]
        tap(folder)
        folder.typeText("Shows\n")
        XCTAssertTrue(wait(5) { !folder.exists }, "Return moves the feed and closes the Move sheet")
        tap(web.buttons["Back to feeds"])
        let folderMore = web.buttons["Folder options for Shows"]
        XCTAssertTrue(folderMore.waitForExistence(timeout: 10), "Manage feeds lists the Shows folder")
        XCTAssertTrue(web.buttons["Dismiss tip"].exists, "the one-time tip about long-pressing a folder")
        RunLoop.current.run(until: Date().addingTimeInterval(4)) // the "Moved" toast goes (mid-audit it can't be named)
        try audit("feeds")
        tap(web.buttons["Dismiss tip"]) // (at the largest text size the tip fills the screen)
        tap(folderMore)
        tap(web.buttons["Rename folder…"])
        XCTAssertTrue(web.textFields["Folder name"].waitForExistence(timeout: 10), "the rename dialog")
        try audit("rename")
        // Return with the name unchanged closes the rename dialog (its buttons can be under the keyboard)
        web.textFields["Folder name"].typeText("\n")
        XCTAssertTrue(wait(5) { !web.textFields["Folder name"].exists }, "the rename dialog closes")
        // close Manage feeds (and the folder's menu, if it's still open above it: both have a Close)
        let manageSearch = web.descendants(matching: .any)["Search feeds"].firstMatch
        for _ in 0..<3 where manageSearch.exists {
            tap(web.buttons["Close"].firstMatch)
            _ = wait(2) { !manageSearch.exists }
        }
        XCTAssertFalse(manageSearch.exists, "Manage feeds closes")

        // the long-press on a folder in the feed list opens its menu (iOS WebKit doesn't cancel the hold), and a tap
        // afterwards still opens the folder
        let menu = web.buttons["Show feeds"] // there and not inert only while the feed list is closed
        if menu.waitForExistence(timeout: 2) && menu.isHittable { tap(menu) }
        let shows = web.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Shows folder'")).firstMatch
        XCTAssertTrue(shows.waitForExistence(timeout: 10), "the Shows folder in the feed list, read as a folder")
        for _ in 0..<12 where !shows.isHittable { app.swipeUp(velocity: .slow) }
        shows.press(forDuration: 1.0)
        XCTAssertTrue(web.buttons["Rename folder…"].waitForExistence(timeout: 5), "a long-press opens the folder's menu")
        XCTAssertTrue(web.buttons["Mark folder as read"].exists, "the menu's other item")
        try audit("folder-menu")
        tap(web.buttons["Close"])
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        tap(shows)
        XCTAssertTrue(wait(5) { web.buttons["Show feeds"].isHittable && !web.buttons["Rename folder…"].exists }, "a tap after the long-press opens the folder (the feed list closes)")

        print("UITEST done \(found.count) issue(s) ignored: \(found.joined(separator: " | "))")
    }

    // MARK: helpers

    private func tap(_ e: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(e.waitForExistence(timeout: 15), "waiting for \(e)", file: file, line: line)
        // at large text sizes a button can be further down a sheet: scroll to it
        // (WebKit calls an element hittable even when its middle is off the screen, where a tap lands on nothing)
        // (each read of an element is a query of the whole tree, and too many make XCTest's own logging crash the
        // app: one read of the frame per check, the screen's height only once)
        if screenHeight == 0 { screenHeight = app.frame.height }
        let screenBottom = screenHeight - 4
        let onScreen = { () -> Bool in
            guard e.isHittable else { return false }
            let y = e.frame.midY; return y > 4 && y < screenBottom
        }
        for _ in 0..<12 where !onScreen() { app.swipeUp(velocity: .slow) }
        if !onScreen() { e.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() } else { e.tap() }
    }

    /// Scrolls the page (by short drags from above the middle) until `e` sits wholly between the status bar and
    /// `barTop`, the top of a bar pinned to the bottom of the screen that would take the tap.
    private func reveal(_ e: XCUIElement, above barTop: CGFloat, file: StaticString = #filePath, line: UInt = #line) {
        let top: CGFloat = 62 // the status bar (Dynamic Island iPhones)
        for _ in 0..<8 {
            let f = e.frame
            if f.minY >= top && f.maxY <= barTop - 8 { break }
            if f.height > barTop - 8 - top && f.midY > top && f.midY < barTop - 8 { break } // too tall to fit: its middle will do
            let up = f.maxY > barTop - 8 // below the space (or taller than it): scroll the page up
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.4 : 0.2))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.2 : 0.4)))
        }
        XCTAssertLessThan(e.frame.midY, barTop - 8, "\(e) scrolled above the bottom bar", file: file, line: line)
    }

    private func subscribe(_ web: XCUIElement, _ url: String) {
        let field = web.textFields["Search or paste a web address"]
        tap(field)
        field.typeText(url + "\n") // Return finds the feed and shows its preview card
        tap(web.buttons["Subscribe"]) // the card's Subscribe (tap() scrolls to it at large text sizes)
    }

    private func wait(_ timeout: TimeInterval = 5, _ cond: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end { if cond() { return true }; RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return cond()
    }

    private func audit(_ screen: String) throws {
        RunLoop.current.run(until: Date().addingTimeInterval(1.2)) // let sheets and transitions settle
        shot(screen)
        if env["FEEDME_DUMP"] == "1" { print("UITEST tree \(screen)\n\(app.debugDescription)\nUITEST tree-end") }
        var issues: [String] = []
        // every issue is handled here (so one run lists them all), and those not ignored fail the test afterwards
        try app.performAccessibilityAudit { issue in
            let target = issue.element.map { "\($0.elementType.rawValue) '\($0.label)'" } ?? issue.detailedDescription
            let what = "\(screen): \(Self.name(issue.auditType)) \"\(issue.compactDescription)\" on \(target)"
            if let why = self.ignored(issue) { self.found.append("\(what) [\(why)]"); print("UITEST audit ignored \(what) — \(why)"); return true }
            issues.append(what); print("UITEST audit ISSUE \(what)")
            return true
        }
        for i in issues { XCTFail("accessibility audit: \(i)") }
        print("UITEST audit \(screen) \(issues.isEmpty ? "ok" : "\(issues.count) issue(s)")")
    }

    private static func name(_ t: XCUIAccessibilityAuditType) -> String {
        let names: [(XCUIAccessibilityAuditType, String)] = [(.contrast, "contrast"), (.elementDetection, "elementDetection"), (.hitRegion, "hitRegion"),
         (.sufficientElementDescription, "sufficientElementDescription"), (.dynamicType, "dynamicType"),
         (.textClipped, "textClipped"), (.trait, "trait")]
        return names.first { $0.0 == t }?.1 ?? "\(t.rawValue)"
    }

    /// Issues that don't apply, and why. Everything else fails the test.
    private func ignored(_ issue: XCUIAccessibilityAuditIssue) -> String? {
        switch issue.auditType {
        case .hitRegion where issue.element?.elementType == .staticText:
            // Text, not a control: WebKit gives text in the page a press action (the page handles taps), so the audit
            // measures it as a tap target. VoiceOver reads it as text. Real controls are at least 44 points.
            return "text, not a control (WebKit reports page text as pressable)"
        default:
            // Nothing else is excused. (Contrast, Dynamic Type, clipped text, descriptions and traits all pass on
            // every screen at the default and the largest text size.)
            return nil
        }
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
        if let dir = env["FEEDME_SHOTS"], !dir.isEmpty {
            try? s.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("uitest-\(env["FEEDME_SHOT_PREFIX"] ?? "")\(name).png"))
        }
    }
}
