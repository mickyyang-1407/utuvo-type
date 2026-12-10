import AudioToolbox
import CoreAudio
import Foundation

struct AudioDeviceOption: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let channelCount: Int
    let isDefault: Bool

    var displayName: String {
        channelCount > 1 ? "\(name) · \(channelCount) channels" : name
    }
}

enum AudioInputChannel: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case average
    case channel1
    case channel2
    case channel3
    case channel4

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .average: return "Average all channels"
        case .channel1: return "Channel 1"
        case .channel2: return "Channel 2"
        case .channel3: return "Channel 3"
        case .channel4: return "Channel 4"
        }
    }

    var channelIndex: Int? {
        switch self {
        case .average: return nil
        case .channel1: return 0
        case .channel2: return 1
        case .channel3: return 2
        case .channel4: return 3
        }
    }

    static func available(for channelCount: Int) -> [AudioInputChannel] {
        allCases.filter { option in
            option.channelIndex.map { $0 < channelCount } ?? true
        }
    }
}

enum AudioDeviceCatalog {
    static func inputDevices() -> [AudioDeviceOption] {
        devices(scope: kAudioObjectPropertyScopeInput, defaultUID: defaultInputUID())
    }

    static func outputDevices() -> [AudioDeviceOption] {
        devices(scope: kAudioObjectPropertyScopeOutput, defaultUID: defaultOutputUID())
    }

    static func deviceID(for uid: String) -> AudioDeviceID? {
        guard !uid.isEmpty else { return nil }
        return deviceIDs().first { stringProperty(kAudioDevicePropertyDeviceUID, deviceID: $0) == uid }
    }

    /// 這台裝置實際的**輸入**聲道數（`kAudioDevicePropertyStreamConfiguration`）。
    /// 拿來跟 engine 報的格式聲道數對照：2026-10-14 選 1 軌的 MV7、engine 卻還
    /// 報 64 軌的預設裝置，錄出來整份都是錯的聲道數。
    static func inputChannelCount(uid: String) -> Int? {
        guard let id = deviceID(for: uid) else { return nil }
        let count = channelCount(deviceID: id, scope: kAudioObjectPropertyScopeInput)
        return count > 0 ? count : nil
    }

    static func defaultInputUID() -> String? {
        defaultDeviceID(selector: kAudioHardwarePropertyDefaultInputDevice)
            .flatMap { stringProperty(kAudioDevicePropertyDeviceUID, deviceID: $0) }
    }

    static func defaultOutputUID() -> String? {
        defaultDeviceID(selector: kAudioHardwarePropertyDefaultOutputDevice)
            .flatMap { stringProperty(kAudioDevicePropertyDeviceUID, deviceID: $0) }
    }

    static func setCurrentInputDevice(uid: String, on audioUnit: AudioUnit?) -> Bool {
        setCurrentDevice(uid: uid, on: audioUnit)
    }

    static func setCurrentOutputDevice(uid: String, on audioUnit: AudioUnit?) -> Bool {
        setCurrentDevice(uid: uid, on: audioUnit)
    }

    /// 藍牙裝置（含 BLE）：開麥時耳機從 A2DP 切到 HFP，剛播的提示音會被吃掉（capture-latency-5）。
    static func isBluetooth(uid: String) -> Bool {
        guard let id = deviceID(for: uid) else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, &value) == noErr else { return false }
        return value == kAudioDeviceTransportTypeBluetooth || value == kAudioDeviceTransportTypeBluetoothLE
    }

    /// 麥克風候選清單（含連接方式），給 `MicrophoneRouting` 挑輸入裝置用。
    static func inputCandidates() -> [MicrophoneCandidate] {
        let defaultUID = defaultInputUID()
        return deviceIDs().compactMap { deviceID in
            guard channelCount(deviceID: deviceID, scope: kAudioObjectPropertyScopeInput) > 0,
                  let uid = stringProperty(kAudioDevicePropertyDeviceUID, deviceID: deviceID),
                  let name = stringProperty(kAudioObjectPropertyName, deviceID: deviceID) else { return nil }
            return MicrophoneCandidate(uid: uid, name: name,
                                       transport: .init(coreAudio: transportType(deviceID: deviceID)),
                                       isDefault: uid == defaultUID)
        }
    }

    private static func transportType(deviceID: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, &value) == noErr else { return 0 }
        return value
    }

    static func outputMuted(uid: String) -> Bool? {
        guard let deviceID = deviceID(for: uid) else { return nil }
        return muteProperty(deviceID: deviceID)
    }

    @discardableResult
    static func setOutputMuted(uid: String, muted: Bool) -> Bool {
        guard let deviceID = deviceID(for: uid) else { return false }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = muted ? 1 : 0
        let dataSize = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectSetPropertyData(
            deviceID,
            &address,
            0,
            nil,
            dataSize,
            &value
        ) == noErr
    }

    private static func setCurrentDevice(uid: String, on audioUnit: AudioUnit?) -> Bool {
        guard let audioUnit, let selectedDeviceID = deviceID(for: uid) else { return false }
        var deviceID = selectedDeviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        return status == noErr
    }

    private static func devices(
        scope: AudioObjectPropertyScope,
        defaultUID: String?
    ) -> [AudioDeviceOption] {
        deviceIDs().compactMap { deviceID in
            let channels = channelCount(deviceID: deviceID, scope: scope)
            guard channels > 0,
                  let uid = stringProperty(kAudioDevicePropertyDeviceUID, deviceID: deviceID),
                  let name = stringProperty(kAudioObjectPropertyName, deviceID: deviceID) else {
                return nil
            }
            return AudioDeviceOption(
                id: uid,
                name: name,
                channelCount: channels,
                isDefault: uid == defaultUID
            )
        }
        .sorted { lhs, rhs in
            if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private static func deviceIDs() -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        guard count > 0 else { return [] }
        var result = Array(repeating: AudioDeviceID(0), count: count)
        let status = result.withUnsafeMutableBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return OSStatus(kAudio_ParamError) }
            return AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &dataSize,
                baseAddress
            )
        }
        return status == noErr ? result : []
    }

    private static func defaultDeviceID(selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var dataSize = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &deviceID) { pointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                0,
                nil,
                &dataSize,
                pointer
            )
        }
        return status == noErr ? deviceID : nil
    }

    private static func stringProperty(
        _ selector: AudioObjectPropertySelector,
        deviceID: AudioDeviceID
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var dataSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, pointer)
        }
        guard status == noErr, let value else { return nil }
        return value.takeUnretainedValue() as String
    }

    private static func channelCount(
        deviceID: AudioDeviceID,
        scope: AudioObjectPropertyScope
    ) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementWildcard
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return 0 }

        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, raw) == noErr else {
            return 0
        }
        let list = raw.assumingMemoryBound(to: AudioBufferList.self)
        return UnsafeMutableAudioBufferListPointer(list).reduce(0) {
            $0 + Int($1.mNumberChannels)
        }
    }

    private static func muteProperty(deviceID: AudioDeviceID) -> Bool? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var dataSize = UInt32(MemoryLayout<UInt32>.size)
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &dataSize, pointer)
        }
        return status == noErr ? value != 0 : nil
    }

    /// 對齊 Typeless「偵測到更好的麥克風」提示：
    /// 目前作用中的麥克風是內建或藍牙、而系統上接有外接 USB／獨立麥克風時，回傳第一支建議切換的外接麥克風。
    static func betterMicrophoneSuggestion(currentUID: String?, candidates: [MicrophoneCandidate]) -> MicrophoneCandidate? {
        let trimmedUID = currentUID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let active: MicrophoneCandidate? = !trimmedUID.isEmpty
            ? candidates.first(where: { $0.uid == trimmedUID })
            : candidates.first(where: { $0.isDefault })
        guard let active, active.transport == .builtIn || active.transport == .bluetooth else {
            return nil
        }
        if let usb = candidates.first(where: { $0.transport == .usb && $0.uid != active.uid }) {
            return usb
        }
        return candidates.first(where: {
            $0.transport == .other && $0.uid != active.uid && !$0.name.localizedCaseInsensitiveContains("iPhone")
        })
    }
}

