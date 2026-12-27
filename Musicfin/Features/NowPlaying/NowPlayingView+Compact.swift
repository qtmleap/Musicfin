import SwiftUI
import UIKit

extension NowPlayingView {
    func content(
        palette: ArtworkPalette,
        artworkSide: CGFloat,
        layout: PlayerLayout,
        controlsInset: CGFloat,
        controlsProgress: CGFloat,
        detailExtra: CGFloat,
        controlsOffset: CGFloat
    ) -> some View {
        // 外側の `ScrollView` も、シーク以降の 4 帯も **3 状態で同じものを使い回す**（仕様 5.1 章）。
        // 以前は状態ごとに構成ごと組み替えていたが、それだと外側が入れ替わるたびに操作帯まで
        // 挿入・削除として消えて現れ、上部が動く裏で画面全体がちらつく。
        // 組み替えるのは上部の配置だけにする。
        // 歌詞を読み進めている間だけ操作帯を画面外へ逃がす（仕様 5.1 章 第 4 版）。
        let controlsHidden = mode == .lyrics && lyricsControlsHidden
        // 本文の下端は、帯の見えている上端へ毎フレーム接続する（仕様 5.1 章 第 6 版）。
        // 二値で遅らせると、短い反転では待ちが完了せず、消えた帯の全高が空白として残る。
        // 同じ補間値から本文の延長量と帯の見た目を作れば、向きを変えても途中の位置から連続する。
        return ScrollView {
            topArea(artworkSide: artworkSide, layout: layout, detailExtra: detailExtra)
                // 重ねた操作帯を通常時の全高へ含め、文字拡大時の外側スクロール範囲は変えない。
                // 歌詞本文だけが `detailExtra` ではみ出すため、上部の高さと位置はこの枠でも動かない。
                .frame(height: layout.media + layout.title + layout.controlsHeight, alignment: .top)
                .overlay(alignment: .bottom) {
                    // シーク以降の 4 帯は **1 つの塊にまとめ、3 状態で同じものを保つ**（仕様 5.1 章 第 4 版）。
                    // 上部との `VStack` に置くと、見た目を 0 まで畳んでも元の高さが兄弟領域として残り、
                    // はみ出して伸ばした歌詞本文がその場所を実際の表示領域として使えない。
                    // 通常時と同じ位置へ重ねれば identity と高さを保ったまま、本文へ場所を譲れる。
                    VStack(spacing: 0) {
                        seekControls.frame(height: layout.seek)
                        transport.frame(height: layout.transport)
                        // 音量は帯の下端へ、下部の記号は帯の上端へ寄せる。この 2 つを中央に置いたままだと
                        // 音量記号から選択円までが (volume + bottom) / 2 で決まってしまい、
                        // 最小値だけで目標を 15 pt 超えるので比率をいくら下げても届かない（仕様 4 章）。
                        // 寄せるのは 44 pt の操作行ごとで、記号だけを動かすのではない。
                        volumeRow.frame(height: layout.volume, alignment: .bottom)
                        bottomControls(palette: palette).frame(height: layout.bottom, alignment: .top)
                    }
                    // 退避と復帰は**縦だけ 0 と 1 の間で伸縮させる**。隠れている間の見た目の高さは 0 で、
                    // 戻るときは下端を置いたまま上へ育って通常の高さになる。横は縮めない——
                    // 幅まで縮むと帯が中央へ吸い込まれる別の動きに見え、4 帯が横に並ぶ組みが崩れて見える。
                    // 下端を基準にするのは参照録画の実測（伸びている間、帯の下端はほぼ動かない）。
                    .scaleEffect(x: 1, y: controlsProgress, anchor: .bottom)
                    // 伸び縮みと**同じ速さで濃さも動かす**。参照録画では高さが 5 割の時点で
                    // まだ半透明で、縦の伸びだけだと畳まれた帯の輪郭が最初から出てしまう。
                    .opacity(controlsProgress)
                    // 下端基準の縮小だけで帯本体の退避量は作れるので、ここで重ねるのは安全域だけにする。
                    // 本文と同じ全量をずらすと帯本体の高さを二重に数え、両者の間へ空白が残る。
                    .offset(y: controlsOffset)
                    // 見えない操作を押せたり読み上げられたりしないようにする。位置だけずらしても残るため。
                    .allowsHitTesting(!controlsHidden)
                    .accessibilityHidden(controlsHidden)
                }
                .padding(.horizontal, 24)
        }
        // 中身は通常ちょうど画面の高さなので、ここは余分に動かない。文字を大きくして
        // 入り切らなくなったときだけ操作部へ届く退避先になる（仕様 5.1 章）。
        // **`.scrollDisabled(true)` は付けない。**内側の歌詞・キューの本文まで無効化が伝わる。
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .overlay(alignment: .top) {
            if UIDevice.current.userInterfaceIdiom != .pad { grabber }
        }
    }

