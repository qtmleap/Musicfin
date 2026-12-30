import SwiftUI
import UIKit

// MARK: - 曲

struct SongsView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @State private var query = ""
    @State private var search = ServerTrackSearch()
    @State private var searchError: String?
    @State private var searchAttempt = 0
    @State private var preparingAction: TrackListActions.Action?
    /// 行から始めた再生の続きの取得。
    @State private var continuation: Task<Void, Never>?
    /// 索引でまだ読んでいない頭文字へ飛んだ先。nil なら先頭からの一覧を出す。
    @State private var jump: TrackJump?
    /// これから飛ぶ頭文字。なぞっている間は次々に替わる。
    @State private var requestedKey: String?
    @State private var isJumping = false
    /// 中身を差し替えた後で見出しへ送るための控え。差し替えと同時に送ると、まだ無い見出しを探して何も起きない。
    @State private var pendingScrollKey: String?

    private typealias TrackSection = (key: String, tracks: [MediaItem])
    private var horizontalMargin: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 34.5 : 20
    }

    var body: some View {
        // 算出プロパティのままだと行を作るたびに全曲を並べ直すので、評価 1 回につき一度だけ作って配る。
        // 区分の頭文字は作品名から採るため、並びの基準も作品名に合わせる（仕様 1.1 章）。
        // サーバーの SortName 順のままだと B → T → C のように区分が前後して見える。
        let source = activeJump?.page.items ?? search.merged(library.tracks.matching(query), query: query)
        let tracks = LibrarySort.title.sort(source)
        let sections = LibrarySectionIndex.sections(from: tracks)
        ScrollViewReader { proxy in
            list(tracks: tracks, sections: sections)
                .overlay(alignment: .trailing) {
                    let keys = indexKeys(sections: sections)
                    if keys.count > 1 {
                        SectionIndexBar(keys: keys) { selectIndex($0, sections: sections, proxy: proxy) }
                    }
                }
                .onChange(of: pendingScrollKey) { _, key in
                    guard let key else { return }
                    pendingScrollKey = nil
                    // 差し替えた行が一覧に入り終えてから送る。
                    Task { proxy.scrollTo(key, anchor: .top) }
                }
        }
        // 今の行は残したまま重ね、待つ間も読み続けられるようにする。
        .overlay { if isJumping { ProgressView().allowsHitTesting(false) } }
        .background(AppBackdrop())
        .prefetchArtwork(activeJump?.page.items ?? library.tracks, size: 48)
        // 一覧の画面名は左寄せの大見出し（仕様 1.1 章）。中央インラインにはしない。
        .libraryChildNavigationTitle(Text("曲"))
        .librarySearchable(text: $query, prompt: "検索", horizontalMargin: horizontalMargin)
        .overlay { status(hasMatches: !tracks.isEmpty) }
        .task { await library.loadTracks() }
        .task(id: requestedKey) { await performJump() }
        // 前のアカウントの曲を残さない。
        .onChange(of: library.generation) { leaveJump() }
        .serverSearch(
            query: query, attempt: searchAttempt, result: $search, errorMessage: $searchError,
            onFailure: { message in
                // 手元の一致があると全面の失敗表示は出ないので、サーバー分が欠けていることを浮き表示で知らせる。
                if !library.tracks.matching(query).isEmpty { library.favoriteErrorMessage = message }
            },
            fetch: { try await library.searchTracksPage(query: $0, startIndex: $1) }
        )
    }

    private func list(tracks: [MediaItem], sections: [TrackSection]) -> some View {
        List {
            if !library.tracks.isEmpty || !tracks.isEmpty {
                TrackListActions(
                    play: { playAll(tracks, shuffled: false) },
                    shuffle: { playAll(tracks, shuffled: true) },
                    listInsets: horizontalMargin,
                    preparing: preparingAction
                )
                .disabled(tracks.isEmpty)
            }

            ForEach(sections, id: \.key) { section in
                Section {
                    ForEach(section.tracks) { track in
                        SongListRow(
                            track: track, horizontalMargin: horizontalMargin,
                            play: { play(track, in: tracks) }
                        )
                        .accessibilityIdentifier("song.row")
                    }
                } header: {
                    Text(section.key)
                        .font(.system(size: 17, weight: .bold))
                        // 見出しの地は secondary なので、階層スタイルではなくラベル色を直に指す。
                        .foregroundStyle(Color.primary)
                        .textCase(nil)
                        .id(section.key)
                        // 下を 6 pt にしてあるのは、カプセル下端から先頭の画像までの合計 60.67 pt が
                        // Apple と一致したあとも、内訳が「見出しの字まで 36.67 / 字から画像まで 12.33」と
                        // Apple の 34.67 / 14.33 から 2 pt ずれていたため。足りないのは見出しの下だった（仕様 1.1 章）。
                        .listRowInsets(
                            EdgeInsets(
                                top: 8,
                                leading: horizontalMargin,
                                bottom: 6,
                                trailing: horizontalMargin
                            )
                        )
                }
            }

            if let activeJump {
                TrackJumpPager(jump: activeJump)
                    // 別の頭文字へ飛んだとき、前の末尾の表示状態を引き継いで読み込みが止まるのを防ぐ。
                    .id(ObjectIdentifier(activeJump.page))
                    .listRowSeparator(.hidden)
            } else if query.isEmpty {
                LibraryFeedLoader(feed: .tracks)
                    .listRowSeparator(.hidden)
            } else {
                ServerSearchPager(query: query, search: $search) {
                    try await library.searchTracksPage(query: $0, startIndex: $1)
                }
                .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        // 「再生 / シャッフル」から最初の頭文字見出しまでが 12 pt 広かった原因は
        // `listRowInsets` ではなく、`List` が節の前に足す既定の間隔（実測 22 pt）だった。
        // 見出し側の上余白 8 pt を削っても足りず、削れば見出しの字が行に貼り付く。
        // カプセル側（`TrackListActions`）はアルバム一覧と共用で、そちらは Apple と一致しているので触れない。
        // 10 pt は目標 34.3 pt から、カプセル下 12 pt・見出し上 8 pt・17 pt 太字の行内の余白約 4.3 pt を引いた残り（仕様 1.1 章）。
        // カプセル下端から先頭の画像の上端までの合計 60.67 pt は、この 10 pt と見出し下 6 pt で作る。
        // 一度この値を 12 pt にして合計を合わせたが、内訳を測ると見出しが 2 pt 下にいたので、
        // 足す場所を見出しの下へ移して 10 pt へ戻した。
        // 行送り・画像・罫線・左端は Apple と一致しているので触っていない。
        // この値は頭文字の区分どうしの間隔でもあるが、Apple 側の撮影に区分が 1 つしか写っておらず、
        // そちらが合っているかは**比較できていない**。
        .listSectionSpacing(10)
        .scrollContentBackground(.hidden)
        .refreshable {
            leaveJump()
            await library.loadTracks(force: true)
        }
    }

    // MARK: - 索引

    /// 絞り込み中は結果だけを見せ、消したら飛んだ先へ戻す。
    private var activeJump: TrackJump? { query.isEmpty ? jump : nil }

    private func indexKeys(sections: [TrackSection]) -> [String] {
        let loaded = sections.map(\.key)
        // 全曲が手元にあるか絞り込み中なら、実際にある区分だけを出す。
        guard query.isEmpty, !library.tracks.isEmpty, !library.page(for: .tracks).isComplete else { return loaded }
        return LibrarySectionIndex.fullIndexKeys(loadedKeys: loaded)
    }

    private func selectIndex(_ key: String, sections: [TrackSection], proxy: ScrollViewProxy) {
        requestedKey = nil
        guard query.isEmpty else { return proxy.scrollTo(key, anchor: .top) }
        let shown = sections.map(\.key)
        let route = LibraryIndexRoute(
            key: key, shownKeys: shown, mainKeys: jump == nil ? shown : mainKeys, activeJumpKey: jump?.key,
            activeJumpLandingKey: jump?.landingKey, isComplete: library.page(for: .tracks).isComplete)
        switch route {
        case .scroll(let target): proxy.scrollTo(target, anchor: .top)
        case .leaveJump(let target):
            leaveJump()
            pendingScrollKey = target
        case .search(let target): requestedKey = target
        }
    }

    /// 先頭からの一覧にある区分。
    private var mainKeys: [String] {
        LibrarySectionIndex.sections(from: LibrarySort.title.sort(library.tracks)).map(\.key)
    }

    private func leaveJump() {
        jump = nil
        requestedKey = nil
    }

    private func performJump() async {
        guard let key = requestedKey else { return }
        // 次の頭文字へ替わって取り消されたときは、新しい要求を消さない。
        defer { if !Task.isCancelled { requestedKey = nil } }
        // なぞって通り過ぎた頭文字ごとには問い合わせない。
        do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        isJumping = true
        defer { isJumping = false }
        let generation = library.generation
        do {
            let found = try await TrackJump.load(
                key: key, total: library.page(for: .tracks).totalRecordCount, fetch: library.fetchTracksPage)
            guard !Task.isCancelled, library.generation == generation, query.isEmpty, let found else { return }
            // 該当が無く先頭に着いたときは同じ曲が並ぶだけなので、飛んだ先を作らず先頭からの一覧へ戻す。
            let startsAtTop = found.page.items.first?.id == library.tracks.first?.id
            jump = startsAtTop && mainKeys.contains(found.landingKey) ? nil : found
            pendingScrollKey = found.landingKey
        } catch {
            // 取れなかったときは、今の一覧をそのまま残して理由だけを知らせる。
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            library.favoriteErrorMessage = error.localizedDescription
        }
    }

    // MARK: - 再生

    private func play(_ track: MediaItem, in queue: [MediaItem]) {
        guard let index = queue.firstIndex(where: { $0.id == track.id }) else { return }
        continuation?.cancel()
        // 絞り込み中は見えている結果だけ。全件を読み終えていれば、足す続きはない。
        let isPartial = ServerTrackSearch.term(for: query).isEmpty && !library.page(for: .tracks).isComplete
        player.play(items: queue, startingAt: index)
        guard isPartial else { return }
        let generation = player.queueGeneration
        let lastShownID = activeJump == nil ? nil : queue.last?.id
        continuation = Task {
            await player.appendRemainingTracks(
                expectedQueueGeneration: generation, onFailure: { library.favoriteErrorMessage = $0 },
                fetchingAll: {
                    LibrarySort.title.sort(try await library.fetchAllTracks()).continuing(after: lastShownID)
                })
        }
    }

    private func playAll(_ displayed: [MediaItem], shuffled: Bool) {
        continuation?.cancel()
        // 絞り込み中は、見えている結果だけを対象にする。
        guard ServerTrackSearch.term(for: query).isEmpty else {
            player.play(items: displayed, startingAt: shuffled ? nil : 0, shuffled: shuffled)
            return
        }
        let token = player.beginAsyncPlaybackRequest()
        preparingAction = shuffled ? .shuffle : .play
        Task {
            defer { preparingAction = nil }
            // 読み込み済みの分は先頭のページでしかないので、サーバーの全曲を対象にする。
            var fetched: [MediaItem] = []
            var failure: String?
            do {
                if shuffled {
                    fetched = try await library.fetchRandomTracks()
                } else {
                    // 一覧と同じ並びにしないと、先頭に見えている曲から始まらない。
                    fetched = LibrarySort.title.sort(try await library.fetchAllTracks())
                }
            } catch is CancellationError {
                return
            } catch {
                // 通信できないときは、下で読み込み済みの分を使う。
                failure = error.localizedDescription
            }
            // 待つ間に別の曲を選んだりログアウトしたりしたら、古い要求で上書きしない。
            guard player.isCurrentPlaybackRequest(token) else { return }
            // 一部しか積まれないことに気付けるよう、理由を知らせる。
            if let failure { library.favoriteErrorMessage = failure }
            let items = fetched.isEmpty ? displayed : fetched
            player.play(items: items, startingAt: shuffled ? nil : 0, shuffled: shuffled)
        }
    }

    @ViewBuilder
    private func status(hasMatches: Bool) -> some View {
        if !hasMatches, let searchError {
            // 取れなかったことを「該当なし」と伝えない。
            LoadErrorView(message: searchError) { searchAttempt += 1 }
        } else if !hasMatches, search.isPending(query) {
            // サーバーの応答前に「該当なし」と言い切らない。
            ProgressView()
        } else if !library.tracks.isEmpty, !hasMatches {
            ContentUnavailableView.search(text: query)
        } else if library.tracks.isEmpty, !hasMatches {
            switch library.tracksState {
            case .idle, .loading: ProgressView()
            case .failed(let message):
                LoadErrorView(message: message) { await library.loadTracks() }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("songs.error")
            case .loaded: ContentUnavailableView("曲がありません", systemImage: "music.note")
            }
        }
    }
}

/// 右端の頭文字索引。幅 16 pt を右端に寄せると文字の中心が Apple 実機と同じ約 385 pt に来る。
/// 区分が多いと画面の高さを超えて端が押せなくなるので、入る数まで間引き、なぞって全区分を選べるようにする。
private struct SectionIndexBar: View {
    let keys: [String]
    let select: (String) -> Void
    /// なぞっている位置の区分。同じ字の上で指が揺れるたびに、同じ区分を選び直さない。
    @GestureState private var draggedKey: String?

    /// 字が固定の 11 pt なので、行の高さも数で持てる。
    private static let rowHeight: CGFloat = 14
    private static let verticalMargin: CGFloat = 4

    var body: some View {
        GeometryReader { geometry in
            // キーボードや文字の大きい見出しで縮むので、入る数はその都度の高さから決める。
            let capacity = Int((geometry.size.height - Self.verticalMargin * 2) / Self.rowHeight)
            let positions = LibrarySectionIndex.visiblePositions(count: keys.count, capacity: capacity)
            VStack(spacing: 0) {
                ForEach(positions.map { keys[$0] }, id: \.self) { key in
                    Button {
                        select(key)
                    } label: {
                        Text(key)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.tint)
                            .frame(width: 16, height: Self.rowHeight)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("songs.index.\(key)")
                }
            }
            .contentShape(.rect)
            // 子のボタンより優先しないと、なぞり終わりに始点のボタンが反応して元の区分へ戻る。
            .highPriorityGesture(
                DragGesture(minimumDistance: 4)
                    .updating($draggedKey) { value, key, _ in
                        let span = Self.rowHeight * CGFloat(max(positions.count - 1, 1))
                        let fraction = (value.location.y - Self.rowHeight / 2) / span
                        key = keys[LibrarySectionIndex.position(atFraction: fraction, count: keys.count)]
                    }
            )
            .onChange(of: draggedKey) { _, key in
                if let key { select(key) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 16)
    }
}

private struct SongListRow: View {
    let track: MediaItem
    let horizontalMargin: CGFloat
    let play: () -> Void

    @Environment(PlaybackEngine.self) private var player

    var body: some View {
        HStack(spacing: 0) {
            Button {
                play()
            } label: {
                TrackRow(
                    track: track, showsArtwork: true, artworkSize: 48,
                    isCurrent: player.currentItem?.id == track.id, isPlaying: player.isPlaying
                )
            }
            .buttonStyle(.plain)

            RowMenu { TrackMenuItems(track: track) }
        }
        .contextMenu { TrackMenuItems(track: track, onPlay: play) }
        // 画像 48 pt に上下 4 pt で行送り 56 pt。画像どうしの間隔が Apple 実機の 8 pt になる。
        .listRowInsets(
            EdgeInsets(
                top: 4,
                leading: horizontalMargin,
                bottom: 4,
                trailing: horizontalMargin
            )
        )
    }
}
