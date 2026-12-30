import SwiftUI

/// プレイリストの編集中に持つ状態。詳細画面はアルバムと共用なので、まとめて 1 つにしておく。
struct PlaylistDetailEditing {
    var isEditing = false
    var showsRename = false
    var renameText = ""
    var confirmsDelete = false
    /// 送信中の並べ替えと削除。終わるまではサーバーの並びで上書きしない。
    var optimistic = PlaylistOptimisticEditor()
}

/// 編集中の行の同一性。位置を ID にすると、並べ替えの動きが追えない。
private struct EditableRow: Identifiable {
    let id: String
    let track: MediaItem
    let isEditable: Bool
}

// MARK: - ツールバー

extension AlbumDetailView {
    var canEditPlaylist: Bool {
        // 保存済みの曲だけを出している間は、サーバー上の並びや行の ID が分からないので書き換えない。
        // 全曲を受け取れていない間も、見えていない曲の位置が分からないので同じ扱いにする。
        isPlaylist && !downloadedOnly && !showsDownloadedFallback && !library.isPlaylistNonEditable(album.id)
            && !library.isPlaylistIncomplete(album.id)
    }

    /// 改名した名前は一覧の側が先に知るので、プレイリストはそちらを優先する。
    var displayTitle: String {
        guard isPlaylist else { return detail.displayName }
        return library.playlists.first { $0.id == album.id }?.displayName ?? detail.displayName
    }

    @ToolbarContentBuilder
    func toolbarContent(foreground: Color) -> some ToolbarContent {
        if editing.isEditing {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    editing.renameText = displayTitle
                    editing.showsRename = true
                } label: {
                    toolbarGlyph("pencil", foreground: foreground)
                }
                .tint(.primary)
                .accessibilityLabel("プレイリスト名を変更")
                .accessibilityIdentifier("playlist.rename")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    editing.confirmsDelete = true
                } label: {
                    Image(systemName: "trash").foregroundStyle(.red)
                }
                .accessibilityLabel("プレイリストを削除")
                .accessibilityIdentifier("playlist.delete")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("完了") { editing.isEditing = false }
                    .tint(.primary)
                    .foregroundStyle(toolbarColor(foreground))
                    .accessibilityIdentifier("playlist.edit.done")
            }
        } else {
            if canEditPlaylist {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("編集") { editing.isEditing = true }
                        .tint(.primary)
                        .foregroundStyle(toolbarColor(foreground))
                        .accessibilityIdentifier("playlist.edit")
                }
            }
            ToolbarItem(placement: .topBarTrailing) { actionsMenu(foreground: foreground) }
        }
    }

    private func actionsMenu(foreground: Color) -> some View {
        Menu {
            Button {
                player.appendToQueue(tracks)
                toastCenter?.showSuccess(
                    String(localized: "最後に追加しました"), systemImage: "text.line.last.and.arrowtriangle.forward")
            } label: {
                Label("最後に追加", systemImage: "text.line.last.and.arrowtriangle.forward")
            }
            Button {
                playNext(tracks)
            } label: {
                Label("次に再生", systemImage: "text.line.first.and.arrowtriangle.forward")
            }
            if let picker {
                Button {
                    picker.add(tracks: tracks)
                } label: {
                    Label("プレイリストに追加…", systemImage: "text.badge.plus")
                }
            }
            Button {
                Task { await library.toggleFavorite(detail) }
            } label: {
                Label(
                    library.isFavorite(for: detail) ? "お気に入りから削除" : "お気に入りに追加",
                    systemImage: library.isFavorite(for: detail) ? "heart.slash" : "heart"
                )
            }
        } label: {
            toolbarGlyph("ellipsis", foreground: foreground)
        }
        .tint(.primary)
        .accessibilityLabel(
            isPlaylist ? String(localized: "プレイリストの操作") : String(localized: "アルバムの操作")
        )
        .disabled(tracks.isEmpty)
    }

    /// ツールバーの記号と文字はアクセント色にしない（仕様 1.1 章）。
    /// iOS 26 は指定しないと全体の tint のピンクを継ぐ。ガラスが無い旧 OS は地の上に直接描くので前景色を渡す。
    private func toolbarColor(_ foreground: Color) -> Color {
        if #available(iOS 26, *) {
            Color.primary
        } else {
            foreground
        }
    }

    private func toolbarGlyph(_ name: String, foreground: Color) -> some View {
        Image(systemName: name).foregroundStyle(toolbarColor(foreground))
    }
}

