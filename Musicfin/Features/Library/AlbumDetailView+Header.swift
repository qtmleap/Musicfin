import SwiftUI
import UIKit

// MARK: - ヘッダー

extension AlbumDetailView {
    /// 再生操作行の円と、ボタン同士の間隔（仕様 7 章）。2 行に分かれても同じ値を使う。
    private static let circleSize: CGFloat = 48
    private static let buttonSpacing: CGFloat = 14
    /// 円の中の記号の寸法。**標準文字サイズのときの本文**と同じ大きさに固定する。
    /// 円を 48 pt で止めた以上、中の記号も止めるのが対であって、地だけ止めて記号を文字サイズへ
    /// 追従させると記号が円からはみ出し、地の外側に描かれる（仕様 7.1 章）。
    /// 48 pt の円は標準文字サイズを基準に決めた寸法なので、記号の基準も同じところから引く。
    /// 数値を直に書かないのは、本文の寸法が変わったときに円と記号で基準がずれないようにするため。
    private static let symbolSize = UIFont.preferredFont(
        forTextStyle: .body,
        compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)
    ).pointSize

    @ViewBuilder
    func header(palette: ArtworkPalette, usesWideLayout: Bool) -> some View {
        if usesWideLayout {
            wideHeader
        } else {
            compactHeader(palette: palette)
        }
    }

    private var wideHeader: some View {
        HStack(alignment: .center, spacing: 34) {
            ArtworkView(item: album, size: 300, cornerRadius: 8)
            VStack(alignment: .leading, spacing: 0) {
                Spacer()
                VStack(alignment: .leading, spacing: 6) {
                    Text(album.displayName)
                        .font(.largeTitle.bold())
                        .accessibilityIdentifier(isPlaylist ? "playlist.detail" : "album.detail")
                    if !isPlaylist, let artist = album.albumArtist ?? album.displayArtist {
                        Text(artist)
                            .font(.title2)
                            .foregroundStyle(.tint)
                    }
                    if !isPlaylist, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                widePlaybackButtons
            }
            .frame(height: 300)
        }
        .padding(.horizontal, 34.5)
        .padding(.top, 4)
        .padding(.bottom, 50)
    }

    private var widePlaybackButtons: some View {
        HStack(spacing: 16) {
            Button {
                player.play(items: tracks)
            } label: {
                Label("再生", systemImage: "play.fill")
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(.white.opacity(0.14), in: .capsule)
            }
            .accessibilityIdentifier("album.play")
            Button {
                player.play(items: tracks, shuffled: true)
            } label: {
                Label("シャッフル", systemImage: "shuffle")
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(.white.opacity(0.14), in: .capsule)
            }
            // 再生側と同じく識別子を持たせ、UI テストから 2 つのカプセルを対で掴めるようにする。
            .accessibilityIdentifier("album.shuffle")
        }
        .font(.headline)
        .foregroundStyle(.tint)
        .buttonStyle(.plain)
        .disabled(tracks.isEmpty)
    }

    private func compactHeader(palette: ArtworkPalette) -> some View {
        VStack(spacing: 14) {
            // 画像下端から題名の見えるグリフ上端までが Apple 実機の 27 pt。
            // 指定 27 pt では実測 31.3 pt になり、行送りの余白 4.3 pt だけ広い分を引く。
            ArtworkView(item: album, size: 257, cornerRadius: 8)
                .padding(.bottom, 9)

            VStack(spacing: 4) {
                Text(album.displayName)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    // 撮影テストが詳細へ着いたことを、一覧にも在る再生ボタンではなくここで判定する。
                    .accessibilityIdentifier(isPlaylist ? "playlist.detail" : "album.detail")

                // プレイリストの所有者を表すフィールドがモデルに無いので、作品側の
                // アーティストで代用せずに行ごと省く。ジャンル・年・曲数の行も Apple 参照に無い（仕様 8 章）。
                if !isPlaylist {
                    if let artist = album.albumArtist ?? album.displayArtist {
                        // アーティスト名はアクセント色にしない（仕様 1.1 章）。曲名と同じ前景色の 20 pt。
                        Text(artist)
                            .font(.title3)
                            .foregroundStyle(palette.foreground)
                    }

                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(palette.foreground)
                            .textCase(.uppercase)
                    }
                }
            }
            .padding(.horizontal, isPlaylist ? 20 : 24)

            playbackButtons(palette: palette)
        }
        .frame(maxWidth: .infinity)
        // ナビゲーション操作面の可視下端から画像上端までを 24 pt にする（仕様 7 章・8 章）。
        // 行の余白を `listRowInsets(EdgeInsets())` で殺してあるので、ここが唯一の調整点。
        // アルバムもプレイリストも同じヘッダーを通るため、分岐させずに両方が揃う。
        .padding(.top, 14)
        // 再生ボタン下端から最初の区切り線まで 24 pt（Apple 実機の実測）。
        .padding(.bottom, 24)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let genre = album.genres?.first { parts.append(genre) }
        if let year = album.productionYear { parts.append("\(year)") }
        return parts.joined(separator: " · ")
    }

    /// 収まらないときはカプセルを上、円 2 つを下に分ける（仕様 7.1 章）。文字を切るより行を増やす。
    /// Apple 実機の文字拡大時の画像が無いので、この形は実測ではなく仕様 7.1 章からの決定。
    /// 判定は `ViewThatFits` に任せる。合計幅を自分で足すと、円やカプセルの寸法を変えたとき
    /// 判定側だけ古い値のまま残って黙ってずれる。文字サイズの段階で切り替えないのは、
    /// 訳語が長いだけで収まらない場合も同じ判定で拾うため。
    private func playbackButtons(palette: ArtworkPalette) -> some View {
        ViewThatFits(in: .horizontal) {
            // 48 + 14 + 160 + 14 + 48 = 284 pt。残り幅いっぱいには伸ばさず、親の中央に置く（仕様 7 章）。
            HStack(spacing: Self.buttonSpacing) {
                shuffleButton(palette: palette)
                playButton(fillsWidth: false, palette: palette)
                downloadButton(palette: palette)
            }

            VStack(spacing: Self.buttonSpacing) {
                // 上の行のカプセルだけは左右 16 pt の内側いっぱいまで使ってよい（仕様 7.1 章）。
                playButton(fillsWidth: true, palette: palette)
                // 円は 48 pt のまま。記号だけのボタンは文字量が増えないので拡大する理由がない（仕様 7.1 章）。
                HStack(spacing: Self.buttonSpacing) {
                    shuffleButton(palette: palette)
                    downloadButton(palette: palette)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(tracks.isEmpty)
        .frame(maxWidth: .infinity)
        // 284 pt の行が収まらない幅でも左右 16 pt は空ける（仕様 7 章）。
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private func shuffleButton(palette: ArtworkPalette) -> some View {
        Button {
            player.play(items: tracks, shuffled: true)
        } label: {
            Image(systemName: "shuffle")
                .font(.system(size: Self.symbolSize))
                .foregroundStyle(palette.foreground)
                .frame(width: Self.circleSize, height: Self.circleSize)
                .background(palette.circleFill, in: .circle)
        }
        // 押せるボタンなのに無効用の様式を当てるのは、**曲が 0 件のとき左右の円が食い違う**ため。
        // `.disabled(tracks.isEmpty)` は 3 ボタンをまとめて無効にするが、右の円はこの様式で
        // 減光されないので、左だけが薄くなって「左右の円の地は同じ色」（仕様 7 章）が壊れる。
        // 代償として `.plain` 由来の押下時の反応を失う。承知のうえで左右をそろえる側を採る。
        .buttonStyle(UndimmedButtonStyle())
        .accessibilityLabel("シャッフル")
    }

    /// `fillsWidth` は 2 行に分けたときの上の行。1 行に収まる間は 160 pt の基準を保つ。
    /// 2 行に分けたら最小幅は外す。160 pt は通常文字サイズの基準（仕様 7 章）であって確保すべき下限ではなく、
    /// 拡大した `playWidth` を下限のまま残すと、行を分けても左右 16 pt の外へはみ出す。
    private func playButton(fillsWidth: Bool, palette: ArtworkPalette) -> some View {
        Button {
            player.play(items: tracks)
        } label: {
            // `Label` を 160 pt の枠に置くと記号と文字が離れるので、実機どおり 6 pt で並べ直す。
            HStack(spacing: 6) {
                Image(systemName: "play.fill")
                Text("再生")
            }
            .font(.headline)
            .foregroundStyle(palette.background)
            // 160×48 pt は通常サイズの基準（仕様 7 章）。文字拡大や長い訳語では切らずに広げる。
            .padding(.horizontal, 20)
            .frame(
                minWidth: fillsWidth ? nil : playWidth,
                maxWidth: fillsWidth ? .infinity : nil,
                minHeight: playHeight
            )
            // 地が前景色・文字が背景色の反転（仕様 7 章の表）。背景が明るければ黒地に明るい文字になる。
            .background(palette.foreground, in: .capsule)
        }
        .accessibilityIdentifier("album.play")
    }

    private func downloadButton(palette: ArtworkPalette) -> some View {
        Button {
        } label: {
            Image(systemName: "arrow.down")
                // 字形が細いので今は溢れないが、症状の有無ではなく円との対で決める（仕様 7.1 章）。
                // 片方だけ固定すると、同じ円に入る 2 つの記号が文字サイズで食い違う。
                .font(.system(size: Self.symbolSize))
                // 記号を薄くするのは Musicfin にダウンロードが無いことを形で示す決め。
                // Apple 実機は左の円と同じ濃さなので、実機に合わせた値ではない（仕様 7 章）。
                .foregroundStyle(palette.disabledForeground)
                .frame(width: Self.circleSize, height: Self.circleSize)
                .background(palette.circleFill, in: .circle)
        }
        // 押せないことと読み上げの「淡色表示」は `.disabled` に任せ、描画の減光だけ外す。
        .buttonStyle(UndimmedButtonStyle())
        .disabled(true)
        .accessibilityLabel("ダウンロード（未対応）")
    }
}

/// 無効なボタンの見た目を様式に任せないための器。`makeBody` が `isEnabled` を読まないので減光が入らない。
/// 既定の様式は無効なボタン全体を約 53% で描き、記号に指定した 40% の上へもう一段重なる。
/// 薄さの度合いは「ダウンロードが無いことを形で示す」こちら側の決めなので、
/// 二重に掛かった結果ではなく指定した値がそのまま出る必要がある（仕様 7 章）。
private struct UndimmedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}
