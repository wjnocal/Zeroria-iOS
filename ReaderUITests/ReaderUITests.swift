import XCTest

final class ReaderUITests: XCTestCase {
    let app = XCUIApplication()
    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchArguments = ["-ReaderUITest", name.contains("testComic") ? "-StartComics" : "-StartNovels", "-reader.hintSeen", "YES", "-AppleLanguages", "(zh-Hans)"]
        if name.contains("GuideNew") { app.launchArguments.append("-GuideFresh") }
        if name.contains("GuideKnown") { app.launchArguments.append("-GuideChanges") }
        if name.contains("GuideReader") { app.launchArguments.append("-GuideReader") }
        if name.contains("GuidePictures") { app.launchArguments.append("-GuidePictures") }
        if name.contains("CloudShelf") { app.launchArguments.append("-CloudFixture") }
        if name.contains("testRelease") { app.launchArguments.append("-ReleaseFixture") }
        if name.contains("testComicOnline") { app.launchArguments += ["-MangaFixture", "-manga.source", "mangadex"] }
        else if name.contains("testComic") { app.launchArguments.append("-ComicFixture") }
        if ["testReader","testNightCurlAndScroll","testGestureCancellation","testRightColumn","testLandscapeTurn","testLargeTypeReading"].contains(where:name.contains) {
            app.launchArguments.append("-LongPagedFixture")
        }
        if name.contains("testAcrossChapters") { app.launchArguments.append("-LongScrollFixture") }
        if name.contains("testPlaza") {
            try XCTSkipUnless(ProcessInfo.processInfo.environment["READER_LIVE_TEST"] == "1", "广场联网交互验证")
            app.launchArguments += ["-online.selectedSources", "no-sources"]
        }
        app.launch()
    }

    func shot(_ name: String) {
        #if targetEnvironment(simulator)
        // A rotated simulator on iOS 26 may crop XCUIApplication.screenshot()
        // to the pre-rotation coordinate space. Keep the entire test viewport.
        let screenshot = XCUIScreen.main.screenshot()
        #else
        let screenshot = app.screenshot()
        #endif
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func readerPoint(_ side:CGFloat = 0.5) -> XCUICoordinate {
        let first = app.textViews["reader.left"].firstMatch
        let other = app.textViews["reader.right"].firstMatch
        if first.exists {
            let a = first.frame
            let spread = other.exists ? a.union(other.frame) : a
            return first.coordinate(withNormalizedOffset:CGVector(dx:side * spread.width / max(1,a.width),dy:0.5))
        }
        let roll = app.scrollViews["continuousReader"].firstMatch
        XCTAssertTrue(roll.waitForExistence(timeout:6))
        return roll.coordinate(withNormalizedOffset:CGVector(dx:side,dy:0.5))
    }
    func navigation(_ title:String) -> XCUIElement {
        let tab = app.tabBars.buttons[title].firstMatch
        if tab.waitForExistence(timeout:1.2) { return tab }
        return app.buttons[title].firstMatch
    }
    func turnToNextSpread() {
        let label = app.staticTexts["reader.page"].firstMatch
        XCTAssertTrue(label.waitForExistence(timeout:5))
        let previous = label.label
        readerPoint(0.84).tap()
        let changed = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label != %@",previous),object:label)
        XCTAssertEqual(XCTWaiter.wait(for:[changed],timeout:5),.completed)
    }

    func testComicOnlineReadingAndShelf() {
        let search = app.buttons["comic.search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        let field = app.textFields["comic.query"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        let item = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "comic.work.")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 6))
        shot("搜漫画")
        field.tap()
        field.typeText("山河")
        app.buttons["comic.submit"].firstMatch.tap()
        let work = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "山河画卷")).firstMatch
        XCTAssertTrue(work.waitForExistence(timeout: 5))
        work.tap()
        let star = app.buttons["comic.collect"].firstMatch
        let read = app.buttons["comic.start"].firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 6))
        shot("在线漫画详情")
        read.tap()
        XCTAssertTrue(app.staticTexts["1 / 3"].waitForExistence(timeout: 6))
        app.buttons["下一页"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["2 / 3"].waitForExistence(timeout: 5))
        app.buttons["添加书签"].firstMatch.tap()
        XCTAssertTrue(app.buttons["删除书签"].firstMatch.waitForExistence(timeout: 5))
        shot("在线漫画试读")
        app.buttons["返回漫画详情"].firstMatch.tap()
        XCTAssertTrue(star.waitForExistence(timeout: 6))
        XCTAssertTrue(star.label.contains("收藏到书架"))
        star.tap()
        let back = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(back.waitForExistence(timeout: 4))
        back.tap()
        let close = app.buttons["manga.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        let resume = app.buttons["comic.resume"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 6))
        shot("在线漫画书架")
        resume.tap()
        XCTAssertTrue(app.staticTexts["2 / 3"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["删除书签"].firstMatch.waitForExistence(timeout: 3))
        app.buttons["下一话"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["1 / 3"].waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["添加书签"].firstMatch.waitForExistence(timeout: 3))
    }

    func testReleasePromptDismissal() {
        let prompt = app.alerts.firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 6))
        XCTAssertTrue(prompt.buttons["查看发布页"].exists)
        XCTAssertTrue(prompt.buttons["忽略此版本"].exists)
        prompt.buttons["稍后再说"].tap()
        XCTAssertTrue(app.staticTexts["我的书架"].waitForExistence(timeout: 4))
    }

    func testComicPagingAndResume() {
        let comic = app.staticTexts["江畔画册"].firstMatch
        XCTAssertTrue(comic.waitForExistence(timeout: 6))
        comic.tap()
        XCTAssertTrue(app.staticTexts["1 / 2"].waitForExistence(timeout: 5))
        app.buttons["下一页"].tap()
        XCTAssertTrue(app.staticTexts["2 / 2"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["无法读取漫画页面，请重新关联原文件"].exists)
        app.buttons["添加书签"].tap()
        XCTAssertTrue(app.buttons["删除书签"].waitForExistence(timeout: 3))
        app.buttons["返回书架"].tap()
        XCTAssertTrue(app.staticTexts["我的书架"].waitForExistence(timeout: 5))
        comic.tap()
        XCTAssertTrue(app.staticTexts["2 / 2"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["删除书签"].exists)
        app.buttons["上一页"].tap()
        XCTAssertTrue(app.staticTexts["1 / 2"].waitForExistence(timeout: 4))
    }

    func testReader() {
        XCTAssertTrue(app.staticTexts["我的书架"].waitForExistence(timeout: 8))
        shot("书架")
        app.staticTexts["横江记"].firstMatch.tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 6))
        shot("正文")
        turnToNextSpread()
        shot("平滑翻页后")
        readerPoint().tap()
        XCTAssertTrue(app.buttons["添加书签"].waitForExistence(timeout: 4))
        shot("控制栏")
        app.buttons["添加书签"].tap()
        XCTAssertTrue(app.buttons["删除书签"].waitForExistence(timeout: 4))
        app.buttons["排版"].tap()
        XCTAssertTrue(app.navigationBars["阅读设置"].waitForExistence(timeout: 4))
        shot("排版")
        app.buttons["完成"].firstMatch.tap()
        app.buttons["返回书架"].tap()
        XCTAssertTrue(app.staticTexts["我的书架"].waitForExistence(timeout: 4))
        shot("续读")
    }

    func testNightCurlAndScroll() {
        XCTAssertTrue(app.staticTexts["横江记"].firstMatch.waitForExistence(timeout: 6))
        app.staticTexts["横江记"].firstMatch.tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 6))
        readerPoint().tap()
        app.buttons["夜间"].tap()
        XCTAssertTrue(app.buttons["日间"].waitForExistence(timeout: 4))
        shot("夜间")
        app.buttons["排版"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS '翻页效果'")).firstMatch.tap()
        app.buttons["仿真卷页"].firstMatch.tap()
        app.buttons["完成"].firstMatch.tap()
        readerPoint().tap()
        turnToNextSpread()
        readerPoint().tap()
        app.buttons["排版"].tap()
        app.segmentedControls.buttons["滚动"].firstMatch.tap()
        app.buttons["完成"].firstMatch.tap()
        readerPoint().tap()
        app.scrollViews["continuousReader"].swipeDown(velocity:.slow)
        shot("滚动")
        XCTAssertTrue(app.scrollViews["continuousReader"].exists)
    }

    func testAcrossChapters() {
        XCTAssertTrue(app.staticTexts["江畔纪行"].firstMatch.waitForExistence(timeout: 8))
        app.staticTexts["江畔纪行"].firstMatch.tap()
        let scroll = app.scrollViews["continuousReader"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 6))
        let label = app.staticTexts.matching(NSPredicate(format:"label ENDSWITH ' / 12 章'")).firstMatch
        XCTAssertEqual(label.label,"1 / 12 章")
        for _ in 0..<3 { scroll.swipeUp(velocity:.slow) }
        shot("连续阅读")
        let position = label.label
        XCTAssertNotEqual(position,"1 / 12 章")
        readerPoint().tap()
        app.buttons["返回书架"].tap()
        XCTAssertTrue(scroll.waitForNonExistence(timeout: 5))
        app.staticTexts["继续阅读"].firstMatch.tap()
        XCTAssertTrue(scroll.waitForExistence(timeout:5))
        XCTAssertEqual(label.label, position)
        for _ in 0..<4 { scroll.swipeDown(velocity:.slow) }
        XCTAssertEqual(label.label,"1 / 12 章")
    }

    func testPlazaScrollingCovers() {
        let tab = navigation("广场")
        XCTAssertTrue(tab.waitForExistence(timeout: 6))
        tab.tap()
        app.segmentedControls.buttons["起点中文网"].tap()
        app.segmentedControls.buttons["男频"].tap()
        XCTAssertTrue(app.buttons["plaza-rank-1"].waitForExistence(timeout: 24))
        let target = app.buttons["plaza-rank-12"]
        for _ in 0..<5 {
            if target.exists && target.isHittable { break }
            app.scrollViews["plaza.scroll"].firstMatch.swipeUp(velocity:.slow)
        }
        XCTAssertTrue(target.isHittable)
        shot("月票榜中段")
        target.tap()
        XCTAssertTrue(app.buttons["在线搜这本书"].waitForExistence(timeout:5))
        shot("中段详情")
        let close = app.buttons["plaza-close"]
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 5))
        close.tap()
        XCTAssertTrue(app.buttons["在线搜这本书"].waitForNonExistence(timeout:5))
        XCTAssertTrue(target.isHittable)
        shot("返回榜单")
    }

    func testPlazaFanqie() {
        let tab = navigation("广场")
        XCTAssertTrue(tab.waitForExistence(timeout:8))
        tab.tap()
        app.segmentedControls.buttons["番茄小说"].tap()
        app.segmentedControls.buttons["男频"].tap()
        app.segmentedControls.buttons["阅读榜"].tap()
        let first = app.buttons["fq-rank-1"]
        XCTAssertTrue(first.waitForExistence(timeout:25))
        XCTAssertTrue(first.label.contains("在读"))
        let initial = first.label
        app.buttons["换一批"].tap()
        app.segmentedControls.buttons["女频"].tap()
        app.segmentedControls.buttons["新书榜"].tap()
        XCTAssertTrue(first.waitForExistence(timeout:25))
        XCTAssertNotEqual(first.label,initial)
        shot("番茄女频")
        app.segmentedControls.buttons["起点中文网"].tap()
        XCTAssertTrue(app.buttons["plaza-boards"].waitForExistence(timeout:4))
        XCTAssertTrue(app.staticTexts["月票总榜"].exists)
        app.segmentedControls.buttons["番茄小说"].tap()
        XCTAssertTrue(first.waitForExistence(timeout:6))
        first.tap()
        let go = app.buttons["在线搜这本书"]
        XCTAssertTrue(go.waitForExistence(timeout:5))
        let download = app.buttons["番茄下载"]
        XCTAssertTrue(download.waitForExistence(timeout: 5))
        download.tap()
        XCTAssertTrue(app.navigationBars["书籍详情"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["下载可读章节"].waitForExistence(timeout: 25))
        app.buttons["关闭"].firstMatch.tap()
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 6))
    }

    func testPlaza() {
        let tab = navigation("广场")
        XCTAssertTrue(tab.waitForExistence(timeout: 6))
        tab.tap()
        app.segmentedControls.buttons["起点中文网"].tap()
        app.segmentedControls.buttons["男频"].tap()
        let row = app.buttons["plaza-rank-1"]
        let pick = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH 'plaza-pick-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 24))
        XCTAssertTrue(pick.waitForExistence(timeout: 24))
        let first = pick.identifier
        let male = row.label
        XCTAssertTrue(male.contains("月票"))
        shot("广场男频")
        app.buttons["换一批"].tap()
        XCTAssertNotEqual(first,pick.identifier)
        app.segmentedControls.buttons["女频"].tap()
        XCTAssertTrue(row.waitForExistence(timeout:24))
        XCTAssertTrue(pick.waitForExistence(timeout:24))
        XCTAssertTrue(app.segmentedControls.buttons["女频"].isSelected)
        XCTAssertNotEqual(male,row.label)
        XCTAssertTrue(row.label.contains("月票"))
        shot("广场女频")
        row.tap()
        let go = app.buttons["在线搜这本书"]
        XCTAssertTrue(go.waitForExistence(timeout:4))
        shot("榜单详情")
        XCTAssertTrue(go.isHittable)
        go.tap()
        XCTAssertTrue(go.waitForNonExistence(timeout:5))
        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout:6))
        XCTAssertFalse((app.textFields.firstMatch.value as? String ?? "").isEmpty)
        shot("带入搜书")
    }

    func testTabs() {
        for title in ["发现", "足迹", "我的"] {
            let tab = navigation(title)
            XCTAssertTrue(tab.waitForExistence(timeout: 6))
            tab.tap()
            shot(title)
        }
    }
}

