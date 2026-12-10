import XCTest
@testable import UTUVOTypeApp

/// 2026-11-18 P0：開 Type 聽寫，藍牙耳機被切成通話音質（HFP）。
final class MicrophoneRoutingTests: XCTestCase {
    private func mic(_ uid: String, _ t: MicrophoneCandidate.Transport, default d: Bool = false) -> MicrophoneCandidate {
        MicrophoneCandidate(uid: uid, name: uid, transport: t, isDefault: d)
    }

    // 該避開的
    func testDefaultBluetoothMicIsAvoidedForBuiltIn() {
        let d = MicrophoneRouting.resolve(preferredUID: "", keepHeadphoneQuality: true, candidates: [
            mic("airpods", .bluetooth, default: true), mic("usb", .usb), mic("builtin", .builtIn)])
        XCTAssertEqual(d.uid, "builtin")
        XCTAssertTrue(d.avoidedBluetooth)
    }

    func testMacStudioWithoutBuiltInPicksUSBNotVirtual() {
        let d = MicrophoneRouting.resolve(preferredUID: "", keepHeadphoneQuality: true, candidates: [
            mic("blackhole", .virtual), mic("airpods", .bluetooth, default: true), mic("mv7", .usb)])
        XCTAssertEqual(d.uid, "mv7")
    }

    func testUnpluggedPreferredMicFallsBackAwayFromBluetooth() {
        let d = MicrophoneRouting.resolve(preferredUID: "mv7-gone", keepHeadphoneQuality: true, candidates: [
            mic("airpods", .bluetooth, default: true), mic("builtin", .builtIn)])
        XCTAssertEqual(d.uid, "builtin")
        XCTAssertTrue(d.preferredMissing)
    }

    // 不該動的
    func testExplicitChoiceWinsEvenIfBluetooth() {
        let d = MicrophoneRouting.resolve(preferredUID: "airpods", keepHeadphoneQuality: true, candidates: [
            mic("airpods", .bluetooth, default: true), mic("builtin", .builtIn)])
        XCTAssertEqual(d, .init(uid: "airpods"))
    }

    func testNonBluetoothDefaultLeftAlone() {
        let d = MicrophoneRouting.resolve(preferredUID: "", keepHeadphoneQuality: true, candidates: [
            mic("builtin", .builtIn, default: true), mic("airpods", .bluetooth)])
        XCTAssertEqual(d, .init())
    }

    func testToggleOffKeepsSystemDefault() {
        let d = MicrophoneRouting.resolve(preferredUID: "", keepHeadphoneQuality: false, candidates: [
            mic("airpods", .bluetooth, default: true), mic("builtin", .builtIn)])
        XCTAssertEqual(d, .init())
    }

    func testOnlyBluetoothAvailableIsFlagged() {
        let d = MicrophoneRouting.resolve(preferredUID: "", keepHeadphoneQuality: true, candidates: [
            mic("airpods", .bluetooth, default: true), mic("blackhole", .virtual)])
        XCTAssertNil(d.uid)
        XCTAssertTrue(d.onlyBluetoothAvailable)
    }
}
