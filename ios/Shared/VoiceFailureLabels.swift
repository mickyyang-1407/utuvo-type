import Foundation
import UTUVOTypeCore

/// 失敗分類代碼 → 使用者看得懂的短標籤（診斷頁與使用數據頁用）。
///
/// 為什麼要有這層：`VoiceFailure` 在核心層是**穩定代碼**（`microphoneTaken` 這種），
/// 直接顯示會變成一串英文識別字；但診斷頁要能一眼看出「這是麥克風被搶走」還是「這是沒聽見」，
/// 才知道該修哪裡。這裡只做代碼 → 短標籤的對照，判斷邏輯仍在核心層。
enum VoiceFailureLabels {
    /// 未知代碼就原樣顯示（不要吞掉：診斷頁要能看出「有分類我們沒預期到」）。
    static func label(for code: String) -> String {
        switch VoiceFailure(rawValue: code) {
        case .microphonePermissionDenied: return String(localized: "麥克風權限未開")
        case .speechPermissionDenied: return String(localized: "語音辨識權限未開")
        case .microphoneUnavailable: return String(localized: "麥克風開不起來")
        case .microphoneBusy: return String(localized: "麥克風正被使用中")
        case .microphoneTaken: return String(localized: "麥克風被拿走")
        case .microphoneSilent: return String(localized: "收不到麥克風的聲音")
        case .noSpeechRecognized: return String(localized: "沒聽見說話")
        case .recognitionInterrupted: return String(localized: "辨識中斷")
        case .recognitionUnavailable: return String(localized: "沒有可用的辨識器")
        case .cloudRecognitionFailed: return String(localized: "雲端辨識失敗")
        case .networkUnavailable: return String(localized: "網路連線失敗")
        case .unknown: return String(localized: "其他失敗")
        case nil: return code
        }
    }

    static func keyboardHint(for code: String?) -> String? {
        switch code.flatMap(VoiceFailure.init(rawValue:)) {
        case .microphoneTaken, .microphoneBusy: return String(localized: "關掉其他 App 再點一次錄音鍵")
        case .noSpeechRecognized: return String(localized: "再說一次就好")
        case .networkUnavailable: return String(localized: "等網路再試")
        default: return nil
        }
    }

    /// 這個失敗要不要使用者先處理別的事（麥克風被搶走要「關掉其他 App 再試」，
    /// 沒聽見要「再說一次」——兩種建議完全不同）。
    static func needsUserAction(_ code: String) -> Bool {
        VoiceFailure(rawValue: code)?.needsUserAction ?? false
    }
}
