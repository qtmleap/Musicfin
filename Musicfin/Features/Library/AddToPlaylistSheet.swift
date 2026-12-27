import SwiftUI

/// 曲を足す先のプレイリストを選ぶシート。新規作成もここから始められる。
struct AddToPlaylistSheet: View {
    let request: PlaylistPickerCoordinator.Request

    @Environment(LibraryStore.self) private var library
    @Environment(AppToastCenter.self) private var toastCenter: AppToastCenter?
    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = true
    @State private var isWorking = false
    @State private var creation: Creation?
    @State private var didCreate = false
    @State private var errorMessage: String?

    private struct Creation: Identifiable {
        let id = UUID()
        let itemIDs: [String]
    }

    private var playlists: [MediaItem] {
        library.playlists
            // 書き換えを断られた一覧は、選べても必ず失敗するので出さない。
            .filter { !library.isPlaylistNonEditable($0.id) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            List {
                Button {
                    startCreating()
                } label: {
                    Label("新規プレイリスト", systemImage: "plus")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(.rect)
                }
                .accessibilityIdentifier("playlist.picker.create")

                if isLoading, library.playlists.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).listRowSeparator(.hidden)
                }

                ForEach(playlists) { playlist in
                    Button {
                        add(to: playlist)
                    } label: {
                        ContainerRow(item: playlist, subtitle: subtitle(playlist))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            // `plain` は描いた所しか押せないので、広げた後の余白まで当たり判定にする。
                            .contentShape(.rect)
                    }
                    .accessibilityIdentifier("playlist.picker.row.\(playlist.id)")
                }
            }
            .listStyle(.plain)
            .buttonStyle(.plain)
            .disabled(isWorking)
            .overlay { if isWorking { ProgressView() } }
            .navigationTitle("プレイリストに追加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                        // iPad のハードウェアキーボードでは Escape で閉じられるようにする。
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("playlist.picker.cancel")
                }
            }
            .alert("プレイリストに追加できませんでした", isPresented: showsError) {
                Button("閉じる", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .sheet(item: $creation, onDismiss: dismissIfCreated) { creation in
            CreatePlaylistSheet(itemIDs: creation.itemIDs) { _ in didCreate = true }
        }
        .task {
            await library.loadPlaylists()
            isLoading = false
        }
    }

    /// 作成で曲も入ったので、追加先を選ぶこのシートも用が済んでいる。
    private func dismissIfCreated() {
        if didCreate { dismiss() }
    }

    private var showsError: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func subtitle(_ playlist: MediaItem) -> String? {
        playlist.childCount.map { String(localized: "\($0) 曲") }
    }

    private func trackIDs() async throws -> [String] {
        guard let container = request.container else { return request.tracks.map(\.id) }
        return try await library.fetchTracks(for: container).map(\.id)
    }

    private func startCreating() {
        perform { creation = Creation(itemIDs: try await trackIDs()) }
    }

    private func add(to playlist: MediaItem) {
        perform {
            let ids = try await trackIDs()
            guard !ids.isEmpty else { return }
            try await library.addItems(ids, toPlaylist: playlist)
            toastCenter?.showSuccess(String(localized: "プレイリストに追加しました"), systemImage: "text.badge.plus")
            dismiss()
        }
    }

    /// 通信を伴う操作は 1 件ずつにする。連打すると同じ曲が二重に入る。
    private func perform(_ operation: @escaping () async throws -> Void) {
        guard !isWorking else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await operation()
            } catch is CancellationError {
                return
            } catch {
                // シートの裏の浮き表示は見えないので、ここで知らせてストア側の控えは消す。
                errorMessage = library.playlistErrorMessage ?? error.localizedDescription
                library.playlistErrorMessage = nil
            }
        }
    }
}

/// メニューからの依頼（追加先の選択・ダウンロードの削除確認）と、ダウンロードの失敗を受ける場所。
struct LibraryActionPresentation: ViewModifier {
    /// フルプレイヤーが覆っている間は根の側を止める。2 か所が同じ依頼を同時に出すと片方の提示が失敗する。
    var isActive = true

    @Environment(PlaylistPickerCoordinator.self) private var picker: PlaylistPickerCoordinator?
    @Environment(DownloadStore.self) private var downloads: DownloadStore?
    @Environment(AppToastCenter.self) private var toastCenter: AppToastCenter?

    private var request: Binding<PlaylistPickerCoordinator.Request?> {
        Binding(get: { isActive ? picker?.request : nil }, set: { if isActive { picker?.request = $0 } })
    }

    private var removal: Binding<DownloadRemoval?> {
        Binding(get: { isActive ? picker?.removal : nil }, set: { if isActive { picker?.removal = $0 } })
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: request) { AddToPlaylistSheet(request: $0) }
            .confirmsDownloadRemoval(removal, downloads: downloads)
            .onChange(of: downloads?.errorMessage, initial: true) { _, message in
                guard isActive, let message else { return }
                toastCenter?.showError(message)
                downloads?.errorMessage = nil
            }
    }
}
