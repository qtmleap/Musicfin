import SwiftUI
import UIKit

/// フルプレイヤー。狭い幅は 4 章の縦積み、広い幅は 6 章の独立した再生列と本文へ並べる。
/// ログイン・設定と同じ背景を保ち、再生操作の主従は塗りではなくグリフの大きさで示す。
struct NowPlayingView: View {
    // 組み立てを `NowPlayingView+*.swift` に分けているので、そちらから読むものは `private` にできない。
    enum DisplayMode { case artwork, lyrics, queue }
    typealias ContentMode = DisplayMode

    @Environment(AuthStore.self) private var auth
    @Environment(LibraryStore.self) var library
    @Environment(PlaybackEngine.self) var player
    @Environment(\.appNavigate) var appNavigate
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @ScaledMetric(relativeTo: .title2) var minimumTitleHeight = 76.0
    @ScaledMetric(relativeTo: .caption) var minimumSeekHeight = 64.0

    /// シークが成立している間だけシステムの対話的な終了を止める（仕様 4.1 章）。
    /// 抑止を掛けるのは sheet を出している `RootView` 側なので、この状態だけ外に持たせて共有する。
    /// 再生側の状態ではないので `PlaybackEngine` には置かない。
    @Binding var isScrubbing: Bool
    /// 閉じる経路。iPhone は UIKit のカスタム提示なので SwiftUI の `dismiss` が届かず、
    /// 提示している側の状態を落としてもらうしかない（仕様 4.1.1 章）。
    let close: () -> Void

    @State var mode: ContentMode
    /// 上部の切り替えが動いている間だけ true。歌詞の初回位置合わせをここが下りるまで待たせる（仕様 5.1 章）。
    /// 上部が動いている最中に本文まで自分でスクロールすると、二つの動きが重なって読む位置を見失う。
    @State var isTopTransitioning = false
    /// 切り替えごとに増やす世代。連打したとき、古い切り替えの完了処理が後から届いて
    /// 新しい遷移の途中で待ちを解いてしまうのを防ぐ。
    @State private var transitionGeneration = 0
    /// 歌詞を読み進めている間だけ操作帯を退避させる（仕様 5.1 章 第 4 版）。
    /// 判定は歌詞本文が持ち、ここは受け取った結果を帯の位置へ反映するだけにする。
    /// キューは第 3 版のまま常時表示なので、`mode == .lyrics` と併せてしか効かせない。
    @State var lyricsControlsHidden = false
    @State var scrubTime = 0.0
    /// 確定させたシーク先。指を離した直後は 0.2 秒間隔の時刻監視がまだ**古い再生位置**を流してくるので、
    /// 実際の再生位置がここへ追いつくまでは表示側を正とする。`Player/` を触らずに吸収するための状態。
    @State var pendingSeekTime: TimeInterval?
    /// キュー内の `MediaItem` はお気に入りの変更を追わないので、サーバーの確定値をここに持つ。
    @State var favoriteTrack: MediaItem?
    @State var isUpdatingFavorite = false
    @State var showsTrackInfo = false
    /// 失敗の帯の実測の高さ。文言と文字の大きさで変わるので、数で持たずに測る。
    @State private var errorBannerHeight: CGFloat = 0
    /// 曲の情報から選んだ行き先。シートが閉じ切る前にプレイヤーも閉じると、UIKit の提示ではシートだけが
    /// 閉じてプレイヤーが残るので、閉じ終わるまで預かる。
    @State private var pendingNavigation: AppNavigationTarget?
    /// 再生状態やお気に入りの値そのものを触覚の合図にすると、曲送りや中断でも震え、下に残る
    /// ミニプレイヤーとも二重になる。押した回数だけを数える。
    @State var playPauseFeedback = 0
    @State var favoriteFeedback = 0

    /// 提示領域の上端からアートワークまで 35 pt（仕様 4 章）。
    /// もとは自前のグラバー（上余白 10 ＋ 高さ 5）の下端から 20 という組み立てだったが、
    /// 指示子をシステムに任せた今は 35 を直接の値として持つ。指示子の寸法から引き算し直さない。
    static let artworkTopInset: CGFloat = 35
    /// アートワークの下に残す空き。帯の高さから一辺を引くときの残りで、上下で使う値を一箇所に持つ。
    static let artworkBottomInset: CGFloat = 12

