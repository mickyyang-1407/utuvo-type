import CryptoKit
import XCTest
@testable import UTUVOTypeiOS

/// T2f：設定 → 開放原始碼授權。
///
/// 頁面資料在 `ios/App/OpenSourceLicenses.json`（由 `build_catalog.py` 從各元件版本的 LICENSE 檔原樣產生）。
/// 這組測試把「Package.resolved 每個元件都要列在授權頁」與「每份條文和來源檔 SHA-256 一致」釘住。
final class OpenSourceLicensesTests: XCTestCase {

    private static let iosRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func catalog() throws -> [OpenSourceLicenseComponent] {
        try OpenSourceLicenses.load(from: .main)
    }

    private func packageResolvedURL() -> URL {
        if let override = ProcessInfo.processInfo.environment["UTUVO_LICENSE_RESOLVED"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return Self.iosRoot.appendingPathComponent("UTUVO Type.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
    }

    private func resolvedIdentities(from url: URL) throws -> Set<String> {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
                                   "\(url.path) 不是 JSON 物件")
        let pins = try XCTUnwrap(object["pins"] as? [[String: Any]], "Package.resolved 沒有 pins")
        return Set(pins.compactMap { $0["identity"] as? String })
    }

    /// 共用的檢查：把一份 Package.resolved 的 pin 和授權頁列出的 resolvedIdentity 對起來，回傳沒列到的。
    static func unlistedPackages(resolvedURL: URL, catalog: [OpenSourceLicenseComponent]) throws -> [String] {
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: resolvedURL)) as? [String: Any],
                                   "\(resolvedURL.path) 不是 JSON 物件")
        let pins = try XCTUnwrap(object["pins"] as? [[String: Any]], "Package.resolved 沒有 pins")
        let resolved = Set(pins.compactMap { $0["identity"] as? String })
        let listed = Set(catalog.compactMap(\.resolvedIdentity))
        return resolved.subtracting(listed).sorted()
    }

    /// 工單驗收的那一條：`Package.resolved` 多了沒列在頁面的元件就會紅。
    func testEveryResolvedPackageIsListedOnTheLicencePage() throws {
        let components = try catalog()
        let missing = try Self.unlistedPackages(resolvedURL: packageResolvedURL(), catalog: components)
        XCTAssertTrue(missing.isEmpty, "Package.resolved 有元件沒列在授權頁：\(missing)")

        let pinned = try resolvedIdentities(from: packageResolvedURL())
        XCTAssertGreaterThanOrEqual(pinned.count, 12, "Package.resolved 應至少有 12 個元件，實際 \(pinned.count)：\(pinned.sorted())")
        let listed = Set(components.compactMap(\.resolvedIdentity))
        XCTAssertEqual(missing, [], "沒列到的：\(missing)")
        XCTAssertTrue(pinned.isSubset(of: listed), "有 pin 不在授權頁：\(pinned.subtracting(listed).sorted())")
    }

    /// 反向驗證：多一個沒列在頁面的 pin，同一個檢查函式真的會列出它（不是形同虛設）。
    func testAddedResolvedPackageWouldTurnTheCheckRed() throws {
        let components = try catalog()
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("Package.resolved-extra-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let json = """
        {
          "originHash" : "test",
          "pins" : [
            { "identity" : "mlx-swift", "kind" : "remoteSourceControl", "location" : "https://github.com/ml-explore/mlx-swift", "state" : { "revision" : "0", "version" : "0.31.6" } },
            { "identity" : "not-listed-anywhere", "kind" : "remoteSourceControl", "location" : "https://example.com/not-listed", "state" : { "revision" : "0", "version" : "1.0.0" } }
          ],
          "version" : 3
        }
        """
        try json.write(to: temp, atomically: true, encoding: .utf8)
        let missing = try Self.unlistedPackages(resolvedURL: temp, catalog: components)
        XCTAssertEqual(missing, ["not-listed-anywhere"], "多了沒列的 pin 必須被檢查抓出來")
    }

    /// 每一份條文都在，且與來源 LICENSE 檔的 SHA-256 一致（沒有手打、沒有改字）。
    func testEveryLicenceTextMatchesItsRecordedSourceHash() throws {
        let components = try catalog()
        var checked = 0
        for component in components {
            guard let text = component.licenseText else { continue }
            XCTAssertFalse(text.isEmpty, "\(component.id) 的授權條文是空的")
            let digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(digest, component.licenseSHA256, "\(component.id) 的授權條文和來源檔 SHA-256 不一致")
            XCTAssertGreaterThan(text.count, 80, "\(component.id) 的條文短得不尋常（\(text.count) 字）")
            checked += 1
        }
        XCTAssertEqual(checked, 20, "應有 20 個元件附授權全文（12 個 Package.resolved + 2 個本機套件 + 1 個改寫程式 + 5 個字表），實際 \(checked)")
        let ids = Set(components.map(\.id))
        for required in ["mlx-swift", "swift-transformers", "swift-collections", "UTUVOLiteRTLM",
                         "UTUVOQwenASR", "OpenCC", "McBopomofo", "SCOWL", "Qwen3-ASR-0.6B-MLX-4bit",
                         "gemma-4-E2B-it-litert-lm"] {
            XCTAssertTrue(ids.contains(required), "授權頁少了 \(required)")
        }
    }

    /// 找不到授權檔的元件要列出來（模型、資料），但不自己補條文。
    func testComponentsWithoutLicenceFileAreListedWithoutMadeUpText() throws {
        let components = try catalog()
        let missing = components.filter { $0.licenseText == nil }
        XCTAssertEqual(Set(missing.map(\.id)),
                       ["Qwen3-ASR-0.6B-MLX-4bit", "gemma-4-E2B-it-litert-lm", "NAER-vocabulary"])
        for component in missing {
            XCTAssertFalse(component.source.isEmpty, "\(component.id) 要列來源")
            XCTAssertFalse(component.licenseName.isEmpty, "\(component.id) 要列授權名稱")
        }
    }

    /// 新加的介面字串中英文（與簡中）都要在字串目錄裡，不能只有繁中。
    func testNewInterfaceStringsHaveEnglishAndSimplifiedChinese() throws {
        let url = Self.iosRoot.appendingPathComponent("App/OpenSourceLicenses.xcstrings")
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let strings = try XCTUnwrap(object["strings"] as? [String: [String: Any]])
        let keys = [
            "開放原始碼授權", "以下是 UTUVO Type 使用與下載的開放原始碼元件及授權條文。條文保留原文。",
            "版權", "來源", "授權檔", "NOTICE 檔", "找不到授權檔的元件", "授權",
            "上游沒有附授權檔，這裡只列出名稱與來源，不自行補上條文。",
            "未附授權檔", "授權檔未列版權行", "Swift 套件", "本機套件", "改寫自上游程式",
            "字表／資料", "下載模型",
        ]
        for key in keys {
            let node = try XCTUnwrap(strings[key], "字串目錄少了「\(key)」")
            let localizations = node["localizations"] as? [String: Any]
            for locale in ["en", "zh-Hans"] {
                let unit = localizations?[locale] as? [String: Any]
                let stringUnit = unit?["stringUnit"] as? [String: Any]
                let value = stringUnit?["value"] as? String ?? ""
                XCTAssertFalse(value.isEmpty, "「\(key)」的 \(locale) 是空的")
                XCTAssertEqual(stringUnit?["state"] as? String, "translated", "「\(key)」的 \(locale) 不是 translated")
            }
        }
    }
}
