import SwiftUI

/// ミニプレイヤー。iOS 26 では `TabAccessoryMiniPlayerView` 越しに `tabViewBottomAccessory` へ置き、
/// `.expanded` / `.inline` で密度を変える（`docs/ui-spec.md` 3 章）。
/// ガラスの帯の上に塗りを重ねず、Apple Music と同じく裸のグリフだけを並べる。
struct MiniPlayerView: View {
    /// 自分の矩形（窓座標）が変わったときに知らせる。フルプレイヤーを「ここから展開する」方式が
    /// 出発・帰着に使う（仕様 4.1.1 章）。既定を空にしてあるのは、矩形を要らない呼び出し側のため。
    var onFrameChange: (CGRect) -> Void = { _ in }
    /// iPad の detail 上では tab accessory の配置値を使わず、参照どおり 2 段表示へ固定する。
    var forceExpanded = false
    /// iPad の detail が狭く、全操作を並べると曲名が読めなくなるか。`forceExpanded` のときだけ効く。
    var isCompactPad = false
    /// 帯がタブバーと同じ行へ畳まれているか。環境値は iOS 26 にしか無いので、ここでは読まずに受け取る。
    /// 旧 OS には畳む仕組みが無く、既定の「開いたまま」で使う。
    var isInline = false
    /// どの面を開くかまで指定する。歌詞とキューのボタンが同じ画面を開くだけにならないように。
    let onOpenPlayer: (NowPlayingView.DisplayMode) -> Void

    @Environment(PlaybackEngine.self) private var player
    /// 再生状態を合図にすると、上に重なったフルプレイヤーの操作でもここが震えるので、押した回数を数える。
    @State private var playPauseFeedback = 0

    var body: some View {
        if let track = player.currentItem {
            if forceExpanded, isCompactPad {
                padCompactPlayer(track)
            } else if forceExpanded {
                padExpandedPlayer(track)
            } else {
                standardPlayer(track)
            }
        }
    }

    private func standardPlayer(_ track: MediaItem) -> some View {
        HStack(spacing: 0) {
            trackButton(track)
            playPauseButton
            if !isInline { nextButton }
        }
        .padding(.leading, isInline ? 8 : 16)
        .padding(.trailing, isInline ? 8 : 14)
        .padding(.vertical, isInline ? 0 : 8)
        .simultaneousGesture(openGesture)
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
        } action: {
            onFrameChange($0)
        }
    }

    private func padExpandedPlayer(_ track: MediaItem) -> some View {
        // 帯は detail の幅で縮むので、当たり判定の 44 pt を保つぶん間隔は持たない。
        HStack(spacing: 0) {
            toggleButton(
                "shuffle", label: "シャッフル", value: onOff(player.isShuffled), isOn: player.isShuffled
            ) { player.toggleShuffle() }
            .accessibilityIdentifier("miniplayer.shuffle")
            glyphButton("backward.fill", label: "前の曲") { player.playPrevious() }
                .accessibilityIdentifier("miniplayer.previous")
            playPauseButton
            nextButton
            toggleButton(
                player.repeatMode.systemImage, label: "リピート", value: repeatValue,
                isOn: player.repeatMode != .off
            ) { player.cycleRepeatMode() }
            .accessibilityIdentifier("miniplayer.repeat")

            Spacer(minLength: 8)
            trackButton(track).frame(maxWidth: 260)
            Spacer(minLength: 8)

            MiniPlayerTrackMenu(track: track)
            glyphButton("quote.bubble", label: "歌詞") { onOpenPlayer(.lyrics) }
                .accessibilityIdentifier("miniplayer.lyrics")
            glyphButton("list.bullet", label: "キュー") { onOpenPlayer(.queue) }
                .accessibilityIdentifier("miniplayer.queue")
        }
        .foregroundStyle(Color.primary)
        .sensoryFeedback(.selection, trigger: player.isShuffled)
        .sensoryFeedback(.selection, trigger: player.repeatMode)
        .padding(.horizontal, 12)
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
        } action: {
            onFrameChange($0)
        }
    }

    /// iPad mini の縦向きなど。何の曲かが読めることを優先し、再生方式と前の曲はフルプレイヤーへ譲る。
    /// 「…」も置けないので、同じ操作は曲名の長押しから届くようにする。
    private func padCompactPlayer(_ track: MediaItem) -> some View {
        HStack(spacing: 0) {
            trackButton(track)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
                .contextMenu { TrackMenuItems(track: track) }
            Spacer(minLength: 8)
            playPauseButton
            nextButton
            glyphButton("quote.bubble", label: "歌詞") { onOpenPlayer(.lyrics) }
                .accessibilityIdentifier("miniplayer.lyrics")
            glyphButton("list.bullet", label: "キュー") { onOpenPlayer(.queue) }
                .accessibilityIdentifier("miniplayer.queue")
        }
        .foregroundStyle(Color.primary)
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
        } action: {
            onFrameChange($0)
        }
    }

    private func glyphButton(
        _ systemImage: String, label: LocalizedStringKey, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// 入っている切り替えは tint で示す。色だけに頼らないよう、読み上げには値と選択状態も渡す。
    private func toggleButton(
        _ systemImage: String, label: LocalizedStringKey, value: String, isOn: Bool,
        action: @escaping () -> Void
    ) -> some View {
        glyphButton(systemImage, label: label, action: action)
            .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary))
            .accessibilityValue(value)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func onOff(_ isOn: Bool) -> String {
        isOn ? String(localized: "オン") : String(localized: "オフ")
    }

    private var repeatValue: String {
        switch player.repeatMode {
        case .off: String(localized: "オフ")
        case .all: String(localized: "すべての曲")
        case .one: String(localized: "1 曲")
        }
    }

    private func trackButton(_ track: MediaItem) -> some View {
        Button {
            onOpenPlayer(.artwork)
        } label: {
            HStack(spacing: 8) {
                artwork(for: track)
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.displayName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.primary)
                    if !isInline {
                        Text(track.displayArtist ?? String(localized: "不明なアーティスト"))
                            .font(.subheadline)
                            // `.secondary` は地の上で薄れすぎるので、曲名と同じ色を基準に減光する。
                            .foregroundStyle(Color.primary.opacity(0.7))
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(track.displayName)、プレイヤーを開く")
        .accessibilityIdentifier("miniplayer.open")
    }

    private var nextButton: some View {
        Button {
            player.playNext()
        } label: {
            Image(systemName: "forward.fill")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.primary)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!player.hasNext)
        .accessibilityLabel("次の曲")
    }

    private var openGesture: some Gesture {
        DragGesture(minimumDistance: 24).onEnded { value in
            if value.translation.height < -30,
                abs(value.translation.height) > abs(value.translation.width) * 1.5
            {
                onOpenPlayer(.artwork)
            }
        }
    }

    private func artwork(for track: MediaItem) -> some View {
        // `.expanded` は Apple 実機の実測 30 pt（仕様 3 章）。`.inline` は参照画像が無いので据え置く。
        ArtworkView(item: track, size: isInline ? 28 : 30, cornerRadius: 6)
            .overlay {
                // バッファ中は画像の上に進行表示を重ね、行の高さを変えずに状態を伝える。
                if player.isBuffering {
                    ProgressView()
                        .controlSize(.small)
                        .padding(4)
                        .background(.regularMaterial, in: .circle)
                }
            }
    }

    private var playPauseButton: some View {
        Button {
            playPauseFeedback += 1
            player.toggle()
        } label: {
            // 塗り円は付けない（仕様 3 章）。記号の高さが約 18 pt になる字送りを選ぶ。
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: isInline ? 16 : 18, weight: .medium))
                .foregroundStyle(Color.primary)
                // 見た目は裸のグリフでも、当たり判定は 44pt を確保する。
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: playPauseFeedback)
        .accessibilityIdentifier("miniplayer.play-pause")
        .accessibilityLabel(player.isPlaying ? String(localized: "一時停止") : String(localized: "再生"))
    }
}