extension ReaderUITests {
    func testComicModesAndThumbnails() {
        let title = app.staticTexts["江畔画册"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 6))
        title.tap()
        let settings = app.buttons["漫画阅读设置"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 6))
        settings.tap()
        let spreads = app.buttons["双页"].firstMatch
        XCTAssertTrue(spreads.waitForExistence(timeout: 4))
        spreads.tap()
        app.buttons["完成"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["1 / 2"].waitForExistence(timeout: 4))
        shot("漫画双页与窄屏回退")
        app.buttons["缩略图"].tap()
        let target = app.buttons.matching(NSPredicate(format: "label CONTAINS '第 2 页'")).firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        shot("漫画缩略图")
        target.tap()
        XCTAssertTrue(app.staticTexts["2 / 2"].waitForExistence(timeout: 4))
        settings.tap()
        app.buttons["条漫"].firstMatch.tap()
        app.buttons["完成"].firstMatch.tap()
        XCTAssertTrue(app.buttons["自动滚动"].waitForExistence(timeout: 5))
        shot("条漫控制栏")
        app.buttons["返回书架"].tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        XCTAssertTrue(app.buttons["自动滚动"].waitForExistence(timeout: 5))
    }
}

extension ReaderUITests {
    func testCloudShelf() { exerciseCloudShelf() }
    func testComicCloudShelf() { exerciseCloudShelf() }
    private func exerciseCloudShelf() {
        func click(_ name:String) {
            let button = app.buttons[name].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout:8),name)
            button.tap()
        }
        click("shelf.more")
        click("shelf.cloud")
        let enable = app.buttons["cloud.enable"].firstMatch
        XCTAssertTrue(enable.waitForExistence(timeout:8))
        shot("云端只读预览")
        enable.tap()
        click("登记本机")
        XCTAssertTrue(app.buttons["cloud.sync"].firstMatch.waitForExistence(timeout:6))
        click("本机")
        let book = app.buttons.matching(NSPredicate(format:"identifier BEGINSWITH %@", "cloud.item.")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout:6))
        book.tap()
        click("cloud.continuous")
        XCTAssertTrue(app.buttons["停止持续同步"].firstMatch.waitForExistence(timeout:10))
        shot("持续同步详情")
        click("各设备的同步选项")
        XCTAssertTrue(app.switches["持续同步"].firstMatch.waitForExistence(timeout:6))
        shot("单书选项")
    }
}

