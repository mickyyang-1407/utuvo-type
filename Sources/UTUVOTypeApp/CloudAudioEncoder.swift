import AVFoundation
import Foundation
import UTUVOTypeCore

/// 雲端上傳前的輕量音訊壓縮（AAC-LC `.m4a`）：將 16 kHz mono PCM 壓為 ~32 kbps M4A，
/// 上傳體積較未壓縮 WAV 減少約 8 倍；若片段太短或壓縮失敗／沒變小，自動退回 WAV，確保行為零風險。
enum CloudAudioEncoder {
    struct EncodedAudio: Sendable, Equatable {
        let data: Data
        let filename: String
        let mimeType: String
        let compressed: Bool
    }

    /// 短於 2.0 秒的片段直接走 WAV，避免編碼器初始化開銷並維持短句測試契約。
    static let minimumDurationForCompression: Double = 2.0

    static func encode(_ samples: [Float], sampleRate: Int = 16_000, bitRate: Int = 32_000) -> EncodedAudio {
        let wavData = WhisperAudio.wav(samples, sampleRate: sampleRate)
        guard sampleRate > 0, !samples.isEmpty else {
            return EncodedAudio(data: wavData, filename: "audio.wav", mimeType: "audio/wav", compressed: false)
        }
        let duration = Double(samples.count) / Double(sampleRate)
        guard duration >= minimumDurationForCompression else {
            return EncodedAudio(data: wavData, filename: "audio.wav", mimeType: "audio/wav", compressed: false)
        }
        if let m4aData = encodeAAC(samples, sampleRate: sampleRate, bitRate: bitRate),
           !m4aData.isEmpty, m4aData.count < wavData.count {
            return EncodedAudio(data: m4aData, filename: "audio.m4a", mimeType: "audio/mp4", compressed: true)
        }
        return EncodedAudio(data: wavData, filename: "audio.wav", mimeType: "audio/wav", compressed: false)
    }

    private static func encodeAAC(_ samples: [Float], sampleRate: Int, bitRate: Int) -> Data? {
        guard let inputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(sampleRate),
            channels: 1,
            interleaved: false
        ) else {
            return nil
        }
        let frameCount = AVAudioFrameCount(samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount),
              let channelData = buffer.floatChannelData?[0] else {
            return nil
        }
        buffer.frameLength = frameCount
        samples.withUnsafeBufferPointer { src in
            guard let base = src.baseAddress else { return }
            channelData.update(from: base, count: samples.count)
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("utuvo-cloud-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Double(sampleRate),
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate
        ]
        do {
            // AVAudioFile 在釋放時才會封裝 M4A 的 moov header，因此必須放在獨立作用域內先關閉。
            do {
                let outputFile = try AVAudioFile(
                    forWriting: tempURL,
                    settings: settings,
                    commonFormat: .pcmFormatFloat32,
                    interleaved: false
                )
                try outputFile.write(from: buffer)
            }
            return try Data(contentsOf: tempURL)
        } catch {
            return nil
        }
    }
}
