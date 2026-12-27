import MediaPlayer
import Synchronization
import UIKit

/// 再生情報の書き込み先。端末全体で共有される実物に触れずに、書き込む内容を検証できるようにする。
@MainActor
protocol NowPlayingInfoStoring: AnyObject {
    var nowPlayingInfo: [String: Any]? { get set }
    var playbackState: MPNowPlayingPlaybackState { get set }
}

/// リモートコマンドの登録先。登録は、この型の実体が生きている間だけ有効とする。
@MainActor
protocol RemoteCommandRegistering: AnyObject {
    func register(_ commands: NowPlayingCenter.Commands)
}

/// アートワークの取得先。URL が同じでも認証が違えば別の画像とみなすため、両方で同一性を決める。
nonisolated struct ArtworkReference: Hashable, Sendable {
    let url: URL
    var authorization: String?
    /// 画面側と保存済みの画像を分け合うための、トークンに左右されない利用者の印。
    var cacheScope: String?
}

/// ロック画面・コントロールセンター・AirPods のリモコン操作との橋渡し。
@MainActor
final class NowPlayingCenter {
    struct Commands {
        var play: () -> Void
        var pause: () -> Void
        var toggle: () -> Void
        var next: () -> Void
        var previous: () -> Void
        var seek: (TimeInterval) -> Void
    }

    /// 曲の ID だけでは、アカウントや画像のタグが変わっても古い絵を使い続けてしまう。
    private struct ArtworkKey: Equatable {
        let itemID: String
        let reference: ArtworkReference?
    }

    private let infoStore: any NowPlayingInfoStoring
    /// 手放すとリモートコマンドの登録も外れるため、この型と同じ寿命で持ち続ける。
    private let commandRegistrar: any RemoteCommandRegistering
    private let artworkLoader: @Sendable (ArtworkReference) async -> UIImage?
    private var artworkProvider: (@Sendable (MediaItem) -> ArtworkReference?)?
    private var artworkTask: Task<Void, Never>?
    /// 同じアートワークを取り直さないための目印。
    private var artworkKey: ArtworkKey?

    /// 通信と画像の読み込みは外から受け取り、Jellyfin への依存なしに単体テストで組み立てられるようにする。
    init(
        commands: Commands,
        infoStore: any NowPlayingInfoStoring = SystemNowPlayingInfoStore(),
        commandRegistrar: any RemoteCommandRegistering = SystemRemoteCommandRegistrar(),
        artworkLoader: @escaping @Sendable (ArtworkReference) async -> UIImage? = { _ in nil }
    ) {
        self.infoStore = infoStore
        self.commandRegistrar = commandRegistrar
        self.artworkLoader = artworkLoader
        commandRegistrar.register(commands)
    }

    /// 差し替えた結果は次の `update` から反映される。
    func updateArtworkProvider(_ provider: (@Sendable (MediaItem) -> ArtworkReference?)?) {
        artworkProvider = provider
    }

    /// 進行中のアートワーク取得が終わるまで待つ。書き戻しの有無をテストから確かめるために使う。
    func waitForArtworkTask() async {
        await artworkTask?.value
    }

    // MARK: - Now Playing 情報

    func update(item: MediaItem?, isPlaying: Bool, position: TimeInterval, duration: TimeInterval) {
        guard let item else {
            clear()
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: item.displayName,
            MPMediaItemPropertyMediaType: MPMediaType.music.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyIsLiveStream: false,
        ]
        if let artist = item.displayArtist { info[MPMediaItemPropertyArtist] = artist }
        if let album = item.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let track = item.indexNumber { info[MPMediaItemPropertyAlbumTrackNumber] = track }
        if let disc = item.parentIndexNumber { info[MPMediaItemPropertyDiscNumber] = disc }

        // 既存のアートワークは引き継ぎ、曲か取得先が変わったときだけ取り直す。
        let key = ArtworkKey(itemID: item.id, reference: artworkProvider?(item))
        if artworkKey == key, let existing = infoStore.nowPlayingInfo?[MPMediaItemPropertyArtwork] {
            info[MPMediaItemPropertyArtwork] = existing
        }

        infoStore.nowPlayingInfo = info
        infoStore.playbackState = isPlaying ? .playing : .paused

        if artworkKey != key {
            artworkKey = key
            loadArtwork(for: key)
        }
    }

    /// 経過時間だけを合わせ直す軽量な更新。再生中の進みは OS が補間するので、状態の変化やずれのときだけ呼ばれる。
    func updateElapsed(_ position: TimeInterval, isPlaying: Bool) {
        guard var info = infoStore.nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        infoStore.nowPlayingInfo = info
        // 待ちからの復帰はこの更新だけで伝わるため、揃えないと一時停止の表示が残る。
        infoStore.playbackState = isPlaying ? .playing : .paused
    }

    func clear() {
        artworkTask?.cancel()
        artworkKey = nil
        infoStore.nowPlayingInfo = nil
        infoStore.playbackState = .stopped
    }

    private func loadArtwork(for key: ArtworkKey) {
        artworkTask?.cancel()
        guard let reference = key.reference else { return }

        artworkTask = Task { [weak self, artworkLoader] in
            guard let image = await artworkLoader(reference) else { return }
            guard let self, !Task.isCancelled, artworkKey == key else { return }
            // MediaPlayer はこのクロージャをバックグラウンドキューから呼ぶため、MainActor 隔離にしない。
            let artwork = MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
            var info = infoStore.nowPlayingInfo ?? [:]
            info[MPMediaItemPropertyArtwork] = artwork
            infoStore.nowPlayingInfo = info
        }
    }
}

