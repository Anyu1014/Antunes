import Foundation
import Testing
@testable import KumoneCore

@Suite("Custom source quality tiers")
struct CustomSourceQualityTierTests {
    @Test func enabledCapabilitiesKeepSevenDistinctTiers() {
        let tiers = CustomSourceResolver.settingsTiers(capabilities: [
            ["wy": ["128k", "320k", "flac", "HiRes", "Dolby", "ATMOS_PLUS", "Master"], "mg": ["jymaster"]],
            ["tx": ["viper_tape", "flac"]],
        ])
        #expect(tiers == [.standard, .exhigh, .lossless, .hires, .jyeffect, .sky, .jymaster])
        #expect(CustomSourceResolver.settingsTiers(capabilities: [["mg": ["master"]]]).isEmpty)
        #expect(CustomSourceResolver.settingsTiers(capabilities: []).isEmpty)
    }

    @Test func lowQualityBytesDoNotSatisfyAMasterRequest() {
        #expect(CustomSourceResolver.selectionTier(requested: .jymaster, measured: .exhigh,
                                                  isMP4: false, bitrate: 320_000) == .exhigh)
        #expect(CustomSourceResolver.selectionTier(requested: .jymaster, measured: .hires,
                                                  isMP4: false, bitrate: nil) == .jymaster)
        #expect(CustomSourceResolver.selectionTier(requested: .jyeffect, measured: .exhigh,
                                                  isMP4: true, bitrate: 320_000) == .jyeffect)
        #expect(CustomSourceResolver.selectionTier(requested: .sky, measured: .exhigh,
                                                  isMP4: true, bitrate: 320_000) == .sky)
    }

    @Test func pickerKeepsDistinctRequestsEvenWhenTheMeasuredTierMatches() {
        func item(_ platform: String, _ token: String, _ quality: AudioQuality, source: String = "fixture") -> CustomSourceResolver.Candidate {
            let url = URL(string: "https://cdn.example/audio")!
            return .init(sourceID: source, sourceName: source, platform: platform, token: token, quality: quality,
                         selectionTier: quality, stream: .init(url: url, quality: quality.rawValue, scriptName: source,
                         sourcePlatform: platform, isFLAC: true), format: .flac, byteCount: 42)
        }
        let rows = CustomSourceResolver.menuCandidates([
            item("kg", "Master", .hires), item("kg", "jymaster", .hires),
            item("kg", "flac24bit", .hires), item("kg", "hires", .hires), item("kg", "flac", .lossless),
            item("kg", "320k", .higher), item("kg", "320k", .exhigh),
            item("tx", "master", .hires), item("kg", "hires", .hires, source: "other"),
        ])
        #expect(rows.map(\.token) == ["Master", "flac24bit", "flac", "320k", "master", "hires"])
        let tiers = rows.prefix(2).map(CustomSourceResolver.menuTier(for:))
        #expect(tiers == [.jymaster, .hires])
        #expect(rows.prefix(2).map(\.quality) == [.hires, .hires])
    }
}
