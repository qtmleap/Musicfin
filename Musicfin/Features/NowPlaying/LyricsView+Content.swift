import SwiftUI

extension LyricsView {
    func lyricsContent(active: Int?, viewportHeight: CGFloat, at time: TimeInterval) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // 操作帯の伸縮中に遅延配置の見積もりが変わると、位置補正が指の送りを押し戻す。
            // 全行の高さを先に確定し、同じ接触のまま本文を送れるようにする。
            VStack(alignment: .leading, spacing: lyricSpacing) {
                // 時刻の無い歌詞では現在行が決まらない。全行を強調して「どれも現在行」に見せるより、
                // 追従できない歌詞だと先に断る（仕様 5.2 章）。時刻は作らない。
                if !isSynced {
                    Text("この歌詞には時間情報がありません。再生に合わせた自動追従は行いません。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom, 8)
                }
                if isSynced, active == nil {
                    introIndicator.id(Self.introID)
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    Group {
                        if let start = line.startSeconds {
                            Button {
                                // 行タップは「ここへ飛ぶ」意思表示なので、追従を切ったままにしない。
                                // タップでも指は触れるので `.tracking` で `isFollowing` が落ちており、
                                // ここで戻さないと、画面外の飛び先は手動閲覧の保護に阻まれて位置が合わなくなる。
                                cancelRoll()
                                directAlignmentUntil = Date.now.timeIntervalSinceReferenceDate + 0.5
                                isFollowing = true
                                player.seek(to: start)
                            } label: {
                                lineText(line, index: index, activeIndex: active)
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("この行の再生位置へ移動")
                            .accessibilityAddTraits(index == active ? .isSelected : [])
                        } else {
                            // 時刻が無ければ飛び先も無いので、押せる行にしない（仕様 5.2 章）。
                            lineText(line, index: index, activeIndex: active)
                        }
                    }
                    .offset(y: CGFloat(scrollLag?.compensation(for: index, at: time, reduceMotion: reduceMotion) ?? 0))
                    .id(index)
                    .accessibilityIdentifier("lyrics.line.\(index)")
                }
            }
            .scrollTargetLayout()
            // 先頭行にも同じ 0.15 の位置を渡せるだけのスクロール可能な余白を作る。
            // 外側へ padding すると本文の見える上端まで下がるので、内容側だけを延ばす。
            .padding(.top, max(0, viewportHeight - bottomExtension) * Self.activeLineTopRatio)
            // 下の 24 pt は最終行が操作帯へ貼り付かないための余白なので残す。
            .padding(.bottom, 24)
            // 同じ画面の小アートワークや曲名と同じ左右 32 pt に載せる（仕様 5 章）。外側の 24 pt との差。
            .padding(.horizontal, 8)
        }
    }

    /// 壁時計だけの繰り返しでは停止やシークとずれるため、前奏は曲の時計に同期させる。
    private var introIndicator: some View {
        LyricsPreludeIndicator(
            position: player.currentTime,
            lyricStart: lines.compactMap(\.startSeconds).min() ?? 0,
            isAdvancing: player.isPlaying && !player.isBuffering,
            lyricSize: lyricSize)
    }

    /// 全行で同じ大きさ・同じウェイトにする。現在行だけ大きくすると行高が変わり、
    /// 追従のたびに前後の行が動いて読む位置を見失う（ファイル冒頭の方針・仕様 5.2 章）。
    /// 濃淡は `.primary` / `.secondary` のまま。**濃さの係数は測れていないので足さない**が、
    /// ぼかしだけは参照録画から逆算できたので入れてある（仕様 5.2 章）。
    /// 段内に `lineSpacing` を足さないのも同じ理由で、項目間隔だけで間を作る。
    private func lineText(_ line: LyricLine, index: Int, activeIndex: Int?) -> some View {
        let active = index == activeIndex
        return Text(line.text.isEmpty ? " " : line.text)
            .font(.system(size: lyricSize, weight: .bold))
            .foregroundStyle(active ? .primary : .secondary)
            // ぼかすのは**文字だけ**。`.frame` と `.contentShape` より前に掛けることで、
            // 押せる範囲と読み上げの範囲はぼかしても動かない。
            .blur(radius: blurRadius(index: index, activeIndex: activeIndex))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            // 44 pt はタップ領域の下限。文字が大きくなれば行の高さはそちらに従って伸びる。
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
    }

    /// ぼかすのは**自動で追い掛けている間の、現在行以外だけ**（仕様 5.2 章）。
    /// 手で送っている間に外すのは、そのとき読みたいのは現在行ではなく指が止めた場所だから。
    /// 前奏中は丸を現在の位置として示し、これから歌う行を同じぼかしで後ろへ退かせる。
    private func blurRadius(index: Int, activeIndex: Int?) -> CGFloat {
        lyricBlur
            * LyricsFollowPolicy.blurMultiplier(
                index: index, activeIndex: activeIndex, isSynced: isSynced, isFollowing: isFollowing,
                reduceTransparency: reduceTransparency)
    }
}
