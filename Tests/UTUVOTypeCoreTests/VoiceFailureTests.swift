import XCTest
@testable import UTUVOTypeCore

/// 失敗分類的測試（2026-11-20，REA 對標 Typeless iOS 2.13.0 的 `messages__error__audio_service_*` 家族）。
///
/// 這組測試守的是三件事：
///   1. 錯誤碼 → 分類的對應不會被改壞（1110 的「有沒有文字」分支最容易改錯）。
///   2. 每個失敗的**穩定代碼**不會變（診斷日誌與歷史靠它比對）。
///   3. 「能不能直接再按一次就繼續」不會被改錯——麥克風被別的 App 拿走時，
///      自動重試只會讓使用者以為 App 壞掉，必須先請他關掉其他 App。
final class VoiceFailureTests: XCTestCase {

    // MARK: - 引擎錯誤碼 → 分類

    func testUserStoppedIsNotAFailure() {
        XCTAssertNil(VoiceFailure.classify(asrErrorCode: 216, hasRecognizedText: false))
        XCTAssertNil(VoiceFailure.classify(asrErrorCode: 216, hasRecognizedText: true))
    }

    func testRequestCancelledIsNotAFailure() {
        XCTAssertNil(VoiceFailure.classify(asrErrorCode: 301, hasRecognizedText: false))
    }

    /// 1110 ＝ 沒偵測到語音。**完全沒字**才是「沒聽見」（要讓使用者知道）。
    func testNoSpeechDetectedWithoutTextIsAFailure() {
        XCTAssertEqual(VoiceFailure.classify(asrErrorCode: 1110, hasRecognizedText: false),
                       .noSpeechRecognized)
    }

    /// 有文字時，1110 只是尾段沒聽清楚，不是錯（照既有文字定稿就好）。
    func testNoSpeechDetectedWithTextIsNotAFailure() {
        XCTAssertNil(VoiceFailure.classify(asrErrorCode: 1110, hasRecognizedText: true))
    }

    /// 其他錯誤碼＝辨識中途壞掉。
    func testOtherErrorCodeIsRecognitionInterrupted() {
        XCTAssertEqual(VoiceFailure.classify(asrErrorCode: 500, hasRecognizedText: false),
                       .recognitionInterrupted)
        XCTAssertEqual(VoiceFailure.classify(asrErrorCode: 500, hasRecognizedText: true),
                       .recognitionInterrupted)
    }

    // MARK: - 穩定代碼

    /// 代碼是診斷與歷史的對接 key，不能跟著顯示文字改。
    func testCodesAreStable() {
        XCTAssertEqual(VoiceFailure.microphonePermissionDenied.code, "microphonePermissionDenied")
        XCTAssertEqual(VoiceFailure.speechPermissionDenied.code, "speechPermissionDenied")
        XCTAssertEqual(VoiceFailure.microphoneUnavailable.code, "microphoneUnavailable")
        XCTAssertEqual(VoiceFailure.microphoneBusy.code, "microphoneBusy")
        XCTAssertEqual(VoiceFailure.microphoneTaken.code, "microphoneTaken")
        XCTAssertEqual(VoiceFailure.microphoneSilent.code, "microphoneSilent")
        XCTAssertEqual(VoiceFailure.noSpeechRecognized.code, "noSpeechRecognized")
        XCTAssertEqual(VoiceFailure.recognitionInterrupted.code, "recognitionInterrupted")
        XCTAssertEqual(VoiceFailure.recognitionUnavailable.code, "recognitionUnavailable")
        XCTAssertEqual(VoiceFailure.cloudRecognitionFailed.code, "cloudRecognitionFailed")
        XCTAssertEqual(VoiceFailure.unknown.code, "unknown")
    }

    /// 代碼要能原樣走進 JSON（跨程序 bridge 與歷史都是 JSON）。
    func testCodesRoundTripThroughJSON() throws {
        for failure in VoiceFailure.allCases {
            let data = try JSONEncoder().encode(failure)
            let decoded = try JSONDecoder().decode(VoiceFailure.self, from: data)
            XCTAssertEqual(decoded, failure)
        }
    }

    // MARK: - 能不能直接重試

    /// 權限沒開、麥克風被別人拿著：使用者得先處理別的事，不能自動重試。
    func testFailuresNeedingUserActionAreNotRetryable() {
        for failure in [VoiceFailure.microphonePermissionDenied, .speechPermissionDenied,
                        .microphoneBusy, .microphoneTaken] {
            XCTAssertFalse(failure.isRetryable, "\(failure.code) 不該被當成可以直接重試")
            XCTAssertTrue(failure.needsUserAction, "\(failure.code) 需要使用者先處理")
        }
    }

    /// 這幾種按一次就能再試。
    func testRetryableFailures() {
        for failure in [VoiceFailure.microphoneUnavailable, .microphoneSilent, .noSpeechRecognized,
                        .recognitionInterrupted, .recognitionUnavailable, .cloudRecognitionFailed, .unknown] {
            XCTAssertTrue(failure.isRetryable, "\(failure.code) 應該可以直接再試")
            XCTAssertFalse(failure.needsUserAction, "\(failure.code) 不需要使用者先處理")
        }
    }
}
