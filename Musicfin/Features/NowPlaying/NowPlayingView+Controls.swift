import SwiftUI

extension NowPlayingView {
    // MARK: - 曲情報

    /// 曲名とアーティスト。歌詞・キューでは 72 pt のアートワーク横へ収まる大きさへ落とす。
    /// 置き場所と幅は `PlayerTopLayout` が決めるので、ここは **leading 揃えのまま**にして
    /// 揃えや余白で位置を繕わない（仕様 5.1 章）。
    /// フォントの変更は `.contentTransition(.interpolate)` に補間させる。意味のある指定
    /// （`.title2.bold()` ↔ `.headline`、`.title3` ↔ `.subheadline`）はそのまま残す。
    /// **曲名・アーティストはどちらも 1 行で、入らない分は末尾を省略する**（仕様 4 章）。
    /// Apple Music が長い曲名を折り返さないためで、**あちらの横スクロールを実測して真似たものではない**。
    /// 縮小して詰め込むと隣の状態と字の大きさが食い違うので `minimumScaleFactor` は足さない。
    /// 文字列は切らずに `Text` へ省略させる。読み上げには省略前の全文が残る。
    ///
    /// 2 行は **`VStack` でまとめず、レイアウトの別々の子として置く**。まとめていたときは
    /// 遷移の途中で曲名だけが遅れ、アーティストが上に出て 2 行が入れ替わって見えた。
    /// 録画のフレームで測ると、レイアウトが直に置くアートワーク・お気に入りと
    /// アーティストは進みが一致し、曲名だけが 0.2 付近で止まっていた
    /// （`.contentTransition` を外しても同じだったので、文字の補間が原因ではない）。
    ///
    /// さらに `.geometryGroup()` を付ける。字の大きさが変わる `Text` は、自分の寸法の変化を
    /// 祖先の位置の変化とは別に補間してしまい、レイアウトが置いた場所へ遅れて着く。
    /// 録画では画像とお気に入りが 0.43 まで進んだところで文字 2 行だけが 0.2 に居残っていた。
    /// この修飾子でジオメトリの変化をひとまとめにすると、位置はレイアウトの `progress` だけで決まる。
    func songTitle(compact: Bool) -> some View {
        // 状態で切り替えるのはフォントだけ。`Text` そのものは作り直さない。
        Text(player.currentItem?.displayName ?? String(localized: "再生していません"))
            .font(compact ? .headline : .title2.bold())
            .lineLimit(1)
            .truncationMode(.tail)
            .contentTransition(reduceMotion ? .identity : .interpolate)
            .geometryGroup()
            // UI テストは固定 ID の要素の label で曲を見分ける。value は VoiceOver がそのまま読み上げるので、
            // サーバー内部の ID は載せず、聞いて意味の分かる再生状態だけを渡す。
            .accessibilityIdentifier("nowplaying.title")
            .accessibilityValue(titleAccessibilityValue)
            // 省略された曲名の全文はここから読める。ボタンで包むと静的な文字でなくなり、見出しとして読まれない。
            .onTapGesture { showTrackInfo() }
            .accessibilityAction(named: String(localized: "曲の情報")) { showTrackInfo() }
    }

    private var titleAccessibilityValue: String {
        guard player.currentItem != nil else { return "" }
        return player.isPlaying ? String(localized: "再生中") : String(localized: "一時停止中")
    }

    private func showTrackInfo() {
        if player.currentItem != nil { showsTrackInfo = true }
    }

