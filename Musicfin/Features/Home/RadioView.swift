import SwiftUI

/// 実在するライブラリ項目を種に Jellyfin の Instant Mix を表示する。
struct RadioView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(LibraryStore.self) private var library
    @Environment(PlaybackEngine.self) private var player
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var showsAccount = false
    @State private var catalog = RadioMixCatalog()
    /// 今の一覧の種。履歴の並びが後から変わっても、流れている曲と局の表示がずれないように留める。
    @State private var selectedSeed: MediaItem?
    /// 画面へ戻るたびに作り直さないよう、今の一覧を作った接続先を覚える。
    @State private var mixClient: JellyfinClient?
    private var mix: [MediaItem] { catalog.items }

    private var activeSeed: MediaItem? {
        selectedSeed ?? library.frequentlyPlayed.first ?? library.recentlyPlayedAlbums.first
            ?? library.recentlyAdded.first
    }
    private var seeds: [MediaItem] {
        RadioStationSeeds.seeds(from: [
            library.frequentlyPlayed, library.recentlyPlayedAlbums, library.recentlyPlayedTracks,
            library.favoriteTracks.filter { library.isFavorite(for: $0) }, library.recentlyAdded,
        ])
    }
    private var horizontalMargin: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 34.5 : 20
    }
    /// iPad の広い窓は sidebar の下端にアカウントがある。
    private var hasSidebarAccount: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
    }
    private var accountName: String? {
        if case .signedIn(let user) = auth.state, !user.isEmpty { return user }
        return nil
    }

    var body: some View {
        Group {
            if activeSeed == nil, mix.isEmpty {
                centered { status }
            } else {
                stationList
            }
        }
        .background(AppBackdrop())
        .tabNavigationTitle(Text("ラジオ"))
        .toolbar {
            if !hasSidebarAccount {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showsAccount = true
                    } label: {
                        AccountAvatar(name: accountName, size: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("アカウント")
                }
                .compatibleSharedBackgroundHidden()
            }
        }
        .sheet(isPresented: $showsAccount) { AccountView() }
        .task(id: auth.client) {
            if mixClient != auth.client {
                mixClient = auth.client
                selectedSeed = nil
                catalog.reset()
            }
            await library.loadHome()
            if mix.isEmpty { await load() }
        }
        .prefetchArtwork(mix, size: 48)
    }

    private var stationList: some View {
        List {
            if let activeSeed {
                RadioStationHeader(
                    seeds: seeds, activeSeed: activeSeed, canPlay: !mix.isEmpty,
                    horizontalMargin: horizontalMargin, select: select,
                    play: { player.play(items: mix, startingAt: 0) }
                )
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            if mix.isEmpty {
                status
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                ForEach(Array(mix.enumerated()), id: \.element.id) { index, track in
                    trackRow(track, at: index)
                }
                continuation
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .refreshable { await refresh() }
    }

    private func trackRow(_ track: MediaItem, at index: Int) -> some View {
        HStack(spacing: 0) {
            Button {
                player.play(items: mix, startingAt: index)
            } label: {
                TrackRow(
                    track: track, showsArtwork: true, artworkSize: 48,
                    isCurrent: player.currentItem?.id == track.id, isPlaying: player.isPlaying)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("radio.track.\(track.id)")

            RowMenu { TrackMenuItems(track: track) }
        }
        .contextMenu {
            TrackMenuItems(track: track, onPlay: { player.play(items: mix, startingAt: index) })
        }
        .listRowInsets(EdgeInsets(top: 4, leading: horizontalMargin, bottom: 4, trailing: horizontalMargin))
        .listRowBackground(Color.clear)
    }

    /// 曲がまだ無い間の表示。
    @ViewBuilder
    private var status: some View {
        if let errorMessage = catalog.errorMessage {
            LoadErrorView(message: errorMessage) { await refresh() }
                .accessibilityIdentifier("radio.error")
                .padding(.horizontal, 20)
        } else if catalog.isLoading || library.homeState == .loading
            || (activeSeed != nil && !catalog.isComplete && !catalog.needsManualContinuation)
        {
            ProgressView("ステーションを作成中…")
                .accessibilityIdentifier("radio.loading")
        } else {
            VStack {
                ContentUnavailableView(
                    "再生できるステーションがありません",
                    systemImage: "dot.radiowaves.left.and.right",
                    description: Text("ライブラリに音楽を追加すると、ステーションを作成できます。")
                )
                .accessibilityIdentifier("radio.empty")
                if catalog.needsManualContinuation { continuation }
            }
        }
    }

    /// 読み込み中・失敗・空は画面の中央に置く。中身の大きさのままだと再試行が端へ寄り、帯に隠れる。
    private func centered(@ViewBuilder content: () -> some View) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func select(_ seed: MediaItem) {
        guard seed.id != activeSeed?.id else { return }
        selectedSeed = seed
        catalog.reset()
        Task { await load() }
    }

    private func refresh() async {
        catalog.reset()
        await library.loadHome(force: true)
        await load()
    }

    @ViewBuilder
    private var continuation: some View {
        if let message = catalog.errorMessage {
            LoadErrorView(message: message) { await load() }
        } else if catalog.needsManualContinuation {
            Button("さらに読み込む") { Task { await load() } }
        } else if !catalog.isComplete {
            PaginationLoader(revision: mix.count, isLoading: { catalog.isLoading }, load: { await load() })
        }
    }

    private func load() async {
        guard let client = auth.client, let userID = client.userID else { return }
        if selectedSeed == nil { selectedSeed = activeSeed }
        await catalog.loadNext(
            preferredSeed: selectedSeed,
            fetchSeeds: { offset in
                try await client.get(
                    "/Items", query: LibraryFeed.recentlyAdded.query(userID: userID, startIndex: offset))
            },
            fetchMix: { try await client.fetchInstantMix(from: $0, limit: 30) }
        )
    }
}

#Preview {
    NavigationStack { RadioView() }
        .environment(AuthStore())
        .environment(LibraryStore())
        .environment(PlaybackEngine())
}