    /// 一辺 `side` で描くのに要する帯の高さ。`artwork(width:height:)` の逆算。
    /// 帯の配分側と描画側で 35 / 12 を別々に書くと、片方だけ動かしたときに一辺が静かに縮む。
    private static func mediaHeight(forArtworkSide side: CGFloat) -> CGFloat {
        side + artworkTopInset + artworkBottomInset
    }
    /// 3 状態の切り替え（仕様 5.1 章）。`.snappy` は `extraBounce: 0` を渡しても基礎の弾みが残り、
    /// 縮みながら動く画像だと行き過ぎて戻る揺れが見えるので使わない。
    /// **0.35 秒は Musicfin の決定値で、Apple 実機を実測した値ではない。**
    private static let modeTransition: Animation = .smooth(duration: 0.35, extraBounce: 0)
    /// 操作帯の出し入れ（仕様 5.1 章 第 4 版）。3 状態の切り替えとは**別の速さ**で、
    /// `docs/org/lyrics-control.mov` を 1 枚ずつ当てて測った値に合わせてある。
    /// 出す動きは臨界制動のばねで ω ≒ 16 rad/s、`2π/ω = 0.39` 秒（当てはめ残差 0.003）。
    /// SwiftUI の `duration` はそのまま `2π/ω` なので 0.4 秒で並ぶ。
    /// **引く側も同じ 0.4 秒を使う**。録画の実測は 0.12 秒だが、実機ではそれだと視線が追い付かず、
    /// 帯が消えたというより落ちたように見えた。往復で速さが違うと、同じ 1 つの帯の出し入れが
    /// 別々の仕掛けに見えてしまうので、向きで値を変えるのはやめて 1 つに揃える。
    private static let controlsTransition: Animation = .smooth(duration: 0.4, extraBounce: 0)

    /// 配色を取り出すためだけに頼む画像の一辺。画面に出す大きさとは別に決める。
    /// 走査は 32×32 まで縮めてから行うので大きな画像は要らず、一方で画面側の一辺は
    /// `GeometryReader` の中でしか決まらないため、ここから同じ値を渡してキャッシュを共有できない。
    /// 固定にしておくと iPhone と iPad で同じ色になる利点もある（仕様 1.2 章 手順 1）。
    /// `RootView` が提示領域の地を同じ色で塗るので、そちらからも同じ値を引けるように公開する。
    static let paletteArtworkSize: CGFloat = 120

    /// 追いついたと見なす差。時刻監視が 0.2 秒間隔なので、着地の遅れを足しても普通はこの内に収まる。
    /// これより細かいずれは 4 分の曲で 1 pt 未満の位置差にしかならず、表示としては区別が付かない。
    private static let seekSettleTolerance: TimeInterval = 0.5
    /// 追いつきを待つ上限。回線や HLS の都合でシークが着地しないときの保険で、待ち時間ではなく上限。
    private static let seekSettleTimeout: Duration = .seconds(3)

    /// 本文と失敗の帯が別々に境界を判定すると、片方だけ直したときに帯が見出しへ重なるので一箇所で決める。
    private enum Arrangement {
        case wide, padPortrait, compact

        init(size: CGSize) {
            if size.width >= 900, size.width > size.height {
                self = .wide
            } else if size.width >= 600, size.height >= size.width {
                self = .padPortrait
            } else {
                self = .compact
            }
        }
    }

    init(isScrubbing: Binding<Bool>, initialMode: DisplayMode = .artwork, close: @escaping () -> Void) {
        _isScrubbing = isScrubbing
        _mode = State(initialValue: initialMode)
        self.close = close
    }

