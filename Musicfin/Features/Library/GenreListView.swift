import SwiftUI

// MARK: - ジャンル

/// ジャンルは全アルバムを読み切ってから集約する（途中の分類を全件として見せない）。
struct GenreListView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(AlbumCatalog.self) private var catalog

    var body: some View {
        Group {
            if catalog.isComplete {
                if catalog.genres.isEmpty {
                    ContentUnavailableView("ジャンルがありません", systemImage: "guitars")
                } else {
                    List(catalog.genres, id: \.self) { genre in
                        NavigationLink {
                            AlbumGridView(title: genre, albums: catalog.albums(in: genre))
                        } label: {
                            HStack(spacing: 14) {
                                MenuIcon(systemImage: "guitars")
                                Text(genre)
                                Spacer()
                                Text("\(catalog.albums(in: genre).count)")
                                    .font(.footnote)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                        // 行送りは変えずに左右だけ 20 pt へ寄せたいので、上下は既定と同じ 11 pt を保つ。
                        .listRowInsets(EdgeInsets(top: 11, leading: 20, bottom: 11, trailing: 20))
                        // 先頭行の上には罫線を引かない（仕様 1.1 章）。
                        .listRowSeparator(genre == catalog.genres.first ? .hidden : .automatic, edges: .top)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            } else if let message = catalog.errorMessage {
                LoadErrorView(message: message) { await load() }
            } else {
                ProgressView("すべてのアルバムを確認中…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(AppBackdrop())
        .prefetchArtwork(catalog.items, size: 200)
        .navigationTitle("ジャンル")
        // 一覧の画面名は左寄せの largeTitle（仕様 1.1 章）。中央インラインにはしない。
        .navigationBarTitleDisplayMode(.large)
        .libraryNavigationMargins()
        .task { await load() }
    }

    private func load() async {
        guard let client = auth.client else { return }
        await catalog.loadAll { try await client.fetchAlbums(startIndex: $0) }
    }
}
