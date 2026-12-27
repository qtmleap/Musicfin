import SwiftUI

nonisolated extension MediaItem {
    /// アルバムはアルバムアーティスト、曲は演奏者を行き先にする。
    var primaryArtistTarget: AppNavigationTarget? {
        let pair =
            type == .musicAlbum
            ? albumArtists?.first ?? artistItems?.first
            : artistItems?.first ?? albumArtists?.first
        guard let pair, !pair.id.isEmpty else { return nil }
        return .artist(id: pair.id, name: pair.name)
    }

    var parentAlbumTarget: AppNavigationTarget? {
        guard let albumId, !albumId.isEmpty else { return nil }
        return .album(id: albumId, name: album, artist: albumArtist)
    }
}

extension LibraryStore {
    /// 項目が ID を持たないサーバーの応答でも、取得済みのアーティストに同名があれば辿れるようにする。
    func artistTarget(for item: MediaItem) -> AppNavigationTarget? {
        if let target = item.primaryArtistTarget { return target }
        let names =
            item.type == .musicAlbum
            ? [item.albumArtist, item.artists?.first]
            : [item.artists?.first, item.albumArtist]
        for name in names.compactMap(\.self) {
            if let artist = artists.first(where: { $0.name == name }) {
                return .artist(id: artist.id, name: artist.name)
            }
        }
        return nil
    }
}

extension PlaybackEngine {
    /// 入れ物の収録曲を集めてから再生する。
    func playContents(of container: MediaItem, from library: LibraryStore, shuffled: Bool = false) {
        let token = beginAsyncPlaybackRequest()
        Task {
            let tracks = await library.tracks(for: container)
            // 集める間に別の曲を選んだりログアウトしたりしたら、古い要求で上書きしない。
            guard !tracks.isEmpty, isCurrentPlaybackRequest(token) else { return }
            play(items: tracks, shuffled: shuffled)
        }
    }
}

/// 行末の「…」、長押し、プレイヤーで共有する曲の操作。
struct TrackMenuItems: View {
    let track: MediaItem
    var showsAlbumNavigation = true
    var showsArtistNavigation = true
    var onPlay: (() -> Void)? = nil

    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @Environment(AppToastCenter.self) private var toastCenter: AppToastCenter?
    @Environment(PlaylistPickerCoordinator.self) private var picker: PlaylistPickerCoordinator?
    @Environment(\.appNavigate) private var appNavigate

    var body: some View {
        if let onPlay {
            Button(action: onPlay) {
                Label("再生", systemImage: "play.fill")
            }
        }
        Button {
            player.playNext([track])
            toastCenter?.showSuccess(
                String(localized: "次に再生に追加"), systemImage: "text.line.first.and.arrowtriangle.forward")
        } label: {
            Label("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        Button {
            player.appendToQueue([track])
            toastCenter?.showSuccess(
                String(localized: "最後に追加しました"), systemImage: "text.line.last.and.arrowtriangle.forward")
        } label: {
            Label("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward")
        }
        if let picker {
            Button {
                picker.add(tracks: [track])
            } label: {
                Label("プレイリストに追加…", systemImage: "text.badge.plus")
            }
            .accessibilityIdentifier("track.addToPlaylist.\(track.id)")
        }
        TrackDownloadMenuItems(track: track)
        if showsAlbumNavigation, let target = track.parentAlbumTarget {
            Button {
                appNavigate(target)
            } label: {
                Label("アルバムを表示", systemImage: "square.stack")
            }
        }
        if showsArtistNavigation, let target = library.artistTarget(for: track) {
            Button {
                appNavigate(target)
            } label: {
                Label("アーティストを表示", systemImage: "music.microphone")
            }
        }
        FavoriteMenuItem(item: track)
    }
}

/// アルバムやプレイリストのカードを長押ししたときの操作。
struct AlbumContextMenuItems: View {
    let album: MediaItem
    var showsArtistNavigation = true

    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @Environment(AppToastCenter.self) private var toastCenter: AppToastCenter?
    @Environment(PlaylistPickerCoordinator.self) private var picker: PlaylistPickerCoordinator?
    @Environment(DownloadStore.self) private var downloads: DownloadStore?
    @Environment(\.appNavigate) private var appNavigate