// MARK: - 並べ替えと削除

extension AlbumDetailView {
    func editableTrackList(foreground: Color, separator: Color, margin: CGFloat) -> some View {
        let duplicates = PlaylistEntryGuard.duplicatePlaylistItemIDs(in: tracks)
        let rows = tracks.enumerated().map { offset, track in
            let entryID = PlaylistEntryGuard.editableEntryID(of: track, duplicates: duplicates)
            // 重複した ID を行の同一性に使うと `ForEach` が行を取り違えるので、位置で代える。
            return EditableRow(id: entryID ?? "\(offset)-\(track.id)", track: track, isEditable: entryID != nil)
        }
        // 送信中や読み直しの間に続けて動かすと、古い行 ID のまま次の要求を作ってしまう。
        let isSending = editing.optimistic.isBusy
        return ForEach(rows) { row in
            TrackRow(track: row.track, showsArtwork: true, artworkSize: 48, currentStyle: AnyShapeStyle(foreground))
                .listRowBackground(Color.clear)
                .listRowSeparatorTint(separator)
                .listRowInsets(EdgeInsets(top: 4, leading: margin, bottom: 4, trailing: margin))
                .accessibilityIdentifier("playlist.editing.track.\(row.track.id)")
                // 一意に指せない行は、押した 1 行以外まで変わり得るので操作を出さない。
                .moveDisabled(isSending || !row.isEditable)
                .deleteDisabled(isSending || !row.isEditable)
        }
        .onMove { moveRows(from: $0, to: $1) }
        .onDelete { deleteRows(at: $0) }
    }

    private func moveRows(from source: IndexSet, to destination: Int) {
        let duplicates = PlaylistEntryGuard.duplicatePlaylistItemIDs(in: tracks)
        // API は 1 件ずつしか動かせないので、複数行同時移動で手元とサーバーがずれるのを防ぐ。
        guard !editing.optimistic.isBusy, source.count == 1, let from = source.first, tracks.indices.contains(from),
            let entryID = PlaylistEntryGuard.editableEntryID(of: tracks[from], duplicates: duplicates)
        else { return }
        let count = tracks.count
        // 応答を待つと行が一度元へ戻るので、手元の並びを先に直す。
        let ticket = beginMutation()
        tracks.move(fromOffsets: source, toOffset: destination)
        mutatePlaylist(ticket, tracksAfterSuccess: tracks) {
            try await library.movePlaylistItem(
                in: album, entryID: entryID, from: from, toSwiftUIDestination: destination, count: count)
        }
    }

    private func deleteRows(at offsets: IndexSet) {
        guard !editing.optimistic.isBusy else { return }
        let duplicates = PlaylistEntryGuard.duplicatePlaylistItemIDs(in: tracks)
        // 送る ID と手元から消す行を揃える。重複 ID を送ると、選んでいない行まで消える。
        let targets = offsets.filteredIndexSet {
            tracks.indices.contains($0)
                && PlaylistEntryGuard.editableEntryID(of: tracks[$0], duplicates: duplicates) != nil
        }
        let entryIDs = targets.compactMap { tracks[$0].playlistItemId }
        guard !entryIDs.isEmpty else { return }
        let ticket = beginMutation()
        tracks.remove(atOffsets: targets)
        mutatePlaylist(ticket, tracksAfterSuccess: tracks) {
            try await library.removePlaylistItems(entryIDs: entryIDs, from: album)
        }
    }