/// 今の曲への操作。iPad の帯だけが使うので、環境の依存ごとここへ分ける。
private struct MiniPlayerTrackMenu: View {
    let track: MediaItem

    var body: some View {
        Menu {
            TrackMenuItems(track: track)
        } label: {
            Image(systemName: "ellipsis")
                .foregroundStyle(Color.primary)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel("曲の操作")
        .accessibilityIdentifier("miniplayer.more")
    }
}

/// `tabViewBottomAccessory` の配置値を読むためだけの包み。
/// `@Environment` の宣言は実行時に分岐できないので、iOS 26 専用の型へ隔離する。
@available(iOS 26, *)
struct TabAccessoryMiniPlayerView: View {
    var onFrameChange: (CGRect) -> Void = { _ in }
    /// 帯の外の明暗。ガラスは裏の明るさで中身の明暗を切り替えることがあり、
    /// ライトの画面で白い文字が白い帯に載っていた。
    let appColorScheme: ColorScheme
    let onOpenPlayer: (NowPlayingView.DisplayMode) -> Void

    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        MiniPlayerView(
            onFrameChange: onFrameChange, isInline: placement == .inline, onOpenPlayer: onOpenPlayer
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // ガラスだけでは裏のアートワーク次第で文字が沈むので、画面の地の色を透かして敷き、
        // 文字との明暗差を裏の色に依らず保つ。
        .background(Color(.systemBackground).opacity(0.72), in: .capsule)
        .environment(\.colorScheme, appColorScheme)
    }
}

#Preview {
    Group {
        if #available(iOS 26, *) {
            Color.clear
                .tabViewBottomAccessory {
                    TabAccessoryMiniPlayerView(appColorScheme: .light) { _ in }
                }
        } else {
            MiniPlayerView { _ in }
                .legacyGlass(.regularMaterial, in: .capsule)
                .padding(.horizontal, 12)
        }
    }
    .environment(AuthStore())
    .environment(LibraryStore())
    .environment(PlaybackEngine())
}
