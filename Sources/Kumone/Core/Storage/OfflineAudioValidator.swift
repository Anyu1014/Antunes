import AVFoundation
import CryptoKit
import Foundation

enum OfflineAudioValidator {
    /// Verify the downloaded file is a complete, playable audio asset rather than
    /// a truncated transfer or an HTML/JSON error response.
    static func validate(url: URL, descriptor: OfflineAudioDescriptor) throws {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize.map(Int64.init) ?? 0
        guard size >= 4096 else { throw OfflineAudioError.incomplete }
        try verifySize(actual: size, expected: descriptor.byteCount)
        try rejectErrorPage(at: url)
        if let checksum = descriptor.checksumMD5 {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var digest = Insecure.MD5()
            while let chunk = try file.read(upToCount: 256 * 1024), !chunk.isEmpty { digest.update(data: chunk) }
            let measured = digest.finalize().map { String(format: "%02x", $0) }.joined()
            guard measured == checksum.lowercased() else { throw OfflineAudioError.checksumMismatch }
        }
        do {
            let audio = try AVAudioFile(forReading: url)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 16_384),
                  audio.processingFormat.sampleRate > 0 else { throw OfflineAudioError.invalidAudio }
            let declaredFrames = audio.length
            var frames: Int64 = 0
            while audio.framePosition < declaredFrames {
                let remaining = declaredFrames - audio.framePosition
                let count = AVAudioFrameCount(min(Int64(buffer.frameCapacity), remaining))
                guard count > 0 else { break }
                try audio.read(into: buffer, frameCount: count)
                if buffer.frameLength == 0 { break }
                frames += Int64(buffer.frameLength)
            }
            try verifyDuration(actual: Double(frames) / audio.processingFormat.sampleRate,
                               expected: max(descriptor.duration, Double(declaredFrames) / audio.processingFormat.sampleRate))
        } catch { throw OfflineAudioError.invalidAudio }
    }

    static func verifySize(actual: Int64, expected: Int64) throws {
        if expected > 1024 && actual != expected { throw OfflineAudioError.incomplete }
    }

    static func verifyDuration(actual: Double, expected: Double) throws {
        guard actual.isFinite, actual >= 1,
              expected < 15 || actual >= expected * 0.92 || expected - actual <= 4 else { throw OfflineAudioError.invalidAudio }
    }

    static func measuredQuality(url: URL, bytes: Int64) -> String? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let header = try? file.read(upToCount: 42) else { return nil }
        if let tier = AudioQualityCheck.flacTier(header: header) { return tier.rawValue }
        guard let audio = try? AVAudioFile(forReading: url), audio.fileFormat.sampleRate > 0 else { return nil }
        let duration = Double(audio.length) / audio.fileFormat.sampleRate
        guard duration > 0 else { return nil }
        return AudioQualityCheck.localTier(url: url, bitrate: Double(bytes) * 8 / duration, fallback: .standard)?.rawValue
    }

    private static func rejectErrorPage(at url: URL) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let head = try file.read(upToCount: 64), !head.isEmpty else {
            throw OfflineAudioError.incomplete
        }
        let prefix = String(decoding: head, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if prefix.hasPrefix("<!doctype") || prefix.hasPrefix("<html") || prefix.hasPrefix("<?xml") || prefix.hasPrefix("{") {
            throw OfflineAudioError.invalidResponse
        }
    }

}