    /// アートワーク・歌詞・キューの 3 状態を 1 つのルートで囲み、そこへ背景を敷く（仕様 1.2 章）。
    /// 歌詞とキューに別の背景を持たせないのと、同じ曲のまま状態を切り替えても
    /// 色を取り出し直さないのは、どちらもこの位置に置くことで自然に満たされる。
    /// 前景はこの 3 画面では常に白なので反転の判定は要らないが、下部の選択中のボタンだけは
    /// 円の地と記号の両方を配色から引くので、背景以外にも配色そのものを下へ渡す。
    /// **地は不透明のまま**にする。半透明にすると sheet の下のアルバム詳細が本文に重なって読めなくなる。
    var body: some View {
        GeometryReader { geometry in
            ArtworkBackdrop(item: player.currentItem, band: .player, artworkSize: Self.paletteArtworkSize) { palette in
                switch Arrangement(size: geometry.size) {
                case .wide:
                    wideContent(palette: palette, size: geometry.size)
                case .padPortrait:
                    padPortraitContent(palette: palette, size: geometry.size)
                case .compact:
                    let artworkSide = geometry.size.width - 48
                    let layout = PlayerLayout(
                        height: geometry.size.height,
                        artworkMedia: Self.mediaHeight(forArtworkSide: artworkSide),
                        titleMinimum: minimumTitleHeight,
                        seekMinimum: minimumSeekHeight
                    )
                    let controlsInset = layout.controlsHeight + geometry.safeAreaInsets.bottom
                    ControlsTransition(
                        progress: lyricsControlsHidden ? 0 : 1,
                        controlsInset: controlsInset,
                        safeAreaInset: geometry.safeAreaInsets.bottom
                    ) { progress, detailExtra, controlsOffset in
                        content(
                            palette: palette,
                            artworkSide: artworkSide,
                            layout: layout,
                            controlsInset: controlsInset,
                            controlsProgress: progress,
                            detailExtra: detailExtra,
                            controlsOffset: controlsOffset
                        )
                    }
                }
            }
            // 再生とお気に入りの失敗は開いている画面で伝える。帯の位置は配置で変わるので、寸法の分かる内側に置く。
            .modifier(
                AppToastModifier(topPadding: toastTopPadding(for: geometry.size)) {
                    if let error = player.playbackError {
                        PlaybackErrorBanner(
                            message: error.message,
                            onRetry: { player.retryCurrentTrack() },
                            onDismiss: { player.clearPlaybackError() }
                        )
                        // 広い画面で全幅に伸ばすと、文言と閉じる操作が離れて一つの知らせに読めない。
                        .frame(maxWidth: 520)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.size.height
                        } action: {
                            errorBannerHeight = $0
                        }
                    }
                }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if UIDevice.current.userInterfaceIdiom == .pad { dismissalHeader }
        }
        // 地が常に暗い帯になったので、明るい外観の端末でも文字と記号は白のままにする（仕様 1.2 章）。
        // 個々の `.primary` / `.secondary` を白に置き換えて回らないのは、選択中の記号が地の色へ
        // 反転する `modeButton` のように、白の指定だけでは足りない組みがあるため。
        .environment(\.colorScheme, .dark)
        // sheet はタブの tint を引き継がないので、ここで改めてピンクに揃える。
        .tint(.pink)
        // 上の暗い環境の外で出し、シートの地と文字の明暗はシート自身に決めさせる。
        .sheet(isPresented: $showsTrackInfo, onDismiss: openPendingNavigation) {
            if let track = player.currentItem {
                NowPlayingTrackInfoSheet(track: track) { target in
                    pendingNavigation = target
                    showsTrackInfo = false
                }
            }
        }
        // iPhone には閉じるボタンを置かない方針（仕様 4 章）なので、下スワイプの届かない VoiceOver へ
        // エスケープ操作だけは自前で用意する（仕様 4.1 章）。iPad でも同じ操作で閉じられるようにしておく。
        .accessibilityAction(.escape) { close() }
        // 外付けキーボードの Escape も同じ理由で受ける。画面には何も出さない。
        // `hidden()` はショートカットまで無効にするので、透明にして置く。
        // iPad は `dismissalHeader` の見えるボタンが受けるので、二重に登録しない。
        .background {
            if UIDevice.current.userInterfaceIdiom != .pad {
                Button("閉じる", action: close)
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .accessibilityHidden(true)
            }
        }
        // 再生位置が目標へ追いついたら、表示の優先を再生側へ返す。
        .onChange(of: player.currentTime) { _, time in
            guard let pending = pendingSeekTime, abs(time - pending) <= Self.seekSettleTolerance else { return }
            pendingSeekTime = nil
        }
        // 着地しなかったときの保険。これが無いと、追いつきを待ち続けて表示が止まったままになる。
        .task(id: pendingSeekTime) {
            guard pendingSeekTime != nil else { return }
            try? await Task.sleep(for: Self.seekSettleTimeout)
            guard !Task.isCancelled else { return }
            pendingSeekTime = nil
        }
        .task(id: player.currentItem?.id) {
            isScrubbing = false
            // 曲が替わると目標は意味を失う。持ち越すと新しい曲の先頭で古い位置を表示してしまう。
            pendingSeekTime = nil
            favoriteTrack = player.currentItem
            guard let id = player.currentItem?.id, let client = auth.client else { return }
            if let item = try? await client.fetchItem(id: id), !Task.isCancelled {
                favoriteTrack = item
            }
        }
    }

