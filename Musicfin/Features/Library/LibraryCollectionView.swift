import SwiftUI
import UIKit

// MARK: - アーティスト / プレイリスト

struct LibraryCollectionView: View {
    enum Kind { case artists, playlists }
    let kind: Kind

    @Environment(LibraryStore.self) private var library
    @State private var isLoading = true
    @State private var query = ""

    private var source: [MediaItem] { kind == .artists ? library.artists : library.playlists }
    private var items: [MediaItem] {
        source.matching(query)
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }
    private var title: LocalizedStringResource { kind == .artists ? "アーティスト" : "プレイリスト" }
    private var horizontalMargin: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 34.5 : 20
    }
    /// 行の上下余白。画像の一辺（アーティスト 48 pt・プレイリスト 64 pt）に対応させる（仕様 1.1 章）。
    private var rowVerticalPadding: CGFloat { kind == .artists ? 4 : 8 }

    var body: some View {
        List(items) { item in
            NavigationLink {
                if kind == .artists {
                    ArtistDetailView(artist: item)
                } else {
                    AlbumDetailView(album: item)
                }
            } label: {
                if kind == .artists {
                    ArtistRow(artist: item)
                } else {
                    // プレイリストにアルバムの副題は出ないので、曲数を添えて中身を推し量れるようにする。
                    ContainerRow(item: item, subtitle: playlistSubtitle(item))
                }
            }
            // 撮影テストが詳細へ進む入口。一覧から消えたことも到達の判定に使う。
            .accessibilityIdentifier(
                kind == .artists ? "artist.row.\(item.id)" : "playlist.row.\(item.id)"
            )
            // 上下の余白は画像の一辺で決まる。アーティストは 48 pt 画像で 4 pt（送り 56 pt）、
            // プレイリストは 64 pt 画像で 8 pt（送り 80 pt）。同じ `List` を通るからといって
            // 一律にすると、画像が大きい側だけ詰まって見える（仕様 1.1 章の表）。
            .listRowInsets(
                EdgeInsets(
                    top: rowVerticalPadding,
                    leading: horizontalMargin,
                    bottom: rowVerticalPadding,
                    trailing: horizontalMargin
                )
            )
            // 罫線の右端は `List` の既定 16 pt のまま。**行の中身の 20 pt とは揃わないのが Apple の実測**で、
            // ここを 20 pt へ寄せる `alignmentGuide` を足すと、一致していたこの画面群が逆にずれる。
            // 右端が画面ごとに違う（一覧 16 pt・詳細 20 pt・検索 0 pt）ことは仕様 1.1 章の表にある（仕様 1.1 章）。
            // 先頭行の上には罫線を引かない。Apple 実機は 1 行目と 2 行目の間から始まる（仕様 1.1 章）。
            .listRowSeparator(item.id == items.first?.id ? .hidden : .automatic, edges: .top)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(AppBackdrop())
        .prefetchArtwork(source, size: 64)
        .navigationTitle(title)
        // 一覧の画面名は左寄せの largeTitle（仕様 1.1 章）。中央インラインにはしない。
        .navigationBarTitleDisplayMode(.large)
        .librarySearchable(text: $query, prompt: "検索", horizontalMargin: horizontalMargin)
        .libraryNavigationMargins(horizontalMargin)
        .toolbar {
            if kind == .artists {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Label("タイトル順", systemImage: "checkmark")
                    } label: {
                        // ツールバーの記号は白の primary（仕様 1.1 章）。tint を継がせない。
                        Image(systemName: "line.3.horizontal.decrease")
                            .foregroundStyle(Color.primary)
                    }
                    .accessibilityLabel("並べ替え")
                }
            }
        }
        .overlay {
            if isLoading, source.isEmpty {
                ProgressView()
            } else if items.isEmpty, !query.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if source.isEmpty {
                ContentUnavailableView(
                    kind == .artists ? "アーティストがありません" : "プレイリストがありません",
                    systemImage: kind == .artists ? "music.mic" : "music.note.list"
                )
            }
        }
        .task { await load() }
        // 引き下げは取り直しの意思表示なので、取得済みでも読み直す。
        .refreshable { await load(force: true) }
    }

    private func playlistSubtitle(_ item: MediaItem) -> String? {
        guard kind == .playlists, let count = item.childCount else { return nil }
        return String(localized: "\(count) 曲")
    }

    private func load(force: Bool = false) async {
        isLoading = true
        if kind == .artists {
            await library.loadArtists(force: force)
        } else {
            await library.loadPlaylists(force: force)
        }
        isLoading = false
    }
}
