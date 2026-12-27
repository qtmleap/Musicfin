import SwiftUI
import UIKit

// MARK: - ジャンル

/// ジャンルの 1 項目。ID が無いのは、サーバーの分類を使えずカタログから代用した場合。
struct GenreEntry: Identifiable, Equatable {
    let name: String
    var genreID: String?
    var id: String { genreID ?? name }

    /// サーバーの分類を 1 回の問い合わせで受け取る。全アルバムを読んで集計すると、枚数に比例して待たされる。
    /// 使えないか空のときは、読み込み済みのカタログがあればそこから引く。
    static func load(from library: LibraryStore, fallback catalog: AlbumCatalog) async throws -> [GenreEntry] {
        var failure: (any Error)?
        do {
            let found = try await library.fetchMusicGenres()
            if !found.isEmpty { return found.map { GenreEntry(name: $0.displayName, genreID: $0.id) } }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            failure = error
        }
        if let failure, catalog.genres.isEmpty { throw failure }
        return catalog.genres.map { GenreEntry(name: $0) }
    }
}

/// ジャンルを選んだ先のアルバム一覧。ジャンル画面と検索タイルで行き先を揃える。
struct GenreAlbumsView: View {
    let genre: GenreEntry

    @Environment(AlbumCatalog.self) private var catalog

    var body: some View {
        AlbumGridView(
            title: genre.name,
            albums: genre.genreID == nil ? catalog.albums(in: genre.name) : nil,
            genreID: genre.genreID)
    }
}

struct GenreListView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(AlbumCatalog.self) private var catalog
    @State private var genres: [GenreEntry]?
    @State private var errorMessage: String?

    private var horizontalMargin: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 34.5 : 20
    }

    var body: some View {
        Group {
            if let genres {
                if genres.isEmpty {
                    ContentUnavailableView("ジャンルがありません", systemImage: "guitars")
                } else {
                    list(genres)
                }
            } else if let errorMessage {
                LoadErrorView(message: errorMessage) { await load() }
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppBackdrop())
        // 一覧の画面名は左寄せの大見出し（仕様 1.1 章）。中央インラインにはしない。
        .libraryChildNavigationTitle(Text("ジャンル"))
        .task { await load() }
    }

    private func list(_ genres: [GenreEntry]) -> some View {
        List(genres) { genre in
            NavigationLink(value: LibraryRoute.genre(name: genre.name, id: genre.genreID)) {
                HStack(spacing: 14) {
                    MenuIcon(systemImage: "guitars")
                    Text(genre.name)
                }
            }
            // 行送りは変えずに左右だけ画面名へ揃えたいので、上下は既定と同じ 11 pt を保つ。
            .listRowInsets(
                EdgeInsets(top: 11, leading: horizontalMargin, bottom: 11, trailing: horizontalMargin)
            )
            // 先頭行の上には罫線を引かない（仕様 1.1 章）。
            .listRowSeparator(genre == genres.first ? .hidden : .automatic, edges: .top)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func load() async {
        errorMessage = nil
        do {
            genres = try await GenreEntry.load(from: library, fallback: catalog)
        } catch {
            // 取り直しの失敗では、見えている一覧を残す。
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            errorMessage = error.localizedDescription
        }
    }
}