    /// 手元の並びを動かす前に呼ぶ。
    private func beginMutation() -> PlaylistOptimisticEditor.MutationTicket {
        editing.optimistic.beginMutation(
            accountGeneration: library.generation, playlistID: album.id, currentTracks: tracks)
    }

    /// 待つ間に対象やアカウントが替わっていないか。編集と関係のない読み込みなら常に `true`。
    func isCurrent(_ ticket: PlaylistOptimisticEditor.MutationTicket?) -> Bool {
        guard let ticket else { return true }
        return library.generation == ticket.accountGeneration && album.id == ticket.playlistID
            && editing.optimistic.isValid(ticket)
    }

    private func mutatePlaylist(
        _ ticket: PlaylistOptimisticEditor.MutationTicket, tracksAfterSuccess: [MediaItem],
        _ operation: @escaping () async throws -> Void
    ) {
        Task {
            var succeeded = true
            do {
                try await operation()
            } catch {
                succeeded = false
                report(error)
            }
            guard isCurrent(ticket),
                case .reconcile(_, let forceReload, let fallback) = editing.optimistic.finishMutation(
                    ticket: ticket, succeeded: succeeded, tracksAfterSuccess: tracksAfterSuccess)
            else { return }
            // 成功ならストアが取り直した並び、失敗なら実際のサーバーの並びへ戻す。
            let reloaded = await load(force: forceReload, ticket: ticket)
            guard isCurrent(ticket),
                let restored = editing.optimistic.completeReconciliation(
                    ticket: ticket, reloadSucceeded: reloaded, fallbackTracks: fallback)
            else { return }
            // 読み直しにも失敗したので、サーバーが最後に受け付けた並びへ戻す。
            tracks = library.tracksByContainer[ticket.playlistID] ?? restored
            if !tracks.isEmpty { loadError = nil }
            showsDownloadedFallback = false
        }
    }

    func renamePlaylist() {
        let name = editing.renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        // 前の改名が送信中だと、画面の名前はまだ古い。同じに見えても送らないと、元の名前へ戻せない。
        guard !name.isEmpty else { return }
        Task {
            do {
                try await library.renamePlaylist(album, to: name)
            } catch {
                report(error)
            }
        }
    }

    func deletePlaylist() {
        Task {
            do {
                try await library.deletePlaylist(album)
                // サーバーから消した一覧の保存分は、もう辿る入口が無い。
                await downloads?.removeContainer(album.id)
                toastCenter?.showSuccess(String(localized: "プレイリストを削除しました"), systemImage: "trash")
                dismiss()
            } catch {
                report(error)
            }
        }
    }

    private func report(_ error: any Error) {
        guard !(error is CancellationError) else { return }
        // ストアは権限の有無などを言い直した文言を持つので、あればそちらを出す。
        toastCenter?.showError(library.playlistErrorMessage ?? error.localizedDescription)
        library.playlistErrorMessage = nil
    }
}

// MARK: - 確認と入力

extension View {
    /// 改名の入力と削除の確認。`body` を型検査が追える大きさに保つため、まとめて掛ける。
    func playlistEditingDialogs(
        _ state: Binding<PlaylistDetailEditing>, onRename: @escaping () -> Void, onDelete: @escaping () -> Void
    ) -> some View {
        alert("プレイリスト名を変更", isPresented: state.showsRename) {
            TextField("プレイリスト名", text: state.renameText)
                .accessibilityIdentifier("playlist.rename.name")
            Button("キャンセル", role: .cancel) {}
            Button("保存", action: onRename)
        }
        .confirmationDialog(
            "このプレイリストを削除しますか？", isPresented: state.confirmsDelete, titleVisibility: .visible
        ) {
            Button("プレイリストを削除", role: .destructive, action: onDelete)
        } message: {
            Text("サーバーからも削除され、元に戻せません。")
        }
    }
}
