import Foundation
import Testing
@testable import KumoneCore

/// 「我的」页把其他账号的创建歌单插进同一个 Section，行 identity 相撞时 SwiftUI 会整行吞掉。
/// 这两个函数是唯一的去重闸门，所以单独钉一下。
@Suite("其他账号歌单去重")
struct OtherAccountPlaylistDedupeTests {
    private func playlist(id: Int, name: String = "歌单") -> PlaylistSummary {
        let json = #"{"id":\#(id),"name":"\#(name)","trackCount":3,"playCount":0}"#
        return try! JSONDecoder().decode(PlaylistSummary.self, from: Data(json.utf8))
    }

    private func row(playlist: PlaylistSummary, accountID: String = "42") -> OtherAccountPlaylist {
        OtherAccountPlaylist(playlist: playlist, platform: .netease, accountID: accountID, accountName: accountID)
    }

    @Test("行身份带平台与账号，不同账号的同 id 歌单不会撞")
    func identityIsNamespaced() {
        let a = row(playlist: playlist(id: 7), accountID: "1")
        let b = row(playlist: playlist(id: 7), accountID: "2")
        #expect(a.id != b.id)
        #expect(a.playlistKey == b.playlistKey)
    }

    @Test("自己的歌单不会以「其他账号」身份重复出现")
    func dropsOwnPlaylists() {
        let rows = [row(playlist: playlist(id: 11)), row(playlist: playlist(id: 22))]
        let kept = OtherAccountPlaylistsModel.excludingOwn(rows, ownPlaylistIDs: [11])
        #expect(kept.map(\.playlist.id) == [22])
    }

    @Test("没有自己的歌单时原样返回")
    func keepsEverythingWithoutOwnIDs() {
        let rows = [row(playlist: playlist(id: 11)), row(playlist: playlist(id: 22))]
        #expect(OtherAccountPlaylistsModel.excludingOwn(rows, ownPlaylistIDs: []).count == 2)
    }

    @Test("QQ 行同样按自己歌单剔除")
    func dropsOwnQQPlaylists() {
        let saved = QQMusicAuth.SavedPlaylistRow(id: "123", name: "未命名歌单", coverURL: "", trackCount: 5)
        let other = QQMusicAuth.SavedPlaylistRow(id: "456", name: "别人的歌单", coverURL: "", trackCount: 9)
        let rows = [
            OtherAccountPlaylistsModel.QqRow(playlist: saved, accountID: "1", accountName: "1"),
            OtherAccountPlaylistsModel.QqRow(playlist: other, accountID: "1", accountName: "1"),
        ]
        let kept = OtherAccountPlaylistsModel.excludingOwnQQ(rows, ownPlaylistIDs: ["123"])
        #expect(kept.map(\.playlist.id) == ["456"])
    }
}
