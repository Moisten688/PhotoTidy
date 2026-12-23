import XCTest

/// UI 测试：验证四个 Tab 存在并能切换、权限弹窗可被正确处理。
final class PhotoTidyUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    func testTabBarShowsFourTabsAndSwitches() {
        let app = XCUIApplication()
        app.launch()

        // 拦截并处理系统「照片权限」弹窗
        addUIInterruptionMonitor(withDescription: "照片权限") { alert in
            for label in ["允许访问所有照片", "允许", "Allow Full Access", "Allow", "OK"] {
                let button = alert.buttons[label]
                if button.exists {
                    button.tap()
                    return true
                }
            }
            return false
        }

        // 如果当前停在自定义权限页，点「允许访问」触发系统弹窗
        let allowButton = app.buttons["允许访问"]
        if allowButton.waitForExistence(timeout: 3) {
            allowButton.tap()
            app.tap() // 触发 interruption monitor 处理系统弹窗
        }

        // 验证 Tab 栏
        let tabBar = app.tabBars.firstMatch
        XCTAssertTrue(tabBar.waitForExistence(timeout: 8), "应出现 Tab 栏")
        XCTAssertTrue(tabBar.buttons["图库"].exists)
        XCTAssertTrue(tabBar.buttons["智能分组"].exists)
        XCTAssertTrue(tabBar.buttons["待清理"].exists)
        XCTAssertTrue(tabBar.buttons["设置"].exists)

        // 依次切换并验证各页导航标题
        tabBar.buttons["智能分组"].tap()
        XCTAssertTrue(app.navigationBars["智能分组"].waitForExistence(timeout: 3))

        tabBar.buttons["待清理"].tap()
        XCTAssertTrue(app.navigationBars["待清理"].waitForExistence(timeout: 3))

        tabBar.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 3))

        tabBar.buttons["图库"].tap()
        XCTAssertTrue(app.navigationBars["图库"].waitForExistence(timeout: 3))
    }
}
