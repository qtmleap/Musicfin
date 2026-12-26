import SwiftUI

/// これから鳴る曲と再生方式。行は長押しで並べ替え、左へ払ってキューから外せる。
struct QueueView: View {
    private struct Row {
        let queueIndex: Int
        let entryID: UUID
        let track: MediaItem
    }

    @Environment(PlaybackEngine.self) private var player
    /// 横長では再生方式を左の操作列に置くため、本文へ重複させない。
    var showsPlaybackModes = true
    @State private var queueEditFeedback = 0

    private var rows: [Row] {
        player.upcoming.indices.compactMap { index in
            player.queueEntryID(at: index).map {
                Row(queueIndex: index, entryID: $0, track: player.queue[index])
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsPlaybackModes { modeRow }
            Text("次に再生")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                // 見出しの直下に罫線は引かず、縦の余白だけで区切る（仕様 5.2 章）。
                .padding(.top, showsPlaybackModes ? 20 : 0)
                .padding(.bottom, 8)
            if player.upcoming.isEmpty {
                ScrollView {
                    Text("次に再生する曲はありません")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                }
            } else {
                List {
                    // ID が同じ曲も別の再生位置として扱い、重複曲を飛ばさない。位置を ID にすると、
                    // 並べ替えや削除で行の中身だけが入れ替わり、動いた行を追えない。
                    ForEach(rows, id: \.entryID) { row in
                        Button {
                            player.play(at: row.queueIndex)
                        } label: {
                            HStack(spacing: 8) {
                                // 既定の 44 pt はホームのお気に入り 3 段組の値。キューの行は他の一覧と同じ 48 pt。
                                TrackRow(track: row.track, showsArtwork: true, artworkSize: 48)
                                Image(systemName: "line.3.horizontal")
                                    .font(.footnote)
                                    // `.tertiary` は暗いアートワークの地に沈み、掴めることが伝わらない。
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                        // 行の地はアートワーク由来の背景の上に黒い帯として残る。以前は地が黒一色で
                        // 見えていなかっただけで、`scrollContentBackground` では行の地まで消えない（仕様 1.2 章）。
                        .listRowBackground(Color.clear)
                        .accessibilityIdentifier("queue.upcoming.\(row.track.id)")
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                player.removeFromQueue(at: row.queueIndex)
                                queueEditFeedback += 1
                            } label: {
                                Label("削除", systemImage: "trash")
                            }
                            // アプリの tint を継ぐと、破壊的な操作の赤が消える。
                            .tint(.red)
                            .accessibilityLabel("キューから削除")
                        }
                    }
                    .onMove { offsets, destination in
                        player.moveUpcomingItems(fromOffsets: offsets, toOffset: destination)
                        queueEditFeedback += 1
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(.bottom, 20, for: .scrollContent)
                .mask { edgeFade }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // 見出しも行も、アートワーク状態の曲名と同じ左右 32 pt に載る（仕様 5 章）。外側の 24 pt との差。
        .padding(.horizontal, 8)
        .prefetchArtwork(Array(player.upcoming), size: 48)
        .sensoryFeedback(.selection, trigger: player.isShuffled)
        .sensoryFeedback(.selection, trigger: player.repeatMode)
        .sensoryFeedback(.impact(flexibility: .rigid), trigger: queueEditFeedback)
    }

    /// 行が見出しや操作帯の際で断ち切られないよう、上下を溶かす。
    /// 幅を行の余白（上 8 pt、下は末尾の 20 pt と合わせて 28 pt）までに留め、端で止まった行は薄めない。
    private var edgeFade: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: min(8, proxy.size.height * 0.03))
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: min(28, proxy.size.height * 0.08))
            }
        }
    }

    /// 再生方式は見出し脇の裸アイコンではなく、独立した淡いカプセルに入れる（仕様 5.2 章）。
    private var modeRow: some View {
        HStack(spacing: 12) {
            modeCapsule(
                symbol: "shuffle",
                isOn: player.isShuffled,
                identifier: "queue.shuffle",
                label: "シャッフル",
                value: player.isShuffled ? String(localized: "オン") : String(localized: "オフ"),
                action: { player.toggleShuffle() }
            )
            modeCapsule(
                symbol: player.repeatMode.systemImage,
                isOn: player.repeatMode != .off,
                identifier: "queue.repeat",
                label: "リピート",
                value: repeatDescription,
                action: { player.cycleRepeatMode() }
            )
        }
    }

    /// Apple 実機の実測どおり約 73×38 pt。オンだけアクセント色にし、地の濃さは変えない。
    private func modeCapsule(
        symbol: String,
        isOn: Bool,
        identifier: String,
        label: LocalizedStringResource,
        value: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body)
                .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .frame(width: 73, height: 38)
                .background(.quaternary, in: .capsule)
                // 見た目は 38 pt でも、当たり判定は 44 pt を確保する。
                .frame(height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // 「シャッフル」は下の画面にも同じ名前のボタンがあるので、UI テストは識別子で掴む。
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var repeatDescription: String {
        switch player.repeatMode {
        case .off: String(localized: "オフ")
        case .all: String(localized: "すべての曲")
        case .one: String(localized: "1 曲")
        }
    }
}

#Preview {
    QueueView()
        .environment(AuthStore())
        .environment(PlaybackEngine())
        .frame(height: 320)
        .padding()
}
