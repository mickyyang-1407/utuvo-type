// ReturnApps.swift
// 「開麥克風後回到哪個 App」：對齊 Hex iOS（anomalyco/hex，MIT）的 Return to 設計。
import Foundation

/// 使用者可以挑的回去目標。`id` 是宿主的 bundle id，網址一律查 `KnownAppSchemes`（實機驗過的那張表）。
struct ReturnApp: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

/// iOS 沒有公開 API 能知道鍵盤是在哪個 App 裡叫出來的（送審版的 `HostAppResolver` 永遠回「不知道」），
/// 所以鍵盤叫起主 app 開麥克風之後，以前一律停在 UTUVO Type，要使用者自己點左上角「◀︎」回去。
///
/// Hex 的做法：讓使用者自己挑「平常在哪個 App 講話」，之後每次開麥克風就用那個 App 的公開 URL scheme
/// 把它叫回前景。挑錯的代價是跳到別的 App，所以：
///   - 預設不自動（`selectedID == nil`），跟以前一樣；
///   - 鍵盤上隨時看得到目前會回到哪裡（↩ 按鈕），點一下就能換；
///   - 只收 `KnownAppSchemes` 裡有網址的 App。
enum ReturnApps {
    static let selectedKey = "utuvo.type.returnApp.selected"
    static let recentKey = "utuvo.type.returnApp.recent"
    static var defaults: UserDefaults { KeyboardPresence.defaults }

    /// 快捷列（鍵盤面板與開麥克風畫面）最多幾個 App。
    static let quickLimit = 7
    /// 快捷列預設：台灣最常講話的地方在前面。
    static let defaultQuickIDs = [
        "jp.naver.line", "com.apple.MobileSMS", "com.facebook.Messenger", "com.apple.mobilenotes",
        "com.openai.chat", "com.anthropic.claude", "com.burbn.barcelona",
    ]

    /// 全部可選的 App（設定頁的完整清單）。名字要在呼叫當下才翻譯，所以是 computed。
    static var catalog: [ReturnApp] {
        [
            ReturnApp(id: "jp.naver.line", name: "LINE"),
            ReturnApp(id: "com.apple.MobileSMS", name: String(localized: "訊息")),
            ReturnApp(id: "com.facebook.Messenger", name: "Messenger"),
            ReturnApp(id: "com.apple.mobilenotes", name: String(localized: "備忘錄")),
            ReturnApp(id: "com.openai.chat", name: "ChatGPT"),
            ReturnApp(id: "com.anthropic.claude", name: "Claude"),
            ReturnApp(id: "com.burbn.barcelona", name: "Threads"),
            ReturnApp(id: "com.burbn.instagram", name: "Instagram"),
            ReturnApp(id: "com.facebook.Facebook", name: "Facebook"),
            ReturnApp(id: "com.google.gemini", name: "Gemini"),
            ReturnApp(id: "ai.perplexity.app", name: "Perplexity"),
            ReturnApp(id: "ai.x.GrokApp", name: "Grok"),
            ReturnApp(id: "com.apple.mobilemail", name: String(localized: "郵件")),
            ReturnApp(id: "com.google.Gmail", name: "Gmail"),
            ReturnApp(id: "com.microsoft.Office.Outlook", name: "Outlook"),
            ReturnApp(id: "com.tinyspeck.chatlyio", name: "Slack"),
            ReturnApp(id: "com.microsoft.skype.teams", name: "Teams"),
            ReturnApp(id: "com.hammerandchisel.discord", name: "Discord"),
            ReturnApp(id: "net.whatsapp.WhatsApp", name: "WhatsApp"),
            ReturnApp(id: "com.telegram.telegram-ios", name: "Telegram"),
            ReturnApp(id: "com.tencent.xin", name: String(localized: "微信")),
            ReturnApp(id: "com.atebits.Tweetie2", name: "X"),
            ReturnApp(id: "notion.id", name: "Notion"),
            ReturnApp(id: "md.obsidian", name: "Obsidian"),
            ReturnApp(id: "com.agiletortoise.Drafts5", name: "Drafts"),
            ReturnApp(id: "com.google.Docs", name: String(localized: "Google 文件")),
            ReturnApp(id: "com.apple.Pages", name: "Pages"),
            ReturnApp(id: "com.apple.reminders", name: String(localized: "提醒事項")),
        ]
    }

    static func app(for id: String?) -> ReturnApp? {
        guard let id, !id.isEmpty else { return nil }
        return catalog.first { $0.id == id }
    }

    /// 目前選的回去目標（nil＝不自動，自己滑回去）。只認清單裡的 App。
    static var selectedID: String? {
        get { app(for: defaults.string(forKey: selectedKey))?.id }
        set {
            if let id = newValue, app(for: id) != nil {
                defaults.set(id, forKey: selectedKey)
                defaults.set(bumpRecent(defaults.stringArray(forKey: recentKey) ?? [], with: id), forKey: recentKey)
            } else {
                defaults.removeObject(forKey: selectedKey)
            }
        }
    }

    static var selected: ReturnApp? { app(for: selectedID) }

    /// 快捷列：最近挑過、但不在預設裡的 App 排前面（最多 3 個），其餘照預設順序；位置大致固定，手指記得住。
    static var quick: [ReturnApp] {
        quickIDs(recent: defaults.stringArray(forKey: recentKey) ?? []).compactMap(app(for:))
    }

    static func quickIDs(recent: [String], defaultIDs: [String] = defaultQuickIDs, limit: Int = quickLimit) -> [String] {
        let extra = recent.filter { !defaultIDs.contains($0) }.prefix(3)
        var seen = Set<String>()
        return (Array(extra) + defaultIDs).filter { seen.insert($0).inserted }.prefix(limit).map { $0 }
    }

    static func bumpRecent(_ recent: [String], with id: String, limit: Int = 8) -> [String] {
        Array(([id] + recent.filter { $0 != id }).prefix(limit))
    }

    /// 鍵盤叫起主 app 時要帶的回去目標：真的知道宿主就用宿主（目前只有除錯版可能知道），否則用使用者挑的。
    static func returnTarget(detectedHost: String?) -> String? {
        detectedHost ?? selectedID
    }
}