extension ReaderUITests {
    func testGuideNewOnboarding() {
        let steps = "navigation books find svip reading profile discover plaza add keyword sources format tasks channels boards comics comicAdd comicFind more cloud comicSources install favorite offline pixiv preview account sync downloads cache start"
        guide(steps)
        XCTAssertTrue(app.buttons["shelf.more"].firstMatch.waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["guide.next"].exists)
    }

    func testGuideKnownOnlyIntroducesChanges() {
        let update = app.staticTexts["guide.update"].firstMatch
        XCTAssertTrue(update.waitForExistence(timeout:6))
        app.buttons["guide.next"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["guide.comics"].firstMatch.waitForExistence(timeout:5))
        XCTAssertFalse(app.staticTexts["guide.navigation"].exists)
        shot("升级指引")
        app.buttons["guide.skip"].firstMatch.tap()
        XCTAssertTrue(app.buttons["shelf.more"].firstMatch.waitForExistence(timeout:5))
    }

    func testGuideReaderAtFirstNovel() {
        let item = app.staticTexts["赤壁赋"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout:6)); item.tap()
        guide("menu chapters bookmark typography")
        XCTAssertFalse(app.buttons["guide.next"].exists)
    }

    func testComicGuidePicturesAtFirstComic() {
        let item = app.staticTexts["江畔画册"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout:6)); item.tap()
        guide("artwork thumbnails artOptions")
        XCTAssertTrue(app.staticTexts["1 / 2"].firstMatch.waitForExistence(timeout:4))
    }

    private func guide(_ steps:String) {
        let overview = Set("navigation books find svip reading profile format start update".split(separator:" ").map(String.init))
        let forward = app.buttons["guide.next"].firstMatch
        let marker = app.descendants(matching:.any)["guide.spot"].firstMatch
        var missing = [String]()
        for step in steps.split(separator:" ").map(String.init) {
            let title = app.staticTexts["guide." + step].firstMatch
            guard title.waitForExistence(timeout:6) else { shot("指引未到达-" + step); XCTFail("未到达 " + step); return }
            if !overview.contains(step) && !marker.waitForExistence(timeout:1.7) { missing.append(step) }
            if !overview.contains(step), marker.exists {
                let frame = marker.frame
                if frame.width < 12 || frame.height < 10 || !app.frame.contains(CGPoint(x:frame.midX,y:frame.midY)) ||
                    frame.intersects(forward.frame) || frame.intersects(title.frame) { missing.append(step+"-重叠") }
            }
            shot("指引-" + step)
            if !forward.isHittable {
                let ready = XCTNSPredicateExpectation(predicate:NSPredicate(format:"hittable == true"),object:forward)
                XCTAssertEqual(XCTWaiter.wait(for:[ready],timeout:3),.completed,step + " " + forward.debugDescription)
            }
            let button = forward.frame
            XCTAssertGreaterThanOrEqual(button.height,43)
            XCTAssertTrue(app.frame.contains(CGPoint(x:button.midX,y:button.midY)))
            print("PARITY_GUIDE",step,button)
            forward.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).tap()
        }
        XCTAssertEqual(missing,[])
    }
}

