import SwiftUI

/// One third-party component the app uses, with the licence text copied verbatim
/// from that version's LICENSE file (see `OpenSourceLicenses.json`).
struct OpenSourceLicenseComponent: Codable, Identifiable, Equatable {
    let id: String
    let name: String
    let version: String
    let kind: String
    let copyright: String
    let licenseName: String
    let source: String
    let licensePath: String
    let licenseText: String?
    let licenseSHA256: String?
    let noticePath: String?
    let noticeText: String?
    let noticeSHA256: String?
    let missingNote: String?
    let resolvedIdentity: String?
    let usedFor: String?
}

enum OpenSourceLicenses {
    static let resourceName = "OpenSourceLicenses"

    static func load(from bundle: Bundle = .main) throws -> [OpenSourceLicenseComponent] {
        guard let url = bundle.url(forResource: resourceName, withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(Catalog.self, from: data).components
    }

    static func bundled() -> [OpenSourceLicenseComponent] {
        (try? load()) ?? []
    }

    private struct Catalog: Decodable {
        let components: [OpenSourceLicenseComponent]
    }
}

/// 設定 → 開放原始碼授權：每個元件的名稱、版權、來源與授權全文（原文，不翻譯）。
/// 點選元件後顯示原文，沒有附檔的元件保留來源和授權名稱。
struct OpenSourceLicensesView: View {
    private let languageOverride: String?
    private let components: [OpenSourceLicenseComponent]

    init(languageOverride: String? = nil, components: [OpenSourceLicenseComponent]? = nil) {
        self.languageOverride = languageOverride
        self.components = components ?? OpenSourceLicenses.bundled()
    }

    var body: some View {
        Form {
            Text(verbatim: t("以下是 UTUVO Type 使用與下載的開放原始碼元件及授權條文。條文保留原文。"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                // Form會把透明列也裁成圓角。讓首尾兩行避開圓角，左右仍與標題對齊。
                .listRowInsets(EdgeInsets(top: 24, leading: 0, bottom: 24, trailing: 0))
                .listRowBackground(Color.clear)
            Section {
                ForEach(components) { component in
                    NavigationLink {
                        detail(component)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            componentHeader(component)
                            Text(verbatim: component.licenseName)
                                .font(.subheadline)
                        }
                        .padding(.vertical, 4)
                        .accessibilityElement(children: .combine)
                    }
                    .accessibilityIdentifier("license-\(component.id)")
                }
            }
        }
        .listSectionSpacing(0)
        .scrollContentBackground(.hidden)
        .roomBelowHinge()
        .besideHinge()
        .background(Aurora.Backdrop())
        .navigationTitle(Text(verbatim: t("開放原始碼授權")))
        .navigationBarTitleDisplayMode(UIDevice.current.userInterfaceIdiom == .pad ? .inline : .automatic)
        .accessibilityIdentifier("openSourceLicensesPage")
    }

    private func detail(_ component: OpenSourceLicenseComponent) -> some View {
        ScrollView {
            SpreadStack(spacing: 14, margin: 20) {
                VStack(alignment: .leading, spacing: 14) {
                    componentHeader(component)
                    metadata(component)
                    if let notice = component.noticeText {
                        Text(verbatim: "NOTICE").font(.caption.weight(.semibold))
                        Text(verbatim: notice)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    if let text = component.licenseText {
                        Text(verbatim: text)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                    } else {
                        Text(verbatim: t("未附授權檔")).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12)
            }
        }
        .keepsPlace()
        .background(Aurora.Backdrop())
        .navigationTitle(Text(verbatim: component.name))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("license-detail-\(component.id)")
    }

    private func componentHeader(_ component: OpenSourceLicenseComponent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: component.name)
                .font(.headline)
            Text(verbatim: "\(kindLabel(component.kind)) · \(component.version)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func metadata(_ component: OpenSourceLicenseComponent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !component.copyright.isEmpty {
                infoRow(t("版權"), component.copyright)
            } else if component.licenseText != nil {
                infoRow(t("版權"), t("授權檔未列版權行"))
            }
            infoRow(t("授權"), component.licenseName)
            infoRow(t("來源"), component.source)
            if !component.licensePath.isEmpty {
                infoRow(t("授權檔"), component.licensePath)
            }
            if let noticePath = component.noticePath, !noticePath.isEmpty {
                infoRow(t("NOTICE 檔"), noticePath)
            }
        }
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(.footnote)
                .textSelection(.enabled)
        }
    }

    private func kindLabel(_ kind: String) -> String {
        switch kind {
        case "swiftPackage": return t("Swift 套件")
        case "localPackage": return t("本機套件")
        case "adaptedCode": return t("改寫自上游程式")
        case "wordList": return t("字表／資料")
        case "model": return t("下載模型")
        default: return kind
        }
    }

    private static let table = "OpenSourceLicenses"

    /// 畫面文字跟系統介面語言（`AppleLanguages`）；截圖測試可指定語言。
    private func t(_ key: String) -> String {
        if let language = languageOverride,
           let path = Bundle.main.path(forResource: language, ofType: "lproj"),
           let bundle = Bundle(path: path) {
            return bundle.localizedString(forKey: key, value: key, table: Self.table)
        }
        return Bundle.main.localizedString(forKey: key, value: key, table: Self.table)
    }
}
