import XCTest

final class ReaderUITests: XCTestCase {
    let app = XCUIApplication()
    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchArguments = ["-ReaderUITest", "-library.comics", name.contains("testComic") ? "YES" : "NO", "-reader.hintSeen", "YES", "-AppleLanguages", "(zh-Hans)"]
        if name.contains("CloudShelf") { app.launchArguments.append("-CloudFixture") }
        if name.contains("testRelease") { app.launchArguments.append("-ReleaseFixture") }
        if name.contains("testComicOnline") { app.launchArguments += ["-MangaFixture", "-manga.source", "mangadex"] }
        else if name.contains("testComic") { app.launchArguments.append("-ComicFixture") }
        if name.contains("testAcrossChapters") { app.launchArguments.append("-LongScrollFixture") }
        if name.contains("testPlaza") {
            try XCTSkipUnless(ProcessInfo.processInfo.environment["READER_LIVE_TEST"] == "1", "广场联网交互验证")
            app.launchArguments += ["-online.selectedSources", "no-sources"]
        }
        app.launch()
    }

    func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func tap(_ x: CGFloat, _ y: CGFloat) {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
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
        app.staticTexts["赤壁赋"].firstMatch.tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 6))
        shot("正文")
        app.swipeLeft(velocity:.slow)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '2 / '")).firstMatch.waitForExistence(timeout: 3))
        shot("平滑翻页后")
        tap(0.5, 0.5)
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
        XCTAssertTrue(app.staticTexts["赤壁赋"].firstMatch.waitForExistence(timeout: 6))
        app.staticTexts["赤壁赋"].firstMatch.tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 6))
        tap(0.5, 0.5)
        app.buttons["夜间"].tap()
        XCTAssertTrue(app.buttons["日间"].waitForExistence(timeout: 4))
        shot("夜间")
        app.buttons["排版"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS '翻页效果'")).firstMatch.tap()
        app.buttons["仿真卷页"].firstMatch.tap()
        app.buttons["完成"].firstMatch.tap()
        tap(0.5, 0.5)
        tap(0.8, 0.5)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '2 / '")).firstMatch.waitForExistence(timeout: 5))
        tap(0.5, 0.5)
        app.buttons["排版"].tap()
        app.segmentedControls.buttons["滚动"].firstMatch.tap()
        app.buttons["完成"].firstMatch.tap()
        tap(0.5,0.5)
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
        tap(0.5,0.45)
        app.buttons["返回书架"].tap()
        XCTAssertTrue(scroll.waitForNonExistence(timeout: 5))
        app.staticTexts["继续阅读"].firstMatch.tap()
        XCTAssertTrue(scroll.waitForExistence(timeout:5))
        XCTAssertEqual(label.label, position)
        for _ in 0..<4 { scroll.swipeDown(velocity:.slow) }
        XCTAssertEqual(label.label,"1 / 12 章")
    }

    func testPlazaScrollingCovers() {
        let tab = app.tabBars.buttons["广场"]
        XCTAssertTrue(tab.waitForExistence(timeout: 6))
        tab.tap()
        app.segmentedControls.buttons["起点中文网"].tap()
        app.segmentedControls.buttons["男频"].tap()
        XCTAssertTrue(app.buttons["plaza-rank-1"].waitForExistence(timeout: 24))
        let target = app.buttons["plaza-rank-12"]
        for _ in 0..<5 {
            if target.exists && target.isHittable { break }
            let start = app.coordinate(withNormalizedOffset:CGVector(dx:0.7,dy:0.78))
            let end = app.coordinate(withNormalizedOffset:CGVector(dx:0.7,dy:0.23))
            start.press(forDuration:0.06,thenDragTo:end,withVelocity:.slow,thenHoldForDuration:0.25)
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
        let tab = app.tabBars.buttons["广场"]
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
        let tab = app.tabBars.buttons["广场"]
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
            let tab = app.tabBars.buttons[title]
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