    /// アーティスト名はアクセント色にしない（仕様 4 章）。曲名に近い大きさの secondary。
    /// 曲がないときは空文字にして、**子の数を 5 で固定する**。子が増減すると
    /// `PlayerTopLayout` の添字がずれる。行として数えるかは `hasArtist` で明示的に渡す。
    /// 行き先の有無でも View を作り分けない。曲送りのたびに文字が作り直され、位置の補間が途切れるため。
    func songArtist(compact: Bool) -> some View {
        let target = player.currentItem.flatMap { library.artistTarget(for: $0) }
        return Button {
            if let target { appNavigate(target) }
        } label: {
            Text(player.currentItem?.displayArtist ?? "")
                .font(compact ? .subheadline : .title3)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .contentTransition(reduceMotion ? .identity : .interpolate)
                // 1 行の文字は指より細いので、見た目を変えずに下へだけ当たり判定を広げる。上は曲名の領域。
                .padding(.bottom, 10)
                .contentShape(.rect)
                .padding(.bottom, -10)
        }
        .buttonStyle(.plain)
        .geometryGroup()
        .allowsHitTesting(target != nil)
        .accessibilityRemoveTraits(target == nil ? .isButton : [])
        .accessibilityHint(target == nil ? Text(verbatim: "") : Text("アーティストを表示"))
        .accessibilityHidden((player.currentItem?.displayArtist ?? "").isEmpty)
    }

    /// `PlayerTopLayout` の子の数を変えないよう、右端の操作は 1 つにまとめて渡す。
    var titleActionButtons: some View {
        HStack(spacing: 0) {
            favoriteButton
            moreMenuButton
        }
    }

