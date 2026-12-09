import Foundation

/// 「本地文件大于一切」：本机任意账号、任意平台下过的同一首歌，只要档位正好是
/// 当前选中的音质，就直接播这个文件，不去网络上重新取流。
///
/// 跨平台靠离线元数据里的歌名/歌手/时长比对（`PlaybackTrackMatch`），
/// 因为网易云和 QQ 的同一首歌编号不一样，不能只按 trackID 找。
enum LocalCopyFinder {
    /// 精确档位的本地租约；找不到就返回 nil，调用方继续走原来的「任意档位本地优先」。
    static func lease(for track: Track, quality: AudioQuality, accountScope: String?) async -> OfflinePlaybackLease? {
        guard !track.isCloud else { return nil }
        let owners = (try? await OfflineStore.shared.metadataTrackIDs()) ?? [:]
        guard !owners.isEmpty else { return nil }

        // 1. 同一首歌在本平台/别的账号下过：编号相同，先本账号后其它。
        for scope in orderedScopes(owners.keys, current: accountScope) where owners[scope]?.contains(track.id) == true {
            if let lease = try? await OfflineStore.shared.acquire(
                accountScope: scope, trackID: track.id, preferredQuality: quality.rawValue,
                allowLowerQuality: false, sameLevelOnly: true) {
                return lease
            }
        }

        // 2. 跨平台：编号不同，按歌名/歌手/时长找到同一首，再要它的同档位文件。
        for scope in orderedScopes(owners.keys, current: accountScope) {
            for id in owners[scope] ?? [] where id != track.id {
                guard let stored = await OfflineMetadataStore.shared.track(id: id, scope: scope),
                      PlaybackTrackMatch.matches(track, stored) else { continue }
                if let lease = try? await OfflineStore.shared.acquire(
                    accountScope: scope, trackID: id, preferredQuality: quality.rawValue,
                    allowLowerQuality: false, sameLevelOnly: true, matchingDuration: track.duration) {
                    return lease
                }
            }
        }
        return nil
    }

    private static func orderedScopes(_ scopes: some Sequence<String>, current: String?) -> [String] {
        scopes.sorted { lhs, rhs in
            if (lhs == current) != (rhs == current) { return lhs == current }
            return lhs < rhs
        }
    }
}