@MainActor
final class SystemNowPlayingInfoStore: NowPlayingInfoStoring {
    var nowPlayingInfo: [String: Any]? {
        get { MPNowPlayingInfoCenter.default().nowPlayingInfo }
        set { MPNowPlayingInfoCenter.default().nowPlayingInfo = newValue }
    }

    var playbackState: MPNowPlayingPlaybackState {
        get { MPNowPlayingInfoCenter.default().playbackState }
        set { MPNowPlayingInfoCenter.default().playbackState = newValue }
    }
}

/// リモコン操作 1 種類分の受け口。
///
/// `MPRemoteCommandEvent` は外から作れず、実物の受け口へ操作を届ける手段もない。登録の中身を
/// 検証できるよう、必要な値だけを受け取る形にして差し替えられるようにする。
nonisolated protocol RemoteCommandSlot: AnyObject {
    var isEnabled: Bool { get set }
    /// 再生位置を持たない操作では `positionTime` が nil になる。戻り値は解除に使う。
    /// どのスレッドから呼ばれるかは決まっていない。
    func addHandler(
        _ handler: @escaping @Sendable (_ positionTime: TimeInterval?) -> MPRemoteCommandHandlerStatus
    ) -> Any
    func removeTarget(_ target: Any?)
}

/// 受け口の一覧。
///
/// 名前を `MPRemoteCommandCenter` と揃えて実物をそのまま準拠させる。間に対応表を挟むと、
/// その表の取り違えだけが検証から漏れてしまう。
nonisolated protocol RemoteCommandSlots: AnyObject {
    associatedtype Command: RemoteCommandSlot
    associatedtype PositionCommand: RemoteCommandSlot
    associatedtype SkipCommand: RemoteCommandSlot

    var playCommand: Command { get }
    var pauseCommand: Command { get }
    var togglePlayPauseCommand: Command { get }
    var nextTrackCommand: Command { get }
    var previousTrackCommand: Command { get }
    var changePlaybackPositionCommand: PositionCommand { get }
    var skipForwardCommand: SkipCommand { get }
    var skipBackwardCommand: SkipCommand { get }
}

nonisolated extension MPRemoteCommand: RemoteCommandSlot {
    func addHandler(
        _ handler: @escaping @Sendable (_ positionTime: TimeInterval?) -> MPRemoteCommandHandlerStatus
    ) -> Any {
        addTarget { event in handler((event as? MPChangePlaybackPositionCommandEvent)?.positionTime) }
    }
}

nonisolated extension MPRemoteCommandCenter: RemoteCommandSlots {}

/// `MPRemoteCommandCenter` への登録と解除を受け持つ。
///
/// 登録先はアプリ全体で 1 つしかなく、外さない限り積み重なる。再ログインで作り直されたときに
/// 1 回の操作が二重に届かないよう、自分の寿命とともに解除する。
@MainActor
final class SystemRemoteCommandRegistrar: RemoteCommandRegistering {
    private let center: any RemoteCommandSlots
    private var cleanup = CleanupBox()

    init(center: any RemoteCommandSlots = MPRemoteCommandCenter.shared()) {
        self.center = center
    }

    func register(_ commands: NowPlayingCenter.Commands) {
        // 同じ実体へ登録し直したときも重ならないよう、箱ごと替えて前の登録を外す。
        cleanup = CleanupBox()

        let registration = RemoteCommandRegistration()
        cleanup.add { registration.invalidate() }

        // 登録先が処理を持ち続けるため、`self` は捕捉しない。捕捉すると解除の機会が来なくなる。
        add(to: center.playCommand, registration) { _ in commands.play() }
        add(to: center.pauseCommand, registration) { _ in commands.pause() }
        add(to: center.togglePlayPauseCommand, registration) { _ in commands.toggle() }
        add(to: center.nextTrackCommand, registration) { _ in commands.next() }
        add(to: center.previousTrackCommand, registration) { _ in commands.previous() }
        add(to: center.changePlaybackPositionCommand, registration, needsPosition: true) { positionTime in
            if let positionTime { commands.seek(positionTime) }
        }

        // 音楽アプリではスキップ（早送り）よりトラック送りを優先する。
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
    }

    /// 配送スレッドは保証されないので、`MainActor` にいると決めつけず、必ず移ってから操作する。
    private func add(
        to command: any RemoteCommandSlot, _ registration: RemoteCommandRegistration, needsPosition: Bool = false,
        perform: @escaping @MainActor (_ positionTime: TimeInterval?) -> Void
    ) {
        let token = command.addHandler { positionTime in
            guard registration.isActive, !needsPosition || positionTime != nil else { return .commandFailed }
            Task { @MainActor in
                // 移るのを待つ間に解除されていたら、次の利用者の再生を動かしてしまう。
                guard registration.isActive else { return }
                perform(positionTime)
            }
            return .success
        }
        cleanup.add { command.removeTarget(token) }
        command.isEnabled = true
    }
}

/// 登録がまだ有効か。解除は `deinit` から、確認は配送スレッドから行うので、ロックで守る。
private nonisolated final class RemoteCommandRegistration: Sendable {
    private let active = Mutex(true)

    var isActive: Bool { active.withLock { $0 } }
    func invalidate() { active.withLock { $0 = false } }
}
