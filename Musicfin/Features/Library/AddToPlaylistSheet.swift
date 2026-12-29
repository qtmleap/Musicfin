import SwiftUI

/// 曲を足す先のプレイリストを選ぶシート。新規作成もここから始められる。
struct AddToPlaylistSheet: View {
    let request: PlaylistPickerCoordinator.Request

    @Environment(LibraryStore.self) private var library
    @Environment(AppToastCenter.self) private var toastCenter: AppToastCenter?
    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = true
    @State private var isWorking = false
    /// 通信中の操作。シートを閉じたら、まだ届いていない追加は送らせない。
    @State private var workTask: Task<Void, Never>?
    @State private var creation: Creation?
    @State private var didCreate = false
    @State private var errorMessage: String?
    /// 途中で失敗した追加の続き。曲を選び直させると、届いた分まで二重に入ってしまう。
    @State private var pendingRetry: PlaylistAddRetryState?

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
                } else if library.playlists.isEmpty, let loadError = library.playlistsLoadError {
                    // 失敗を黙っていると、追加先が 1 つも無いように見える。
                    LoadErrorView(message: loadError) { await reloadPlaylists() }
                        .listRowInsets(EdgeInsets(top: 16, leading: 0, bottom: 16, trailing: 0))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("playlist.picker.error")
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
                    Button("キャンセル") { cancelAndDismiss() }
                        // 通信が長引いたときこそ、やめられる必要がある。
                        .disabled(false)
                        // iPad のハードウェアキーボードでは Escape で閉じられるようにする。
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("playlist.picker.cancel")
                }
            }
            .alert("プレイリストに追加できませんでした", isPresented: showsError) {
                if pendingRetry != nil {
                    Button("残りを再試行") { retryPendingAdd() }
                        .accessibilityIdentifier("playlist.picker.retry")
                }
                Button("閉じる", role: .cancel) { pendingRetry = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        // 下へ引いて閉じたときも、ボタンと同じく取り消す。
        .onDisappear { cancelWork() }
        .sheet(item: $creation, onDismiss: dismissIfCreated) { creation in
            CreatePlaylistSheet(itemIDs: creation.itemIDs) { _ in didCreate = true }
        }
        .task {
            isLoading = library.playlists.isEmpty
            await library.loadPlaylists()
            isLoading = false
        }
    }

    private func reloadPlaylists() async {
        isLoading = true
        await library.loadPlaylists(force: true)
        isLoading = false
    }

    private func cancelWork() {
        workTask?.cancel()
        workTask = nil
    }

    private func cancelAndDismiss() {
        cancelWork()
        dismiss()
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
        pendingRetry = nil
        perform {
            let ids = try await trackIDs()
            try Task.checkCancellation()
            creation = Creation(itemIDs: ids)
        }
    }

    private func add(to playlist: MediaItem) {
        // 別の追加の失敗の案内に、前の追加の続きを出さない。
        pendingRetry = nil
        perform {
            let generation = library.generation
            let ids = try await trackIDs()
            guard !ids.isEmpty else { return }
            // 曲を調べる間にアカウントが替わったら、前の利用者の ID を新しいサーバーへ送らない。
            guard library.generation == generation else { return }
            try Task.checkCancellation()
            do {
                try await library.addItems(ids, toPlaylist: playlist)
            } catch let batch as PlaylistBatchAddError {
                pendingRetry =
                    library.isPlaylistNonEditable(playlist.id)
                    ? nil : PlaylistAddRetryState(playlist: playlist, error: batch)
                throw batch
            }
            try Task.checkCancellation()
            finishAdding()
        }
    }

    private func retryPendingAdd() {
        guard let retry = pendingRetry else { return }
        perform {
            do {
                try Task.checkCancellation()
                try await library.retryAddItems(retry)
            } catch {
                pendingRetry =
                    library.isPlaylistNonEditable(retry.playlist.id) ? nil : retry.next(after: error)
                throw error
            }
            pendingRetry = nil
            try Task.checkCancellation()
            finishAdding()
        }
    }

    private func finishAdding() {
        toastCenter?.showSuccess(String(localized: "プレイリストに追加しました"), systemImage: "text.badge.plus")
        dismiss()
    }

    /// 通信を伴う操作は 1 件ずつにする。連打すると同じ曲が二重に入る。
    private func perform(_ operation: @escaping () async throws -> Void) {
        guard !isWorking else { return }
        isWorking = true
        workTask = Task {
            defer {
                isWorking = false
                workTask = nil
            }
            do {
                try await operation()
            } catch is CancellationError {
                return
            } catch {
                // やめた操作の失敗は知らせない。ストア側の控えも、ほかの画面へ持ち越さない。
                guard !Task.isCancelled else {
                    library.playlistErrorMessage = nil
                    return
                }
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
