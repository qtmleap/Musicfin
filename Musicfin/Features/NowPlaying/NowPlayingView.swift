import AVKit
import MediaPlayer
import SwiftUI

/// フルプレイヤー。`.large` 固定の sheet で、アートワーク領域だけを歌詞・キューと切り替える。
struct NowPlayingView: View {
    /// アートワーク領域に出す内容。歌詞とキューは同時には出さない排他的 3 状態。
    private enum Stage {
        case artwork, lyrics, queue
    }

    @Environment(PlaybackEngine.self) private var player
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var stage: Stage = .artwork
    /// エンジンのキュー内の MediaItem までは書き戻せないので、お気に入りは表示用に控えを持つ。
    @State private var isFavorite = false
    /// シーク操作中はスライダーの値を再生位置と切り離し、指を離した瞬間にだけ seek する。
    @State private var isSeeking = false
    @State private var seekFraction = 0.0

    var body: some View {
        // 高さ配分は安全領域内の比率で決める(合計 100%)。低い画面や文字拡大では
        // 各領域が比例して縮み、アートワークは幅と残り高さの小さい方に収まる。
        GeometryReader { geometry in
            let height = geometry.size.height
            VStack(spacing: 0) {
                closeBar.frame(height: height * 0.07)
                stageArea(in: geometry).frame(height: height * 0.43)
                titleRow.frame(height: height * 0.12)
                seekBar.frame(height: height * 0.08)
                transportControls.frame(height: height * 0.13)
                volumeBar.frame(height: height * 0.08)
                bottomBar.frame(height: height * 0.09)
            }
        }
        .presentationDetents([.large])
        // iPad では中央の大きな sheet(幅 560pt 目安)、iPhone では通常の sheet に解決される。
        .presentationSizing(.form)
        .presentationDragIndicator(.hidden)
        .task(id: player.currentItem?.id) {
            isFavorite = player.currentItem?.isFavorite ?? false
        }
    }

    // MARK: - 閉じる

    private var closeBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("閉じる")
            Spacer()
        }
        .padding(.horizontal, 12)
    }

    // MARK: - アートワーク / 歌詞 / キュー

    @ViewBuilder
    private func stageArea(in geometry: GeometryProxy) -> some View {
        Group {
            switch stage {
            case .artwork:
                artworkStage(width: geometry.size.width, height: geometry.size.height * 0.43)
            case .lyrics:
                if let item = player.currentItem {
                    LyricsView(track: item)
                }
            case .queue:
                QueueView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .animation(.easeInOut(duration: 0.2), value: stage)
    }

    private func artworkStage(width: CGFloat, height: CGFloat) -> some View {
        // 正方形で、横幅(余白込み)を上限に領域へ収める。
        let side = min(width - 48, height)
        return ArtworkView(item: player.currentItem, size: side, cornerRadius: 12)
            .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
            // 再生中 100% / 停止中 90%。「視差効果を減らす」設定では動かさない。
            .scaleEffect(reduceMotion ? 1 : (player.isPlaying ? 1 : 0.9))
            .animation(.spring(duration: 0.35), value: player.isPlaying)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - タイトル行

    private var titleRow: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(player.currentItem?.displayName ?? "再生していません")
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                if let artist = player.currentItem?.displayArtist {
                    Text(artist)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            favoriteButton
        }
        .padding(.horizontal, 24)
    }

    private var favoriteButton: some View {
        Button {
            guard let item = player.currentItem else { return }
            // 表示は先にローカルで反映し、サーバー反映はストアの楽観更新に任せる。
            isFavorite.toggle()
            Task { await library.toggleFavorite(item) }
        } label: {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.title3)
                .foregroundStyle(isFavorite ? Color.accentColor : .secondary)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(player.currentItem == nil)
        .accessibilityLabel(isFavorite ? "お気に入りから削除" : "お気に入りに追加")
    }

    // MARK: - シーク

    /// スライダーと時間表示が参照する再生位置。シーク中はドラッグ位置を優先する。
    private var displayTime: TimeInterval {
        isSeeking ? seekFraction * player.duration : player.currentTime
    }

    private var seekBar: some View {
        VStack(spacing: 2) {
            Slider(
                value: Binding(
                    get: { isSeeking ? seekFraction : player.progress },
                    set: { seekFraction = $0 }
                ),
                in: 0...1
            ) { editing in
                if editing {
                    seekFraction = player.progress
                    isSeeking = true
                } else {
                    player.seek(to: seekFraction * player.duration)
                    isSeeking = false
                }
            }
            .disabled(player.currentItem == nil)

            HStack {
                Text(displayTime.timeLabel)
                Spacer()
                Text(max(player.duration - displayTime, 0).remainingLabel)
            }
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 24)
    }

    // MARK: - 再生操作

    private var transportControls: some View {
        HStack {
            Spacer()
            transportButton("backward.fill", size: 30, label: "前の曲") {
                player.playPrevious()
            }
            Spacer()
            Button {
                player.toggle()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 44))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 72, height: 72)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.isPlaying ? "一時停止" : "再生")
            Spacer()
            transportButton("forward.fill", size: 30, label: "次の曲") {
                player.playNext()
            }
            .disabled(!player.hasNext)
            Spacer()
        }
        .disabled(player.currentItem == nil)
        .padding(.horizontal, 24)
    }

    private func transportButton(
        _ systemImage: String, size: CGFloat, label: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size))
                .frame(width: 60, height: 60)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - 音量

    private var volumeBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
            SystemVolumeSlider()
                .frame(height: 34)
            Image(systemName: "speaker.wave.3.fill")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 24)
    }

    // MARK: - 歌詞・出力先・キュー

    private var bottomBar: some View {
        HStack {
            Spacer()
            stageToggle(.lyrics, systemImage: "quote.bubble", label: "歌詞")
            Spacer()
            AudioRoutePicker()
                .frame(width: 44, height: 44)
                .accessibilityLabel("出力先")
            Spacer()
            stageToggle(.queue, systemImage: "list.bullet", label: "キュー")
            Spacer()
        }
        .padding(.horizontal, 24)
    }

    private func stageToggle(_ target: Stage, systemImage: String, label: String) -> some View {
        Button {
            // 同じボタンをもう一度押すとアートワークへ戻る。
            stage = stage == target ? .artwork : target
        } label: {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(stage == target ? Color.accentColor : .secondary)
                .frame(width: 44, height: 44)
                .background {
                    if stage == target {
                        RoundedRectangle(cornerRadius: 10).fill(.quaternary)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: - UIKit ラッパー

/// システム音量のスライダー。エンジン側に音量の概念は持たせない。
private struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView { MPVolumeView() }
    func updateUIView(_ view: MPVolumeView, context: Context) {}
}

/// AirPlay の出力先ピッカー。
private struct AudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .secondaryLabel
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
