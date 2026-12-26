import SwiftUI

/// Top Picks の 1 枚。なぜ出ているかを偽らないよう、拾った元を持つ。
nonisolated struct HomeTopPick: Identifiable, Equatable, Sendable {
    nonisolated enum Reason: Equatable, Sendable {
        case recentlyPlayed, frequentlyPlayed, recentlyAdded

        var label: LocalizedStringResource {
            switch self {
            case .recentlyPlayed: "最近再生"
            case .frequentlyPlayed: "よく聴く"
            case .recentlyAdded: "最近追加"
            }
        }
    }

    let album: MediaItem
    let reason: Reason

    var id: String { album.id }
}

nonisolated enum HomeTopPicksBuilder {
    /// 1 つの一覧だけで枠が埋まらないよう、3 つの元から 1 枚ずつ順に拾う。
    /// 同じ作品は最初に拾った理由を残す。
    static func picks(
        recentlyPlayed: [MediaItem], frequentlyPlayed: [MediaItem], recentlyAdded: [MediaItem], limit: Int = 12
    ) -> [HomeTopPick] {
        let sources: [(HomeTopPick.Reason, [MediaItem])] = [
            (.recentlyPlayed, recentlyPlayed), (.frequentlyPlayed, frequentlyPlayed), (.recentlyAdded, recentlyAdded),
        ]
        var seen = Set<String>()
        var result: [HomeTopPick] = []
        for index in 0..<(sources.map(\.1.count).max() ?? 0) {
            for (reason, albums) in sources where albums.indices.contains(index) && result.count < limit {
                let album = albums[index]
                if seen.insert(album.id).inserted { result.append(HomeTopPick(album: album, reason: reason)) }
            }
        }
        return result
    }
}

/// 色付きカードの小さな文字を WCAG AA（4.5:1）で読めるようにする下敷き。New の注目カードと共有する。
enum TintedCardScrim {
    static let fadeHeight: CGFloat = 32
    static let secondaryOpacity = 0.9

    /// 明るい地は文字が黒になる。そこへ黒を重ねると対比が落ちるので、白い文字のときだけ敷く。
    static func color(for palette: ArtworkPalette) -> Color {
        palette.prefersDarkForeground ? .clear : .black.opacity(0.32)
    }
}

/// Top Picks の 1 枚は裸のアートワークではなく、内余白 16 pt の板にアートワークと文字を収めたカード
/// （Apple 実機の実測、仕様 2 章）。
private struct TopPickMetrics {
    static let inset: CGFloat = 16
    static let cornerRadius: CGFloat = 16

    let width: CGFloat
    let height: CGFloat
    let spacing: CGFloat

    var artwork: CGFloat { width - Self.inset * 2 }

    init(isPad: Bool) {
        width = isPad ? 234 : 240.5
        // 実測の板の高さに、作品名の 2 行目が入るぶんを足す。
        height = isPad ? 333.5 : 342.5
        spacing = isPad ? 20 : 12
    }
}

struct HomeTopPicksSection: View {
    let picks: [HomeTopPick]
    let hasFavorites: Bool
    let horizontalMargin: CGFloat

    private var metrics: TopPickMetrics { TopPickMetrics(isPad: UIDevice.current.userInterfaceIdiom == .pad) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Top Picks for You")
                .font(.title2.weight(.semibold))
                .padding(.horizontal, horizontalMargin)
                .accessibilityAddTraits(.isHeader)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: metrics.spacing) {
                    ForEach(picks) { pick in
                        NavigationLink(
                            value: AppNavigationTarget.album(
                                id: pick.album.id, name: pick.album.name, artist: pick.album.displayArtist)
                        ) {
                            EditorialTopPickCard(pick: pick, metrics: metrics)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("home.top-pick.\(pick.album.id)")
                        .contentShape(.contextMenuPreview, .rect(cornerRadius: TopPickMetrics.cornerRadius))
                        .contextMenu { AlbumContextMenuItems(album: pick.album) }
                    }

                    NavigationLink(value: LibraryRoute.favorites) {
                        FavoriteSongsTopPickCard(hasFavorites: hasFavorites, metrics: metrics)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.top-pick.favorites")
                }
                .padding(.horizontal, horizontalMargin)
            }
            .scrollIndicators(.hidden)
        }
    }
}