    /// 失敗の帯を出している間、歌詞とキューの本文を下げる量。帯が先頭行や再生方式の操作を覆わないようにする。
    var errorBannerInset: CGFloat {
        guard player.playbackError != nil else { return 0 }
        // 帯は `minimumTitleHeight` の下から始まるので、見出しの 72 pt との差も足す。
        return errorBannerHeight + max(0, minimumTitleHeight - PlayerTopLayout.compactArtworkSide) + 8
    }

    /// 失敗の表示を置く上端。閉じる操作や曲の見出しに重なると、何が失敗したかも次の操作も見えなくなる。
    private func toastTopPadding(for size: CGSize) -> CGFloat {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        // 歌詞・キューの見出しの高さ。文字を大きくすると画像より高くなるので、帯も同じだけ下げる。
        let headerHeight = max(PlayerTopLayout.compactArtworkSide, minimumTitleHeight)
        switch Arrangement(size: size) {
        case .wide:
            // 左右 2 列で上端に見出しが無いので、閉じる帯だけを避ける。
            return 48
        case .padPortrait:
            // 44 は `padPortraitContent` の見出しの上端。
            return mode == .artwork ? 48 : 44 + headerHeight
        case .compact:
            // アートワーク状態で避けるのは上端のグラバー（iPad は閉じる帯）だけ。
            guard mode != .artwork else { return isPad ? 48 : 20 }
            // 32 は `PlayerTopLayout` の見出しの上端。iPad の閉じる帯より下になるので加算は要らない。
            return 32 + headerHeight
        }
    }

    /// 帯と本文は同じ補間値で動くため、ここでは目標だけを切り替える（仕様 5.1 章 第 6 版）。
    /// 途中で向きが変わっても SwiftUI が現在の提示値から次の目標へ補間し直す。
    func setLyricsControlsHidden(_ hidden: Bool) {
        guard lyricsControlsHidden != hidden else { return }
        if reduceMotion {
            lyricsControlsHidden = hidden
        } else {
            withAnimation(Self.controlsTransition) { lyricsControlsHidden = hidden }
        }
    }

    /// 状態を切り替え、上部の遷移が終わってから歌詞の位置合わせを許す（仕様 5.1 章）。
    /// 世代と現在のモードの両方を確かめてから待ちを解くのは、連打したときに古い切り替えの
    /// 完了処理が後から届き、まだ動いている新しい遷移の途中で歌詞を跳ばせてしまうため。
    func switchMode(to next: ContentMode) {
        // 見出しのアートワークはアートワーク状態でも押せる（仕様 5.1 章 第 4 版）ので、
        // 同じ状態への切り替えが来る。遷移を始めてしまうと、動かない画面のまま待ちだけが立つ。
        guard next != mode else { return }
        transitionGeneration += 1
        let generation = transitionGeneration
        // 歌詞を離れたら操作帯は出した状態へ戻す（仕様 5.1 章 第 4 版）。歌詞で隠したまま移ると、
        // 判定を持たないキューやアートワークで操作が消えたきりになる。
        // 「視差効果を減らす」設定では位置・大きさを補間しないので、待たせる理由もない（仕様 5.1 章）。
        guard !reduceMotion else {
            mode = next
            lyricsControlsHidden = false
            isTopTransitioning = false
            return
        }
        isTopTransitioning = true
        // 操作帯の復帰は出し入れ固有の 0.4 秒を保つ。モードの 0.35 秒へ同居させると、
        // 歌詞から離れる経路だけ復帰速度が変わり、通常の表示操作と別の帯に見える。
        withAnimation(Self.controlsTransition) { lyricsControlsHidden = false }
        withAnimation(Self.modeTransition) {
            mode = next
        } completion: {
            guard transitionGeneration == generation, mode == next else { return }
            isTopTransitioning = false
        }
    }

    private func openPendingNavigation() {
        guard let target = pendingNavigation else { return }
        pendingNavigation = nil
        appNavigate(target)
    }

    func toggleFavorite() async {
        guard let track = favoriteTrack else { return }
        isUpdatingFavorite = true
        defer { isUpdatingFavorite = false }
        await library.toggleFavorite(track)
        guard let client = auth.client,
            let updated = try? await client.fetchItem(id: track.id),
            player.currentItem?.id == track.id
        else { return }
        favoriteTrack = updated
    }
}

#Preview {
    NowPlayingView(isScrubbing: .constant(false), close: {})
        .environment(AuthStore())
        .environment(LibraryStore())
        .environment(PlaybackEngine())
}
