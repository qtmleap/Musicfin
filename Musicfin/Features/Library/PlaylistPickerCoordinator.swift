import Foundation
import Observation

/// 曲やアルバムのメニューから、画面の根にシートや確認を依頼する窓口。
///
/// メニューは閉じると中身ごと消えるので、そこに提示の修飾子を置いても何も出ない。
@MainActor
@Observable
final class PlaylistPickerCoordinator {
    struct Request: Identifiable {
        let id = UUID()
        /// そのまま足す曲。入れ物を指定したときは空。
        let tracks: [MediaItem]
        /// 収録曲を後から集めて足すアルバムやプレイリスト。
        let container: MediaItem?
    }

    var request: Request?
    var removal: DownloadRemoval?

    func add(tracks: [MediaItem]) {
        request = Request(tracks: tracks, container: nil)
    }

    func add(container: MediaItem) {
        request = Request(tracks: [], container: container)
    }
}
