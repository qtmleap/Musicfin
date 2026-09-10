import SwiftUI

/// タブバー直上のミニプレイヤー。タブバーの状態に応じて `.expanded` / `.inline` を出し分ける。
struct MiniPlayerView: View {
    /// フルプレイヤーを開く。sheet の提示状態は RootView が持つ。
    var openNowPlaying: () -> Void

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(PlaybackEngine.self) private var player

    var body: some View {
        Group {
            if placement == .inline {
                inlineBody
            } else {
                expandedBody
            }
        }
        .contentShape(.rect)
        // 上方向のスワイプだけをフルプレイヤーの導線にする。
        // 横方向はシステムのタブ操作に譲るため、縦が卓越したときのみ反応させる。
        .gesture(
            DragGesture(minimumDistance: 20)
                .onEnded { value in
                    guard value.translation.height < -30,
                        abs(value.translation.height) > abs(value.translation.width)
                    else { return }
                    openNowPlaying()
                }
        )
    }

    // MARK: - 状態別レイアウト

    private var expandedBody: some View {
        HStack(spacing: 8) {
            infoButton(artworkSize: 40, showsArtist: true)
            playPauseButton
            nextButton
        }
        .padding(.horizontal, 12)
    }

    private var inlineBody: some View {
        HStack(spacing: 8) {
            infoButton(artworkSize: 28, showsArtist: false)
            playPauseButton
        }
        .padding(.horizontal, 12)
    }

    // MARK: - 部品

    /// 画像と曲名のまとまり。タップでフルプレイヤーを開く。
    private func infoButton(artworkSize: CGFloat, showsArtist: Bool) -> some View {
        Button(action: openNowPlaying) {
            HStack(spacing: 10) {
                artwork(size: artworkSize)

                VStack(alignment: .leading, spacing: 1) {
                    Text(player.currentItem?.displayName ?? "")
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)

                    if showsArtist, let artist = player.currentItem?.displayArtist {
                        Text(artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func artwork(size: CGFloat) -> some View {
        ArtworkView(item: player.currentItem, size: size, cornerRadius: 6)
            .overlay {
                // バッファ待ちは画像上に重ねて知らせる(専用の行は増やさない)。
                if player.isBuffering {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.35))
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white)
                    }
                }
            }
    }

    private var playPauseButton: some View {
        Button {
            player.toggle()
        } label: {
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                .font(.title3)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(player.isPlaying ? "一時停止" : "再生")
    }

    private var nextButton: some View {
        Button {
            player.playNext()
        } label: {
            Image(systemName: "forward.fill")
                .font(.title3)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("次の曲")
    }
}