    // MARK: - 上部のグラバー

    /// 上部のグラバー（仕様 4 章）。システムの指示子は 36 pt 幅で Apple 実機の 60 pt より細いので、
    /// `RootView` 側で指示子を消し、同じ 60×5 pt をここで描く。
    /// 記号自体は触れない。iPhone は提示側の対話的な終了、iPad の cover は上部 44 pt の
    /// `dismissalHeader` が閉じる操作を担い、本文のジェスチャとは分ける。
    /// 色は `reference/nowplaying.png` の実測（地 (99,79,76) に対しグラバー (169,149,149)）から。
    /// 白を 0.42 で重ねると 4〜5 階調以内で合う。仕様 4 章の選択中ボタンと同じ「成分への一律加算」でも
    /// 同じくらい合うが、あちらは palette の中央 stop を前提にした規則で、グラバーが載るのは
    /// 帯の上端なので、同じ規則だと決めつけずに重ねる側で書く。
    var grabber: some View {
        Capsule()
            .fill(.white.opacity(0.42))
            .frame(width: 60, height: 5)
            // 10 pt だと上端が 72 pt に出て、仕様 4 章が記録する 67 pt より 5 pt 下がったので引いた。
            // なぜ 5 pt ずれるのかは確かめていない。この値は撮り直して測るまで確定ではない。
            .padding(.top, 5)
            // 触れない・読み上げない。閉じる経路は `accessibilityAction(.escape)` が持つ。
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    // MARK: - アートワーク / 歌詞 / キュー

    /// メディア領域と曲情報行を合わせた上部。**切り替えるのはここの配置だけ**で、高さは 3 状態で同じ（仕様 5.1 章）。
    /// 高さを固定して下の 4 帯を押し下げさせないので、あふれたぶんは歌詞・キューが自分でスクロールする。
    /// クリップを掛けるのはこの境界だけにする。内側で切ると、縮みながら動く画像が
    /// 経路の途中で切り落とされて、消えてから現れたように見える。
    ///
    /// 子は **5 つを常に同じ順序で並べ、`if` / `else` で作り分けない**。状態で変えるのは
    /// `PlayerTopLayout` に渡す `progress` だけなので、画像も曲名も状態ごとに別の View へ
    /// 差し替わらず、遷移の途中で 2 つ写ることがない（仕様 5.1 章）。
    /// 明示的なフェードを足すのは歌詞・キューの本文だけ。
    private func topArea(artworkSide: CGFloat, layout: PlayerLayout, detailExtra: CGFloat) -> some View {
        // 基準は幅いっぱいで、帯の高さが足りないときだけ縮める（仕様 4 章）。
        // 帯のほうは `PlayerLayout` が一辺を先に確保しに行くので、通常は `artworkSide` で決まる。
        let bigSide = max(1, min(artworkSide, layout.media - Self.artworkTopInset - Self.artworkBottomInset))
        return PlayerTopLayout(
            progress: mode == .artwork ? 0 : 1,
            bigArtworkSide: bigSide,
            artworkTop: Self.artworkTopInset,
            mediaHeight: layout.media,
            titleHeight: layout.title,
            hasArtist: !(player.currentItem?.displayArtist ?? "").isEmpty,
            // 歌詞だけ見出しと本文を**隙間なく繋ぐ**（仕様 5.1 章）。参照では先頭行が見出しの
            // すぐ下から入って上端へ抜けていくので、ここに段があると行が途中から現れる。
            // キューは「次に再生」の見出しから始まる別の組みなので、そちらの 16 pt は残す。
            detailGap: (mode == .lyrics ? 0 : PlayerTopLayout.compactBottom) + errorBannerInset
        ) {
            // 並び順は `PlayerTopLayout` の添字と対応する。本文を最初に置くのは、
            // 縮んでいく画像が本文の領域を通る間、画像が上に来て文字と重なって見えないようにするため。
            detailSlot(extra: detailExtra)
            artworkSlot(bigSide: bigSide)
            songTitle(compact: mode != .artwork)
            songArtist(compact: mode != .artwork)
            titleActionButtons
        }
        .frame(height: layout.media + layout.title)
        // 大画像はこの枠の幅いっぱいなので、影が左右で切り落とされないよう外側の余白まで切り抜きを広げる。
        .padding(.horizontal, Self.shadowClipMargin)
        // 切り抜きは**下だけ `detailExtra` ぶん広げる**（仕様 5.1 章 第 4 版）。`.clipped()` のままだと
        // 伸ばした本文がこの枠の下端で切り落とされ、帯を隠しても読める行が増えない。
        // 上を広げないのは、縮んでいく画像がこの境界の外へ出ないようにするため。
        .clipShape(BottomExtendedRect(extra: detailExtra))
        .padding(.horizontal, -Self.shadowClipMargin)
        // **切り抜きは当たり判定を決めない。**`.clipped()` も `.clipShape` も形を描くだけなので、
        // これを付けないと伸ばした領域でスクロールも行タップも効かない。切り抜きと同じ形にする。
        .contentShape(.interaction, BottomExtendedRect(extra: detailExtra))
        // **ここに `.animation(value: detailExtra)` は置かない**（仕様 5.1 章 第 4 版の差し替え）。
        // 置いていたときは、`.animation` が subtree 全体に掛かるせいで帯が動くのと同じ更新で
        // 現在行が移ると、行の濃さとぼかしまで帯の 0.4 秒のばねに乗って遅れて追い付いた。
        // 本文の高さ・切り抜き・当たり判定は**即時に**変える。補間するのは帯だけにする。
    }

    /// 外側の左右余白と同じ値。これより広げても画面の外になる。
    private static let shadowClipMargin: CGFloat = 24

    /// アートワーク。**大きさも角丸も同じ View の上で変える**ので、状態を切り替えても
    /// 画像の読み込みやプレースホルダーからのフェードは起き直らない（仕様 5.1 章）。
    /// 一辺はレイアウトが提示した枠から読む。ここで状態を見て決めると、補間の途中の値を取れない。
    func artworkSlot(bigSide: CGFloat, pausedScale: CGFloat = 0.9) -> some View {
        // **3 状態とも同じ `Button`** にする（仕様 5.1 章 第 4 版）。歌詞で操作帯が退避している間は
        // 下部の 3 ボタンが画面外にあるので、この見出しの画像だけがアートワーク状態へ戻る道になる。
        // 状態によって `Button` を付け外しすると identity が変わり、補間の途中で画像が作り直される。
        // アートワーク状態では同じ状態への切り替えになり、`switchMode(to:)` が何もしない。
        let shadow = artworkShadow
        return Button {
            switchMode(to: .artwork)
        } label: {
            GeometryReader { proxy in
                let side = max(1, min(proxy.size.width, proxy.size.height))
                ArtworkView(
                    item: player.currentItem,
                    size: side,
                    cornerRadius: Self.artworkCornerRadius(forSide: side, bigSide: bigSide),
                    // 縮小中の解像度切り替えと画像差し替えを避け、同じ画像の配置だけを補間する。
                    requestSize: bigSide
                )
                // 影は大画像だけに付け、見出しの小画像と未再生の枠は平らなままにする。
                .shadow(
                    color: .black.opacity(shadow.opacity), radius: shadow.radius, y: shadow.y
                )
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("アートワークへ戻る")
        // アートワーク状態のこれは押しても何も起きない大きな画像なので、操作として読み上げない。
        // `ArtworkView` 自体は読み上げ対象を持たず、曲名・アーティストは隣の `Text` が読まれる。
        .accessibilityHidden(mode == .artwork)
        // 停止中は縮めて「止まっている」ことを形で示す。横長は参照の 380 pt、狭い幅は従来の 90%。
        // 72 pt まで縮んだ状態では掛けない。小さい画像でさらに縮めても止まっていることは伝わらず、
        // 曲名との縦位置だけがずれる。
        .scaleEffect(reduceMotion || player.isPlaying || mode != .artwork ? 1 : pausedScale)
        .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.2), value: player.isPlaying)
    }

    /// 再生中は浮かせ、止まると地へ近づける。拡大縮小と同じ合図を影でも揃える。
    private var artworkShadow: (opacity: Double, radius: CGFloat, y: CGFloat) {
        guard mode == .artwork, player.currentItem != nil else { return (0, 0, 0) }
        return player.isPlaying ? (0.42, 28, 16) : (0.22, 12, 6)
    }

    /// 小画像は既存の 8 pt、大画像は参照の輪郭を測った 10 pt とし、遷移の途中だけ両端を補間する。
    private static func artworkCornerRadius(forSide side: CGFloat, bigSide: CGFloat) -> CGFloat {
        let span = bigSide - PlayerTopLayout.compactArtworkSide
        guard span > 0 else { return 10 }
        let ratio = min(max((side - PlayerTopLayout.compactArtworkSide) / span, 0), 1)
        return 8 + (10 - 8) * ratio
    }

    /// 本文の置き場。中身が無いアートワーク状態でも**子の数と順序を変えない**ために、
    /// 透明な枠で場所だけ確保する（仕様 5.1 章）。
    private func detailSlot(extra: CGFloat) -> some View {
        Color.clear
            .overlay {
                detail(extra: extra).transition(.opacity)
            }
            // アートワーク状態ではこの枠に大画像が重なるので、透明な枠に操作を吸わせない。
            .allowsHitTesting(mode != .artwork)
    }

    /// 歌詞・キューの本体。アートワーク状態では出さない。
    @ViewBuilder
    private func detail(extra: CGFloat) -> some View {
        switch mode {
        case .artwork:
            EmptyView()
        case .lyrics:
            if let track = player.currentItem {
                // 置かれた枠から**下へだけ** `extra` ぶんはみ出させる（仕様 5.1 章 第 4 版）。
                // `GeometryReader` 自身の大きさは提案どおりなので、はみ出しは `PlayerTopLayout` へ
                // 逆流しない。`PlayerTopLayout` は本文の y を `mediaHeight` から決めておらず、
                // `sizeThatFits` も子の高さを見ないので、伸ばしても上部は 1 px も動かない。
                GeometryReader { proxy in
                    // 上部が動いている間は歌詞に位置合わせをさせない（仕様 5.1 章）。
                    LyricsView(
                        track: track,
                        isSettled: !isTopTransitioning,
                        isSeeking: isScrubbing || pendingSeekTime != nil,
                        bottomExtension: extra,
                        onControlsVisibilityChange: { setLyricsControlsHidden($0) }
                    )
                    .id(track.id)
                    .frame(height: proxy.size.height + extra, alignment: .top)
                }
            }
        case .queue:
            QueueView()
        }
    }
}
