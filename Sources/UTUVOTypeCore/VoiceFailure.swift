import Foundation

/// 語音失敗的**具名分類**（跨平台核心；使用者看得到的句子留在各平台層）。
///
/// 為什麼要這一層（2026-11-20，REA 分段比對 Typeless iOS 2.13.0）：
/// Typeless 鍵盤把每一種失敗都分開命名並配一句專屬的話——
/// `messages__error__audio_service_start_failed`（開不起來）、
/// `audio_service_recording_failed`（錄音中壞掉）、
/// `audio_service_stop_recording_failed`（停不掉）、
/// `audio_service_interrupted_by_other_application`（被別的 App 打斷）、
/// `audio_service_interruption_with_exception`（中斷時出例外）、
/// `audio_silence_detected`（沒有聲音）、
/// `microphone_inuse` / `microphone_resumed`（麥克風被搶走／搶回來）。
/// 使用者因此知道下一步該做什麼。
///
/// UTUVO Type 原本只有一個自由字串（`VoiceBridge.State.error`）：畫面上看得到話，
/// 但**程式分辨不出是哪一種失敗**——診斷只能靠人讀句子，日誌無法統計，
/// 鍵盤也無法依失敗種類做不同反應（麥克風被搶走要「關掉別的 App 再試」，
/// 沒聽見要「再說一次」，這兩件事的建議完全不同）。
///
/// 這裡只放**分類與行為**（穩定代碼、能不能直接重試、引擎錯誤碼怎麼對應），
/// 不放使用者文案：文案是介面語言的東西，留在 iOS／macOS 那一層。
public enum VoiceFailure: String, Error, Codable, Equatable, Sendable, CaseIterable {
    /// 沒有麥克風權限（使用者得自己去設定開）。
    case microphonePermissionDenied
    /// 沒有語音辨識權限。
    case speechPermissionDenied
    /// 麥克風開不起來（裝置忙碌、路由被佔、格式不對）。
    case microphoneUnavailable
    /// 麥克風正被別人／別的 App 使用中（來電、語音助理、視訊會議）。
    case microphoneBusy
    /// 麥克風被拿走了（系統靜音、畫面鏡像、遠端遙控）。
    case microphoneTaken
    /// 麥克風開著但整段都是零（收到的是靜音，不是「沒講話」）。
    case microphoneSilent
    /// 引擎回報「沒偵測到語音」。
    case noSpeechRecognized
    /// 辨識中途出錯（引擎錯誤、雲端連線中斷）。
    case recognitionInterrupted
    /// 這個語言沒有可用的辨識器（裝置端模型沒裝、雲端沒設定）。
    case recognitionUnavailable
    /// 雲端辨識失敗（網路、額度、金鑰）。
    case cloudRecognitionFailed
    case networkUnavailable
    /// 還沒分類的失敗。
    case unknown

    /// **穩定代碼**：寫進診斷日誌、歷史與跨程序 bridge。
    /// 用 raw value 而不是顯示文字，是為了顯示文字改版時程式仍然對得上。
    public var code: String { rawValue }

    /// 使用者只要再按一次就能繼續嗎？
    /// 麥克風被別的 App 拿走不行——使用者得先關掉它；權限沒開也不行。
    public var isRetryable: Bool {
        switch self {
        case .microphonePermissionDenied, .speechPermissionDenied, .microphoneBusy, .microphoneTaken, .networkUnavailable:
            return false
        case .microphoneUnavailable, .microphoneSilent, .noSpeechRecognized,
             .recognitionInterrupted, .recognitionUnavailable, .cloudRecognitionFailed, .unknown:
            return true
        }
    }

    /// 需要使用者先做別的事嗎（要提示「先關掉其他 App」而不是「再試一次」）。
    public var needsUserAction: Bool { !isRetryable }

    /// 逾時、憑證與額度問題也可能讓雲端失敗；只有連線明確中斷才建議等網路。
    public static func cloudTransportFailure(_ error: Error) -> VoiceFailure {
        switch (error as? URLError)?.code {
        case .notConnectedToInternet, .networkConnectionLost: return .networkUnavailable
        default: return .cloudRecognitionFailed
        }
    }

    /// 引擎回來的數字錯誤碼 → 分類。
    ///
    /// - Parameters:
    ///   - asrErrorCode: 辨識引擎的錯誤碼（`216` 使用者停止／取消、`1110` 沒偵測到語音、`301` 請求已取消）。
    ///   - hasRecognizedText: 這一段是不是已經有文字了。
    /// - Returns: 分類；`nil` 表示**不是錯**，照既有流程定稿就好。
    ///
    /// 為什麼 1110 要分「有沒有文字」：有文字時只是尾段沒聽清楚，不是問題；
    /// 完全沒字才是「使用者講了但引擎沒聽見」——那種情況靜靜地結束會讓人以為 App 壞了。
    public static func classify(asrErrorCode: Int, hasRecognizedText: Bool) -> VoiceFailure? {
        switch asrErrorCode {
        case 1110:
            return hasRecognizedText ? nil : .noSpeechRecognized
        case 216, 301:
            // 使用者自己停的、或請求被取消：不是錯。
            return nil
        default:
            return .recognitionInterrupted
        }
    }
}