extension ReaderUITests {
    func testFiveCommentKeyboardsAndReplies() {
        let book = app.staticTexts["赤壁赋"].firstMatch
        XCTAssertTrue(book.waitForExistence(timeout:8))
        book.tap()
        let body = app.textViews["reader.left"].firstMatch
        XCTAssertTrue(body.waitForExistence(timeout:6))
        readerPoint().tap()
        let notes = app.buttons["批注"].firstMatch
        XCTAssertTrue(notes.waitForExistence(timeout:6))
        notes.tap()
        let tab = app.segmentedControls.buttons["评论"].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout:5))
        tab.tap()
        let write = app.buttons["notes.compose"].firstMatch
        XCTAssertTrue(write.waitForExistence(timeout:4))
        let save = app.buttons["editor.save"].firstMatch
        let input = app.textViews["editor.input"].firstMatch
        for n in 1...5 {
            if n == 5 {
                let reply = app.buttons["notes.reply"].firstMatch
                XCTAssertTrue(reply.waitForExistence(timeout:4))
                reply.tap()
            } else { write.tap() }
            XCTAssertTrue(input.waitForExistence(timeout:4))
            input.tap()
            let text = "note \(n)"
            input.typeText(text)
            let keyboard = app.keyboards.firstMatch
            let software = keyboard.waitForExistence(timeout:1.3)
            print("PARITY_INPUT",n,software,input.frame,save.frame,software ? keyboard.frame : CGRect.zero)
            XCTAssertTrue(save.isEnabled)
            XCTAssertTrue(save.isHittable)
            XCTAssertTrue(app.frame.contains(CGPoint(x:save.frame.midX,y:save.frame.midY)))
            if software {
                XCTAssertLessThan(save.frame.maxY,keyboard.frame.minY)
                XCTAssertLessThan(input.frame.minY,keyboard.frame.minY)
            }
            if n == 1 || n == 5 { shot("评论键盘-\(n)") }
            save.tap()
            XCTAssertTrue(save.waitForNonExistence(timeout:5))
            XCTAssertTrue(write.waitForExistence(timeout:4))
            let title = app.navigationBars["评论 · \(n) 条"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout:4))
            XCTAssertTrue(app.buttons.matching(NSPredicate(format:"label CONTAINS %@",text)).firstMatch.exists
                          || app.staticTexts[text].firstMatch.exists)
            if n == 1 {
                let expand = app.buttons["notes.expand"].firstMatch
                XCTAssertTrue(expand.waitForExistence(timeout:4))
                expand.tap()
                shot("长摘录展开")
                expand.tap()
            }
        }
        shot("提交四条评论和一条回复")
    }
}

