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
        // 文字拡大や低い窓では曲情報が上へ広がるため、画像の下端との間に必ず 16 pt を残す。
        // 画像の一辺はその上の空きから決めてあるので、中心を上げても画像上端は表示領域内に収まる。
        let artworkCenterY = min(height * 0.357, titleTop - 16 - artworkSide / 2)

        return ScrollView {
            ZStack(alignment: .topLeading) {
                Color.clear
                    .overlay {
                        switch mode {
                        case .artwork:
                            EmptyView()
                        case .lyrics:
                            if let track = player.currentItem {
                                // 右列は最初から全高を使えるため、歌詞を送っても左列の操作を隠さない。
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
                    .frame(width: size.width - detailLeading - margin + 8, height: height - 116)
                    .position(x: (detailLeading + size.width - margin + 8) / 2, y: (height - 116) / 2 + 40)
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
                        favoriteButton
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

    var dismissalHeader: some View {
        Color.clear
            .frame(height: 44)
            .contentShape(.rect)
            .overlay(alignment: .top) { grabber }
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
            .accessibilityHidden(true)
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
