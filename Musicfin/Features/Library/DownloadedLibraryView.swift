import SwiftUI
import UIKit

/// 端末に保存した音楽の一覧。通信できなくてもここから再生まで辿れる。
struct DownloadedLibraryView: View {
    enum Segment: CaseIterable {
        case albums, playlists, songs

        var title: LocalizedStringKey {
            switch self {
            case .albums: "アルバム"
            case .playlists: "プレイリスト"
            case .songs: "曲"
            }
        }
    }

    @Environment(DownloadStore.self) private var downloads: DownloadStore?
    @Environment(PlaybackEngine.self) private var player
    @State private var segment = Segment.albums
    @State private var removal: DownloadRemoval?

    private var horizontalMargin: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 34.5 : 20
    }

    private var hasContent: Bool {
        guard let downloads else { return false }
        return downloads.hasDownloadedTracks || !downloads.tasksByTrackID.isEmpty
    }

    /// 保存済みの曲を 1 つも出せない理由が、一覧を読めなかったことにあるか。
    /// 頼んだ曲が失敗として残っていても一覧の行にはならないので、曲があるとはみなさない。
    private var isMissingCatalog: Bool {
        guard let downloads, !downloads.hasDownloadedTracks else { return false }
        if case .failed = downloads.ledgerState { return true }
        // 読めない一覧を退けた後に頼んだ曲が進んでいるなら、その様子を見せる方が役に立つ。
        return downloads.hasUnreadableCatalog && downloads.activeDownloadCount == 0
    }

    var body: some View {
        Group {
            if let downloads, isMissingCatalog {
                // 読めなかっただけで「何も無い」と見せると、保存した曲が消えたと受け取られる。
                missingCatalog(downloads)
            } else if let downloads, hasContent {
                list(downloads)
            } else {
                ContentUnavailableView("ダウンロードした音楽はありません", systemImage: "arrow.down.circle")
                    .accessibilityIdentifier("downloaded.empty")
            }
        }
        .background(AppBackdrop())
        .libraryChildNavigationTitle(Text("ダウンロード済み"))
        .confirmsDownloadRemoval($removal, downloads: downloads)
    }

    @ViewBuilder
    private func missingCatalog(_ downloads: DownloadStore) -> some View {
        let failedIDs = downloads.tasksByTrackID.filter { if case .failed = $0.value { true } else { false } }.keys
        if case .failed(let message) = downloads.ledgerState {
            LoadErrorView(message: message) { await downloads.reloadStorage() }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !failedIDs.isEmpty {
            // 退けた一覧は読み直しても戻らない。やり直せるのは、失敗したまま残っている曲だけ。
            LoadErrorView(message: DownloadError.ledgerLoadFailed.localizedDescription) {
                for id in failedIDs { downloads.retryDownload(trackID: id) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // 押しても何も変わらない「再試行」は出さず、残ったファイルの片付け方を伝える。
            ContentUnavailableView(
                "読み込めませんでした", systemImage: "exclamationmark.circle",
                description: Text("以前のダウンロード一覧を読み込めなかったため、残っているファイルがあります。「すべてのダウンロードを削除」で空き容量を確保できます。"))
        }
    }

    private func list(_ downloads: DownloadStore) -> some View {
        List {
            Picker("表示", selection: $segment) {
                ForEach(Segment.allCases, id: \.self) { segment in
                    Text(segment.title).tag(segment)
                }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 420)
            .frame(maxWidth: .infinity)
            .listRowInsets(rowInsets(vertical: 8))
            .listRowSeparator(.hidden)
            .accessibilityIdentifier("downloaded.segment")

            if downloads.activeDownloadCount > 0 {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("\(downloads.activeDownloadCount)曲をダウンロード中")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .listRowInsets(rowInsets(vertical: 8))
            }

            switch segment {
            case .albums: containers(downloads.downloadedAlbums, in: downloads)
            case .playlists: containers(downloads.downloadedPlaylists, in: downloads)
            case .songs: songs(downloads)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func containers(_ containers: [DownloadedContainer], in downloads: DownloadStore) -> some View {
        ForEach(containers) { container in
            NavigationLink(value: LibraryRoute.downloadedContainer(container.item)) {
                ContainerRow(item: container.item, subtitle: subtitle(container, in: downloads))
            }
            .listRowInsets(rowInsets(vertical: 8))
            .swipeActions(allowsFullSwipe: false) { removeButton(.container(container.item)) }
            .contextMenu { removeMenuItem(.container(container.item)) }
            .accessibilityIdentifier("downloaded.row.\(container.id)")
        }
    }

    private func subtitle(_ container: DownloadedContainer, in downloads: DownloadStore) -> String {
        let count = downloads.downloadedTracks(forContainerID: container.id).count
        let size = downloads.bytes(forContainerID: container.id).formatted(.byteCount(style: .file))
        return "\(String(localized: "\(count) 曲")) · \(size)"
    }

    private func songs(_ downloads: DownloadStore) -> some View {
        let tracks = downloads.downloadedTracks.map(\.item)
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        return ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
            HStack(spacing: 0) {
                Button {
                    player.play(items: tracks, startingAt: index)
                } label: {
                    TrackRow(
                        track: track, showsArtwork: true, artworkSize: 48,
                        isCurrent: player.currentItem?.id == track.id, isPlaying: player.isPlaying
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("downloaded.track.\(track.id)")

                RowMenu { TrackMenuItems(track: track) }
                    .accessibilityIdentifier("downloaded.menu.\(track.id)")
            }
            .contextMenu {
                TrackMenuItems(track: track, onPlay: { player.play(items: tracks, startingAt: index) })
            }
            .listRowInsets(rowInsets(vertical: 4))
            .swipeActions(allowsFullSwipe: false) { removeButton(.track(track)) }
        }
    }

    private func rowInsets(vertical: CGFloat) -> EdgeInsets {
        EdgeInsets(top: vertical, leading: horizontalMargin, bottom: vertical, trailing: horizontalMargin)
    }

    /// `role: .destructive` は付けない。付けると確認の前に行が消えたように動く。赤の指定と確認側の役割で示す。
    private func removeButton(_ target: DownloadRemoval) -> some View {
        Button("削除", systemImage: "trash") { removal = target }
            .tint(.red)
    }

    private func removeMenuItem(_ target: DownloadRemoval) -> some View {
        Button("ダウンロードを削除", systemImage: "trash", role: .destructive) { removal = target }
    }
}
