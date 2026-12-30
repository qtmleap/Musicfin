import SwiftUI

// MARK: - 収録曲の読み込み

extension AlbumDetailView {
    /// 端末に保存してある、この一覧の曲。
    var storedTracks: [MediaItem] { downloads?.downloadedTracks(forContainerID: album.id) ?? [] }

    /// 保存分だけを並べる。通信しないので、待たせる表示も失敗の表示も出ない。
    func showStoredTracks() {
        tracks = storedTracks
        showsDownloadedFallback = true
        isLoading = false
        loadError = nil
    }

    /// - Parameter ticket: 編集の後の読み直しなら、その編集。待つ間に画面の対象が替わったら何も書かない。
    /// - Returns: サーバーの一覧を出せたか。
    @discardableResult
    func load(force: Bool = false, ticket: PlaylistOptimisticEditor.MutationTicket? = nil) async -> Bool {
        guard isCurrent(ticket) else { return false }
        if downloadedOnly {
            showStoredTracks()
            return false
        }
        loadError = nil
        // 圏外だと時間切れまで十数秒待つ。保存してある曲は応答を待たずに出して、すぐ再生できるようにする。
        // 編集の後の読み直しでは、全部消した直後に保存分の曲が戻って見えるので出さない。
        if ticket == nil, tracks.isEmpty {
            let stored = storedTracks
            if !stored.isEmpty {
                tracks = stored
                showsDownloadedFallback = true
            }
        }
        isLoading = tracks.isEmpty
        do {
            let fetched = try await library.loadTracks(for: album, force: force)
            // 切り替え前の一覧の応答が後から届いても、次の一覧へ混ぜない。
            guard !Task.isCancelled, isCurrent(ticket) else { return false }
            tracks = fetched
            showsDownloadedFallback = false
            isLoading = false
            return true
        } catch {
            // 画面を離れた取消は失敗ではない。次に現れたときに取り直す。
            guard !Task.isCancelled, !(error is CancellationError), isCurrent(ticket) else { return false }
            showLoadFailure(error, isRefresh: force)
        }
        isLoading = false
        return false
    }

    private func showLoadFailure(_ error: any Error, isRefresh: Bool) {
        if showsDownloadedFallback, !tracks.isEmpty {
            // 保存分は出せているので開いただけなら黙って見せ続け、引き下げて頼まれた更新の失敗だけを知らせる。
            if isRefresh { library.favoriteErrorMessage = error.localizedDescription }
            return
        }
        let stored = storedTracks
        if tracks.isEmpty, !stored.isEmpty {
            // 保存してある曲は通信できなくても聴けるので、失敗の画面で隠さない。
            tracks = stored
            showsDownloadedFallback = true
        } else {
            loadError = error.localizedDescription
            // 曲が出ている間は全面の失敗表示が出ないので、更新できなかったことを浮き表示で知らせる。
            if !tracks.isEmpty { library.favoriteErrorMessage = error.localizedDescription }
        }
    }
}