extension ReaderUITests {
    func testRapidShelfChanges() {
        let novels = app.buttons["shelf.novel"].firstMatch
        let comics = app.buttons["shelf.comic"].firstMatch
        XCTAssertTrue(novels.waitForExistence(timeout:8))
        XCTAssertTrue(novels.isSelected)
        for move in 0..<8 {
            let showComic = move.isMultiple(of:2)
            (showComic ? comics : novels).tap()
            XCTAssertEqual(comics.isSelected,showComic)
            XCTAssertEqual(novels.isSelected,!showComic)
            XCTAssertEqual(app.buttons["comic.search"].firstMatch.exists,showComic)
            XCTAssertEqual(app.staticTexts["赤壁赋"].firstMatch.exists,!showComic)
            if move >= 6 { shot(showComic ? "切换漫画" : "切换小说") }
        }
    }

    func testGestureCancellation() {
        let title = app.staticTexts["横江记"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout:8))
        title.tap()
        let page = app.staticTexts["reader.page"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout:8))
        let initial = page.label
        let start = readerPoint(0.63)
        let end = readerPoint(0.54)
        start.press(forDuration:0.07,thenDragTo:end,withVelocity:100,thenHoldForDuration:0.5)
        shot("短拖取消翻页")
        XCTAssertEqual(page.label,initial)
        readerPoint().tap()
        let back = app.buttons["返回书架"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout:5))
        back.tap()
        XCTAssertTrue(title.waitForExistence(timeout:6))
        title.tap()
        XCTAssertTrue(page.waitForExistence(timeout:6))
        XCTAssertEqual(page.label,initial)
        readerPoint(0.83).press(forDuration:0.04,thenDragTo:readerPoint(0.12))
        let changed = XCTNSPredicateExpectation(predicate:NSPredicate(format:"label != %@",initial),object:page)
        XCTAssertEqual(XCTWaiter.wait(for:[changed],timeout:6),.completed)
        shot("完成拖动翻页")
    }

    func testRightColumnSelection() throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("Mac 另测文本选择")
        #else
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "在 iPad 宽屏验证双栏")
        rotateAndSettle(.landscapeLeft)
        defer { XCUIDevice.shared.orientation = .portrait }
        let title = app.staticTexts["横江记"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout:8))
        title.tap()
        let right = app.textViews["reader.right"].firstMatch
        XCTAssertTrue(right.waitForExistence(timeout:6))
        let left = app.textViews["reader.left"].firstMatch
        XCTAssertGreaterThan(right.frame.minX,left.frame.maxX)
        let text = try XCTUnwrap(right.value as? String)
        XCTAssertFalse(text.isEmpty)
        right.coordinate(withNormalizedOffset:CGVector(dx:0.42,dy:0.36)).press(forDuration:1.05)
        shot("右栏选字")
        let note = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@", "记笔记")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout:6))
        note.tap()
        let quote = app.staticTexts["editor.quote"].firstMatch
        XCTAssertTrue(quote.waitForExistence(timeout:6))
        XCTAssertFalse(quote.label.isEmpty)
        XCTAssertTrue(text.contains(quote.label))
        shot("右栏摘录")
        app.buttons["editor.save"].firstMatch.tap()
        XCTAssertTrue(quote.waitForNonExistence(timeout:6))
        rotateAndSettle(.portrait)
        XCTAssertTrue(left.waitForExistence(timeout:6))
        shot("旋转重排")
        #endif
    }

    func testHelpReplayUsesSample() {
        let me = navigation("我的")
        XCTAssertTrue(me.waitForExistence(timeout:6))
        me.tap()
        let help = app.buttons["profile.help"].firstMatch
        for _ in 0..<4 where !help.isHittable { app.swipeUp() }
        XCTAssertTrue(help.isHittable)
        help.tap()
        let demo = app.buttons["guide.novelDemo"].firstMatch
        XCTAssertTrue(demo.waitForExistence(timeout:6))
        demo.tap()
        guide("menu chapters bookmark typography")
        XCTAssertFalse(app.buttons["guide.next"].exists)
        navigation("书架").tap()
        XCTAssertTrue(app.staticTexts["赤壁赋"].firstMatch.waitForExistence(timeout:6))
        XCTAssertFalse(app.buttons["继续阅读"].exists)
        shot("演示后原书架")
    }
}

