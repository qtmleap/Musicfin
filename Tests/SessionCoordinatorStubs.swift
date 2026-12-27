import Foundation
import MediaPlayer
import Synchronization
import UIKit

/// 同じモジュールの宣言が優先されるので、本番の接続処理のまま、実行中の Mac の再生情報を書き換えずに済む。
nonisolated final class MPNowPlayingInfoCenter: Sendable {
    private static let shared = MPNowPlayingInfoCenter()
    private let state = Mutex<(title: String?, playbackState: MPNowPlayingPlaybackState)>((nil, .stopped))

    static func `default`() -> MPNowPlayingInfoCenter { shared }
    static var title: String? { shared.state.withLock { $0.title } }

    /// 誰の曲を出しているかだけを見分けられればよいので、曲名だけを残す。
    var nowPlayingInfo: [String: Any]? {
        get { state.withLock { $0.title }.map { [MPMediaItemPropertyTitle: $0] } }
        set {
            let title = newValue?[MPMediaItemPropertyTitle] as? String
            state.withLock { $0.title = title }
        }
    }
    var playbackState: MPNowPlayingPlaybackState {
        get { state.withLock { $0.playbackState } }
        set { state.withLock { $0.playbackState = newValue } }
    }
}

/// アートワークは検証の対象外なので、画像の取得で外部へ通信しないようにする。
actor ArtworkLoader {
    static let shared = ArtworkLoader()
    nonisolated let authorization = Mutex<String?>(nil)

    func image(for request: ArtworkRequest) async -> Result<UIImage, ArtworkFailure> {
        authorization.withLock { $0 = request.authorization }
        return .failure(.invalidImage)
    }

    func clearAll() async { await ArtworkDataStore.shared.clearAll() }
}
