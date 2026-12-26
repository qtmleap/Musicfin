import SwiftUI

nonisolated enum RadioStationSeeds {
    /// 1 つの一覧だけで枠が埋まらないよう、各一覧から 1 件ずつ順に拾う。
    static func seeds(from sources: [[MediaItem]], limit: Int = 8) -> [MediaItem] {
        var seen = Set<String>()
        var result: [MediaItem] = []
        for index in 0..<(sources.map(\.count).max() ?? 0) {
            for items in sources where items.indices.contains(index) && result.count < limit {
                let item = items[index]
                // 曲とその収録アルバムは、並ぶと同じ画像の局が 2 つに見える。
                if seen.insert(item.albumId ?? item.id).inserted { result.append(item) }
            }
        }
        return result
    }
}

/// ラジオの先頭に置く局の切り替えと、選んでいる局の見出し。
struct RadioStationHeader: View {
    let seeds: [MediaItem]
    let activeSeed: MediaItem
    let canPlay: Bool
    let horizontalMargin: CGFloat
    let select: (MediaItem) -> Void
    let play: () -> Void

    @State private var playCount = 0

    private static let cardWidth: CGFloat = 148
    private static let cardArtwork: CGFloat = 132

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if seeds.count > 1 { switcher }
            hero
        }
        .padding(.vertical, 8)
        .sensoryFeedback(.selection, trigger: activeSeed.id)
        .sensoryFeedback(.impact(flexibility: .soft), trigger: playCount)
    }

    private var switcher: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(seeds) { seed in
                    stationCard(seed)
                }
            }
            .padding(.horizontal, horizontalMargin)
        }
        .scrollIndicators(.hidden)
    }

    private func stationCard(_ seed: MediaItem) -> some View {
        let isActive = seed.id == activeSeed.id
        return Button {
            select(seed)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                ArtworkView(item: seed, size: Self.cardArtwork, cornerRadius: 8)
                    .padding(.bottom, 4)
                Text("ミックス")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(seed.displayName)
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(width: Self.cardArtwork, alignment: .leading)
            .padding((Self.cardWidth - Self.cardArtwork) / 2)
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.tint, lineWidth: 2)
                    .opacity(isActive ? 1 : 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("radio.station.\(seed.id)")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ArtworkView(item: activeSeed, size: 80, cornerRadius: 8)
                    .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text("ステーション")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(activeSeed.displayName)
                        .font(.title3.bold())
                        .lineLimit(2)
                    Text("ライブラリから自動生成")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 16) {
                Button {
                    playCount += 1
                    play()
                } label: {
                    capsule("再生", systemImage: "play.fill")
                }
                .disabled(!canPlay)
                Button {
                    selectNext()
                } label: {
                    capsule("別のミックス", systemImage: "arrow.trianglehead.2.clockwise")
                }
                .disabled(seeds.count < 2)
            }
            .font(.body.weight(.semibold))
            // 行内に複数のボタンがあるので、行全体のタップにしない。
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
        }
        .padding(.horizontal, horizontalMargin)
    }

    private func capsule(_ title: LocalizedStringResource, systemImage: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
            Text(title)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(Color(.secondarySystemBackground), in: .capsule)
    }

    private func selectNext() {
        // 再読み込みで今の局が候補から外れても、先頭から選び直せる。
        let next = seeds.firstIndex { $0.id == activeSeed.id }.map { ($0 + 1) % seeds.count } ?? 0
        if seeds.indices.contains(next) { select(seeds[next]) }
    }
}
