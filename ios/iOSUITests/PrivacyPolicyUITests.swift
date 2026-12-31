import XCTest

/// 蘋果要求隱私權政策在App裡就找得到。三種語言各走一次：設定捲到底、看得到、點了真的打開網頁。
@MainActor
final class PrivacyPolicyUITests: XCTestCase {
    func testPrivacyPolicyOpensFromSettingsInTraditionalChinese() { open(language: "zh-Hant", title: "隱私權政策") }
    func testPrivacyPolicyOpensFromSettingsInSimplifiedChinese() { open(language: "zh-Hans", title: "隐私政策") }
    func testPrivacyPolicyOpensFromSettingsInEnglish() { open(language: "en", title: "Privacy Policy") }

    private func open(language: String, title: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-utuvo.type.ios.debugTab", "2", "-AppleLanguages", "(\(language))"]
        app.launch()
        defer { app.terminate() }
        let row = app.descendants(matching: .any)["privacyPolicyRow"].firstMatch
        for _ in 0..<20 where !(row.exists && row.isHittable) { app.swipeUp() }
        XCTAssertTrue(row.exists && row.isHittable, "設定裡找不到隱私權政策")
        XCTAssertTrue(row.label.contains(title), "\(language)的標題是「\(row.label)」")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "隱私權政策-\(language)"
        shot.lifetime = .keepAlways
        add(shot)
        row.tap()
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 15), "點了沒有打開網頁")
        safari.terminate()
    }
}
