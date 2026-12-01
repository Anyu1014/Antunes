import Foundation

/// RFC 9639 `STREAMINFO` 元数据摘要。
struct FLACStreamInfo {
    let minBlockSize: Int
    let maxBlockSize: Int
    let sampleRate: Int
    let channels: Int
    let bitsPerSample: Int
    let totalSamples: UInt64
    let rawPayload: Data

    var duration: TimeInterval {
        sampleRate > 0 && totalSamples > 0 ? Double(totalSamples) / Double(sampleRate) : 0
    }

    /// 构造 42 字节合法 FLAC 头部（`fLaC` + `isLast=1` 的 `STREAMINFO`），用于 Range seek 后重建解码器。
    var standaloneHeader: Data {
        var data = Data([0x66, 0x4C, 0x61, 0x43, 0x80, 0x00, 0x00, 0x22])
        data.append(rawPayload)
        return data
    }
}

struct FLACSeekPoint {
    let sampleNumber: UInt64
    let streamOffset: UInt64
    let frameSamples: UInt16
}

struct FLACMetadata {
    let info: FLACStreamInfo
    let seekTable: [FLACSeekPoint]
    let audioDataOffset: Int
}

/// 纯 Swift 的 RFC 9639 FLAC 元数据与音频帧头解析器（含 CRC-8 校验）。
enum FLACParser {
    /// 检查本地文件头（自动跳过可能内嵌封面的 ID3v2 标签）是否为 `fLaC`。
    static func isFLACFile(at url: URL) -> Bool {
        if url.pathExtension.lowercased() == "flac" { return true }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 16), head.count >= 4 else { return false }
        let b = [UInt8](head)
        if b[0] == 0x66, b[1] == 0x4C, b[2] == 0x61, b[3] == 0x43 { return true }
        if b.count >= 10, b[0] == 0x49, b[1] == 0x44, b[2] == 0x33 {
            let id3Len = (UInt64(b[6] & 0x7F) << 21)
                | (UInt64(b[7] & 0x7F) << 14)
                | (UInt64(b[8] & 0x7F) << 7)
                | UInt64(b[9] & 0x7F)
            if (try? handle.seek(toOffset: 10 + id3Len)) != nil,
               let magic = try? handle.read(upToCount: 4), magic.count == 4 {
                let m = [UInt8](magic)
                return m[0] == 0x66 && m[1] == 0x4C && m[2] == 0x61 && m[3] == 0x43
            }
        }
        return false
    }

    /// 尝试从文件头字节解析 `STREAMINFO`、`SEEKTABLE` 与音频帧起始偏移；字节不足时返回 nil。
    static func parseMetadata(from data: Data) -> FLACMetadata? {
        let bytes = [UInt8](data)
        var pos = 0

        if bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            let id3Len = (Int(bytes[6] & 0x7F) << 21)
                | (Int(bytes[7] & 0x7F) << 14)
                | (Int(bytes[8] & 0x7F) << 7)
                | Int(bytes[9] & 0x7F)
            pos = 10 + id3Len
        }

        guard pos + 4 <= bytes.count else { return nil }
        guard bytes[pos] == 0x66, bytes[pos + 1] == 0x4C, bytes[pos + 2] == 0x61, bytes[pos + 3] == 0x43 else {
            return nil
        }
        pos += 4

        var streamInfo: FLACStreamInfo?
        var seekTable: [FLACSeekPoint] = []

        while true {
            guard pos + 4 <= bytes.count else { return nil }
            let header0 = bytes[pos]
            let isLast = (header0 & 0x80) != 0
            let blockType = header0 & 0x7F
            let length = (Int(bytes[pos + 1]) << 16) | (Int(bytes[pos + 2]) << 8) | Int(bytes[pos + 3])
            pos += 4
            guard pos + length <= bytes.count else { return nil }

            if blockType == 0, length >= 34 {
                let b = bytes[pos ..< pos + 34]
                let i = b.startIndex
                let minBS = (Int(b[i]) << 8) | Int(b[i + 1])
                let maxBS = (Int(b[i + 2]) << 8) | Int(b[i + 3])
                let sr = (Int(b[i + 10]) << 12) | (Int(b[i + 11]) << 4) | (Int(b[i + 12]) >> 4)
                let ch = ((Int(b[i + 12]) >> 1) & 0x07) + 1
                let bps = (((Int(b[i + 12]) & 0x01) << 4) | (Int(b[i + 13]) >> 4)) + 1
                let total = (UInt64(b[i + 13] & 0x0F) << 32)
                    | (UInt64(b[i + 14]) << 24)
                    | (UInt64(b[i + 15]) << 16)
                    | (UInt64(b[i + 16]) << 8)
                    | UInt64(b[i + 17])
                streamInfo = FLACStreamInfo(
                    minBlockSize: minBS,
                    maxBlockSize: maxBS,
                    sampleRate: sr,
                    channels: ch,
                    bitsPerSample: bps,
                    totalSamples: total,
                    rawPayload: Data(b)
                )
            } else if blockType == 3 {
                let count = length / 18
                for idx in 0 ..< count {
                    let s = pos + idx * 18
                    let sample = readUInt64BE(bytes, at: s)
                    if sample == UInt64.max { continue }
                    let offset = readUInt64BE(bytes, at: s + 8)
                    let samples = (UInt16(bytes[s + 16]) << 8) | UInt16(bytes[s + 17])
                    seekTable.append(FLACSeekPoint(sampleNumber: sample, streamOffset: offset, frameSamples: samples))
                }
            }

            pos += length
            if isLast {
                guard let info = streamInfo else { return nil }
                return FLACMetadata(info: info, seekTable: seekTable, audioDataOffset: pos)
            }
        }
    }

    /// 在字节流中查找第一个通过 CRC-8 校验的合法 FLAC 音频帧头，返回其字节偏移与精确采样号。
    static func findFirstValidFrame(in data: Data, info: FLACStreamInfo) -> (offset: Int, firstSample: UInt64)? {
        let bytes = [UInt8](data)
        guard bytes.count >= 16 else { return nil }
        let limit = bytes.count - 16

        for i in 0 ... limit {
            guard bytes[i] == 0xFF, (bytes[i + 1] & 0xFE) == 0xF8 else { continue }
            let isVariable = (bytes[i + 1] & 0x01) != 0
            let bsCode = (bytes[i + 2] >> 4) & 0x0F
            let srCode = bytes[i + 2] & 0x0F
            let chCode = (bytes[i + 3] >> 4) & 0x0F
            let ssCode = (bytes[i + 3] >> 1) & 0x07
            let reserved = bytes[i + 3] & 0x01

            guard bsCode != 0, srCode != 0x0F, reserved == 0, ssCode != 3, ssCode != 7 else { continue }
            let frameChannels: Int
            if chCode <= 7 { frameChannels = Int(chCode) + 1 }
            else if chCode <= 10 { frameChannels = 2 }
            else { continue }
            guard frameChannels == info.channels else { continue }

            guard let (codedNumber, utf8Len) = decodeFLACUTF8(bytes, at: i + 4) else { continue }
            var p = i + 4 + utf8Len
            guard p < bytes.count else { continue }

            let blockSize: Int
            if bsCode == 1 {
                blockSize = 192
            } else if bsCode >= 2 && bsCode <= 5 {
                blockSize = 576 << (Int(bsCode) - 2)
            } else if bsCode == 6 {
                guard p < bytes.count else { continue }
                blockSize = Int(bytes[p]) + 1
                p += 1
            } else if bsCode == 7 {
                guard p + 1 < bytes.count else { continue }
                blockSize = ((Int(bytes[p]) << 8) | Int(bytes[p + 1])) + 1
                p += 2
            } else {
                blockSize = 256 << (Int(bsCode) - 8)
            }

            let frameSampleRate: Int
            switch srCode {
            case 0: frameSampleRate = info.sampleRate
            case 1: frameSampleRate = 88_200
            case 2: frameSampleRate = 176_400
            case 3: frameSampleRate = 192_000
            case 4: frameSampleRate = 8_000
            case 5: frameSampleRate = 16_000
            case 6: frameSampleRate = 22_050
            case 7: frameSampleRate = 24_000
            case 8: frameSampleRate = 32_000
            case 9: frameSampleRate = 44_100
            case 10: frameSampleRate = 48_000
            case 11: frameSampleRate = 96_000
            case 12:
                guard p < bytes.count else { continue }
                frameSampleRate = Int(bytes[p]) * 1000
                p += 1
            case 13:
                guard p + 1 < bytes.count else { continue }
                frameSampleRate = (Int(bytes[p]) << 8) | Int(bytes[p + 1])
                p += 2
            case 14:
                guard p + 1 < bytes.count else { continue }
                frameSampleRate = ((Int(bytes[p]) << 8) | Int(bytes[p + 1])) * 10
                p += 2
            default:
                continue
            }
            guard frameSampleRate == info.sampleRate else { continue }
            guard p < bytes.count else { continue }

            let expectedCRC = crc8(bytes, start: i, end: p)
            guard expectedCRC == bytes[p] else { continue }

            let firstSample: UInt64
            if isVariable {
                firstSample = codedNumber
            } else {
                let fixedBS = (info.minBlockSize > 0 && info.minBlockSize == info.maxBlockSize)
                    ? info.minBlockSize
                    : blockSize
                firstSample = codedNumber * UInt64(fixedBS)
            }
            return (i, firstSample)
        }
        return nil
    }

    private static func readUInt64BE(_ bytes: [UInt8], at i: Int) -> UInt64 {
        var v: UInt64 = 0
        for k in 0 ..< 8 { v = (v << 8) | UInt64(bytes[i + k]) }
        return v
    }

    private static func decodeFLACUTF8(_ bytes: [UInt8], at start: Int) -> (UInt64, Int)? {
        guard start < bytes.count else { return nil }
        let b0 = bytes[start]
        if (b0 & 0x80) == 0 { return (UInt64(b0), 1) }

        let totalBytes: Int
        var value: UInt64
        if (b0 & 0xE0) == 0xC0 { totalBytes = 2; value = UInt64(b0 & 0x1F) }
        else if (b0 & 0xF0) == 0xE0 { totalBytes = 3; value = UInt64(b0 & 0x0F) }
        else if (b0 & 0xF8) == 0xF0 { totalBytes = 4; value = UInt64(b0 & 0x07) }
        else if (b0 & 0xFC) == 0xF8 { totalBytes = 5; value = UInt64(b0 & 0x03) }
        else if (b0 & 0xFE) == 0xFC { totalBytes = 6; value = UInt64(b0 & 0x01) }
        else if b0 == 0xFE { totalBytes = 7; value = 0 }
        else { return nil }

        guard start + totalBytes <= bytes.count else { return nil }
        for k in 1 ..< totalBytes {
            let bk = bytes[start + k]
            guard (bk & 0xC0) == 0x80 else { return nil }
            value = (value << 6) | UInt64(bk & 0x3F)
        }
        return (value, totalBytes)
    }

    /// FLAC 帧头 CRC-8（多项式 x^8 + x^2 + x^1 + 1，即 0x07）。
    private static func crc8(_ bytes: [UInt8], start: Int, end: Int) -> UInt8 {
        var crc: UInt8 = 0
        for idx in start ..< end {
            crc ^= bytes[idx]
            for _ in 0 ..< 8 {
                if (crc & 0x80) != 0 {
                    crc = (crc << 1) ^ 0x07
                } else {
                    crc <<= 1
                }
            }
        }
        return crc
    }
}