#if !targetEnvironment(macCatalyst)
extension ReaderUITests {
    /// The first accessibility snapshot after rotation can still use the old
    /// bounds. Do not type or sample the transition curtain as a final layout.
    private func rotateAndSettle(_ orientation: UIDeviceOrientation,
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCUIDevice.shared.orientation = orientation
        let until = Date().addingTimeInterval(7)
        var last = CGRect.null
        var stableSince = Date()
        while Date() < until {
            let rect = app.frame
            if rect != last {
                last = rect
                stableSince = Date()
            }
            if rect.height > 0, rect.width > 0,
               (rect.width > rect.height) == orientation.isLandscape,
               Date().timeIntervalSince(stableSince) > 0.45 { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.08))
        }
        XCTFail("旋转后窗口未稳定：\(last)", file:file, line:line)
    }

    func testComicSourceRotation() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "在 iPad 上验证左右栏")
        rotateAndSettle(.landscapeLeft)
        defer { XCUIDevice.shared.orientation = .portrait }
        let more = app.buttons["shelf.more"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout:8))
        more.tap()
        let sources = app.buttons["shelf.sources"].firstMatch
        XCTAssertTrue(sources.waitForExistence(timeout:5))
        sources.tap()
        let pixiv = app.buttons["sources.row.pixiv"].firstMatch
        XCTAssertTrue(pixiv.waitForExistence(timeout:6))
        pixiv.tap()
        let toggle = app.switches["sources.enabled.pixiv"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout:5))
        let state = try XCTUnwrap(toggle.value as? String)
        XCTAssertTrue(pixiv.isSelected)
        shot("漫画源-横屏选择")
        for turn in [UIDeviceOrientation.portrait,.landscapeRight] {
            rotateAndSettle(turn)
            XCTAssertTrue(pixiv.waitForExistence(timeout:5))
            XCTAssertTrue(pixiv.isSelected)
            XCTAssertTrue(toggle.waitForExistence(timeout:6))
            XCTAssertEqual(toggle.value as? String,state)
            XCTAssertTrue(toggle.isHittable)
            shot(turn == .portrait ? "漫画源-缩回竖屏" : "漫画源-恢复宽屏")
        }
    }

    func testPortraitSearchRotation() {
        let find = app.buttons["shelf.find"].firstMatch
        XCTAssertTrue(find.waitForExistence(timeout:8))
        find.tap()
        let box = app.textFields["shelf.query"].firstMatch
        XCTAssertTrue(box.waitForExistence(timeout:6))
        box.tap()
        box.typeText("spring")
        shot("搜索-旋转前")
        defer { XCUIDevice.shared.orientation = .portrait }
        rotateAndSettle(.landscapeLeft)
        XCTAssertTrue(box.waitForExistence(timeout:5))
        XCTAssertEqual(box.value as? String,"spring")
        box.typeText(" 9")
        XCTAssertEqual(box.value as? String,"spring 9")
        shot("搜索-横屏保留焦点")
        rotateAndSettle(.portrait)
        XCTAssertTrue(box.waitForExistence(timeout:5))
        XCTAssertEqual(box.value as? String,"spring 9")
        shot("搜索-返回竖屏")
    }
}
#endif