private struct EditorialTopPickCard: View {
    let pick: HomeTopPick
    let metrics: TopPickMetrics

    private var artist: String? { pick.album.displayArtist ?? pick.album.albumArtist }

    var body: some View {
        ArtworkBackdrop(item: pick.album, band: .detail, artworkSize: metrics.artwork) { palette in
            TopPickCardLayout(metrics: metrics) {
                ArtworkView(item: pick.album, size: metrics.artwork, cornerRadius: 10)
                Text(pick.reason.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.foreground.opacity(TintedCardScrim.secondaryOpacity))
                    .lineLimit(1)
                    .padding(.top, 8)
                Text(pick.album.displayName)
                    .font(.headline)
                    .foregroundStyle(palette.foreground)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .padding(.top, 2)
                if let artist {
                    Text(artist)
                        .font(.subheadline)
                        .foregroundStyle(palette.foreground.opacity(TintedCardScrim.secondaryOpacity))
                        .lineLimit(1)
                        .padding(.top, 1)
                }
            }
            .background { textScrim(palette) }
        }
        .clipShape(.rect(cornerRadius: TopPickMetrics.cornerRadius, style: .continuous))
        .contentShape(.rect)
    }

    /// 文字の側だけを沈める。溶け際は画像の高さに置き（中央は隠れ、左右の余白に出る）、
    /// 文字の拡大で板が伸びても下端まで同じ濃さにする。
    private func textScrim(_ palette: ArtworkPalette) -> some View {
        let color = TintedCardScrim.color(for: palette)
        return VStack(spacing: 0) {
            Color.clear
                .frame(height: TopPickMetrics.inset + metrics.artwork - TintedCardScrim.fadeHeight)
            LinearGradient(colors: [.clear, color], startPoint: .top, endPoint: .bottom)
                .frame(height: TintedCardScrim.fadeHeight)
            color
        }
    }
}

private struct FavoriteSongsTopPickCard: View {
    let hasFavorites: Bool
    let metrics: TopPickMetrics

    private static let tileTop = Color(red: 250 / 255, green: 46 / 255, blue: 87 / 255)
    private static let tileBottom = Color(red: 204 / 255, green: 20 / 255, blue: 71 / 255)
    // 白い小さな文字を載せる面は、記号のタイルより暗くして対比を確保する。
    private static let surfaceTop = Color(red: 158 / 255, green: 18 / 255, blue: 56 / 255)
    private static let surfaceBottom = Color(red: 106 / 255, green: 11 / 255, blue: 38 / 255)

    var body: some View {
        TopPickCardLayout(metrics: metrics) {
            ZStack {
                LinearGradient(colors: [Self.tileTop, Self.tileBottom], startPoint: .top, endPoint: .bottom)
                RadialGradient(
                    colors: [.white.opacity(0.22), .clear], center: .topLeading,
                    startRadius: 0, endRadius: metrics.artwork)
                Image(systemName: "star.fill")
                    .font(.system(size: 80, weight: .medium))
                    .foregroundStyle(.white)
            }
            .frame(width: metrics.artwork, height: metrics.artwork)
            .clipShape(.rect(cornerRadius: 10, style: .continuous))
            Text("Made By You")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(TintedCardScrim.secondaryOpacity))
                .padding(.top, 8)
            Text("Favorite Songs")
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.top, 2)
            Text(
                hasFavorites
                    ? String(localized: "Your favorite songs in one collection.")
                    : String(localized: "Songs you favorite will appear here.")
            )
            .font(.subheadline)
            .foregroundStyle(.white.opacity(TintedCardScrim.secondaryOpacity))
            .multilineTextAlignment(.leading)
            .lineLimit(2)
            .padding(.top, 1)
        }
        .background(
            LinearGradient(colors: [Self.surfaceTop, Self.surfaceBottom], startPoint: .top, endPoint: .bottom)
        )
        .clipShape(.rect(cornerRadius: TopPickMetrics.cornerRadius, style: .continuous))
        .contentShape(.rect)
    }
}

/// 2 種類のカードの外形を揃える。
private struct TopPickCardLayout<Content: View>: View {
    let metrics: TopPickMetrics
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .padding(TopPickMetrics.inset)
        .frame(width: metrics.width)
        // 文字拡大では板を伸ばし、固定高で文字を切らない。
        .frame(minHeight: metrics.height, alignment: .top)
    }
}
