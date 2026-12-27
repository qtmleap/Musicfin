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
                    Text(displayTitle)
                        .font(.largeTitle.bold())
                        // 長い題名は切らずに折り返し、列を縦に伸ばす。
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier(isPlaylist ? "playlist.detail" : "album.detail")
                    if !isPlaylist, let artist = detail.albumArtist ?? detail.displayArtist {
                        // 移り先の無い名前を操作色にすると、押せるように見えてしまう。
                        let isLink = library.artistTarget(for: detail) != nil
                        artistName(artist)
                            .font(.title2)
                            .foregroundStyle(isLink ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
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
            .frame(minHeight: 300)
        }
        .padding(.horizontal, 34.5)
        .padding(.top, 4)
        .padding(.bottom, 50)
    }

    private var widePlaybackButtons: some View {
        HStack(spacing: 16) {
            Button {
                startPlayback(shuffled: false)
            } label: {
                Label("再生", systemImage: "play.fill")
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color(.secondarySystemFill), in: .capsule)
            }
            .accessibilityIdentifier("album.play")
            Button {
                startPlayback(shuffled: true)
            } label: {
                Label("シャッフル", systemImage: "shuffle")
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color(.secondarySystemFill), in: .capsule)
            }
            // 再生側と同じく識別子を持たせ、UI テストから 2 つのカプセルを対で掴めるようにする。
            .accessibilityIdentifier("album.shuffle")
            downloadButton(foreground: .accentColor, fill: Color(.secondarySystemFill))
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
                Text(displayTitle)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    // 撮影テストが詳細へ着いたことを、一覧にも在る再生ボタンではなくここで判定する。
                    .accessibilityIdentifier(isPlaylist ? "playlist.detail" : "album.detail")

                // プレイリストの所有者を表すフィールドがモデルに無いので、作品側の
                // アーティストで代用せずに行ごと省く。ジャンル・年・曲数の行も Apple 参照に無い（仕様 8 章）。
                if !isPlaylist {
                    if let artist = detail.albumArtist ?? detail.displayArtist {
                        // アーティスト名はアクセント色にしない（仕様 1.1 章）。曲名と同じ前景色の 20 pt。
                        artistName(artist)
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

    /// 移り先が分かるときだけ押せるようにする。押せない名前に「›」を付けない。
    /// ヘッダーは `List` の行なので、`NavigationLink` にすると行全体が入口になる。同じ値を経路へ積む。
    @ViewBuilder
    private func artistName(_ name: String) -> some View {
        if let target = library.artistTarget(for: detail) {
            Button {
                appNavigate(target)
            } label: {
                HStack(spacing: 4) {
                    Text(name)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .opacity(0.6)
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("アーティストを表示")
            .accessibilityIdentifier("album.artist")
        } else {
            Text(name)
        }
    }

    private func startPlayback(shuffled: Bool) {
        playFeedback += 1
        player.play(items: tracks, shuffled: shuffled)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let genre = detail.genres?.first { parts.append(genre) }
        if let year = detail.productionYear { parts.append("\(year)") }
        return parts.joined(separator: " · ")
    }

    /// 収まらないときはカプセルを上、円を下に分ける（仕様 7.1 章）。文字を切るより行を増やす。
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
                downloadButton(foreground: palette.foreground, fill: palette.circleFill)
            }

            VStack(spacing: Self.buttonSpacing) {
                // 上の行のカプセルだけは左右 16 pt の内側いっぱいまで使ってよい（仕様 7.1 章）。
                playButton(fillsWidth: true, palette: palette)
                // 円は 48 pt のまま。記号だけのボタンは文字量が増えないので拡大する理由がない（仕様 7.1 章）。
                HStack(spacing: Self.buttonSpacing) {
                    shuffleButton(palette: palette)
                    downloadButton(foreground: palette.foreground, fill: palette.circleFill)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(tracks.isEmpty)
        .frame(maxWidth: .infinity)
        // 1 行が収まらない幅でも左右 16 pt は空ける（仕様 7 章）。
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private func downloadButton(foreground: Color, fill: Color) -> some View {
        DownloadStatusButton(
            target: .container(detail, tracks: tracks), diameter: Self.circleSize, symbolSize: Self.symbolSize,
            foreground: foreground, fill: fill
        )
        .disabled(tracks.isEmpty)
        .accessibilityIdentifier("album.download")
    }

    private func shuffleButton(palette: ArtworkPalette) -> some View {
        Button {
            startPlayback(shuffled: true)
        } label: {
            Image(systemName: "shuffle")
                .font(.system(size: Self.symbolSize))
                .foregroundStyle(palette.foreground)
                .frame(width: Self.circleSize, height: Self.circleSize)
                .background(palette.circleFill, in: .circle)
        }
        .accessibilityLabel("シャッフル")
    }

    /// `fillsWidth` は 2 行に分けたときの上の行。1 行に収まる間は 160 pt の基準を保つ。
    /// 2 行に分けたら最小幅は外す。160 pt は通常文字サイズの基準（仕様 7 章）であって確保すべき下限ではなく、
    /// 拡大した `playWidth` を下限のまま残すと、行を分けても左右 16 pt の外へはみ出す。
    private func playButton(fillsWidth: Bool, palette: ArtworkPalette) -> some View {
        Button {
            startPlayback(shuffled: false)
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
}