/// 一支麥克風與它的連接方式（只用來決定要不要避開藍牙耳機麥克風）。
struct MicrophoneCandidate: Hashable, Sendable {
    enum Transport: Hashable, Sendable {
        case builtIn, usb, bluetooth, virtual, other

        init(coreAudio value: UInt32) {
            switch value {
            case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
            case kAudioDeviceTransportTypeUSB: self = .usb
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: self = .bluetooth
            case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate,
                 kAudioDeviceTransportTypeAutoAggregate: self = .virtual
            default: self = .other
            }
        }
    }

    let uid: String
    let name: String
    let transport: Transport
    let isDefault: Bool
}

/// 這次錄音要用哪一支麥克風（2026-11-18 Micky P0：開 Type 聽寫，藍牙耳機被切成「電話模式」）。
///
/// macOS 只要有 App 開藍牙耳機的**麥克風**，耳機就從 A2DP（立體聲高音質）切到 HFP
/// （單聲道、16／24 kHz 的通話音質），講完還要幾秒才切回來。Type 閒置時本來就不開麥克風；
/// 會切過去，是因為「系統預設」麥克風在耳機連上時常被系統換成耳機自己的麥克風。
///
/// 規則：
/// 1. 使用者在設定裡**指定**的麥克風還在 → 照用（就算是藍牙，那是他自己選的）。
/// 2. 指定的那支不在了（例如 USB 麥克風拔掉）→ 改走自動，不再直接報錯。
/// 3. 自動：預設麥克風是藍牙、而且「保持藍牙耳機音質」開著 → 改用別的實體麥克風
///    （內建 > USB > 其他；虛擬／聚集裝置不算）。找不到別支才只好用藍牙。
enum MicrophoneRouting {
    struct Decision: Equatable, Sendable {
        /// nil＝照系統預設（不另外指定裝置）。
        var uid: String?
        /// 原本會用藍牙耳機麥克風，改用了別支。
        var avoidedBluetooth = false
        /// 只剩藍牙耳機麥克風可用：這次錄音耳機會短暫變成通話音質。
        var onlyBluetoothAvailable = false
        /// 設定裡指定的麥克風不在了，改走自動。
        var preferredMissing = false
    }

    static func resolve(preferredUID: String, keepHeadphoneQuality: Bool,
                        candidates: [MicrophoneCandidate]) -> Decision {
        var decision = Decision()
        if !preferredUID.isEmpty {
            if candidates.contains(where: { $0.uid == preferredUID }) {
                decision.uid = preferredUID
                return decision
            }
            decision.preferredMissing = true
        }
        guard let systemDefault = candidates.first(where: { $0.isDefault }),
              systemDefault.transport == .bluetooth else { return decision }
        guard keepHeadphoneQuality else { return decision }
        let rank: [MicrophoneCandidate.Transport] = [.builtIn, .usb, .other]
        for transport in rank {
            if let pick = candidates.first(where: { $0.transport == transport }) {
                decision.uid = pick.uid
                decision.avoidedBluetooth = true
                return decision
            }
        }
        decision.onlyBluetoothAvailable = true
        return decision
    }
}
