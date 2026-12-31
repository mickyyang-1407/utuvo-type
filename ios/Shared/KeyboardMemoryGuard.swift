import Darwin.Mach
import Foundation
import os

/// 鍵盤擴充（`UTUVOKeyboard`）輕量記憶體防線（iOS 鍵盤約 ~50 MB 上限）。
///
/// 只使用 Apple 公開 Mach VM API（`task_info` / `TASK_VM_INFO` `phys_footprint`）量測記憶體，
/// 在超標或系統發出記憶體警告時主動釋放未使用的輸入法引擎與可重建快取；
/// 診斷事件獨立存在 `diagnosticsKey`，絕不寫進 `SmartLog.key`（以免被 `SmartLog.summary` 計為整理失敗）。
enum KeyboardMemoryGuard {
    // iOS can send a burst of warnings. Release resources each time, but
    // avoid repeatedly serializing the shared preferences during pressure.
    struct EventLimiter {
        private var last: (reason: String, time: TimeInterval)?
        mutating func shouldRecord(reason: String, now: TimeInterval) -> Bool {
            if let last, last.reason == reason, now - last.time < 2 { return false }
            last = (reason, now)
            return true
        }
    }

    enum Level: String, Equatable, Comparable, Sendable {
        case normal
        case elevated
        case critical

        private var rank: Int {
            switch self {
            case .normal: 0
            case .elevated: 1
            case .critical: 2
            }
        }

        static func < (lhs: Level, rhs: Level) -> Bool {
            lhs.rank < rhs.rank
        }
    }

    struct Thresholds: Equatable, Sendable {
        var elevatedBytes: UInt64 = 32 * 1024 * 1024
        var criticalBytes: UInt64 = 42 * 1024 * 1024

        static let `default` = Thresholds()
    }

    struct Snapshot: Equatable, Sendable {
        let footprintBytes: UInt64
        let level: Level

        var footprintMB: Double {
            Double(footprintBytes) / (1024.0 * 1024.0)
        }
    }

    struct Evaluation: Equatable, Sendable {
        let snapshot: Snapshot

        var shouldReleaseInactiveIME: Bool { snapshot.level >= .elevated }
        var shouldPurgeCaches: Bool { snapshot.level >= .critical }
    }

    static let diagnosticsKey = "utuvo.type.keyboard.memory.log"
    private static let appGroupSuite = "group.com.utuvo.type"
    private static let maxStoredEvents = 10
    private static let log = Logger(subsystem: "com.utuvo.type.keyboard", category: "memory")

    /// 回傳目前行程實際佔用的實體記憶體（`phys_footprint` bytes）；讀取失敗時回 0。
    static func currentFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr: kern_return_t = withUnsafeMutablePointer(to: &info) { infoPtr in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return UInt64(max(0, info.phys_footprint))
    }

    static func classify(_ footprintBytes: UInt64, thresholds: Thresholds = .default) -> Level {
        if footprintBytes >= thresholds.criticalBytes { return .critical }
        if footprintBytes >= thresholds.elevatedBytes { return .elevated }
        return .normal
    }

    static func evaluate(footprintBytes: UInt64? = nil, thresholds: Thresholds = .default) -> Evaluation {
        let bytes = footprintBytes ?? currentFootprintBytes()
        let snapshot = Snapshot(footprintBytes: bytes, level: classify(bytes, thresholds: thresholds))
        return Evaluation(snapshot: snapshot)
    }

    /// 記錄記憶體降載事件（僅存時間、原因、等級與 MB，不含任何輸入文字）。
    static func recordPressureEvent(reason: String,
                                    snapshot: Snapshot,
                                    releasedInactiveIME: Bool,
                                    purgedCaches: Bool,
                                    now: Date = Date(),
                                    defaults: UserDefaults? = nil) {
        let mbText = String(format: "%.1f", snapshot.footprintMB)
        log.notice("memory guard reason=\(reason, privacy: .public) level=\(snapshot.level.rawValue, privacy: .public) mb=\(mbText, privacy: .public) releasedIME=\(releasedInactiveIME, privacy: .public) purgedCaches=\(purgedCaches, privacy: .public)")

        let store = defaults ?? UserDefaults(suiteName: appGroupSuite)
        guard let store else { return }
        let entry: [String: String] = [
            "at": ISO8601DateFormatter().string(from: now),
            "reason": reason,
            "level": snapshot.level.rawValue,
            "mb": mbText,
            "releasedIME": releasedInactiveIME ? "1" : "0",
            "purgedCaches": purgedCaches ? "1" : "0",
        ]
        var entries = store.array(forKey: diagnosticsKey) as? [[String: String]] ?? []
        entries.append(entry)
        store.set(Array(entries.suffix(maxStoredEvents)), forKey: diagnosticsKey)
    }

    static func recentEvents(defaults: UserDefaults? = nil) -> [[String: String]] {
        let store = defaults ?? UserDefaults(suiteName: appGroupSuite)
        return store?.array(forKey: diagnosticsKey) as? [[String: String]] ?? []
    }
}
