import SwiftUI

extension RootView {
    /// 参照の板は常に見えていて閉じられない。`.balanced` の split view は detail へ重ねずに
    /// 並べてくれるが、列幅と閉じる導線は SwiftUI 側から決められないので、
    /// `PadSplitViewConfigurator` が裏の `UISplitViewController` を直に設定する（仕様 6 章）。
    var padSplitView: some View {
        NavigationSplitView(columnVisibility: $padColumnVisibility) {
            padSidebar
                // 列そのものが地を持つので、板の material を見せるには一覧側と同じく外す。
                .scrollContentBackground(.hidden)
                .toolbar(removing: .sidebarToggle)
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbarVisibility(.hidden, for: .navigationBar)
                .background {
                    let shape = RoundedRectangle(
                        cornerRadius: PadShell.sidebarCornerRadius, style: .continuous)
                    shape.fill(.ultraThinMaterial)
                    // 素の material は黒地の上で白 12 % まで明るくなる。参照の板は実測 6 % なので、
                    // 透け方は残したまま黒を重ねて明るさだけ合わせる。
                    shape.fill(Color.black.opacity(0.5))
                    // `.navigationSplitViewColumnWidth` は `.balanced` では無視され、列幅が
                    // 320 pt に固定される。板を参照の 269.5 pt にできる唯一の経路がこれ。
                    PadSplitViewConfigurator(primaryColumnWidth: PadShell.sidebarWidth)
                }
        } detail: {
            padDetailColumn
                .toolbar(removing: .sidebarToggle)
        }
        .navigationSplitViewStyle(.balanced)
        // 端の払いや toolbar から閉じられても、参照どおり常に開いた状態へ戻す。
        // 狭い窓はこの shell へ来ない（`usesTabShell`）ので、ここで固定して詰むことはない。
        .onChange(of: padColumnVisibility) { _, visibility in
            if visibility != .all { padColumnVisibility = .all }
        }
        // 選択が変わったら detail に残った深い path を捨て、常に選択先の root から見せる。
        // 行が `Button` だったときは押した側でやっていた片付けで、選択へ移したぶんをここへ寄せる。
        .onChange(of: padSelection) { _, destination in
            homePath = NavigationPath()
            libraryPath = NavigationPath()
            searchPath = NavigationPath()
            if destination == .search { searchQuery = "" }
        }
        .sheet(isPresented: $showsAccount) { AccountView() }
    }

    private var padDetailColumn: some View {
        ZStack(alignment: .bottom) {
            padDetail
            if showsMiniPlayer {
                MiniPlayerView(
                    onFrameChange: { miniPlayerSource.rect = $0 },
                    forceExpanded: true
                ) { showsPlayer = true }
                .frame(maxWidth: 689)
                .frame(height: 63.5)
                .compatibleGlass(in: .rect(cornerRadius: 24, style: .continuous))
                .padding(.horizontal, 16)
                .background { PlayerZoomSource(source: miniPlayerSource) }
                // 下端 25 pt は窓の下端から測る（仕様 6 章）。帯は高さが決まっているので
                // `ignoresSafeArea` だけでは動かない。伸び縮みする枠でいったん包み、その枠を
                // 窓の下端まで広げてから 25 pt 詰める。枠のままだとホームインジケータぶん浮く。
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 25)
                .ignoresSafeArea(edges: .bottom)
            }
        }
    }

    /// `List(selection:)` は選択解除のために optional を要求するが、参照の板は必ずどこかが
    /// 選ばれている。空になった場合はホームとして扱い、detail を空白にしない。
    private var padDestination: PadDestination { padSelection ?? .home }

    @ViewBuilder
    private var padDetail: some View {
        switch padDestination {
        case .home:
            homeNavigation
        case .search:
            searchNavigation
        case .new:
            NavigationStack(path: $libraryPath) {
                AlbumGridView(title: String(localized: "新着"), albums: library.recentlyAdded, isTabRoot: true)
            }
        case .radio:
            NavigationStack(path: $libraryPath) { RadioView() }
        case .favorites:
            NavigationStack(path: $libraryPath) { FavoriteTracksView() }
        case .unavailable(let screen):
            padUnavailableDetail(screen)
        case .pinned:
            // 固定そのものが Jellyfin に無いので、開くのは行の見た目ではなく「ピン」の未対応案内。
            padUnavailableDetail(.pins)
        case .recentlyAdded:
            NavigationStack(path: $libraryPath) {
                AlbumGridView(title: String(localized: "最近追加した項目"), feed: .recentlyAdded)
            }
        case .albums:
            NavigationStack(path: $libraryPath) {
                AlbumGridView(title: String(localized: "アルバム"))
            }
        case .artists:
            NavigationStack(path: $libraryPath) { LibraryCollectionView(kind: .artists) }
        case .songs:
            NavigationStack(path: $libraryPath) { SongsView() }
        case .playlists:
            NavigationStack(path: $libraryPath) { LibraryCollectionView(kind: .playlists) }
        case .playlist(let playlist):
            NavigationStack(path: $libraryPath) { AlbumDetailView(album: playlist) }
        }
    }

    private func padUnavailableDetail(_ screen: PadUnavailable) -> some View {
        NavigationStack {
            ContentUnavailableView(
                screen.title,
                systemImage: screen.systemImage,
                description: Text("この項目は Jellyfin では扱えません。")
            )
            .navigationTitle(screen.title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}