    var body: some View {
        Button {
            player.playContents(of: album, from: library)
        } label: {
            Label("再生", systemImage: "play.fill")
        }
        Button {
            player.playContents(of: album, from: library, shuffled: true)
        } label: {
            Label("シャッフル", systemImage: "shuffle")
        }
        Button {
            enqueue(message: String(localized: "次に再生に追加"), systemImage: "text.line.first.and.arrowtriangle.forward") {
                player.playNext($0)
            }
        } label: {
            Label("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward")
        }
        Button {
            enqueue(message: String(localized: "最後に追加しました"), systemImage: "text.line.last.and.arrowtriangle.forward") {
                player.appendToQueue($0)
            }
        } label: {
            Label("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward")
        }
        if let picker {
            Button {
                picker.add(container: album)
            } label: {
                Label("プレイリストに追加…", systemImage: "text.badge.plus")
            }
        }
        downloadItem
        // プレイリストはアーティストの持ち物ではないので、行き先を出さない。
        if showsArtistNavigation, album.type != .playlist, let target = library.artistTarget(for: album) {
            Button {
                appNavigate(target)
            } label: {
                Label("アーティストを表示", systemImage: "music.microphone")
            }
        }
        FavoriteMenuItem(item: album)
    }

    @ViewBuilder
    private var downloadItem: some View {
        if let downloads {
            if downloads.containersByID[album.id] != nil {
                Button("ダウンロードを削除", systemImage: "trash", role: .destructive) {
                    picker?.removal = .container(album)
                }
            } else {
                Button("ダウンロード", systemImage: "arrow.down.circle") {
                    enqueue(message: String(localized: "ダウンロードを開始しました"), systemImage: "arrow.down.circle") {
                        downloads.download(container: album, tracks: $0)
                    }
                }
            }
        }
    }

    private func enqueue(message: String, systemImage: String, add: @escaping ([MediaItem]) -> Void) {
        Task {
            let tracks = await library.tracks(for: album)
            // 取得の失敗は `LibraryStore` が知らせるので、成功の表示だけを控える。
            guard !tracks.isEmpty else { return }
            add(tracks)
            toastCenter?.showSuccess(message, systemImage: systemImage)
        }
    }
}

/// 1 曲のダウンロード操作。状態に合わせて次にできることだけを出す。
private struct TrackDownloadMenuItems: View {
    let track: MediaItem

    @Environment(DownloadStore.self) private var downloads: DownloadStore?
    @Environment(PlaylistPickerCoordinator.self) private var picker: PlaylistPickerCoordinator?
    @Environment(AppToastCenter.self) private var toastCenter: AppToastCenter?

    var body: some View {
        if let downloads {
            switch downloads.buttonState(forTrackID: track.id) {
            case .notDownloaded:
                item("ダウンロード", systemImage: "arrow.down.circle") {
                    downloads.download(track: track)
                    toastCenter?.showSuccess(
                        String(localized: "ダウンロードを開始しました"), systemImage: "arrow.down.circle")
                }
            case .waiting, .downloading:
                item("ダウンロードを一時停止", systemImage: "pause.circle") { downloads.pauseDownload(trackID: track.id) }
                cancelItem(downloads)
            case .paused:
                item("ダウンロードを再開", systemImage: "play.circle") { downloads.resumeDownload(trackID: track.id) }
                cancelItem(downloads)
            case .failed:
                item("ダウンロードを再試行", systemImage: "arrow.clockwise") { downloads.retryDownload(trackID: track.id) }
                cancelItem(downloads)
            case .downloaded:
                Button("ダウンロードを削除", systemImage: "trash", role: .destructive) {
                    picker?.removal = .track(track)
                }
            }
        }
    }

    private func item(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: systemImage, action: action)
            .accessibilityIdentifier("track.download.\(track.id)")
    }

    private func cancelItem(_ downloads: DownloadStore) -> some View {
        Button("ダウンロードをキャンセル", systemImage: "xmark", role: .destructive) {
            downloads.cancelDownload(trackID: track.id)
        }
    }
}

/// 画面が持つ曲の写しは古くなるので、表示は `LibraryStore` の今の値で決める。
private struct FavoriteMenuItem: View {
    let item: MediaItem

    @Environment(LibraryStore.self) private var library

    var body: some View {
        let isFavorite = library.isFavorite(for: item)
        Button {
            Task { await library.toggleFavorite(item) }
        } label: {
            Label(
                isFavorite ? "お気に入りから削除" : "お気に入りに追加",
                systemImage: isFavorite ? "heart.slash" : "heart")
        }
    }
}