    private var moreMenuButton: some View {
        Menu {
            if let track = player.currentItem { TrackMenuItems(track: track) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.title3)
                .foregroundStyle(Color.primary)
                .frame(width: 32, height: 32)
                .background(.quaternary, in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(player.currentItem == nil)
        .accessibilityIdentifier("nowplaying.more")
        .accessibilityLabel("曲の操作")
    }

    private var favoriteButton: some View {
        // 隣のメニューからも切り替えられるので、手元の写しではなく `LibraryStore` の今の値で描く。
        let isFavorite = favoriteTrack.map { library.isFavorite(for: $0) } ?? false
        return Button {
            favoriteFeedback += 1
            Task { await toggleFavorite() }
        } label: {
            // ブラウズ画面と同じくお気に入りはハートで表す。
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .font(.title3)
                .foregroundStyle(isFavorite ? AnyShapeStyle(.pink) : AnyShapeStyle(.primary))
                // 見える円は直径 32 pt、操作領域は 44 pt（仕様 4 章）。地と当たり判定を別の枠で持つ。
                .frame(width: 32, height: 32)
                .background(.quaternary, in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(favoriteTrack == nil || isUpdatingFavorite)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: favoriteFeedback)
        .accessibilityIdentifier("nowplaying.favorite")
        .accessibilityLabel(
            isFavorite ? String(localized: "お気に入りから削除") : String(localized: "お気に入りに追加")
        )
    }

    // MARK: - シーク

    /// 指の位置 → 確定したシーク先 → 実際の再生位置、の順に優先する。
    private var displayedTime: TimeInterval {
        if isScrubbing { return scrubTime }
        return pendingSeekTime ?? player.currentTime
    }

    /// シークを確定させ、再生位置が追いつくまでの表示を引き受ける。`player.seek(to:)` と同じ切り詰めを
    /// ここでもするのは、尺の外を指したときに目標へ永遠に届かず表示が固まるのを避けるため。
    private func commitSeek(to time: TimeInterval) {
        let clamped = min(max(time, 0), max(player.duration, 0))
        pendingSeekTime = clamped
        player.seek(to: clamped)
    }

    var seekControls: some View {
        // バーの当たり判定 44 pt は 6 pt の線の下に 19 pt の透明な余白を残すので、時刻がその分だけ落ちる。
        // 時刻だけを 8 pt 引き上げ、同じだけ下に余白を戻してブロック全体の高さ（＝バーの位置）は変えない。
        VStack(spacing: -8) {
            PlayerSeekBar(
                value: displayedTime,
                duration: player.duration,
                isScrubbing: isScrubbing,
                onChanged: { value in
                    scrubTime = value
                    isScrubbing = true
                },
                onEnded: { value in
                    scrubTime = value
                    isScrubbing = false
                    commitSeek(to: value)
                },
                // システムに取り消されたら、掴んだ値は捨てて現在の再生位置の表示へ戻す（仕様 4.2 章）。
                onCancelled: { isScrubbing = false },
                // 連続して調整したときに差分が積み上がるよう、起点は再生位置ではなく表示している位置にする。
                adjust: { offset in commitSeek(to: displayedTime + offset) }
            )
            HStack {
                Text(displayedTime.timeLabel)
                Spacer()
                Text(max(0, player.duration - displayedTime).remainingLabel)
            }
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        .padding(.bottom, 8)
        // シークバーも曲名と同じ左右 32 pt に揃える（仕様 4 章）。
        .padding(.horizontal, 8)
    }

    // MARK: - 再生操作

    var transport: some View {
        // 記号の輪郭の中心どうしが Apple 実機で 106.8 pt。字形に依らない量として測れたのでそれに合わせる。
        // 以前の 61 は端末幅 430 pt を仮定した概算で、実測ではこの間隔が 9.7 pt 広かった。
        HStack(spacing: 51) {
            Button {
                player.playPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 30, weight: .semibold))
                    // 塗りのない記号なので、当たり判定の 44 pt を形で明示する。
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("前の曲")

            Button {
                playPauseFeedback += 1
                player.toggle()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 48, weight: .semibold))
                    .frame(width: 64, height: 64)
                    .overlay(alignment: .bottom) {
                        if player.isBuffering {
                            ProgressView().controlSize(.mini).tint(.primary).padding(.bottom, 8)
                        }
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .sensoryFeedback(.impact(flexibility: .soft), trigger: playPauseFeedback)
            .accessibilityLabel(player.isPlaying ? String(localized: "一時停止") : String(localized: "再生"))

            Button {
                player.playNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!player.hasNext)
            .accessibilityLabel("次の曲")
        }
        .disabled(player.currentItem == nil)
        .frame(maxWidth: .infinity)
    }

    // MARK: - 音量

    var volumeRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill")
            SystemVolumeView()
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .accessibilityLabel("音量")
            Image(systemName: "speaker.wave.3.fill")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        // 曲名やシークと同じ左右 32 pt へ揃える（仕様 5 章）。外側の 24 pt との差を足す。
        .padding(.horizontal, 8)
    }

    // MARK: - 下部（歌詞 / 出力先 / キュー）

    func bottomControls(palette: ArtworkPalette) -> some View {
        HStack {
            modeButton(.lyrics, symbol: "quote.bubble", label: "歌詞", palette: palette)
            Spacer()
            AudioRouteView()
                .frame(width: 44, height: 44)
                .accessibilityLabel("出力先")
            Spacer()
            modeButton(.queue, symbol: "list.bullet", label: "次に再生", palette: palette)
        }
        // 左右の操作の中心を端から約 82 pt に置く（仕様 4 章）。外側の 24 pt と合わせて 60 pt。
        .padding(.horizontal, 36)
    }

    /// 選択中は直径 38 pt の明るい円を地に敷き、記号を暗色へ反転させる（仕様 4 章）。
    /// 円も記号も配色から引くのは、白と黒の固定色だと帯の色が変わっても円だけ同じ明るさで残り、
    /// 画面の中でここだけ無彩色に浮くため。円は背景に 0.45 を足した色、記号は背景そのもの。
    /// 色だけで選択を示さない一方、当たり判定の 44 pt は外側の枠で保つ。
    func modeButton(
        _ target: ContentMode,
        symbol: String,
        label: LocalizedStringResource,
        palette: ArtworkPalette
    ) -> some View {
        let isSelected = mode == target
        return Button {
            switchMode(to: isSelected ? .artwork : target)
        } label: {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(
                    isSelected ? AnyShapeStyle(palette.selectedModeForeground) : AnyShapeStyle(.secondary)
                )
                .frame(width: 38, height: 38)
                .background {
                    if isSelected { Circle().fill(palette.selectedModeFill) }
                }
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("nowplaying.mode.\(target)")
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
