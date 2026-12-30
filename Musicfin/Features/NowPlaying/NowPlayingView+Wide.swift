import SwiftUI

extension NowPlayingView {
    /// 横長では操作列を 520 pt に保ち、本文に場所を譲ってもシーク以降の縦位置は動かさない。
    /// 子を差し替えず列全体の位置と画像の寸法だけを変えるため、切り替え中も操作と画像の identity が続く。
    func wideContent(palette: ArtworkPalette, size: CGSize) -> some View {
        let margin = max(32, size.width * 0.049)
        let columnWidth = min(536, (size.width - margin * 3) * 0.46)
        let columnLeading = mode == .artwork ? (size.width - columnWidth) / 2 : margin - 8
        let detailLeading = margin + columnWidth + 42
        // 横長の帯は iPhone の再配分から独立させ、参照で測った操作列の間隔を保つ。
        let seekHeight = max(minimumSeekHeight, 64.4)
        let volumeHeight: CGFloat = 54.6
        let controlsHeight = seekHeight + 80 + volumeHeight
        // 文字拡大時は外側を送れば全操作へ届き、通常時は 1366×1024 pt の参照位置を保つ。
        let height = max(size.height, minimumTitleHeight + controlsHeight + 420)
        let controlsTop = height - controlsHeight - 81
        let bigSide = min(columnWidth - 16, max(180, controlsTop - minimumTitleHeight - 80))
        let artworkSide = mode == .artwork && player.currentItem != nil ? bigSide : min(380, bigSide)
        let titleTop = controlsTop - minimumTitleHeight + 16
        // 画像は曲情報のすぐ上へ寄せる。窓の高さの比で置くと、縦に余った分が画像と曲名の間に空く。
        // 上端の閉じる帯（44 pt）には重ねない。
        let artworkCenterY = max(44 + artworkSide / 2, titleTop - 24 - artworkSide / 2)
        // 失敗の帯は上端中央に出て本文の列へ掛かるので、本文の上端だけを下げる。
        let detailInset = errorBannerInset

        return ScrollView {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .overlay { padDetail }
                    .frame(width: size.width - detailLeading - margin + 8, height: height - 116 - detailInset)
                    .position(
                        x: (detailLeading + size.width - margin + 8) / 2,
                        y: (height - 116 - detailInset) / 2 + 40 + detailInset
                    )
                    .allowsHitTesting(mode != .artwork)

                ZStack(alignment: .topLeading) {
                    artworkSlot(bigSide: bigSide, pausedScale: player.currentItem == nil ? 1 : min(1, 380 / bigSide))
                        .frame(width: artworkSide, height: artworkSide)
                        .position(x: columnWidth / 2, y: artworkCenterY)
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            songTitle(compact: false)
                            songArtist(compact: false)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        titleActionButtons
                    }
                    .padding(.horizontal, 8)
                    .frame(width: columnWidth, height: minimumTitleHeight)
                    .position(x: columnWidth / 2, y: controlsTop - minimumTitleHeight / 2 + 16)
                    VStack(spacing: 0) {
                        seekControls.frame(height: seekHeight)
                        wideTransport.frame(height: 80)
                        volumeRow.frame(height: volumeHeight, alignment: .bottom)
                    }
                    .frame(width: columnWidth, height: controlsHeight)
                    .position(x: columnWidth / 2, y: controlsTop + controlsHeight / 2)
                }
                .frame(width: columnWidth, height: height)
                .offset(x: columnLeading)
            }
            .frame(width: size.width, height: height)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .overlay(alignment: .bottom) { wideBottomControls(palette: palette) }
    }

    /// 縦長の iPad。横長の 2 列は入らず、iPhone の縦積みでは画像と操作の間が大きく空くので、
    /// 通常時は塊のまま中央へ、歌詞・キューでは見出しを上、操作を下へ寄せて本文に場所を譲る。
    /// `wideContent` と同じく子は差し替えず、位置と寸法だけを変えて画像と操作の identity を保つ。
    func padPortraitContent(palette: ArtworkPalette, size: CGSize) -> some View {
        let isArtwork = mode == .artwork
        let contentWidth = min(isArtwork ? 520 : 640, size.width - 96)
        let contentLeading = (size.width - contentWidth) / 2
        let seekHeight = max(minimumSeekHeight, 64.4)
        let volumeHeight: CGFloat = 54.6
        let controlsHeight = seekHeight + 80 + volumeHeight
        // 上は閉じる帯、下は出力先と歌詞・キューの行のぶん。
        let top: CGFloat = 44
        let bottom: CGFloat = 81
        let bigSide = min(520, size.width - 96, max(240, size.height - 460))
        let headerHeight = max(PlayerTopLayout.compactArtworkSide, minimumTitleHeight)
        let stackHeight = bigSide + 28 + minimumTitleHeight + 16 + controlsHeight
        // 文字拡大や低い窓では縮めて重ねず、外側を送って全操作へ届かせる。
        // 失敗の帯は見出しのすぐ下に出るので、歌詞・キューの本文はそのぶん下げる。
        let detailGap = 16 + errorBannerInset
        let height = max(
            size.height, top + stackHeight + bottom,
            top + headerHeight + detailGap + 240 + 16 + controlsHeight + bottom)

        let stackTop = top + (height - top - bottom - stackHeight) / 2
        let artworkSide = isArtwork ? bigSide : PlayerTopLayout.compactArtworkSide
        let artworkX = isArtwork ? size.width / 2 : contentLeading + 8 + artworkSide / 2
        let artworkY = isArtwork ? stackTop + bigSide / 2 : top + headerHeight / 2
        let titleLeading = isArtwork ? contentLeading + 8 : contentLeading + 8 + artworkSide + 12
        let titleTrailing = contentLeading + contentWidth - (isArtwork ? 8 : 0)
        let titleY = isArtwork ? stackTop + bigSide + 28 + minimumTitleHeight / 2 : artworkY
        let controlsTop = isArtwork ? stackTop + stackHeight - controlsHeight : height - bottom - controlsHeight
        let detailTop = top + headerHeight + detailGap
        let detailHeight = height - bottom - controlsHeight - 16 - detailTop

        return ScrollView {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .overlay { padDetail.transition(.opacity) }
                    .frame(width: min(640, size.width - 96), height: detailHeight)
                    .position(x: size.width / 2, y: detailTop + detailHeight / 2)
                    .allowsHitTesting(!isArtwork)
                artworkSlot(bigSide: bigSide)
                    .frame(width: artworkSide, height: artworkSide)
                    .position(x: artworkX, y: artworkY)
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: isArtwork ? 4 : 2) {
                        songTitle(compact: !isArtwork)
                        songArtist(compact: !isArtwork)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    titleActionButtons
                }
                .frame(width: titleTrailing - titleLeading, height: isArtwork ? minimumTitleHeight : headerHeight)
                .position(x: (titleLeading + titleTrailing) / 2, y: titleY)
                VStack(spacing: 0) {
                    seekControls.frame(height: seekHeight)
                    wideTransport.frame(height: 80)
                    volumeRow.frame(height: volumeHeight, alignment: .bottom)
                }
                .frame(width: contentWidth, height: controlsHeight)
                .position(x: size.width / 2, y: controlsTop + controlsHeight / 2)
            }
            .frame(width: size.width, height: height)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .overlay(alignment: .bottom) { wideBottomControls(palette: palette) }
    }

    /// 操作列が常に見えている iPad の本文。歌詞を送っても隠す帯が無いので、その通知は受け取らない。
    @ViewBuilder
    private var padDetail: some View {
        switch mode {
        case .artwork:
            EmptyView()
        case .lyrics:
            if let track = player.currentItem {
                LyricsView(
                    track: track, isSettled: !isTopTransitioning,
                    isSeeking: isScrubbing || pendingSeekTime != nil
                )
                .id(track.id)
            }
        case .queue:
            QueueView(showsPlaybackModes: false)
        }
    }

    var dismissalHeader: some View {
        Color.clear
            .frame(height: 44)
            .contentShape(.rect)
            .overlay(alignment: .top) { grabber }
            // cover には sheet のような外側が無く、グラバーだけでは閉じ方に気付けない。
            // 中央のグラバーと知らせの帯、右の本文を避けて左上へ置く。
            .overlay(alignment: .topLeading) { dismissButton.padding(.leading, 16) }
            // cover の上端だけに閉じる操作を持たせ、歌詞の縦送りやシークとは競合させない。
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onEnded { value in
                        if value.translation.height > 60,
                            value.translation.height > abs(value.translation.width)
                        {
                            close()
                        }
                    }
            )
    }

    /// iPad だけに出す閉じるボタン。Escape もここで受け、同じショートカットを二重に登録しない。
    private var dismissButton: some View {
        Button(action: close) {
            Image(systemName: "chevron.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.primary)
                .frame(width: 32, height: 32)
                .background(.quaternary, in: .circle)
                // 狭い窓では見出しの画像が上端から 32 pt に来る。円を当たり判定の上へ寄せて重ねない。
                .frame(width: 44, height: 44, alignment: .top)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("閉じる")
        .accessibilityIdentifier("nowplaying.close")
    }

    private var wideTransport: some View {
        HStack(spacing: 0) {
            Button {
                player.toggleShuffle()
            } label: {
                Image(systemName: "shuffle").frame(width: 44, height: 44)
            }
            .accessibilityLabel("シャッフル")
            .accessibilityAddTraits(player.isShuffled ? .isSelected : [])
            .foregroundStyle(player.isShuffled ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            transport
            Button {
                player.cycleRepeatMode()
            } label: {
                Image(systemName: player.repeatMode.systemImage).frame(width: 44, height: 44)
            }
            .accessibilityLabel("リピート")
            .accessibilityAddTraits(player.repeatMode != .off ? .isSelected : [])
            .foregroundStyle(player.repeatMode != .off ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(.plain)
        .disabled(player.currentItem == nil)
        .sensoryFeedback(.selection, trigger: player.isShuffled)
        .sensoryFeedback(.selection, trigger: player.repeatMode)
    }

    private func wideBottomControls(palette: ArtworkPalette) -> some View {
        HStack(spacing: 34) {
            AudioRouteView()
                .frame(width: 44, height: 44)
                .accessibilityLabel("出力先")
            Spacer()
            modeButton(.lyrics, symbol: "quote.bubble", label: "歌詞", palette: palette)
            modeButton(.queue, symbol: "list.bullet", label: "次に再生", palette: palette)
        }
        .padding(.leading, 56)
        .padding(.trailing, 50)
    }
}
