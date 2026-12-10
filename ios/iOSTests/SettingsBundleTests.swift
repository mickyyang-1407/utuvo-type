import XCTest

/// 系統「設定 → UTUVO Type」第一層鍵盤引導（`Settings.bundle`）。
final class SettingsBundleTests: XCTestCase {
    func testSettingsBundleRootPlistAndStringsExistInAppBundle() throws {
        let settingsURL = try XCTUnwrap(Bundle.main.url(forResource: "Settings", withExtension: "bundle"),
                                        "UTUVOTypeiOS.app 缺少 Settings.bundle")
        let settingsBundle = try XCTUnwrap(Bundle(url: settingsURL))

        let rootPlistURL = settingsURL.appendingPathComponent("Root.plist")
        let plistData = try Data(contentsOf: rootPlistURL)
        let root = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        )
        XCTAssertEqual(root["StringsTable"] as? String, "Root")

        let specifiers = try XCTUnwrap(root["PreferenceSpecifiers"] as? [[String: Any]])
        XCTAssertTrue(specifiers.contains {
            ($0["Type"] as? String) == "PSGroupSpecifier"
                && ($0["Title"] as? String) == "KeyboardSetupTitle"
                && ($0["FooterText"] as? String) == "KeyboardSetupFooter"
        })

        let expected: [(locale: String, requiredWords: [String])] = [
            ("zh-Hant", ["鍵盤", "允許完整取用"]),
            ("zh-Hans", ["键盘", "允许完全访问"]),
            ("en", ["Keyboards", "Allow Full Access"]),
        ]

        for (locale, requiredWords) in expected {
            let lprojURL = try XCTUnwrap(
                settingsBundle.url(forResource: locale, withExtension: "lproj"),
                "Settings.bundle 缺少 \(locale).lproj"
            )
            let stringsURL = lprojURL.appendingPathComponent("Root.strings")
            let stringsData = try Data(contentsOf: stringsURL)
            let dict = try XCTUnwrap(
                PropertyListSerialization.propertyList(from: stringsData, format: nil) as? [String: String],
                "無法解析 \(locale).lproj/Root.strings"
            )
            XCTAssertFalse(dict["KeyboardSetupTitle", default: ""].isEmpty, "\(locale) 缺少 KeyboardSetupTitle")
            let footer = dict["KeyboardSetupFooter", default: ""]
            for word in requiredWords {
                XCTAssertTrue(footer.contains(word), "\(locale) Root.strings 應包含「\(word)」：\(footer)")
            }
        }
    }
}
